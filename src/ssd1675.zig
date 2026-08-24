//! SSD1675 backend — the original Inky wHAT (EEPROM display variants 2/3/6/7/8).
//!
//! This controller has no usable waveform in OTP for these panels, so the host
//! uploads a lookup table on every update. The tables below are Pimoroni's,
//! and the timing they encode is why a full refresh takes seconds: the first
//! two phases deliberately flash the panel to shake the ink loose and stop
//! image retention.

const std = @import("std");
const Bus = @import("bus.zig").Bus;
const Rect = @import("framebuffer.zig").Rect;

pub const SPI_HZ: u32 = 488_000;

pub const cmd = struct {
    pub const DRIVER_CONTROL: u8 = 0x01;
    pub const GATE_VOLTAGE: u8 = 0x03;
    pub const SOURCE_VOLTAGE: u8 = 0x04;
    pub const GATE_SCAN_START: u8 = 0x0F;
    pub const DEEP_SLEEP: u8 = 0x10;
    pub const DATA_MODE: u8 = 0x11;
    pub const SW_RESET: u8 = 0x12;
    pub const MASTER_ACTIVATE: u8 = 0x20;
    pub const DISP_CTRL2: u8 = 0x22;
    pub const WRITE_RAM: u8 = 0x24;
    pub const WRITE_ALTRAM: u8 = 0x26;
    pub const WRITE_VCOM: u8 = 0x2C;
    pub const WRITE_LUT: u8 = 0x32;
    pub const WRITE_DUMMY: u8 = 0x3A;
    pub const WRITE_GATELINE: u8 = 0x3B;
    pub const WRITE_BORDER: u8 = 0x3C;
    pub const SET_RAMXPOS: u8 = 0x44;
    pub const SET_RAMYPOS: u8 = 0x45;
    pub const SET_RAMXCOUNT: u8 = 0x4E;
    pub const SET_RAMYCOUNT: u8 = 0x4F;
    pub const ANALOG_BLOCK: u8 = 0x74;
    pub const DIGITAL_BLOCK: u8 = 0x7E;
};

/// 35 waveform bytes (5 stages x 7 phases) followed by 35 timing bytes
/// (7 phases x {4 step durations, repeat count}).
pub const Lut = [70]u8;

pub const lut_black: Lut = .{
    0b01001000, 0b10100000, 0b00010000, 0b00010000, 0b00010011, 0b00000000, 0b00000000,
    0b01001000, 0b10100000, 0b10000000, 0b00000000, 0b00000011, 0b00000000, 0b00000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0b01001000, 0b10100101, 0b00000000, 0b10111011, 0b00000000, 0b00000000, 0b00000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0x10,       0x04,       0x04,       0x04,       0x04,       0x10,       0x04,
    0x04,       0x04,       0x04,       0x04,       0x08,       0x08,       0x10,
    0x10,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
};

pub const lut_red: Lut = .{
    0b01001000, 0b10100000, 0b00010000, 0b00010000, 0b00010011, 0b00000000, 0b00000000,
    0b01001000, 0b10100000, 0b10000000, 0b00000000, 0b00000011, 0b00000000, 0b00000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0b01001000, 0b10100101, 0b00000000, 0b10111011, 0b00000000, 0b00000000, 0b00000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0x40,       0x0C,       0x20,       0x0C,       0x06,       0x10,       0x08,
    0x04,       0x04,       0x06,       0x04,       0x08,       0x08,       0x10,
    0x10,       0x02,       0x02,       0x02,       0x40,       0x20,       0x02,
    0x02,       0x02,       0x02,       0x02,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
};

pub const lut_red_ht: Lut = .{
    0b01001000, 0b10100000, 0b00010000, 0b00010000, 0b00010011, 0b00010000, 0b00010000,
    0b01001000, 0b10100000, 0b10000000, 0b00000000, 0b00000011, 0b10000000, 0b10000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0b01001000, 0b10100101, 0b00000000, 0b10111011, 0b00000000, 0b01001000, 0b00000000,
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0x43,       0x0A,       0x1F,       0x0A,       0x04,       0x10,       0x08,
    0x04,       0x04,       0x06,       0x04,       0x08,       0x08,       0x10,
    0x0B,       0x02,       0x04,       0x04,       0x40,       0x10,       0x06,
    0x06,       0x06,       0x02,       0x02,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
};

