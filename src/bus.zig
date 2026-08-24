//! Wire-level transport shared by both wHAT controllers: SPI for bytes, GPIO
//! for RESET / DATA-COMMAND / CHIP-SELECT / BUSY.
//!
//! Chip-select has two modes. With `.hardware` the kernel SPI controller
//! drives CE0, which is what works with a stock `dtparam=spi=on` -- the driver
//! claims GPIO 8 as `spi0 CS0`, so a GPIO request for it returns EBUSY.
//! The SSD1675 explicitly permits CS# going high between transfers
//! (tCSHIGH, min 100 ns), and D/C# is held across the whole payload, so
//! splitting a burst into several spidev transfers is safe.
//!
//! `.gpio` drives CE0 by hand with SPI_NO_CS, matching Pimoroni's reference
//! driver. It requires GPIO 8 to be free, i.e. `dtoverlay=spi0-0cs`.

const std = @import("std");
const gpio = @import("linux/gpio.zig");
const spidev = @import("linux/spidev.zig");
const sys = @import("linux/sys.zig");

/// Who drives chip-select.
pub const CsMode = enum { hardware, gpio };

pub const Pins = struct {
    /// BCM numbering, matching the Inky wHAT's fixed pinout.
    reset: u32 = 27,
    busy: u32 = 17,
    dc: u32 = 22,
    cs: u32 = 8,
    cs_mode: CsMode = .hardware,
};

pub const Error = error{BusyTimeout};

pub const Bus = struct {
    spi: spidev.Spi,
    chip: gpio.Chip,
    out: gpio.Lines,
    busy_line: gpio.Lines,
    /// Index of CS within `out`, or null when the controller drives it.
    cs_idx: ?u6,
    dc_idx: u6,
    rst_idx: u6,

    pub fn init(spi_path: []const u8, speed_hz: u32, pins: Pins) !Bus {
        var chip = try gpio.Chip.openHeader();
        errdefer chip.close();

        // Only claim CE0 when we intend to drive it; the SPI driver already
        // owns it otherwise.
        var offsets: [3]u32 = undefined;
        var n: usize = 0;
        var cs_idx: ?u6 = null;
        if (pins.cs_mode == .gpio) {
            offsets[n] = pins.cs;
            cs_idx = @intCast(n);
            n += 1;
        }
        const dc_idx: u6 = @intCast(n);
        offsets[n] = pins.dc;
        n += 1;
        const rst_idx: u6 = @intCast(n);
        offsets[n] = pins.reset;
        n += 1;

        // CS and RESET idle high; DC low means "command".
        var initial: u64 = @as(u64, 1) << rst_idx;
        if (cs_idx) |i| initial |= @as(u64, 1) << i;

        var out = try chip.requestOutputs(offsets[0..n], initial, "inky-zig");
        errdefer out.close();

        var busy_line = try chip.requestInput(pins.busy, "inky-zig");
        errdefer busy_line.close();

        const mode: u32 = spidev.Mode.MODE_0 |
            (if (pins.cs_mode == .gpio) spidev.Mode.NO_CS else 0);

        const spi = try spidev.Spi.open(spi_path, speed_hz, mode, spidev.Spi.detectChunkSize());

        return .{
            .spi = spi,
            .chip = chip,
            .out = out,
            .busy_line = busy_line,
            .cs_idx = cs_idx,
            .dc_idx = dc_idx,
            .rst_idx = rst_idx,
        };
    }

    pub fn deinit(self: *Bus) void {
        self.spi.close();
        self.busy_line.close();
        self.out.close();
        self.chip.close();
    }

    /// Hardware reset pulse. The 100 ms dwells come from the reference driver;
    /// the panel's power rails need them.
    pub fn hardReset(self: *Bus) !void {
        try self.out.setOne(self.rst_idx, false);
        sys.sleepNs(100 * std.time.ns_per_ms);
        try self.out.setOne(self.rst_idx, true);
        sys.sleepNs(100 * std.time.ns_per_ms);
    }

    /// BUSY is asserted high while the controller is working.
    pub fn waitBusy(self: *Bus, timeout_ms: u64) !void {
        var waited: u64 = 0;
        const step_ms: u64 = 5;
        while (true) {
            if (!try self.busy_line.getOne(0)) return;
            if (waited >= timeout_ms) return Error.BusyTimeout;
            sys.sleepNs(step_ms * std.time.ns_per_ms);
            waited += step_ms;
        }
    }

    fn transfer(self: *Bus, is_data: bool, bytes: []const u8) !void {
        if (self.cs_idx) |i| try self.out.setOne(i, false);
        defer if (self.cs_idx) |i| self.out.setOne(i, true) catch {};
        try self.out.setOne(self.dc_idx, is_data);
        try self.spi.write(bytes);
    }

    pub fn command(self: *Bus, c: u8) !void {
        try self.transfer(false, &[_]u8{c});
    }

    pub fn data(self: *Bus, bytes: []const u8) !void {
        if (bytes.len == 0) return;
        try self.transfer(true, bytes);
    }

    pub fn cmd(self: *Bus, c: u8, payload: []const u8) !void {
        try self.command(c);
        try self.data(payload);
    }

    pub fn cmd1(self: *Bus, c: u8, byte: u8) !void {
        try self.cmd(c, &[_]u8{byte});
    }
};
