//! Getting pictures onto the panel, and the panel's contents back out.
//!
//! Loading covers PNG and the Netpbm formats (P5 greyscale, P6 colour), which
//! between them cover anything ImageMagick or a screenshot tool will produce.
//! Everything is scaled, then reduced to the two or three colours the panel can
//! actually show.

const std = @import("std");
const png = @import("png.zig");
const fbuf = @import("framebuffer.zig");
const sys = @import("linux/sys.zig");

const Framebuffer = fbuf.Framebuffer;
const Colour = fbuf.Colour;

pub const Error = error{
    UnknownFormat,
    BadNetpbm,
    ImageTooLarge,
};

/// 64 MB is far more than a panel-sized picture needs, and stops a wrong path
/// from being read into memory forever.
const max_file_bytes = 64 * 1024 * 1024;

/// Loads a PNG or Netpbm file. The result is always RGBA8.
pub fn load(allocator: std.mem.Allocator, path: []const u8) !png.Image {
    const bytes = try sys.readFileAlloc(allocator, path, max_file_bytes);
    defer allocator.free(bytes);
    return decode(allocator, bytes);
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !png.Image {
    if (bytes.len >= 8 and std.mem.eql(u8, bytes[0..8], &png.signature)) {
        return png.decode(allocator, bytes);
    }
    if (bytes.len >= 2 and bytes[0] == 'P' and (bytes[1] == '5' or bytes[1] == '6')) {
        return decodeNetpbm(allocator, bytes);
    }
    return Error.UnknownFormat;
}

/// P5 (greyscale) and P6 (RGB), binary, 8 bits per sample.
fn decodeNetpbm(allocator: std.mem.Allocator, bytes: []const u8) !png.Image {
    const colour = bytes[1] == '6';
    var pos: usize = 2;

    var fields: [3]u32 = undefined;
    var got: usize = 0;
    while (got < 3) {
        // Skip whitespace and '#' comments to end of line.
        while (pos < bytes.len and (std.ascii.isWhitespace(bytes[pos]) or bytes[pos] == '#')) {
            if (bytes[pos] == '#') {
                while (pos < bytes.len and bytes[pos] != '\n') pos += 1;
            } else pos += 1;
        }
        const start = pos;
        while (pos < bytes.len and std.ascii.isDigit(bytes[pos])) pos += 1;
        if (pos == start) return Error.BadNetpbm;
        fields[got] = std.fmt.parseInt(u32, bytes[start..pos], 10) catch return Error.BadNetpbm;
        got += 1;
    }
    if (pos < bytes.len) pos += 1; // single whitespace byte before the data

    const width = fields[0];
    const height = fields[1];
    if (fields[2] != 255) return Error.BadNetpbm;
    if (width == 0 or height == 0) return Error.BadNetpbm;

    const channels: usize = if (colour) 3 else 1;
    const need = @as(usize, width) * height * channels;
    if (pos + need > bytes.len) return Error.BadNetpbm;

    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    errdefer allocator.free(pixels);

    var i: usize = 0;
    while (i < @as(usize, width) * height) : (i += 1) {
        const src = bytes[pos + i * channels ..];
        const o = i * 4;
        if (colour) {
            pixels[o] = src[0];
            pixels[o + 1] = src[1];
            pixels[o + 2] = src[2];
        } else {
            pixels[o] = src[0];
            pixels[o + 1] = src[0];
            pixels[o + 2] = src[0];
        }
        pixels[o + 3] = 255;
    }

    return .{ .width = width, .height = height, .pixels = pixels, .allocator = allocator };
}

// ------------------------------------------------------------------ drawing

pub const Fit = enum {
    /// Fill the target exactly, ignoring the original proportions.
    stretch,
    /// Largest size that fits inside the target, proportions kept.
    contain,
    /// Smallest size that covers the target, proportions kept, edges cropped.
    cover,
    /// No scaling; crop or centre as needed.
    none,
};

pub const Dither = enum {
    /// Nearest colour, no error spreading. Hard edges, posterised look.
    none,
    /// Floyd-Steinberg. The usual choice for photographs.
    floyd_steinberg,
    /// Atkinson. Spreads only three quarters of the error, so contrast stays
    /// high and highlights stay clean. Often better on e-paper.
    atkinson,
};

pub const DrawOptions = struct {
    x: i32 = 0,
    y: i32 = 0,
    /// Target size; defaults to the whole framebuffer.
    width: ?u16 = null,
    height: ?u16 = null,
    fit: Fit = .contain,
    dither: Dither = .floyd_steinberg,
    /// Include the accent colour in the palette. Ignored on mono panels.
    use_accent: bool = false,
    /// Which accent the panel has, as an RGB triple.
    accent_rgb: [3]f32 = .{ 255, 0, 0 },
};

const Palette = struct {
    entries: [3][3]f32,
    colours: [3]Colour,
    len: usize,
};

fn buildPalette(opts: DrawOptions) Palette {
    var p = Palette{
        .entries = .{ .{ 255, 255, 255 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } },
        .colours = .{ .white, .black, .accent },
        .len = 2,
    };
    if (opts.use_accent) {
        p.entries[2] = opts.accent_rgb;
        p.len = 3;
    }
    return p;
}

fn nearest(p: Palette, r: f32, g: f32, b: f32) usize {
    var best: usize = 0;
    var best_d: f32 = std.math.floatMax(f32);
    for (0..p.len) |i| {
        const dr = r - p.entries[i][0];
        const dg = g - p.entries[i][1];
        const db = b - p.entries[i][2];
        const d = dr * dr + dg * dg + db * db;
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

/// Averages the source pixels covering one destination pixel. Averaging rather
/// than point sampling matters when shrinking a photograph: it keeps detail
/// that nearest-neighbour would drop entirely.
fn sampleBox(img: *const png.Image, sx0: f32, sy0: f32, sx1: f32, sy1: f32) [3]f32 {
    const x0: u32 = @intFromFloat(@max(0, @floor(sx0)));
    const y0: u32 = @intFromFloat(@max(0, @floor(sy0)));
    const x1: u32 = @min(img.width, @as(u32, @intFromFloat(@max(1, @ceil(sx1)))));
    const y1: u32 = @min(img.height, @as(u32, @intFromFloat(@max(1, @ceil(sy1)))));

    var r: f32 = 0;
    var g: f32 = 0;
    var b: f32 = 0;
    var n: f32 = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const px = img.at(x, y);
            // Composite onto white, since the panel has no transparency.
            const a = @as(f32, @floatFromInt(px[3])) / 255.0;
            r += @as(f32, @floatFromInt(px[0])) * a + 255.0 * (1 - a);
            g += @as(f32, @floatFromInt(px[1])) * a + 255.0 * (1 - a);
            b += @as(f32, @floatFromInt(px[2])) * a + 255.0 * (1 - a);
            n += 1;
        }
    }
    if (n == 0) return .{ 255, 255, 255 };
    return .{ r / n, g / n, b / n };
}

/// Scales `img` into the framebuffer and reduces it to the panel's colours.
pub fn draw(
    allocator: std.mem.Allocator,
    fb: *Framebuffer,
    img: *const png.Image,
    opts: DrawOptions,
) !void {
    const target_w: u32 = opts.width orelse fb.width;
    const target_h: u32 = opts.height orelse fb.height;
    if (target_w == 0 or target_h == 0) return;

    // Work out the drawn size and where it sits inside the target.
    var draw_w: u32 = target_w;
    var draw_h: u32 = target_h;
    switch (opts.fit) {
        .stretch => {},
        .none => {
            draw_w = @min(img.width, target_w);
            draw_h = @min(img.height, target_h);
        },
        .contain, .cover => {
            const sx = @as(f32, @floatFromInt(target_w)) / @as(f32, @floatFromInt(img.width));
            const sy = @as(f32, @floatFromInt(target_h)) / @as(f32, @floatFromInt(img.height));
            const s = if (opts.fit == .contain) @min(sx, sy) else @max(sx, sy);
            draw_w = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(img.width)) * s))));
            draw_h = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(img.height)) * s))));
        },
    }

    const off_x = opts.x + @divTrunc(@as(i32, @intCast(target_w)) - @as(i32, @intCast(draw_w)), 2);
    const off_y = opts.y + @divTrunc(@as(i32, @intCast(target_h)) - @as(i32, @intCast(draw_h)), 2);

    // One row of RGB error carried forward, two rows for the diffusion kernels.
    const row_len = @as(usize, draw_w) * 3;
    const work = try allocator.alloc(f32, row_len * 3);
    defer allocator.free(work);
    @memset(work, 0);

    const pal = buildPalette(opts);
    const scale_x = @as(f32, @floatFromInt(img.width)) / @as(f32, @floatFromInt(draw_w));
    const scale_y = @as(f32, @floatFromInt(img.height)) / @as(f32, @floatFromInt(draw_h));

    var cur: usize = 0;
    var dy: u32 = 0;
    while (dy < draw_h) : (dy += 1) {
        const next1 = (cur + 1) % 3;
        const next2 = (cur + 2) % 3;

        var dx: u32 = 0;
        while (dx < draw_w) : (dx += 1) {
            const sx0 = @as(f32, @floatFromInt(dx)) * scale_x;
            const sy0 = @as(f32, @floatFromInt(dy)) * scale_y;
            const rgb = sampleBox(img, sx0, sy0, sx0 + scale_x, sy0 + scale_y);

            const i = @as(usize, dx) * 3;
            const r = rgb[0] + work[cur * row_len + i];
            const g = rgb[1] + work[cur * row_len + i + 1];
            const b = rgb[2] + work[cur * row_len + i + 2];

            const pick = nearest(pal, r, g, b);
            fb.setPixel(
                off_x + @as(i32, @intCast(dx)),
                off_y + @as(i32, @intCast(dy)),
                pal.colours[pick],
            );

            if (opts.dither == .none) continue;

            const er = r - pal.entries[pick][0];
            const eg = g - pal.entries[pick][1];
            const eb = b - pal.entries[pick][2];

            switch (opts.dither) {
                .none => unreachable,
                .floyd_steinberg => {
                    spread(work, cur * row_len, row_len, dx + 1, draw_w, er, eg, eb, 7.0 / 16.0);
                    if (dx > 0) spread(work, next1 * row_len, row_len, dx - 1, draw_w, er, eg, eb, 3.0 / 16.0);
                    spread(work, next1 * row_len, row_len, dx, draw_w, er, eg, eb, 5.0 / 16.0);
                    spread(work, next1 * row_len, row_len, dx + 1, draw_w, er, eg, eb, 1.0 / 16.0);
                },
                .atkinson => {
                    const w: f32 = 1.0 / 8.0;
                    spread(work, cur * row_len, row_len, dx + 1, draw_w, er, eg, eb, w);
                    spread(work, cur * row_len, row_len, dx + 2, draw_w, er, eg, eb, w);
                    if (dx > 0) spread(work, next1 * row_len, row_len, dx - 1, draw_w, er, eg, eb, w);
                    spread(work, next1 * row_len, row_len, dx, draw_w, er, eg, eb, w);
                    spread(work, next1 * row_len, row_len, dx + 1, draw_w, er, eg, eb, w);
                    spread(work, next2 * row_len, row_len, dx, draw_w, er, eg, eb, w);
                },
            }
        }

        // The row just finished becomes free; clear it for reuse two rows down.
        @memset(work[cur * row_len ..][0..row_len], 0);
        cur = next1;
    }
}