pub const lut_yellow: Lut = .{
    0b11111010, 0b10010100, 0b10001100, 0b11000000, 0b11010000, 0b00000000, 0b00000000,
    0b11111010, 0b10010100, 0b00101100, 0b10000000, 0b11100000, 0b00000000, 0b00000000,
    0b11111010, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    0b11111010, 0b10010100, 0b11111000, 0b10000000, 0b01010000, 0b00000000, 0b11001100,
    0b10111111, 0b01011000, 0b11111100, 0b10000000, 0b11010000, 0b00000000, 0b00010001,
    0x40,       0x10,       0x40,       0x10,       0x08,       0x08,       0x10,
    0x04,       0x04,       0x10,       0x08,       0x08,       0x03,       0x08,
    0x20,       0x08,       0x04,       0x00,       0x00,       0x10,       0x10,
    0x08,       0x08,       0x00,       0x20,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
};

/// Minimal mono waveform for partial refreshes.
///
/// Per the datasheet (Table 6-6) the LUT group is chosen by the *target*
/// pixel colour: LUT0 drives black pixels, LUT1 white ones. A fast table
/// therefore has to keep a phase in which those two rows differ -- that is the
/// step that actually moves ink toward the requested colour.
///
/// Phase 0 mirrors the differentiating phase of `lut_black`: step A drives
/// white pixels with VSL while black ones sit at VSS, then step B drives black
/// pixels with VSH1 while white ones sit at VSS. Pushing the two colours in
/// separate steps avoids driving opposite polarities at once. The vendor
/// table's two leading flash phases are dropped, which is the whole saving,
/// and also the reason ghosting accumulates and needs a periodic full refresh.
///
/// Voltage encoding, 2 bits per step, A..D from MSB:
///   00 = VSS, 01 = VSH1, 10 = VSL, 11 = VSH2
pub const lut_fast_mono: Lut = .{
    // LUT0 - Black: step B at VSH1.
    0b00010000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT1 - White: step A at VSL.
    0b10000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT2 - Red: unused on a mono panel.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT3 - Red: unused on a mono panel.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT4 - VCOM: held at DCVCOM throughout.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // TP[A], TP[B], TP[C], TP[D], RP. Run count is RP + 1.
    0x04,       0x08,       0x00,       0x00,       0x04,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
    0x00,       0x00,       0x00,       0x00,       0x00,       0x00,       0x00,
};

/// True differential waveform for mono partial updates.
///
/// Datasheet Table 6-4 selects the LUT group from the (RED, B/W) RAM pair. On
/// a mono panel the RED plane is otherwise unused, so loading it with the
/// *previous* frame turns the four groups into transition classes:
///
///   LUT0  R=0 B/W=0   was black, still black  -> no drive
///   LUT1  R=0 B/W=1   was black, now white    -> reset, then drive white
///   LUT2  R=1 B/W=0   was white, now black    -> reset, then drive black
///   LUT3  R=1 B/W=1   was white, still white  -> no drive
///
/// (RAM(BW) holds 1 for white and 0 for black, per the 0x24 description.)
///
/// The phase structure copies `lut_black`, which is worth understanding before
/// changing anything here. The vendor table spends its first two phases
/// flashing a pixel fully black and then fully white, and only afterwards
/// applies a fairly short drive toward the colour it actually wants. The flash
/// is not decoration: pigment that has been sitting in one state needs to be
/// dislodged before a short drive can place it accurately. Skipping it leaves
/// large solid areas half-erased, which reads as the previous glyph showing
/// through the new one.
///
/// So phases 0 and 1 reset, and phase 2 differentiates. The difference from
/// the vendor table is who it happens to: LUT0 and LUT3 stay idle throughout,
/// so pixels that did not change are never driven and never accumulate
/// anything to clear.
pub const lut_differential_mono: Lut = .{
    // LUT0 - unchanged black: idle.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT1 - black to white: reset black (B), reset white (A), drive white (A).
    0b00010000, 0b10000000, 0b10000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT2 - white to black: reset black (B), reset white (A), drive black (B).
    0b00010000, 0b10000000, 0b00010000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT3 - unchanged white: idle.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // LUT4 - VCOM: held at DCVCOM.
    0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000, 0b00000000,
    // TP[A], TP[B], TP[C], TP[D], RP. Run count is RP + 1.
    0x00, 0x10, 0x00, 0x00, 0x02, // phase 0: flash black
    0x10, 0x00, 0x00, 0x00, 0x02, // phase 1: flash white
    0x08, 0x08, 0x00, 0x00, 0x08, // phase 2: settle on the target
    0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00,
};

