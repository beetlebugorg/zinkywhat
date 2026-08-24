//! SSD1683 backend — the later Inky wHAT respin (EEPROM display variants
//! 17/18/19).
//!
//! Unlike the SSD1675 board, this controller ships a usable waveform in OTP,
//! so no lookup table is uploaded and the bus runs at 10 MHz instead of
//! 488 kHz. That makes pixel transfer effectively free and leaves the ink
//! waveform as the only thing standing between you and a fast frame.

const std = @import("std");
const Bus = @import("bus.zig").Bus;
const Rect = @import("framebuffer.zig").Rect;

pub const SPI_HZ: u32 = 10_000_000;

pub const cmd = struct {
    pub const DRIVER_CONTROL: u8 = 0x01;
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
};

pub const Accent = enum { black_only, red, yellow };
pub const Border = enum { black, white, accent };

pub const Config = struct {
    width: u16 = 400,
    height: u16 = 300,
    accent: Accent = .black_only,
    border: Border = .white,
    /// `null` uses the OTP waveform, which is the vendor default. Supplying a
    /// table drives the panel from a host LUT instead — EXPERIMENTAL.
    lut_override: ?*const [153]u8 = null,
    /// Optional DISP_CTRL2 payload sent before MASTER_ACTIVATE. The reference
    /// driver omits it entirely and lets the controller use its default cycle.
    update_control: ?u8 = null,
};

pub fn begin(bus: *Bus, cfg: Config) !void {
    try bus.hardReset();
    try bus.command(cmd.SW_RESET);
    try bus.waitBusy(2_000);

    // Gate count is expressed as "last gate index", so height - 1.
    const last_row = cfg.height - 1;
    try bus.cmd(cmd.DRIVER_CONTROL, &[_]u8{
        @intCast(last_row & 0xFF),
        @intCast(last_row >> 8),
        0x00,
    });

    try bus.cmd1(cmd.WRITE_DUMMY, 0x1B);
    try bus.cmd1(cmd.WRITE_GATELINE, 0x0B);
    try bus.cmd1(cmd.DATA_MODE, 0x03);
    try bus.cmd1(cmd.WRITE_VCOM, 0x70);
    try bus.cmd1(cmd.WRITE_BORDER, borderByte(cfg));

    if (cfg.lut_override) |lut| try bus.cmd(cmd.WRITE_LUT, lut);
}

fn borderByte(cfg: Config) u8 {
    return switch (cfg.border) {
        .black => 0b00000000,
        .white => 0b00000001,
        .accent => switch (cfg.accent) {
            .red => 0b00000110,
            .yellow => 0b00001111,
            .black_only => 0b00000001,
        },
    };
}

pub fn setWindow(bus: *Bus, rect: Rect) !void {
    try bus.cmd(cmd.SET_RAMXPOS, &[_]u8{
        @intCast(rect.x0 / 8),
        @intCast(rect.x1 / 8),
    });
    try bus.cmd(cmd.SET_RAMYPOS, &[_]u8{
        @intCast(rect.y0 & 0xFF),
        @intCast(rect.y0 >> 8),
        @intCast(rect.y1 & 0xFF),
        @intCast(rect.y1 >> 8),
    });
}

pub fn setCursor(bus: *Bus, x_px: u16, y_px: u16) !void {
    try bus.cmd1(cmd.SET_RAMXCOUNT, @intCast(x_px / 8));
    try bus.cmd(cmd.SET_RAMYCOUNT, &[_]u8{
        @intCast(y_px & 0xFF),
        @intCast(y_px >> 8),
    });
}

pub fn activate(bus: *Bus, control: ?u8) !void {
    if (control) |c| try bus.cmd1(cmd.DISP_CTRL2, c);
    try bus.command(cmd.MASTER_ACTIVATE);
}

pub fn sleep(bus: *Bus) !void {
    try bus.cmd1(cmd.DEEP_SLEEP, 0x01);
}