fn spread(
    work: []f32,
    base: usize,
    row_len: usize,
    x: u32,
    width: u32,
    er: f32,
    eg: f32,
    eb: f32,
    factor: f32,
) void {
    if (x >= width) return;
    const i = base + @as(usize, x) * 3;
    _ = row_len;
    work[i] += er * factor;
    work[i + 1] += eg * factor;
    work[i + 2] += eb * factor;
}

// ------------------------------------------------------------------ export

pub const ExportOptions = struct {
    /// Whole-pixel magnification, so a 400x300 panel can produce a legible
    /// image in documentation.
    scale: u32 = 1,
    white: [3]u8 = .{ 0xFF, 0xFF, 0xFF },
    black: [3]u8 = .{ 0x1A, 0x1A, 0x1A },
    accent: [3]u8 = .{ 0xC0, 0x2A, 0x2A },
};

/// Renders the framebuffer to a PNG, for documentation and for checking output
/// without a panel attached.
pub fn exportPng(
    allocator: std.mem.Allocator,
    fb: *const Framebuffer,
    opts: ExportOptions,
) ![]u8 {
    const scale = @max(1, opts.scale);
    const w = @as(u32, fb.width) * scale;
    const h = @as(u32, fb.height) * scale;

    const rgb = try allocator.alloc(u8, @as(usize, w) * h * 3);
    defer allocator.free(rgb);

    var y: u32 = 0;
    while (y < h) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            const c = fb.getPixel(@intCast(x / scale), @intCast(y / scale));
            const t = switch (c) {
                .white => opts.white,
                .black => opts.black,
                .accent => opts.accent,
            };
            const o = (@as(usize, y) * w + x) * 3;
            rgb[o] = t[0];
            rgb[o + 1] = t[1];
            rgb[o + 2] = t[2];
        }
    }

    return png.encodeRgb(allocator, w, h, rgb);
}