pub const Accent = enum { black_only, red, red_high_temp, yellow };

pub fn lutFor(accent: Accent) *const Lut {
    return switch (accent) {
        .black_only => &lut_black,
        .red => &lut_red,
        .red_high_temp => &lut_red_ht,
        .yellow => &lut_yellow,
    };
}

pub const Border = enum { black, white, accent };

pub const Config = struct {
    width: u16 = 400,
    height: u16 = 300,
    accent: Accent = .black_only,
    border: Border = .white,
    /// Overrides the waveform table; used for fast/partial refreshes.
    lut_override: ?*const Lut = null,
    /// Frame timing. See `setFrameTiming`.
    dummy_lines: u8 = 0x07,
    gate_line_width: u8 = 0x04,
    /// DISP_CTRL2 payload. 0xC7 runs the full enable/display/disable cycle.
    update_control: u8 = 0xC7,
};

/// Brings the panel out of reset and programs every register that does not
/// depend on the frame contents.
pub fn begin(bus: *Bus, cfg: Config) !void {
    try bus.hardReset();
    try bus.command(cmd.SW_RESET);
    try bus.waitBusy(2_000);

    try bus.cmd1(cmd.ANALOG_BLOCK, 0x54);
    try bus.cmd1(cmd.DIGITAL_BLOCK, 0x3B);

    // Gate count is the panel's row count, little-endian, plus a scan-order byte.
    var gate: [3]u8 = undefined;
    std.mem.writeInt(u16, gate[0..2], cfg.height, .little);
    gate[2] = 0x00;
    try bus.cmd(cmd.DRIVER_CONTROL, &gate);

    try bus.cmd1(cmd.GATE_VOLTAGE, 0x17);
    try bus.cmd(cmd.SOURCE_VOLTAGE, &[_]u8{ 0x41, 0xAC, 0x32 });
    try setFrameTiming(bus, cfg.dummy_lines, cfg.gate_line_width);
    try bus.cmd1(cmd.DATA_MODE, 0x03); // X and Y both increment
    try bus.cmd1(cmd.WRITE_VCOM, 0x3C);

    try bus.cmd1(cmd.WRITE_BORDER, borderByte(cfg));

    // Some panels need their source voltage retuned for the accent waveform.
    switch (cfg.accent) {
        .yellow => try bus.cmd(cmd.SOURCE_VOLTAGE, &[_]u8{ 0x07, 0xAC, 0x32 }),
        .red, .red_high_temp => {
            if (cfg.width == 400 and cfg.height == 300) {
                try bus.cmd(cmd.SOURCE_VOLTAGE, &[_]u8{ 0x30, 0xAC, 0x22 });
            }
        },
        .black_only => {},
    }

    const lut = cfg.lut_override orelse lutFor(cfg.accent);
    try bus.cmd(cmd.WRITE_LUT, lut);
}

fn borderByte(cfg: Config) u8 {
    return switch (cfg.border) {
        .black => 0b00000000,
        .white => 0b00110001,
        .accent => switch (cfg.accent) {
            .red, .red_high_temp => 0b01110011,
            .yellow => 0b00110011,
            .black_only => 0b00110001,
        },
    };
}

