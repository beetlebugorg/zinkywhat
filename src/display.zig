//! Panel orchestration: variant detection, and the dirty-region flush path.
//!
//! The fast path exists because a waveform activation costs the same whether
//! it repaints one byte or the whole panel, while shifting pixels costs time
//! proportional to area. So a flush writes *only* the dirty runs into RAM —
//! each in its own window — and then fires exactly one activation covering
//! their union. Untouched pixels inside that union do not move, because the
//! waveform is differential against what is already in RAM.

const std = @import("std");
const fbuf = @import("framebuffer.zig");
const eeprom = @import("eeprom.zig");
const ssd1675 = @import("ssd1675.zig");
const ssd1683 = @import("ssd1683.zig");
const busmod = @import("bus.zig");
const sys = @import("linux/sys.zig");

const Framebuffer = fbuf.Framebuffer;
const Rect = fbuf.Rect;
const Bus = busmod.Bus;

pub const Accent = enum { black_only, red, yellow };

/// Which waveform a partial flush runs.
pub const RefreshMode = enum {
    /// Cut-down mono waveform: fastest, ghosts, needs periodic full refreshes.
    fast,
    /// The vendor waveform, but scanned over only the changed band of rows.
    /// Ghost-free like a full refresh, and costs roughly in proportion to the
    /// band height rather than the whole panel.
    quality,
};

pub const Variant = struct {
    controller: eeprom.Controller = .ssd1675,
    width: u16 = 400,
    height: u16 = 300,
    accent: Accent = .black_only,
    high_temp_red: bool = false,

    pub fn hasAccent(self: Variant) bool {
        return self.accent != .black_only;
    }
};

/// Display Update Control 2 (R22h) payloads, taken from the SSD1675 and
/// SSD1683 datasheets.
///
/// On the SSD1683 the byte selects the colour mode *and* whether temperature
/// and the LUT are reloaded. The first update after a reset must reload them;
/// later updates can skip straight to the display stage, which is where the
/// per-frame saving comes from.
///
/// The SSD1675 lists no separate partial opcode: 0xC7 is the whole documented
/// display sequence. On that controller the win comes from the smaller RAM
/// window and the shorter waveform table, not from a different sequence byte.
pub const Tuning = struct {
    /// Enable clock, enable analog, display, disable analog, disable OSC.
    update_control_1675: u8 = 0xC7,

    /// Load temperature + LUT, then display, in 3-colour mode.
    full_control_1683_colour: u8 = 0xF7,
    /// Load temperature + LUT, then display, in black/white mode.
    full_control_1683_mono: u8 = 0xFF,
    /// Display only, reusing the already-loaded LUT (3-colour).
    fast_control_1683_colour: u8 = 0xC7,
    /// Display only, reusing the already-loaded LUT (black/white).
    fast_control_1683_mono: u8 = 0xCF,

    /// Upper bound on how long a waveform may run before we call it stuck.
    busy_timeout_ms: u64 = 30_000,
    /// Use the cut-down mono waveform for SSD1675 partial flushes. Ignored on
    /// panels with an accent colour, which have no fast waveform at all.
    use_fast_mono_lut: bool = true,
    /// Use the RED plane as a previous-frame shadow so the controller drives
    /// only pixels that actually changed. SSD1675 mono panels only.
    use_differential_partial: bool = true,
    /// Gate line width (TGate). Lower is faster: an update costs
    /// LUT phases * (rows + dummy_lines) * TGate. 4 is Pimoroni's value, 10 is
    /// the power-on default. Below about 3 the source drivers may not settle.
    gate_line_width: u8 = 0x04,
    /// Dummy line periods per frame, in units of TGate.
    dummy_lines: u8 = 0x07,
    /// Leave the analog supply powered between partial updates.
    ///
    /// The usual 0xC7 sequence powers the charge pump up, displays, then powers
    /// it down again, and the ramp is a fixed cost on every update regardless
    /// of how short the waveform is. Splitting it into 0xC0 (power up), 0x04
    /// (display) and 0x03 (power down) pays the ramp once. Costs a little idle
    /// power while the panel is left awake.
    keep_analog_on: bool = true,
    /// Hold the border at VCOM during partial updates so it does not flash.
    hold_border_on_partial: bool = true,
    /// Restrict the gate scan to the changed band. Cuts update time roughly in
    /// proportion to band height. SSD1675 only.
    restrict_gate_scan: bool = true,
};

pub const Options = struct {
    spi_path: []const u8 = "/dev/spidev0.0",
    i2c_path: []const u8 = "/dev/i2c-1",
    pins: busmod.Pins = .{},
    /// Skips EEPROM probing and uses this panel description instead.
    force: ?Variant = null,
    tuning: Tuning = .{},
    refresh_mode: RefreshMode = .fast,
};

