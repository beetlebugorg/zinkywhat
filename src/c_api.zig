//! C ABI for zinkywhat.
//!
//! Mirrors the Zig API with an opaque handle and integer status codes. The
//! framebuffer lives inside the handle, so a C caller draws and then flushes
//! without managing any memory of its own; the only allocation it owns is the
//! handle itself, released by `zw_close`.
//!
//! Every entry point is `callconv(.c)` and never lets a Zig error escape: each
//! one maps to a `zw_status`. See include/zinkywhat.h for the header.

const std = @import("std");
const zw = @import("zinkywhat");

/// C has no allocator to pass in, so the library owns one. smp_allocator is
/// thread-safe, which matters because a caller may drive the panel from one
/// thread while drawing on another.
const gpa = std.heap.smp_allocator;

pub const Status = enum(c_int) {
    ok = 0,
    no_device = 1,
    access_denied = 2,
    device_busy = 3,
    panel_not_detected = 4,
    unsupported_panel = 5,
    busy_timeout = 6,
    out_of_memory = 7,
    io = 8,
    invalid_argument = 9,
    unsupported_format = 10,
};

fn statusFor(err: anyerror) Status {
    return switch (err) {
        error.NoDevice, error.OpenFailed => .no_device,
        error.AccessDenied => .access_denied,
        error.DeviceBusy, error.ChipNotFound => .device_busy,
        error.PanelNotDetected => .panel_not_detected,
        error.UnsupportedPanel => .unsupported_panel,
        error.BusyTimeout => .busy_timeout,
        error.OutOfMemory => .out_of_memory,
        error.UnknownFormat, error.NotPng, error.BadNetpbm => .unsupported_format,
        else => .io,
    };
}

const Handle = struct {
    dev: zw.Display,
    /// Reported by `zw_panel_name`; owned here so the caller can hold the
    /// pointer for the lifetime of the handle.
    name: [64]u8,
    name_len: usize,
};

pub const Config = extern struct {
    /// NULL selects /dev/spidev0.0.
    spi_path: ?[*:0]const u8 = null,
    /// NULL selects /dev/i2c-1.
    i2c_path: ?[*:0]const u8 = null,
    /// 0 reads the panel's EEPROM.
    controller: c_int = 0,
    /// Only consulted when `controller` is not 0.
    accent: c_int = 0,
    width: u16 = 0,
    height: u16 = 0,
    refresh_mode: c_int = 0,
};

pub const FlushResult = extern struct {
    regions: usize = 0,
    bytes: usize = 0,
    elapsed_ns: u64 = 0,
    painted: bool = false,
};

fn colorFrom(v: c_int) zw.Color {
    return switch (v) {
        1 => .black,
        2 => .accent,
        else => .white,
    };
}

fn fontFrom(v: c_int) *const zw.font.Font {
    return switch (v) {
        1 => &zw.font.bold,
        2 => &zw.font.large,
        else => &zw.font.regular,
    };
}

fn span(p: ?[*:0]const u8, fallback: []const u8) []const u8 {
    return if (p) |s| std.mem.span(s) else fallback;
}

// ---------------------------------------------------------------- lifecycle

/// `zw.version` comes from a build option, so it is a plain slice. C needs a
/// terminated string, so one is built at comptime.
const version_z: [zw.version.len:0]u8 = blk: {
    var buf: [zw.version.len:0]u8 = undefined;
    @memcpy(buf[0..zw.version.len], zw.version);
    buf[zw.version.len] = 0;
    break :blk buf;
};

export fn zw_version() callconv(.c) [*:0]const u8 {
    return &version_z;
}

export fn zw_strerror(status: c_int) callconv(.c) [*:0]const u8 {
    const s: Status = @enumFromInt(status);
    return switch (s) {
        .ok => "ok",
        .no_device => "device not found; is SPI or I2C enabled?",
        .access_denied => "permission denied; check the spi, gpio and i2c groups",
        .device_busy => "a pin is already claimed; try hardware chip-select",
        .panel_not_detected => "no panel EEPROM answered; set controller explicitly",
        .unsupported_panel => "that panel is not supported",
        .busy_timeout => "the panel never finished an update",
        .out_of_memory => "out of memory",
        .io => "I/O error",
        .invalid_argument => "invalid argument",
        .unsupported_format => "unsupported image format",
    };
}

