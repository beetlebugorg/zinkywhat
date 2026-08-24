//! Minimal spidev (/dev/spidevB.D) binding: mode, speed, and TX transfers.

const std = @import("std");
const linux = std.os.linux;
const ioc = @import("ioctl.zig");
const sys = @import("sys.zig");

const MAGIC: u32 = 'k';

pub const Mode = struct {
    pub const CPHA: u32 = 0x01;
    pub const CPOL: u32 = 0x02;
    pub const CS_HIGH: u32 = 0x04;
    pub const LSB_FIRST: u32 = 0x08;
    pub const THREE_WIRE: u32 = 0x10;
    pub const LOOP: u32 = 0x20;
    pub const NO_CS: u32 = 0x40;
    pub const READY: u32 = 0x80;
    /// SSD16xx samples on the rising edge with an idle-low clock: CPOL=0, CPHA=0.
    pub const MODE_0: u32 = 0;
};

/// struct spi_ioc_transfer — 32 bytes, must match the kernel exactly.
pub const Transfer = extern struct {
    tx_buf: u64 = 0,
    rx_buf: u64 = 0,
    len: u32 = 0,
    speed_hz: u32 = 0,
    delay_usecs: u16 = 0,
    bits_per_word: u8 = 0,
    cs_change: u8 = 0,
    tx_nbits: u8 = 0,
    rx_nbits: u8 = 0,
    word_delay_usecs: u8 = 0,
    pad: u8 = 0,
};

comptime {
    std.debug.assert(@sizeOf(Transfer) == 32);
}

fn WR_MODE32() u32 {
    return ioc.IOW(MAGIC, 5, u32);
}
fn WR_BITS_PER_WORD() u32 {
    return ioc.IOW(MAGIC, 3, u8);
}
fn WR_MAX_SPEED_HZ() u32 {
    return ioc.IOW(MAGIC, 4, u32);
}
fn MESSAGE(n: u32) u32 {
    return ioc.IOW_SIZE(MAGIC, 0, n * @sizeOf(Transfer));
}

pub const Error = error{
    OpenFailed,
    IoctlFailed,
    AccessDenied,
    NoDevice,
    DeviceBusy,
    TransferTooLarge,
};

fn check(rc: usize) Error!void {
    return switch (linux.errno(rc)) {
        .SUCCESS => {},
        .ACCES, .PERM => Error.AccessDenied,
        .NOENT, .NODEV => Error.NoDevice,
        .BUSY => Error.DeviceBusy,
        .MSGSIZE, .@"2BIG" => Error.TransferTooLarge,
        else => Error.IoctlFailed,
    };
}

pub const Spi = struct {
    fd: linux.fd_t,
    speed_hz: u32,
    /// spidev's per-transfer ceiling (module param `bufsiz`, 4096 by default).
    chunk: usize,

    pub fn open(path: []const u8, speed_hz: u32, mode: u32, chunk: usize) !Spi {
        const fd = sys.open(path, sys.rdwr) catch |e| switch (e) {
            sys.Error.AccessDenied => return Error.AccessDenied,
            sys.Error.NoDevice => return Error.NoDevice,
            else => return Error.OpenFailed,
        };
        errdefer sys.close(fd);

        var m: u32 = mode;
        try check(linux.ioctl(fd, WR_MODE32(), @intFromPtr(&m)));

        var bits: u8 = 8;
        try check(linux.ioctl(fd, WR_BITS_PER_WORD(), @intFromPtr(&bits)));

        var hz: u32 = speed_hz;
        try check(linux.ioctl(fd, WR_MAX_SPEED_HZ(), @intFromPtr(&hz)));

        return .{ .fd = fd, .speed_hz = speed_hz, .chunk = chunk };
    }

    pub fn close(self: *Spi) void {
        sys.close(self.fd);
        self.fd = -1;
    }

    /// Write-only transfer, split into `chunk`-sized pieces. Chip-select is
    /// driven by the caller over GPIO (see `Mode.NO_CS`), so splitting a
    /// logical transfer across several ioctls does not disturb the frame.
    pub fn write(self: *Spi, bytes: []const u8) !void {
        var off: usize = 0;
        while (off < bytes.len) {
            const n = @min(self.chunk, bytes.len - off);
            var xfer = Transfer{
                .tx_buf = @intFromPtr(bytes.ptr + off),
                .rx_buf = 0,
                .len = @intCast(n),
                .speed_hz = self.speed_hz,
                .bits_per_word = 8,
                .cs_change = 0,
            };
            try check(linux.ioctl(self.fd, MESSAGE(1), @intFromPtr(&xfer)));
            off += n;
        }
    }

    /// Reads spidev's configured max transfer size, falling back to 4096.
    pub fn detectChunkSize() usize {
        var buf: [32]u8 = undefined;
        const s = sys.readSmallFile("/sys/module/spidev/parameters/bufsiz", &buf) orelse return 4096;
        return std.fmt.parseInt(usize, s, 10) catch 4096;
    }
};
