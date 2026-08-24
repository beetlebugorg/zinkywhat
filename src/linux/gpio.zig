//! GPIO character-device v2 uAPI (/dev/gpiochipN). Works on any Pi generation:
//! the controller is located by pinctrl label, so BCM pin numbers map straight
//! to line offsets whether the SoC is a BCM2835/2711 or an RP1.

const std = @import("std");
const linux = std.os.linux;
const ioc = @import("ioctl.zig");
const sys = @import("sys.zig");

pub const MAX_NAME_SIZE = 32;
pub const LINES_MAX = 64;
pub const LINE_NUM_ATTRS_MAX = 10;

const MAGIC: u32 = 0xB4;

pub const Flag = struct {
    pub const USED: u64 = 1 << 0;
    pub const ACTIVE_LOW: u64 = 1 << 1;
    pub const INPUT: u64 = 1 << 2;
    pub const OUTPUT: u64 = 1 << 3;
    pub const EDGE_RISING: u64 = 1 << 4;
    pub const EDGE_FALLING: u64 = 1 << 5;
    pub const OPEN_DRAIN: u64 = 1 << 6;
    pub const OPEN_SOURCE: u64 = 1 << 7;
    pub const BIAS_PULL_UP: u64 = 1 << 8;
    pub const BIAS_PULL_DOWN: u64 = 1 << 9;
    pub const BIAS_DISABLED: u64 = 1 << 10;
};

const ATTR_ID_FLAGS: u32 = 1;
const ATTR_ID_OUTPUT_VALUES: u32 = 2;
const ATTR_ID_DEBOUNCE: u32 = 3;

pub const ChipInfo = extern struct {
    name: [MAX_NAME_SIZE]u8,
    label: [MAX_NAME_SIZE]u8,
    lines: u32,
};

pub const LineValues = extern struct {
    bits: u64 = 0,
    mask: u64 = 0,
};

pub const LineAttribute = extern struct {
    id: u32 = 0,
    padding: u32 = 0,
    value: u64 = 0,
};

pub const LineConfigAttribute = extern struct {
    attr: LineAttribute = .{},
    mask: u64 = 0,
};

pub const LineConfig = extern struct {
    flags: u64 = 0,
    num_attrs: u32 = 0,
    padding: [5]u32 = @splat(0),
    attrs: [LINE_NUM_ATTRS_MAX]LineConfigAttribute = @splat(.{}),
};

pub const LineRequest = extern struct {
    offsets: [LINES_MAX]u32 = @splat(0),
    consumer: [MAX_NAME_SIZE]u8 = @splat(0),
    config: LineConfig = .{},
    num_lines: u32 = 0,
    event_buffer_size: u32 = 0,
    padding: [5]u32 = @splat(0),
    fd: i32 = 0,
};

comptime {
    // Guard against silent ABI drift; these are fixed by the kernel uAPI.
    std.debug.assert(@sizeOf(ChipInfo) == 68);
    std.debug.assert(@sizeOf(LineConfig) == 272);
    std.debug.assert(@sizeOf(LineRequest) == 592);
}

pub const Error = error{
    OpenFailed,
    IoctlFailed,
    AccessDenied,
    NoDevice,
    DeviceBusy,
    ChipNotFound,
    TooManyLines,
};

fn check(rc: usize) Error!void {
    return switch (linux.errno(rc)) {
        .SUCCESS => {},
        .ACCES, .PERM => Error.AccessDenied,
        .NOENT, .NODEV => Error.NoDevice,
        .BUSY => Error.DeviceBusy,
        else => Error.IoctlFailed,
    };
}

/// Pinctrl labels for the header GPIO across Pi generations.
const header_labels = [_][]const u8{
    "pinctrl-rp1", // Pi 5
    "pinctrl-bcm2711", // Pi 4
    "pinctrl-bcm2835", // Pi 3 and earlier
};