export fn zw_open(cfg: ?*const Config, out: ?**Handle) callconv(.c) c_int {
    const dst = out orelse return @intFromEnum(Status.invalid_argument);

    var opts = zw.display.Options{};
    if (cfg) |c| {
        opts.spi_path = span(c.spi_path, "/dev/spidev0.0");
        opts.i2c_path = span(c.i2c_path, "/dev/i2c-1");
        opts.refresh_mode = if (c.refresh_mode == 1) .quality else .fast;
        if (c.controller != 0) {
            opts.force = .{
                .controller = if (c.controller == 2) .ssd1683 else .ssd1675,
                .width = if (c.width == 0) 400 else c.width,
                .height = if (c.height == 0) 300 else c.height,
                .accent = switch (c.accent) {
                    1 => .red,
                    2 => .yellow,
                    else => .black_only,
                },
            };
        }
    }

    const h = gpa.create(Handle) catch return @intFromEnum(Status.out_of_memory);
    errdefer gpa.destroy(h);

    h.dev = zw.Display.open(gpa, opts) catch |e| {
        gpa.destroy(h);
        return @intFromEnum(statusFor(e));
    };

    const label = if (h.dev.info) |i| i.variantName() else "forced";
    h.name_len = @min(label.len, h.name.len - 1);
    @memcpy(h.name[0..h.name_len], label[0..h.name_len]);
    h.name[h.name_len] = 0;

    dst.* = h;
    return @intFromEnum(Status.ok);
}

export fn zw_close(handle: ?*Handle) callconv(.c) void {
    const h = handle orelse return;
    h.dev.deinit();
    gpa.destroy(h);
}

export fn zw_width(handle: ?*const Handle) callconv(.c) u16 {
    const h = handle orelse return 0;
    return h.dev.fb.width;
}

export fn zw_height(handle: ?*const Handle) callconv(.c) u16 {
    const h = handle orelse return 0;
    return h.dev.fb.height;
}

/// 0 none, 1 red, 2 yellow.
export fn zw_panel_accent(handle: ?*const Handle) callconv(.c) c_int {
    const h = handle orelse return 0;
    return switch (h.dev.variant.accent) {
        .black_only => 0,
        .red => 1,
        .yellow => 2,
    };
}

/// 1 SSD1675, 2 SSD1683, 0 unknown.
export fn zw_panel_controller(handle: ?*const Handle) callconv(.c) c_int {
    const h = handle orelse return 0;
    return switch (h.dev.variant.controller) {
        .ssd1675 => 1,
        .ssd1683 => 2,
        else => 0,
    };
}

export fn zw_panel_name(handle: ?*const Handle) callconv(.c) [*:0]const u8 {
    const h = handle orelse return "unknown";
    return @ptrCast(&h.name);
}

// ------------------------------------------------------------------ drawing

export fn zw_fill(handle: ?*Handle, color: c_int) callconv(.c) void {
    const h = handle orelse return;
    h.dev.fb.fill(colorFrom(color));
}

export fn zw_set_pixel(handle: ?*Handle, x: i32, y: i32, color: c_int) callconv(.c) void {
    const h = handle orelse return;
    h.dev.fb.setPixel(x, y, colorFrom(color));
}

export fn zw_get_pixel(handle: ?*const Handle, x: u16, y: u16) callconv(.c) c_int {
    const h = handle orelse return 0;
    if (x >= h.dev.fb.width or y >= h.dev.fb.height) return 0;
    return @intFromEnum(h.dev.fb.getPixel(x, y));
}

export fn zw_fill_rect(handle: ?*Handle, x: i32, y: i32, w: i32, hh: i32, color: c_int) callconv(.c) void {
    const h = handle orelse return;
    h.dev.fb.fillRect(x, y, w, hh, colorFrom(color));
}

export fn zw_draw_rect(handle: ?*Handle, x: i32, y: i32, w: i32, hh: i32, color: c_int) callconv(.c) void {
    const h = handle orelse return;
    zw.draw.rect(&h.dev.fb, x, y, w, hh, colorFrom(color));
}

export fn zw_draw_line(handle: ?*Handle, x0: i32, y0: i32, x1: i32, y1: i32, color: c_int) callconv(.c) void {
    const h = handle orelse return;
    zw.draw.line(&h.dev.fb, x0, y0, x1, y1, colorFrom(color));
}

