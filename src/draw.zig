//! Drawing primitives over a `Framebuffer`. Everything routes through
//! `setPixel`, so dirty tracking stays exact no matter what is drawn.

const std = @import("std");
const fbuf = @import("framebuffer.zig");
const font = @import("font.zig");

const Framebuffer = fbuf.Framebuffer;
const Colour = fbuf.Colour;

pub const Font = font.Font;

pub fn glyph(fb: *Framebuffer, x: i32, y: i32, c: u8, colour: Colour, f: *const Font) void {
    const bmp = f.glyph(c);
    var row: u8 = 0;
    while (row < f.height) : (row += 1) {
        const base = @as(usize, row) * f.stride;
        var col: u8 = 0;
        while (col < f.width) : (col += 1) {
            const byte = bmp[base + col / 8];
            if (byte & (@as(u8, 0x80) >> @intCast(col % 8)) != 0) {
                fb.setPixel(x + col, y + row, colour);
            }
        }
    }
}

/// Draws `s` with the top-left of the first glyph at (x, y). Returns the x
/// coordinate just past the last glyph.
pub fn text(fb: *Framebuffer, x: i32, y: i32, s: []const u8, colour: Colour, f: *const Font) i32 {
    var cx = x;
    for (s) |ch| {
        if (ch == '\n') continue;
        glyph(fb, cx, y, ch, colour, f);
        cx += f.width;
    }
    return cx;
}

pub fn textWidth(s: []const u8, f: *const Font) i32 {
    return @as(i32, @intCast(s.len)) * f.width;
}

pub fn hLine(fb: *Framebuffer, x: i32, y: i32, w: i32, colour: Colour) void {
    var i: i32 = 0;
    while (i < w) : (i += 1) fb.setPixel(x + i, y, colour);
}

pub fn vLine(fb: *Framebuffer, x: i32, y: i32, h: i32, colour: Colour) void {
    var i: i32 = 0;
    while (i < h) : (i += 1) fb.setPixel(x, y + i, colour);
}

pub fn rect(fb: *Framebuffer, x: i32, y: i32, w: i32, h: i32, colour: Colour) void {
    hLine(fb, x, y, w, colour);
    hLine(fb, x, y + h - 1, w, colour);
    vLine(fb, x, y, h, colour);
    vLine(fb, x + w - 1, y, h, colour);
}

/// Bresenham, so diagonals stay one pixel thick.
pub fn line(fb: *Framebuffer, x0: i32, y0: i32, x1: i32, y1: i32, colour: Colour) void {
    var x = x0;
    var y = y0;
    const dx = @abs(x1 - x0);
    const dy = -@as(i32, @intCast(@abs(y1 - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err = @as(i32, @intCast(dx)) + dy;

    while (true) {
        fb.setPixel(x, y, colour);
        if (x == x1 and y == y1) break;
        const e2 = 2 * err;
        if (e2 >= dy) {
            if (x == x1) break;
            err += dy;
            x += sx;
        }
        if (e2 <= @as(i32, @intCast(dx))) {
            if (y == y1) break;
            err += @as(i32, @intCast(dx));
            y += sy;
        }
    }
}

const testing = std.testing;

test "text advances by the glyph width and dirties only its cells" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();

    const end = text(&fb, 0, 0, "Hi", .black, &font.regular);
    try testing.expectEqual(@as(i32, 2 * font.regular.width), end);

    var rects: std.ArrayList(fbuf.Rect) = .empty;
    defer rects.deinit(testing.allocator);
    _ = try fb.collectRegions(testing.allocator, &rects);

    const bb = Framebuffer.boundingBox(rects.items).?;
    try testing.expectEqual(@as(u16, 0), bb.x0);
    try testing.expect(bb.y1 < font.regular.height);
}

test "wide font uses multi-byte glyph rows" {
    try testing.expect(font.large.stride > 1);
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();
    const end = text(&fb, 0, 0, "W", .black, &font.large);
    try testing.expectEqual(@as(i32, font.large.width), end);
}

test "line stays inside the buffer when clipped" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    line(&fb, -50, -50, 450, 350, .black); // must not trap or overrun
    line(&fb, 0, 0, 0, 0, .black);
}
