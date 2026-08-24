//! Thin syscall helpers. The driver talks to character devices and procfs
//! directly, so it deliberately bypasses `std.Io` and its allocator/context
//! plumbing in favour of raw file descriptors.

const std = @import("std");
const linux = std.os.linux;

pub const fd_t = linux.fd_t;

pub const Error = error{
    OpenFailed,
    AccessDenied,
    NoDevice,
    DeviceBusy,
    ReadFailed,
    PathTooLong,
};

pub const rdwr: linux.O = .{ .ACCMODE = .RDWR, .CLOEXEC = true };
pub const rdonly: linux.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };

fn mapOpenErrno(e: linux.E) Error {
    return switch (e) {
        .ACCES, .PERM => Error.AccessDenied,
        .NOENT, .NODEV, .NXIO => Error.NoDevice,
        .BUSY => Error.DeviceBusy,
        else => Error.OpenFailed,
    };
}

pub fn open(path: []const u8, flags: linux.O) Error!fd_t {
    var buf: [256]u8 = undefined;
    if (path.len >= buf.len) return Error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    const rc = linux.open(@ptrCast(&buf), flags, 0);
    return switch (linux.errno(rc)) {
        .SUCCESS => @intCast(rc),
        else => |e| mapOpenErrno(e),
    };
}

pub const wronly_create: linux.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true };

/// Creates or truncates a file for writing.
pub fn create(path: []const u8) Error!fd_t {
    var buf: [256]u8 = undefined;
    if (path.len >= buf.len) return Error.PathTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    const rc = linux.open(@ptrCast(&buf), wronly_create, 0o644);
    return switch (linux.errno(rc)) {
        .SUCCESS => @intCast(rc),
        else => |e| mapOpenErrno(e),
    };
}

pub fn writeAll(fd: fd_t, bytes: []const u8) Error!void {
    var off: usize = 0;
    while (off < bytes.len) {
        const rc = linux.write(fd, bytes.ptr + off, bytes.len - off);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return Error.ReadFailed;
                off += rc;
            },
            .INTR => {},
            else => return Error.ReadFailed,
        }
    }
}

pub fn close(fd: fd_t) void {
    _ = linux.close(fd);
}

pub fn read(fd: fd_t, buf: []u8) Error!usize {
    const rc = linux.read(fd, buf.ptr, buf.len);
    return switch (linux.errno(rc)) {
        .SUCCESS => rc,
        else => Error.ReadFailed,
    };
}

/// Reads a whole small file (procfs/sysfs) into `buf`, returning the trimmed
/// contents, or null if it could not be read.
pub fn readSmallFile(path: []const u8, buf: []u8) ?[]const u8 {
    const fd = open(path, rdonly) catch return null;
    defer close(fd);
    const n = read(fd, buf) catch return null;
    if (n == 0) return null;
    return std.mem.trim(u8, buf[0..n], " \t\r\n");
}

/// Reads a whole file into freshly allocated memory. `max` caps the size, so a
/// mistaken path cannot exhaust memory.
pub fn readFileAlloc(allocator: std.mem.Allocator, path: []const u8, max: usize) ![]u8 {
    const fd = try open(path, rdonly);
    defer close(fd);

    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);

    var chunk: [64 * 1024]u8 = undefined;
    while (true) {
        const n = try read(fd, &chunk);
        if (n == 0) break;
        if (list.items.len + n > max) return Error.ReadFailed;
        try list.appendSlice(allocator, chunk[0..n]);
    }
    return list.toOwnedSlice(allocator);
}

/// struct statfs as the arm64 kernel defines it (identical to statfs64).
pub const Statfs = extern struct {
    f_type: i64,
    f_bsize: i64,
    f_blocks: u64,
    f_bfree: u64,
    f_bavail: u64,
    f_files: u64,
    f_ffree: u64,
    f_fsid: [2]i32,
    f_namelen: i64,
    f_frsize: i64,
    f_flags: i64,
    f_spare: [4]i64,
};

comptime {
    std.debug.assert(@sizeOf(Statfs) == 120);
}

pub fn statfs(path: []const u8) ?Statfs {
    var pbuf: [256]u8 = undefined;
    if (path.len >= pbuf.len) return null;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;

    var st: Statfs = undefined;
    const rc = linux.syscall2(.statfs, @intFromPtr(&pbuf), @intFromPtr(&st));
    if (linux.errno(rc) != .SUCCESS) return null;
    return st;
}

/// Nanoseconds from the monotonic clock. Immune to wall-clock adjustments,
/// which matters because these values are only ever subtracted.
pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

/// Sleeps at least `ns`, resuming across signal interruptions.
pub fn sleepNs(ns: u64) void {
    var req: linux.timespec = .{
        .sec = @intCast(ns / std.time.ns_per_s),
        .nsec = @intCast(ns % std.time.ns_per_s),
    };
    var rem: linux.timespec = undefined;
    while (true) {
        const rc = linux.nanosleep(&req, &rem);
        if (linux.errno(rc) != .INTR) return;
        req = rem;
    }
}

/// Spin-then-sleep mutex.
///
/// `std.Io.Mutex` in 0.16 requires an `Io` instance, which this driver
/// deliberately does not carry. Contention here is rare and critical sections
/// are microseconds long, so backing off to a short sleep is more than
/// adequate and keeps the dependency surface at zero.
pub const Mutex = struct {
    state: std.atomic.Mutex = .unlocked,

    pub fn lock(self: *Mutex) void {
        var spins: u32 = 0;
        while (!self.state.tryLock()) {
            spins += 1;
            if (spins < 128) {
                std.atomic.spinLoopHint();
            } else {
                sleepNs(50 * std.time.ns_per_us);
            }
        }
    }

    pub fn unlock(self: *Mutex) void {
        self.state.unlock();
    }
};

test "monotonic clock advances across a sleep" {
    const a = monotonicNs();
    sleepNs(2 * std.time.ns_per_ms);
    try std.testing.expect(monotonicNs() > a);
}

test "mutex round-trips" {
    var m = Mutex{};
    m.lock();
    m.unlock();
    m.lock();
    m.unlock();
}

test "statfs reports a non-empty root filesystem" {
    const st = statfs("/") orelse return error.SkipZigTest;
    try std.testing.expect(st.f_blocks > 0);
    try std.testing.expect(st.f_bsize > 0);
}

test "readSmallFile reads procfs" {
    var buf: [256]u8 = undefined;
    const s = readSmallFile("/proc/uptime", &buf) orelse return error.SkipZigTest;
    try std.testing.expect(s.len > 0);
}