/// Writes the framebuffer to `path` as a PNG.
pub fn writePng(
    allocator: std.mem.Allocator,
    fb: *const Framebuffer,
    path: []const u8,
    opts: ExportOptions,
) !void {
    const bytes = try exportPng(allocator, fb, opts);
    defer allocator.free(bytes);

    const fd = try sys.create(path);
    defer sys.close(fd);
    try sys.writeAll(fd, bytes);
}

const testing = std.testing;

test "netpbm P6 decodes" {
    const src = "P6\n2 1\n255\n" ++ [_]u8{ 255, 0, 0, 0, 255, 0 };
    var img = try decode(testing.allocator, src);
    defer img.deinit();

    try testing.expectEqual(@as(u32, 2), img.width);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, &img.at(0, 0));
    try testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, &img.at(1, 0));
}

test "netpbm comments are skipped" {
    const src = "P5\n# a comment\n2 1\n255\n" ++ [_]u8{ 0, 255 };
    var img = try decode(testing.allocator, src);
    defer img.deinit();
    try testing.expectEqual(@as(u8, 0), img.at(0, 0)[0]);
    try testing.expectEqual(@as(u8, 255), img.at(1, 0)[0]);
}

test "a grey image dithers to a mix of both colours" {
    const gpa = testing.allocator;
    var src = try gpa.alloc(u8, 16 * 16 * 4);
    for (0..16 * 16) |i| {
        src[i * 4] = 128;
        src[i * 4 + 1] = 128;
        src[i * 4 + 2] = 128;
        src[i * 4 + 3] = 255;
    }
    var img = png.Image{ .width = 16, .height = 16, .pixels = src, .allocator = gpa };
    defer img.deinit();

    var fb = try Framebuffer.init(gpa, 16, 16);
    defer fb.deinit();

    try draw(gpa, &fb, &img, .{ .fit = .stretch, .dither = .floyd_steinberg });

    var black: usize = 0;
    var white: usize = 0;
    for (0..16) |y| for (0..16) |x| {
        switch (fb.getPixel(@intCast(x), @intCast(y))) {
            .black => black += 1,
            .white => white += 1,
            .accent => {},
        }
    };
    // Mid grey should land near an even split, and must use both.
    try testing.expect(black > 40 and white > 40);
}

test "export round-trips through the decoder" {
    const gpa = testing.allocator;
    var fb = try Framebuffer.init(gpa, 16, 8);
    defer fb.deinit();
    fb.fill(.white);
    fb.fillRect(0, 0, 4, 4, .black);

    const bytes = try exportPng(gpa, &fb, .{ .scale = 2 });
    defer gpa.free(bytes);

    var img = try png.decode(gpa, bytes);
    defer img.deinit();
    try testing.expectEqual(@as(u32, 32), img.width);
    try testing.expectEqual(@as(u32, 16), img.height);
    try testing.expectEqual(@as(u8, 0x1A), img.at(0, 0)[0]);
    try testing.expectEqual(@as(u8, 0xFF), img.at(31, 15)[0]);
}
