//! Reads live host metrics from procfs/sysfs for the status demo.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("linux/sys.zig");

const readFile = sys.readSmallFile;

/// Field `n` (0-based) of a whitespace-separated line.
fn field(line: []const u8, n: usize) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, line, " \t");
    var i: usize = 0;
    while (it.next()) |tok| : (i += 1) {
        if (i == n) return tok;
    }
    return null;
}

pub fn hostname(buf: []u8) []const u8 {
    var tmp: [128]u8 = undefined;
    if (readFile("/proc/sys/kernel/hostname", &tmp)) |h| {
        const n = @min(h.len, buf.len);
        @memcpy(buf[0..n], h[0..n]);
        return buf[0..n];
    }
    const fallback = "raspberrypi";
    const n = @min(fallback.len, buf.len);
    @memcpy(buf[0..n], fallback[0..n]);
    return buf[0..n];
}

/// Seconds since boot.
pub fn uptimeSecs() u64 {
    var buf: [64]u8 = undefined;
    const line = readFile("/proc/uptime", &buf) orelse return 0;
    const first = field(line, 0) orelse return 0;
    const v = std.fmt.parseFloat(f64, first) catch return 0;
    return @intFromFloat(v);
}

pub const Load = struct { one: f32 = 0, five: f32 = 0, fifteen: f32 = 0 };

pub fn loadAvg() Load {
    var buf: [128]u8 = undefined;
    const line = readFile("/proc/loadavg", &buf) orelse return .{};
    var out = Load{};
    if (field(line, 0)) |s| out.one = std.fmt.parseFloat(f32, s) catch 0;
    if (field(line, 1)) |s| out.five = std.fmt.parseFloat(f32, s) catch 0;
    if (field(line, 2)) |s| out.fifteen = std.fmt.parseFloat(f32, s) catch 0;
    return out;
}

/// SoC temperature in degrees C, or null if no thermal zone is exposed.
pub fn cpuTempC() ?f32 {
    var buf: [32]u8 = undefined;
    const s = readFile("/sys/class/thermal/thermal_zone0/temp", &buf) orelse return null;
    const milli = std.fmt.parseInt(i64, s, 10) catch return null;
    return @as(f32, @floatFromInt(milli)) / 1000.0;
}

pub const Memory = struct { total_kb: u64 = 0, available_kb: u64 = 0 };

pub fn memory() Memory {
    var buf: [4096]u8 = undefined;
    const text = readFile("/proc/meminfo", &buf) orelse return .{};
    var out = Memory{};
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "MemTotal:")) {
            if (field(line, 1)) |v| out.total_kb = std.fmt.parseInt(u64, v, 10) catch 0;
        } else if (std.mem.startsWith(u8, line, "MemAvailable:")) {
            if (field(line, 1)) |v| out.available_kb = std.fmt.parseInt(u64, v, 10) catch 0;
        }
    }
    return out;
}

/// Sampler for CPU utilisation, which is only meaningful as a delta between
/// two readings of /proc/stat.
pub const CpuSampler = struct {
    prev_idle: u64 = 0,
    prev_total: u64 = 0,
    primed: bool = false,

    fn read(self: *CpuSampler) ?struct { idle: u64, total: u64 } {
        _ = self;
        var buf: [512]u8 = undefined;
        const text = readFile("/proc/stat", &buf) orelse return null;
        var it = std.mem.splitScalar(u8, text, '\n');
        const line = it.next() orelse return null;
        if (!std.mem.startsWith(u8, line, "cpu ")) return null;

        var total: u64 = 0;
        var idle: u64 = 0;
        var tok = std.mem.tokenizeAny(u8, line[4..], " \t");
        var i: usize = 0;
        while (tok.next()) |t| : (i += 1) {
            const v = std.fmt.parseInt(u64, t, 10) catch continue;
            total += v;
            // Fields 3 and 4 are idle and iowait.
            if (i == 3 or i == 4) idle += v;
        }
        return .{ .idle = idle, .total = total };
    }

    /// Fraction busy in [0, 1] since the previous call. The first call primes
    /// the sampler and reports 0.
    pub fn sample(self: *CpuSampler) f32 {
        const cur = self.read() orelse return 0;
        defer {
            self.prev_idle = cur.idle;
            self.prev_total = cur.total;
            self.primed = true;
        }
        if (!self.primed) return 0;

        const d_total = cur.total -| self.prev_total;
        const d_idle = cur.idle -| self.prev_idle;
        if (d_total == 0) return 0;
        const busy = d_total -| d_idle;
        return @as(f32, @floatFromInt(busy)) / @as(f32, @floatFromInt(d_total));
    }
};

pub const Disk = struct { total_bytes: u64 = 0, free_bytes: u64 = 0 };

pub fn disk(path: []const u8) Disk {
    const st = sys.statfs(path) orelse return .{};
    const bsize: u64 = @intCast(st.f_bsize);
    return .{
        .total_bytes = st.f_blocks * bsize,
        .free_bytes = st.f_bavail * bsize,
    };
}

/// Formats a byte count as a short human-readable string ("3.7G").
pub fn humanBytes(buf: []u8, bytes: u64) []const u8 {
    const units = [_][]const u8{ "B", "K", "M", "G", "T" };
    var v: f64 = @floatFromInt(bytes);
    var u: usize = 0;
    while (v >= 1024.0 and u + 1 < units.len) : (u += 1) v /= 1024.0;
    return std.fmt.bufPrint(buf, "{d:.1}{s}", .{ v, units[u] }) catch "?";
}

pub fn formatUptime(buf: []u8, secs: u64) []const u8 {
    const d = secs / 86400;
    const h = (secs % 86400) / 3600;
    const m = (secs % 3600) / 60;
    if (d > 0) return std.fmt.bufPrint(buf, "{d}d {d}h", .{ d, h }) catch "?";
    if (h > 0) return std.fmt.bufPrint(buf, "{d}h {d}m", .{ h, m }) catch "?";
    return std.fmt.bufPrint(buf, "{d}m", .{m}) catch "?";
}

const testing = std.testing;

test "humanBytes scales units" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("512.0B", humanBytes(&buf, 512));
    try testing.expectEqualStrings("1.0K", humanBytes(&buf, 1024));
    try testing.expectEqualStrings("1.0G", humanBytes(&buf, 1024 * 1024 * 1024));
}

test "formatUptime picks a sensible unit" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("5m", formatUptime(&buf, 300));
    try testing.expectEqualStrings("2h 5m", formatUptime(&buf, 7500));
    try testing.expectEqualStrings("1d 2h", formatUptime(&buf, 93600));
}

test "reads real host metrics without trapping" {
    var buf: [128]u8 = undefined;
    _ = hostname(&buf);
    _ = uptimeSecs();
    _ = loadAvg();
    _ = cpuTempC();
    _ = memory();
    _ = disk("/");
    var s = CpuSampler{};
    _ = s.sample();
}