/// Sets the gate line width (TGate) and the number of dummy lines.
///
/// These decide how long one waveform frame takes:
///
///     frame = (scanned rows + dummy lines) * TGate
///
/// and an update is simply the LUT's total phase count multiplied by that. So
/// halving TGate halves every update, or equivalently buys twice the waveform
/// for the same wall-clock time. Power-on default is TGate 10 with 48 dummy
/// lines, which the datasheet notes gives a 50 Hz frame rate; Pimoroni use 4
/// and 7. Going lower is worth trying but leaves the source drivers less time
/// to settle, so too small a value drives the ink weakly.
pub fn setFrameTiming(bus: *Bus, dummy_lines: u8, gate_line_width: u8) !void {
    try bus.cmd1(cmd.WRITE_DUMMY, dummy_lines & 0x7F);
    try bus.cmd1(cmd.WRITE_GATELINE, gate_line_width & 0x0F);
}

/// Sets the border (VBD) waveform.
///
/// A[7:6] picks the mode: 00 follows a LUT transition, 01 holds a fixed level
/// from A[5:4], 10 holds VCOM, 11 is high impedance. Following a transition is
/// right for a full refresh, where the border should be repainted along with
/// everything else, but during a partial update it makes the border flash on
/// every single update. Holding VCOM puts no voltage across it, so it stays
/// where it is.
pub fn setBorder(bus: *Bus, value: u8) !void {
    try bus.cmd1(cmd.WRITE_BORDER, value);
}

/// Border held at VCOM: no drive, so no flashing during partial updates.
pub const border_hold: u8 = 0b10000000;

/// Restricts the gate scan to `count` rows starting at `y0`.
///
/// Gates outside the range are not driven at all, and e-paper is bistable, so
/// those rows keep whatever they were showing. Because a waveform frame scans
/// only the active gates, update time falls roughly in proportion to `count` --
/// this is what makes a full-quality waveform affordable over a small band.
///
/// MUX is expressed as "last gate index", i.e. count - 1 (datasheet 8.1);
/// Gate Scan Start is a 9-bit value (datasheet 8.2).
pub fn setGateRange(bus: *Bus, y0: u16, count: u16) !void {
    var mux: [3]u8 = undefined;
    std.mem.writeInt(u16, mux[0..2], count - 1, .little);
    mux[2] = 0x00;
    try bus.cmd(cmd.DRIVER_CONTROL, &mux);

    try bus.cmd(cmd.GATE_SCAN_START, &[_]u8{
        @intCast(y0 & 0xFF),
        @intCast((y0 >> 8) & 0x01),
    });
}

/// Uploads a waveform table. Cheap enough (70 bytes) to switch per update:
/// about 1.2 ms at 488 kHz, against seconds of waveform.
pub fn setLut(bus: *Bus, lut: *const Lut) !void {
    try bus.cmd(cmd.WRITE_LUT, lut);
}

/// Restricts RAM writes to `rect`. X is expressed in bytes, Y in rows.
pub fn setWindow(bus: *Bus, rect: Rect) !void {
    try bus.cmd(cmd.SET_RAMXPOS, &[_]u8{
        @intCast(rect.x0 / 8),
        @intCast(rect.x1 / 8),
    });

    var y: [4]u8 = undefined;
    std.mem.writeInt(u16, y[0..2], rect.y0, .little);
    std.mem.writeInt(u16, y[2..4], rect.y1, .little);
    try bus.cmd(cmd.SET_RAMYPOS, &y);
}

pub fn setCursor(bus: *Bus, x_px: u16, y_px: u16) !void {
    try bus.cmd1(cmd.SET_RAMXCOUNT, @intCast(x_px / 8));
    var y: [2]u8 = undefined;
    std.mem.writeInt(u16, y[0..2], y_px, .little);
    try bus.cmd(cmd.SET_RAMYCOUNT, &y);
}

/// Fires the waveform. `control` selects the update cycle; the caller waits on
/// BUSY afterwards.
pub fn activate(bus: *Bus, control: u8) !void {
    try bus.cmd1(cmd.DISP_CTRL2, control);
    try bus.command(cmd.MASTER_ACTIVATE);
}

pub fn sleep(bus: *Bus) !void {
    try bus.cmd1(cmd.DEEP_SLEEP, 0x01);
}
