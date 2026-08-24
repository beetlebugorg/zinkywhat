//! Inky display-type EEPROM: a 29-byte record at 0x50 identifying the exact
//! panel, so the driver can pick the right controller without being told.

const std = @import("std");
const I2c = @import("linux/i2c.zig").I2c;

pub const ADDRESS: u16 = 0x50;
pub const RECORD_LEN = 29;

/// Which display controller a variant is built around. The wHAT shipped with
/// two different controllers over its life and they need different init
/// sequences, which is the whole reason this lookup exists.
pub const Controller = enum { ssd1675, ssd1683, ssd1608, unsupported };

pub const Colour = enum(u8) {
    unknown = 0,
    black = 1,
    red = 2,
    yellow = 3,
    seven_colour = 5,
    spectra6 = 6,
    red_yellow = 7,
    _,
};

pub const Info = struct {
    width: u16,
    height: u16,
    colour: Colour,
    pcb_variant: u8,
    display_variant: u8,
    write_time: []const u8,

    pub fn controller(self: Info) Controller {
        return switch (self.display_variant) {
            // Original wHAT / pHAT boards.
            1, 2, 3, 4, 5, 6, 7, 8 => .ssd1675,
            10, 11, 12 => .ssd1608,
            // Later wHAT respin.
            17, 18, 19 => .ssd1683,
            else => .unsupported,
        };
    }

    pub fn variantName(self: Info) []const u8 {
        return switch (self.display_variant) {
            1 => "Red pHAT (High-Temp)",
            2 => "Yellow wHAT",
            3 => "Black wHAT",
            4 => "Black pHAT",
            5 => "Yellow pHAT",
            6 => "Red wHAT",
            7 => "Red wHAT (High-Temp)",
            8 => "Red wHAT",
            10 => "Black pHAT (SSD1608)",
            11 => "Red pHAT (SSD1608)",
            12 => "Yellow pHAT (SSD1608)",
            14 => "7-Colour (UC8159)",
            15, 16 => "7-Colour 640x400 (UC8159)",
            17 => "Black wHAT (SSD1683)",
            18 => "Red wHAT (SSD1683)",
            19 => "Yellow wHAT (SSD1683)",
            20 => "7-Colour 800x480 (AC073TC1A)",
            else => "Unknown",
        };
    }

    /// True when the accent plane is driven with the high-temperature red
    /// waveform, which needs a different LUT on the SSD1675.
    pub fn isHighTempRed(self: Info) bool {
        return self.display_variant == 1 or self.display_variant == 7;
    }
};

pub const Error = error{ BadRecord, NotPresent };

pub fn parse(raw: []const u8) Error!Info {
    if (raw.len < RECORD_LEN) return Error.BadRecord;

    const width = std.mem.readInt(u16, raw[0..2], .little);
    const height = std.mem.readInt(u16, raw[2..4], .little);

    // A blank (0xFF) or zeroed EEPROM means "no usable record".
    if (width == 0 or width == 0xFFFF or height == 0 or height == 0xFFFF) {
        return Error.NotPresent;
    }

    // Trailing field is a Pascal string: one length byte then the text.
    const str_len = @min(raw[7], RECORD_LEN - 8);

    return .{
        .width = width,
        .height = height,
        .colour = @enumFromInt(raw[4]),
        .pcb_variant = raw[5],
        .display_variant = raw[6],
        .write_time = raw[8 .. 8 + str_len],
    };
}

/// Reads the EEPROM over I2C. Returns `null` when no Inky EEPROM answers,
/// which is normal on boards that predate it or when I2C is disabled.
pub fn read(bus_path: []const u8, out: *[RECORD_LEN]u8) !?Info {
    var bus = I2c.open(bus_path) catch return null;
    defer bus.close();

    const reg = [_]u8{ 0x00, 0x00 }; // 16-bit word address
    bus.writeRead(ADDRESS, &reg, out) catch return null;

    return parse(out) catch |e| switch (e) {
        Error.NotPresent => null,
        else => return e,
    };
}

const testing = std.testing;

test "parses a Red wHAT record" {
    // 400x300, colour=red(2), pcb=12, variant=6, then a 4-char pascal string.
    var raw = [_]u8{0} ** RECORD_LEN;
    std.mem.writeInt(u16, raw[0..2], 400, .little);
    std.mem.writeInt(u16, raw[2..4], 300, .little);
    raw[4] = 2;
    raw[5] = 12;
    raw[6] = 6;
    raw[7] = 4;
    @memcpy(raw[8..12], "2020");

    const info = try parse(&raw);
    try testing.expectEqual(@as(u16, 400), info.width);
    try testing.expectEqual(@as(u16, 300), info.height);
    try testing.expectEqual(Colour.red, info.colour);
    try testing.expectEqual(Controller.ssd1675, info.controller());
    try testing.expectEqualStrings("Red wHAT", info.variantName());
    try testing.expectEqualStrings("2020", info.write_time);
}

test "later wHAT respin selects the SSD1683 backend" {
    var raw = [_]u8{0} ** RECORD_LEN;
    std.mem.writeInt(u16, raw[0..2], 400, .little);
    std.mem.writeInt(u16, raw[2..4], 300, .little);
    raw[4] = 2;
    raw[6] = 18;

    const info = try parse(&raw);
    try testing.expectEqual(Controller.ssd1683, info.controller());
}

test "blank eeprom is reported as absent" {
    const raw = [_]u8{0xFF} ** RECORD_LEN;
    try testing.expectError(Error.NotPresent, parse(&raw));
}
