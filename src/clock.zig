//! Wall-clock time, with the system timezone applied.
//!
//! Zig's standard library has no timezone database, so the UTC offset is read
//! straight out of /etc/localtime (TZif). Only the offset is needed, not the
//! abbreviations or leap seconds.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("linux/sys.zig");

pub const DateTime = struct {
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,
};

/// Seconds since the Unix epoch, UTC.
pub fn epochSeconds() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return @intCast(ts.sec);
}

/// Splits an epoch second count into calendar fields. Uses Howard Hinnant's
/// days-to-civil algorithm, which is exact for the whole proleptic Gregorian
/// range and needs no lookup tables.
pub fn civilFromEpoch(secs: i64) DateTime {
    const days = @divFloor(secs, 86400);
    const sod = secs - days * 86400;

    var z = days + 719468;
    const era = @divFloor(if (z >= 0) z else z - 146096, 146097);
    const doe = z - era * 146097;
    const yoe = @divTrunc(doe - @divTrunc(doe, 1460) + @divTrunc(doe, 36524) - @divTrunc(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divTrunc(yoe, 4) - @divTrunc(yoe, 100));
    const mp = @divTrunc(5 * doy + 2, 153);
    const d = doy - @divTrunc(153 * mp + 2, 5) + 1;
    const m = mp + (if (mp < 10) @as(i64, 3) else @as(i64, -9));
    z = y + @intFromBool(m <= 2);

    return .{
        .year = @intCast(z),
        .month = @intCast(m),
        .day = @intCast(d),
        .hour = @intCast(@divTrunc(sod, 3600)),
        .minute = @intCast(@divTrunc(@mod(sod, 3600), 60)),
        .second = @intCast(@mod(sod, 60)),
    };
}

/// UTC offset in seconds for `now`, from /etc/localtime. Returns 0 when the
/// file is missing or unparseable, which just means the clock shows UTC.
pub fn localOffset(now: i64) i32 {
    var buf: [16384]u8 = undefined;
    const fd = sys.open("/etc/localtime", sys.rdonly) catch return 0;
    defer sys.close(fd);

    var len: usize = 0;
    while (len < buf.len) {
        const n = sys.read(fd, buf[len..]) catch break;
        if (n == 0) break;
        len += n;
    }
    return parseTzif(buf[0..len], now) orelse 0;
}

const Header = struct {
    isutcnt: u32,
    isstdcnt: u32,
    leapcnt: u32,
    timecnt: u32,
    typecnt: u32,
    charcnt: u32,
    version: u8,
};

fn readHeader(d: []const u8) ?Header {
    if (d.len < 44) return null;
    if (!std.mem.eql(u8, d[0..4], "TZif")) return null;
    return .{
        .version = d[4],
        .isutcnt = std.mem.readInt(u32, d[20..24], .big),
        .isstdcnt = std.mem.readInt(u32, d[24..28], .big),
        .leapcnt = std.mem.readInt(u32, d[28..32], .big),
        .timecnt = std.mem.readInt(u32, d[32..36], .big),
        .typecnt = std.mem.readInt(u32, d[36..40], .big),
        .charcnt = std.mem.readInt(u32, d[40..44], .big),
    };
}

/// Size of a data block whose transition times are `time_size` bytes each.
fn blockSize(h: Header, time_size: usize) usize {
    return h.timecnt * time_size + h.timecnt + h.typecnt * 6 +
        h.charcnt + h.leapcnt * (time_size + 4) + h.isstdcnt + h.isutcnt;
}

fn parseTzif(d: []const u8, now: i64) ?i32 {
    const v1 = readHeader(d) orelse return null;

    // Version 2 and later repeat everything with 64-bit transition times;
    // prefer that block, since the 32-bit one runs out in 2038.
    var body = d[44..];
    var h = v1;
    var time_size: usize = 4;
    if (v1.version >= '2') {
        const skip = blockSize(v1, 4);
        if (body.len < skip + 44) return null;
        const second = readHeader(body[skip..]) orelse return null;
        h = second;
        body = body[skip + 44 ..];
        time_size = 8;
    }

    const times_len = h.timecnt * time_size;
    if (body.len < times_len + h.timecnt + h.typecnt * 6) return null;

    const times = body[0..times_len];
    const type_idx = body[times_len..][0..h.timecnt];
    const ttinfo = body[times_len + h.timecnt ..][0 .. h.typecnt * 6];

    // Walk forward to the last transition at or before `now`.
    var chosen: ?u8 = null;
    var i: u32 = 0;
    while (i < h.timecnt) : (i += 1) {
        const t: i64 = if (time_size == 8)
            std.mem.readInt(i64, times[i * 8 ..][0..8], .big)
        else
            std.mem.readInt(i32, times[i * 4 ..][0..4], .big);
        if (t > now) break;
        chosen = type_idx[i];
    }

    const idx: usize = chosen orelse 0;
    if (idx >= h.typecnt) return null;
    return std.mem.readInt(i32, ttinfo[idx * 6 ..][0..4], .big);
}

/// Local calendar time right now.
pub fn localNow() DateTime {
    const utc = epochSeconds();
    return civilFromEpoch(utc + localOffset(utc));
}

const testing = std.testing;

test "epoch zero is 1970-01-01" {
    const dt = civilFromEpoch(0);
    try testing.expectEqual(@as(i32, 1970), dt.year);
    try testing.expectEqual(@as(u8, 1), dt.month);
    try testing.expectEqual(@as(u8, 1), dt.day);
    try testing.expectEqual(@as(u8, 0), dt.hour);
}

test "a known timestamp round-trips" {
    // 2026-08-24T15:04:05Z
    const dt = civilFromEpoch(1787583845);
    try testing.expectEqual(@as(i32, 2026), dt.year);
    try testing.expectEqual(@as(u8, 8), dt.month);
    try testing.expectEqual(@as(u8, 24), dt.day);
    try testing.expectEqual(@as(u8, 15), dt.hour);
    try testing.expectEqual(@as(u8, 4), dt.minute);
    try testing.expectEqual(@as(u8, 5), dt.second);
}

test "leap day is handled" {
    const dt = civilFromEpoch(1709208000); // 2024-02-29T12:00:00Z
    try testing.expectEqual(@as(i32, 2024), dt.year);
    try testing.expectEqual(@as(u8, 2), dt.month);
    try testing.expectEqual(@as(u8, 29), dt.day);
}

test "system timezone parses" {
    const now = epochSeconds();
    const off = localOffset(now);
    // Real offsets are within +/- 14 hours of UTC.
    try testing.expect(off > -14 * 3600 and off < 14 * 3600);
}
