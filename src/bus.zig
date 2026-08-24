//! Wire-level transport shared by both wHAT controllers: SPI for bytes, GPIO
//! for RESET / DATA-COMMAND / CHIP-SELECT / BUSY.
//!
//! Chip-select is driven by hand rather than by the SPI controller (the bus is
//! opened with SPI_NO_CS). That matches Pimoroni's reference driver and keeps
//! CS asserted across an entire command+payload even when the payload has to
//! be split into several spidev transfers.

const std = @import("std");
const gpio = @import("linux/gpio.zig");
const spidev = @import("linux/spidev.zig");
const sys = @import("linux/sys.zig");

pub const Pins = struct {
    /// BCM numbering, matching the Inky wHAT's fixed pinout.
    reset: u32 = 27,
    busy: u32 = 17,
    dc: u32 = 22,
    cs: u32 = 8,
};

pub const Error = error{BusyTimeout};

pub const Bus = struct {
    spi: spidev.Spi,
    chip: gpio.Chip,
    out: gpio.Lines,
    busy_line: gpio.Lines,

    // Indices into the `out` line request, in the order they were claimed.
    const CS: u6 = 0;
    const DC: u6 = 1;
    const RST: u6 = 2;

    pub fn init(spi_path: []const u8, speed_hz: u32, pins: Pins) !Bus {
        var chip = try gpio.Chip.openHeader();
        errdefer chip.close();

        // CS and RESET idle high; DC low means "command".
        const initial: u64 = (@as(u64, 1) << CS) | (@as(u64, 1) << RST);
        var out = try chip.requestOutputs(
            &.{ pins.cs, pins.dc, pins.reset },
            initial,
            "inky-zig",
        );
        errdefer out.close();

        var busy_line = try chip.requestInput(pins.busy, "inky-zig");
        errdefer busy_line.close();

        const spi = try spidev.Spi.open(
            spi_path,
            speed_hz,
            spidev.Mode.MODE_0 | spidev.Mode.NO_CS,
            spidev.Spi.detectChunkSize(),
        );

        return .{ .spi = spi, .chip = chip, .out = out, .busy_line = busy_line };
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
        try self.out.setOne(RST, false);
        sys.sleepNs(100 * std.time.ns_per_ms);
        try self.out.setOne(RST, true);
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
        try self.out.setOne(CS, false);
        defer self.out.setOne(CS, true) catch {};
        try self.out.setOne(DC, is_data);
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