pub const Chip = struct {
    fd: linux.fd_t,
    label: [MAX_NAME_SIZE]u8,
    lines: u32,

    pub fn open(path: []const u8) !Chip {
        const fd = sys.open(path, sys.rdwr) catch |e| switch (e) {
            sys.Error.AccessDenied => return Error.AccessDenied,
            sys.Error.NoDevice => return Error.NoDevice,
            else => return Error.OpenFailed,
        };
        errdefer sys.close(fd);

        var info: ChipInfo = undefined;
        try check(linux.ioctl(fd, ioc.IOR(MAGIC, 0x01, ChipInfo), @intFromPtr(&info)));
        return .{ .fd = fd, .label = info.label, .lines = info.lines };
    }

    /// Finds the chip that owns the 40-pin header, so caller-supplied BCM
    /// numbers are valid line offsets. Probes /dev/gpiochipN directly rather
    /// than scanning the directory, since the numbering is dense and small.
    pub fn openHeader() !Chip {
        var n: u8 = 0;
        while (n < 16) : (n += 1) {
            var path_buf: [32]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buf, "/dev/gpiochip{d}", .{n}) catch continue;

            var chip = Chip.open(path) catch continue;
            const label = std.mem.sliceTo(&chip.label, 0);
            for (header_labels) |want| {
                if (std.mem.eql(u8, label, want)) return chip;
            }
            chip.close();
        }
        return Error.ChipNotFound;
    }

    pub fn close(self: *Chip) void {
        sys.close(self.fd);
        self.fd = -1;
    }

    /// Requests `offsets` as outputs, driving `initial` (bit i = offsets[i])
    /// from the moment the lines are claimed, so RESET/CS never glitch low.
    pub fn requestOutputs(self: *Chip, offsets: []const u32, initial: u64, consumer: []const u8) !Lines {
        var req = LineRequest{};
        if (offsets.len > LINES_MAX) return Error.TooManyLines;
        for (offsets, 0..) |off, i| req.offsets[i] = off;
        req.num_lines = @intCast(offsets.len);
        copyConsumer(&req.consumer, consumer);

        req.config.flags = Flag.OUTPUT | Flag.BIAS_DISABLED;
        req.config.num_attrs = 1;
        req.config.attrs[0] = .{
            .attr = .{ .id = ATTR_ID_OUTPUT_VALUES, .value = initial },
            .mask = (@as(u64, 1) << @intCast(offsets.len)) - 1,
        };

        try check(linux.ioctl(self.fd, ioc.IOWR(MAGIC, 0x07, LineRequest), @intFromPtr(&req)));
        return .{ .fd = req.fd, .count = @intCast(offsets.len) };
    }

    pub fn requestInput(self: *Chip, offset: u32, consumer: []const u8) !Lines {
        var req = LineRequest{};
        req.offsets[0] = offset;
        req.num_lines = 1;
        copyConsumer(&req.consumer, consumer);
        req.config.flags = Flag.INPUT | Flag.BIAS_DISABLED;

        try check(linux.ioctl(self.fd, ioc.IOWR(MAGIC, 0x07, LineRequest), @intFromPtr(&req)));
        return .{ .fd = req.fd, .count = 1 };
    }
};

fn copyConsumer(dst: *[MAX_NAME_SIZE]u8, name: []const u8) void {
    const n = @min(name.len, MAX_NAME_SIZE - 1);
    @memcpy(dst[0..n], name[0..n]);
    dst[n] = 0;
}

/// A claimed set of lines. Bit `i` in every mask/value refers to the `i`th
/// offset passed at request time, not to the GPIO number.
pub const Lines = struct {
    fd: i32,
    count: u6,

    pub fn close(self: *Lines) void {
        sys.close(self.fd);
        self.fd = -1;
    }

    pub fn setValues(self: *Lines, mask: u64, bits: u64) !void {
        var v = LineValues{ .bits = bits, .mask = mask };
        try check(linux.ioctl(self.fd, ioc.IOWR(MAGIC, 0x0F, LineValues), @intFromPtr(&v)));
    }

    pub fn setOne(self: *Lines, index: u6, value: bool) !void {
        const bit = @as(u64, 1) << index;
        try self.setValues(bit, if (value) bit else 0);
    }

    pub fn getValues(self: *Lines, mask: u64) !u64 {
        var v = LineValues{ .bits = 0, .mask = mask };
        try check(linux.ioctl(self.fd, ioc.IOWR(MAGIC, 0x0E, LineValues), @intFromPtr(&v)));
        return v.bits;
    }

    pub fn getOne(self: *Lines, index: u6) !bool {
        const bit = @as(u64, 1) << index;
        return (try self.getValues(bit)) & bit != 0;
    }
};