/// Draws text and returns the x coordinate just past the last glyph. The
/// background is painted too, so redrawing a changing value erases the old one.
export fn zw_draw_text(
    handle: ?*Handle,
    x: i32,
    y: i32,
    text: ?[*:0]const u8,
    fg: c_int,
    bg: c_int,
    font: c_int,
) callconv(.c) i32 {
    const h = handle orelse return x;
    const s = text orelse return x;
    return zw.draw.textOpaque(&h.dev.fb, x, y, std.mem.span(s), colorFrom(fg), colorFrom(bg), fontFrom(font));
}

export fn zw_draw_text_scaled(
    handle: ?*Handle,
    x: i32,
    y: i32,
    text: ?[*:0]const u8,
    fg: c_int,
    bg: c_int,
    font: c_int,
    scale: i32,
) callconv(.c) i32 {
    const h = handle orelse return x;
    const s = text orelse return x;
    return zw.draw.textScaled(&h.dev.fb, x, y, std.mem.span(s), colorFrom(fg), colorFrom(bg), fontFrom(font), scale);
}

export fn zw_text_width(text: ?[*:0]const u8, font: c_int) callconv(.c) i32 {
    const s = text orelse return 0;
    return zw.draw.textWidth(std.mem.span(s), fontFrom(font));
}

export fn zw_mark_all_dirty(handle: ?*Handle) callconv(.c) void {
    const h = handle orelse return;
    h.dev.fb.markAllDirty();
}

// ------------------------------------------------------------------ updates

export fn zw_flush(handle: ?*Handle, out: ?*FlushResult) callconv(.c) c_int {
    const h = handle orelse return @intFromEnum(Status.invalid_argument);
    const r = h.dev.flush() catch |e| return @intFromEnum(statusFor(e));
    if (out) |o| o.* = .{
        .regions = r.regions,
        .bytes = r.bytes,
        .elapsed_ns = r.elapsed_ns,
        .painted = r.painted,
    };
    return @intFromEnum(Status.ok);
}

export fn zw_refresh_full(handle: ?*Handle, out: ?*FlushResult) callconv(.c) c_int {
    const h = handle orelse return @intFromEnum(Status.invalid_argument);
    const r = h.dev.refreshFull() catch |e| return @intFromEnum(statusFor(e));
    if (out) |o| o.* = .{
        .regions = r.regions,
        .bytes = r.bytes,
        .elapsed_ns = r.elapsed_ns,
        .painted = r.painted,
    };
    return @intFromEnum(Status.ok);
}

export fn zw_sleep(handle: ?*Handle) callconv(.c) c_int {
    const h = handle orelse return @intFromEnum(Status.invalid_argument);
    h.dev.sleep() catch |e| return @intFromEnum(statusFor(e));
    return @intFromEnum(Status.ok);
}

// ------------------------------------------------------------------- canvas

const CanvasHandle = struct {
    canvas: zw.Canvas,
};

/// Creates a canvas over the display's framebuffer. It borrows the display, so
/// destroy the canvas before closing the display.
export fn zw_canvas_create(handle: ?*Handle) callconv(.c) ?*CanvasHandle {
    const h = handle orelse return null;
    const c = gpa.create(CanvasHandle) catch return null;
    c.canvas = zw.Canvas.init(gpa, &h.dev.fb);
    return c;
}

export fn zw_canvas_destroy(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.deinit();
    gpa.destroy(cv);
}

export fn zw_canvas_save(c: ?*CanvasHandle) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.save() catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_restore(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.restore();
}

export fn zw_canvas_translate(c: ?*CanvasHandle, dx: f32, dy: f32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.translate(dx, dy);
}

export fn zw_canvas_scale(c: ?*CanvasHandle, sx: f32, sy: f32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.scale(sx, sy);
}

export fn zw_canvas_reset_transform(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.resetTransform();
}

export fn zw_canvas_set_fill(c: ?*CanvasHandle, color: c_int) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.state.fill_style = colorFrom(color);
}

export fn zw_canvas_set_stroke(c: ?*CanvasHandle, color: c_int) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.state.stroke_style = colorFrom(color);
}

export fn zw_canvas_set_line_width(c: ?*CanvasHandle, w: i32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.state.line_width = w;
}

export fn zw_canvas_set_font(c: ?*CanvasHandle, font: c_int, scale: i32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.setFont(fontFrom(font), scale);
}