pub const FlushResult = struct {
    regions: usize = 0,
    bytes: usize = 0,
    elapsed_ns: u64 = 0,
    /// False when nothing was dirty and the panel was left alone.
    painted: bool = false,
};

pub const Error = error{
    UnsupportedPanel,
    PanelNotDetected,
};

pub const Display = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    fb: Framebuffer,
    variant: Variant,
    info: ?eeprom.Info,
    tuning: Tuning,
    refresh_mode: RefreshMode,
    rects: std.ArrayList(Rect),
    scratch: []u8,
    /// What the glass is currently showing. Loaded into the RED plane so the
    /// controller can pick a transition LUT per pixel (datasheet Table 6-4).
    shadow: Framebuffer,
    /// The panel keeps its RAM and register state while awake. Staying awake
    /// is what lets a partial flush skip the 200 ms reset dance.
    awake: bool,
    /// SSD1683 keeps its waveform in OTP and loads it as part of the display
    /// sequence, so the first update after a reset must use a LUT-loading
    /// opcode. Cleared on reset, set once an update has loaded it.
    lut_loaded: bool,
    /// Whether the analog supply is currently powered up.
    analog_on: bool,
    /// Which waveform table the SSD1675 currently holds. The panel keeps it
    /// across updates, so switching between the vendor and fast tables means
    /// re-uploading rather than relying on begin().
    active_lut: ?*const ssd1675.Lut,

    pub fn open(allocator: std.mem.Allocator, opts: Options) !Display {
        var raw: [eeprom.RECORD_LEN]u8 = undefined;
        const info: ?eeprom.Info = if (opts.force != null)
            null
        else
            try eeprom.read(opts.i2c_path, &raw);

        const variant = opts.force orelse blk: {
            const i = info orelse return Error.PanelNotDetected;
            const ctrl = i.controller();
            if (ctrl != .ssd1675 and ctrl != .ssd1683) return Error.UnsupportedPanel;
            break :blk Variant{
                .controller = ctrl,
                .width = i.width,
                .height = i.height,
                .accent = switch (i.colour) {
                    .red, .red_yellow => .red,
                    .yellow => .yellow,
                    else => .black_only,
                },
                .high_temp_red = i.isHighTempRed(),
            };
        };

        const speed: u32 = switch (variant.controller) {
            .ssd1683 => ssd1683.SPI_HZ,
            else => ssd1675.SPI_HZ,
        };

        var bus = try Bus.init(opts.spi_path, speed, opts.pins);
        errdefer bus.deinit();

        var fb = try Framebuffer.init(allocator, variant.width, variant.height);
        errdefer fb.deinit();

        const scratch = try allocator.alloc(u8, @as(usize, fb.stride) * fb.height);
        errdefer allocator.free(scratch);

        var shadow = try Framebuffer.init(allocator, variant.width, variant.height);
        errdefer shadow.deinit();

        return .{
            .allocator = allocator,
            .bus = bus,
            .fb = fb,
            .variant = variant,
            .info = info,
            .tuning = opts.tuning,
            .refresh_mode = opts.refresh_mode,
            .rects = .empty,
            .scratch = scratch,
            .shadow = shadow,
            .awake = false,
            .lut_loaded = false,
            .analog_on = false,
            .active_lut = null,
        };
    }

    pub fn deinit(self: *Display) void {
        self.rects.deinit(self.allocator);
        self.allocator.free(self.scratch);
        self.shadow.deinit();
        self.fb.deinit();
        self.bus.deinit();
    }

    fn accent1675(self: *const Display) ssd1675.Accent {
        return switch (self.variant.accent) {
            .black_only => .black_only,
            .yellow => .yellow,
            .red => if (self.variant.high_temp_red) .red_high_temp else .red,
        };
    }

    /// Whether the controller can be asked to diff frames itself. Needs the
    /// RED plane free, so it is mono-only, and the host-uploaded LUT of the
    /// SSD1675.
    fn useDifferential(self: *const Display) bool {
        return self.variant.controller == .ssd1675 and
            !self.variant.hasAccent() and
            self.refresh_mode == .fast and
            self.tuning.use_differential_partial;
    }

    /// The waveform the SSD1675 should be running for this kind of update.
    fn desiredLut(self: *const Display, fast: bool) *const ssd1675.Lut {
        if (fast and self.useDifferential()) return &ssd1675.lut_differential_mono;
        const use_fast = fast and
            self.refresh_mode == .fast and
            self.tuning.use_fast_mono_lut and
            !self.variant.hasAccent();
        if (use_fast) return &ssd1675.lut_fast_mono;
        return ssd1675.lutFor(self.accent1675());
    }

    /// Makes sure the panel holds `lut`, uploading only on a change.
    fn ensureLut(self: *Display, lut: *const ssd1675.Lut) !void {
        if (self.variant.controller != .ssd1675) return;
        if (self.active_lut == lut) return;
        try ssd1675.setLut(&self.bus, lut);
        self.active_lut = lut;
    }

    fn begin(self: *Display, fast: bool) !void {
        switch (self.variant.controller) {
            .ssd1683 => try ssd1683.begin(&self.bus, .{
                .width = self.variant.width,
                .height = self.variant.height,
                .accent = switch (self.variant.accent) {
                    .black_only => .black_only,
                    .red => .red,
                    .yellow => .yellow,
                },
            }),
            else => {
                const lut = self.desiredLut(fast);
                try ssd1675.begin(&self.bus, .{
                    .width = self.variant.width,
                    .height = self.variant.height,
                    .accent = self.accent1675(),
                    .lut_override = lut,
                    .dummy_lines = self.tuning.dummy_lines,
                    .gate_line_width = self.tuning.gate_line_width,
                });
                self.active_lut = lut;
            },
        }
        self.awake = true;
        self.lut_loaded = false;
        self.analog_on = false;
    }


    /// Points the gate scan at `y0..y0+count-1`, or the whole panel.
    fn setGateRange(self: *Display, y0: u16, count: u16) !void {
        if (self.variant.controller != .ssd1675) return;
        try ssd1675.setGateRange(&self.bus, y0, count);
    }

    fn setWindow(self: *Display, rect: Rect) !void {
        switch (self.variant.controller) {
            .ssd1683 => try ssd1683.setWindow(&self.bus, rect),
            else => try ssd1675.setWindow(&self.bus, rect),
        }
    }

    fn setCursor(self: *Display, x: u16, y: u16) !void {
        switch (self.variant.controller) {
            .ssd1683 => try ssd1683.setCursor(&self.bus, x, y),
            else => try ssd1675.setCursor(&self.bus, x, y),
        }
    }

    /// Powers the analog supply down if it was left up.
    fn analogOff(self: *Display) !void {
        if (!self.analog_on) return;
        try ssd1675.activate(&self.bus, 0x03); // disable analog, then clock
        try self.bus.waitBusy(self.tuning.busy_timeout_ms);
        self.analog_on = false;
    }

    fn activate(self: *Display, full: bool) !void {
        switch (self.variant.controller) {
            .ssd1683 => {
                const t = self.tuning;
                const control: u8 = if (self.variant.hasAccent())
                    (if (full) t.full_control_1683_colour else t.fast_control_1683_colour)
                else
                    (if (full) t.full_control_1683_mono else t.fast_control_1683_mono);
                try ssd1683.activate(&self.bus, control);
            },
            else => {
                if (!full and self.tuning.keep_analog_on) {
                    if (!self.analog_on) {
                        // Enable clock and analog, and leave them enabled.
                        try ssd1675.activate(&self.bus, 0xC0);
                        try self.bus.waitBusy(self.tuning.busy_timeout_ms);
                        self.analog_on = true;
                    }
                    try ssd1675.activate(&self.bus, 0x04); // display only
                } else {
                    // The SSD1675 uploads its LUT explicitly in begin(), so the
                    // same sequence serves full and partial updates.
                    try ssd1675.activate(&self.bus, self.tuning.update_control_1675);
                    self.analog_on = false; // 0xC7 powers the analog down again
                }
            },
        }
        if (full) self.lut_loaded = true;
    }

    fn ramCommands(self: *const Display) struct { black: u8, accent: u8 } {
        return switch (self.variant.controller) {
            .ssd1683 => .{ .black = ssd1683.cmd.WRITE_RAM, .accent = ssd1683.cmd.WRITE_ALTRAM },
            else => .{ .black = ssd1675.cmd.WRITE_RAM, .accent = ssd1675.cmd.WRITE_ALTRAM },
        };
    }

    /// Writes one rectangle of one plane into controller RAM.
    fn writeRegionFrom(
        self: *Display,
        src: *const Framebuffer,
        rect: Rect,
        plane: fbuf.Plane,
        ram_cmd: u8,
    ) !usize {
        const n = rect.byteCount();
        src.packRegion(rect, plane, self.scratch[0..n]);
        try self.setWindow(rect);
        try self.setCursor(rect.x0, rect.y0);
        try self.bus.cmd(ram_cmd, self.scratch[0..n]);
        return n;
    }

    fn writeRegion(self: *Display, rect: Rect, plane: fbuf.Plane, ram_cmd: u8) !usize {
        return self.writeRegionFrom(&self.fb, rect, plane, ram_cmd);
    }

    /// Repaints the whole panel with the vendor waveform. Slow (seconds), but
    /// it is the only thing that fully clears ghosting, and the only supported
    /// path on tri-colour panels.
    pub fn refreshFull(self: *Display) !FlushResult {
        const t0 = sys.monotonicNs();
        try self.analogOff();
        try self.begin(false);
        try self.ensureLut(self.desiredLut(false));
        try self.setGateRange(0, self.fb.height);

        const full = Rect{
            .x0 = 0,
            .y0 = 0,
            .x1 = self.fb.width - 1,
            .y1 = self.fb.height - 1,
        };
        const ram = self.ramCommands();

        var bytes = try self.writeRegion(full, .black, ram.black);
        bytes += try self.writeRegion(full, .accent, ram.accent);

        try self.activate(true);
        try self.bus.waitBusy(self.tuning.busy_timeout_ms);

        if (self.useDifferential()) {
            // A full refresh writes the accent plane as all-zero, so seed the
            // RED plane with the frame just painted or the first diff would
            // see every pixel as changed.
            bytes += try self.writeRegionFrom(&self.fb, full, .black, ram.accent);
        }
        @memcpy(self.shadow.pixels, self.fb.pixels);

        self.fb.clearDirty();
        return .{
            .regions = 1,
            .bytes = bytes,
            .elapsed_ns = sys.monotonicNs() - t0,
            .painted = true,
        };
    }

    /// Repaints only what changed. Returns immediately if nothing is dirty.
    pub fn flush(self: *Display) !FlushResult {
        const t0 = sys.monotonicNs();

        self.rects.clearRetainingCapacity();
        _ = try self.fb.collectRegions(self.allocator, &self.rects);
        if (self.rects.items.len == 0) {
            return .{ .elapsed_ns = sys.monotonicNs() - t0 };
        }

        if (!self.awake) try self.begin(true);
        // The panel retains whatever table was uploaded last, so a flush that
        // follows a full refresh has to swap the fast one back in itself.
        try self.ensureLut(self.desiredLut(true));
        // Skipping the LUT load is only safe once something has loaded it.
        const needs_lut = !self.lut_loaded;

        const ram = self.ramCommands();
        const differential = self.useDifferential();
        var bytes: usize = 0;
        for (self.rects.items) |r| {
            bytes += try self.writeRegion(r, .black, ram.black);
            if (differential) {
                // RED plane carries the previous frame, which is what lets the
                // controller drive only the pixels that changed.
                bytes += try self.writeRegionFrom(&self.shadow, r, .black, ram.accent);
            } else if (self.variant.hasAccent()) {
                bytes += try self.writeRegion(r, .accent, ram.accent);
            }
        }

        // One activation for every region touched this frame, scanned over
        // only the band of gates those regions occupy.
        const bb = Framebuffer.boundingBox(self.rects.items).?;
        if (self.tuning.restrict_gate_scan) {
            try self.setGateRange(bb.y0, bb.heightPx());
        }
        if (self.tuning.hold_border_on_partial and self.variant.controller == .ssd1675) {
            // Otherwise the border follows a LUT transition and flashes on
            // every update.
            try ssd1675.setBorder(&self.bus, ssd1675.border_hold);
        }
        try self.setWindow(bb);
        try self.activate(needs_lut);
        try self.bus.waitBusy(self.tuning.busy_timeout_ms);

        if (differential) {
            // Bring the RED plane up to date so the next diff sees "unchanged"
            // for these pixels. Without this they would be re-driven forever.
            for (self.rects.items) |r| {
                bytes += try self.writeRegionFrom(&self.fb, r, .black, ram.accent);
            }
            @memcpy(self.shadow.pixels, self.fb.pixels);
        }

        self.fb.clearDirty();
        return .{
            .regions = self.rects.items.len,
            .bytes = bytes,
            .elapsed_ns = sys.monotonicNs() - t0,
            .painted = true,
        };
    }

    /// Powers the panel down. The image persists; the next flush pays for a
    /// full re-init.
    pub fn sleep(self: *Display) !void {
        self.analogOff() catch {};
        switch (self.variant.controller) {
            .ssd1683 => try ssd1683.sleep(&self.bus),
            else => try ssd1675.sleep(&self.bus),
        }
        self.awake = false;
        self.lut_loaded = false;
        self.active_lut = null;
        self.analog_on = false;
    }
};
