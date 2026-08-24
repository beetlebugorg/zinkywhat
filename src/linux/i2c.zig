//! Minimal i2c-dev binding, enough to read the Inky's display-type EEPROM.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

const I2C_SLAVE: u32 = 0x0703;
const I2C_RDWR: u32 = 0x0707;
const I2C_M_RD: u16 = 0x0001;

pub const Msg = extern struct {
    addr: u16,
    flags: u16,
    len: u16,
    buf: u64,
};

pub const RdwrData = extern struct {
    msgs: u64,
    nmsgs: u32,
};

comptime {
    std.debug.assert(@sizeOf(Msg) == 16);
}

pub const Error = error{
    OpenFailed,
    IoctlFailed,
    AccessDenied,
    NoDevice,
    NoAck,
};

fn check(rc: usize) Error!void {
    return switch (linux.errno(rc)) {
        .SUCCESS => {},
        .ACCES, .PERM => Error.AccessDenied,
        .NOENT, .NODEV => Error.NoDevice,
        .REMOTEIO, .NXIO => Error.NoAck,
        else => Error.IoctlFailed,
    };
}

pub const I2c = struct {
    fd: linux.fd_t,

    pub fn open(path: []const u8) !I2c {
        const fd = sys.open(path, sys.rdwr) catch |e| switch (e) {
            sys.Error.AccessDenied => return Error.AccessDenied,
            sys.Error.NoDevice => return Error.NoDevice,
            else => return Error.OpenFailed,
        };
        return .{ .fd = fd };
    }

    pub fn close(self: *I2c) void {
        sys.close(self.fd);
        self.fd = -1;
    }

    /// Writes a register address then reads `out.len` bytes in one bus
    /// transaction (repeated START), which is what 24Cxx EEPROMs expect.
    pub fn writeRead(self: *I2c, addr: u16, reg: []const u8, out: []u8) !void {
        var msgs = [2]Msg{
            .{ .addr = addr, .flags = 0, .len = @intCast(reg.len), .buf = @intFromPtr(reg.ptr) },
            .{ .addr = addr, .flags = I2C_M_RD, .len = @intCast(out.len), .buf = @intFromPtr(out.ptr) },
        };
        var data = RdwrData{ .msgs = @intFromPtr(&msgs), .nmsgs = 2 };
        try check(linux.ioctl(self.fd, I2C_RDWR, @intFromPtr(&data)));
    }
};