export fn zw_canvas_set_text_align(c: ?*CanvasHandle, v: c_int) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.state.text_align = switch (v) {
        1 => .center,
        2 => .right,
        else => .left,
    };
}

export fn zw_canvas_set_text_baseline(c: ?*CanvasHandle, v: c_int) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.state.text_baseline = switch (v) {
        1 => .middle,
        2 => .bottom,
        else => .top,
    };
}

export fn zw_canvas_begin_path(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.beginPath();
}

export fn zw_canvas_move_to(c: ?*CanvasHandle, x: f32, y: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.moveTo(x, y) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_line_to(c: ?*CanvasHandle, x: f32, y: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.lineTo(x, y) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_close_path(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.closePath();
}

export fn zw_canvas_rect(c: ?*CanvasHandle, x: f32, y: f32, w: f32, h: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.rect(x, y, w, h) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_arc(c: ?*CanvasHandle, cx: f32, cy: f32, r: f32, start: f32, end: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.arc(cx, cy, r, start, end) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_circle(c: ?*CanvasHandle, cx: f32, cy: f32, r: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.circle(cx, cy, r) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_fill(c: ?*CanvasHandle) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.fill() catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_stroke(c: ?*CanvasHandle) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.stroke();
}

export fn zw_canvas_fill_rect(c: ?*CanvasHandle, x: f32, y: f32, w: f32, h: f32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.fillRect(x, y, w, h);
}

export fn zw_canvas_clear_rect(c: ?*CanvasHandle, x: f32, y: f32, w: f32, h: f32) callconv(.c) void {
    const cv = c orelse return;
    cv.canvas.clearRect(x, y, w, h);
}

export fn zw_canvas_stroke_rect(c: ?*CanvasHandle, x: f32, y: f32, w: f32, h: f32) callconv(.c) c_int {
    const cv = c orelse return @intFromEnum(Status.invalid_argument);
    cv.canvas.strokeRect(x, y, w, h) catch return @intFromEnum(Status.out_of_memory);
    return @intFromEnum(Status.ok);
}

export fn zw_canvas_fill_text(
    c: ?*CanvasHandle,
    text: ?[*:0]const u8,
    x: f32,
    y: f32,
    bg: c_int,
) callconv(.c) void {
    const cv = c orelse return;
    const s = text orelse return;
    cv.canvas.fillText(std.mem.span(s), x, y, colorFrom(bg));
}

export fn zw_canvas_measure_text(c: ?*const CanvasHandle, text: ?[*:0]const u8) callconv(.c) i32 {
    const cv = c orelse return 0;
    const s = text orelse return 0;
    return cv.canvas.measureText(std.mem.span(s));
}

// ------------------------------------------------------------------- images

export fn zw_draw_image_file(
    handle: ?*Handle,
    path: ?[*:0]const u8,
    fit: c_int,
    dither: c_int,
) callconv(.c) c_int {
    const h = handle orelse return @intFromEnum(Status.invalid_argument);
    const p = path orelse return @intFromEnum(Status.invalid_argument);

    var img = zw.image.load(gpa, std.mem.span(p)) catch |e| return @intFromEnum(statusFor(e));
    defer img.deinit();

    zw.image.draw(gpa, &h.dev.fb, &img, .{
        .fit = switch (fit) {
            1 => .cover,
            2 => .stretch,
            3 => .none,
            else => .contain,
        },
        .dither = switch (dither) {
            1 => .atkinson,
            2 => .none,
            else => .floyd_steinberg,
        },
        .use_accent = h.dev.variant.hasAccent(),
        .accent_rgb = if (h.dev.variant.accent == .yellow) .{ 255, 255, 0 } else .{ 255, 0, 0 },
    }) catch |e| return @intFromEnum(statusFor(e));

    return @intFromEnum(Status.ok);
}

export fn zw_write_png(handle: ?*const Handle, path: ?[*:0]const u8, scale: u32) callconv(.c) c_int {
    const h = handle orelse return @intFromEnum(Status.invalid_argument);
    const p = path orelse return @intFromEnum(Status.invalid_argument);
    zw.image.writePng(gpa, &h.dev.fb, std.mem.span(p), .{ .scale = scale }) catch |e|
        return @intFromEnum(statusFor(e));
    return @intFromEnum(Status.ok);
}
