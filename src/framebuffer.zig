//! Pixel buffer with dirty tracking and rectangle coalescing.
//!
//! Dirty state is recorded per 8-pixel *cell*, because that is the smallest
//! unit the SSD16xx can address: RAM is byte-packed along X, so touching one
//! pixel necessarily rewrites its whole byte. Callers still set individual
//! pixels; the quantisation happens here and is invisible from the outside.

const std = @import("std");

pub const Colour = enum(u8) {
    white = 0,
    black = 1,
    /// Red or yellow depending on the panel variant.
    accent = 2,
};

/// Inclusive rectangle. `x0`/`x1` are pixel coordinates already snapped to
/// cell boundaries, so `x0 % 8 == 0` and `x1 % 8 == 7`.
pub const Rect = struct {
    x0: u16,
    y0: u16,
    x1: u16,
    y1: u16,

    pub fn widthPx(self: Rect) u16 {
        return self.x1 - self.x0 + 1;
    }
    pub fn heightPx(self: Rect) u16 {
        return self.y1 - self.y0 + 1;
    }
    pub fn widthBytes(self: Rect) u16 {
        return self.widthPx() / 8;
    }
    pub fn byteCount(self: Rect) usize {
        return @as(usize, self.widthBytes()) * self.heightPx();
    }

    pub fn unionWith(a: Rect, b: Rect) Rect {
        return .{
            .x0 = @min(a.x0, b.x0),
            .y0 = @min(a.y0, b.y0),
            .x1 = @max(a.x1, b.x1),
            .y1 = @max(a.y1, b.y1),
        };
    }
};

/// Which RAM plane a packed buffer targets.
pub const Plane = enum { black, accent };

pub const Framebuffer = struct {
    width: u16,
    height: u16,
    /// Cells per row (width / 8).
    stride: u16,
    /// One byte per pixel, holding a `Colour`.
    pixels: []u8,
    /// One bit per cell, `stride * height` bits.
    dirty: []u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, width: u16, height: u16) !Framebuffer {
        std.debug.assert(width % 8 == 0);
        const stride = width / 8;

        const pixels = try allocator.alloc(u8, @as(usize, width) * height);
        errdefer allocator.free(pixels);
        @memset(pixels, @intFromEnum(Colour.white));

        const dirty_bytes = (@as(usize, stride) * height + 7) / 8;
        const dirty = try allocator.alloc(u8, dirty_bytes);
        errdefer allocator.free(dirty);
        @memset(dirty, 0xFF); // first flush must paint everything

        return .{
            .width = width,
            .height = height,
            .stride = stride,
            .pixels = pixels,
            .dirty = dirty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Framebuffer) void {
        self.allocator.free(self.pixels);
        self.allocator.free(self.dirty);
        self.* = undefined;
    }

    inline fn cellIndex(self: *const Framebuffer, cx: u16, y: u16) usize {
        return @as(usize, y) * self.stride + cx;
    }

    pub fn isCellDirty(self: *const Framebuffer, cx: u16, y: u16) bool {
        const idx = self.cellIndex(cx, y);
        return self.dirty[idx >> 3] & (@as(u8, 1) << @intCast(idx & 7)) != 0;
    }

    fn markCell(self: *Framebuffer, cx: u16, y: u16) void {
        const idx = self.cellIndex(cx, y);
        self.dirty[idx >> 3] |= @as(u8, 1) << @intCast(idx & 7);
    }

    pub fn markAllDirty(self: *Framebuffer) void {
        @memset(self.dirty, 0xFF);
    }

    pub fn clearDirty(self: *Framebuffer) void {
        @memset(self.dirty, 0);
    }

    /// Sets one pixel. Out-of-bounds writes are dropped, and writing the value
    /// a pixel already holds does not dirty its cell — so an idle frame costs
    /// nothing to flush.
    pub fn setPixel(self: *Framebuffer, x: i32, y: i32, c: Colour) void {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return;
        const ux: u16 = @intCast(x);
        const uy: u16 = @intCast(y);
        const off = @as(usize, uy) * self.width + ux;
        const v = @intFromEnum(c);
        if (self.pixels[off] == v) return;
        self.pixels[off] = v;
        self.markCell(ux / 8, uy);
    }

    pub fn getPixel(self: *const Framebuffer, x: u16, y: u16) Colour {
        return @enumFromInt(self.pixels[@as(usize, y) * self.width + x]);
    }

    pub fn fill(self: *Framebuffer, c: Colour) void {
        const v = @intFromEnum(c);
        for (self.pixels, 0..) |*p, i| {
            if (p.* != v) {
                p.* = v;
                const y: u16 = @intCast(i / self.width);
                const x: u16 = @intCast(i % self.width);
                self.markCell(x / 8, y);
            }
        }
    }

    pub fn fillRect(self: *Framebuffer, x: i32, y: i32, w: i32, h: i32, c: Colour) void {
        var yy = y;
        while (yy < y + h) : (yy += 1) {
            var xx = x;
            while (xx < x + w) : (xx += 1) self.setPixel(xx, yy, c);
        }
    }

    /// Collects dirty cells into rectangles: horizontal runs per row, then
    /// vertically merged where consecutive rows share an identical span.
    /// Appends to `out` and returns the number of rectangles produced.
    pub fn collectRegions(
        self: *const Framebuffer,
        allocator: std.mem.Allocator,
        out: *std.ArrayList(Rect),
    ) !usize {
        const before = out.items.len;
        // Index into `out` of a rect from the previous row still open for
        // vertical extension, keyed by the run's start cell.
        var open: std.ArrayList(usize) = .empty;
        defer open.deinit(allocator);

        var y: u16 = 0;
        while (y < self.height) : (y += 1) {
            var next_open: std.ArrayList(usize) = .empty;
            defer next_open.deinit(allocator);

            var cx: u16 = 0;
            while (cx < self.stride) {
                if (!self.isCellDirty(cx, y)) {
                    cx += 1;
                    continue;
                }
                const run_start = cx;
                while (cx < self.stride and self.isCellDirty(cx, y)) cx += 1;
                const run_end = cx - 1;

                const x0 = run_start * 8;
                const x1 = run_end * 8 + 7;

                // Extend a rect from the row above with the exact same span.
                var extended = false;
                for (open.items) |idx| {
                    const r = &out.items[idx];
                    if (r.x0 == x0 and r.x1 == x1 and r.y1 + 1 == y) {
                        r.y1 = y;
                        try next_open.append(allocator, idx);
                        extended = true;
                        break;
                    }
                }
                if (!extended) {
                    try out.append(allocator, .{ .x0 = x0, .y0 = y, .x1 = x1, .y1 = y });
                    try next_open.append(allocator, out.items.len - 1);
                }
            }

            open.clearRetainingCapacity();
            try open.appendSlice(allocator, next_open.items);
        }
        return out.items.len - before;
    }

    /// Copies only this buffer's dirty cells into `dst`, marking `dst` dirty
    /// where the pixels genuinely differ, then clears this buffer's dirty set.
    ///
    /// Comparing before marking is what makes repeated redraws free: a frame
    /// that redraws the same content leaves `dst` clean and costs the panel
    /// nothing. Returns the number of cells that actually changed.
    pub fn copyDirtyInto(self: *Framebuffer, dst: *Framebuffer) usize {
        std.debug.assert(dst.width == self.width and dst.height == self.height);
        var changed: usize = 0;

        var y: u16 = 0;
        while (y < self.height) : (y += 1) {
            const row = @as(usize, y) * self.width;
            var cx: u16 = 0;
            while (cx < self.stride) : (cx += 1) {
                if (!self.isCellDirty(cx, y)) continue;
                const off = row + @as(usize, cx) * 8;
                const src = self.pixels[off .. off + 8];
                const dest = dst.pixels[off .. off + 8];
                if (!std.mem.eql(u8, src, dest)) {
                    @memcpy(dest, src);
                    dst.markCell(cx, y);
                    changed += 1;
                }
            }
        }
        self.clearDirty();
        return changed;
    }

    /// Bounding box of every rectangle, i.e. the window a single waveform
    /// activation must cover.
    pub fn boundingBox(rects: []const Rect) ?Rect {
        if (rects.len == 0) return null;
        var acc = rects[0];
        for (rects[1..]) |r| acc = acc.unionWith(r);
        return acc;
    }

    /// Packs one plane of `rect` into MSB-first bytes, matching the SSD16xx
    /// RAM layout: black plane stores 0 for black, accent plane stores 1 for
    /// accent-coloured pixels.
    pub fn packRegion(self: *const Framebuffer, rect: Rect, plane: Plane, out: []u8) void {
        std.debug.assert(out.len >= rect.byteCount());
        const black = @intFromEnum(Colour.black);
        const accent = @intFromEnum(Colour.accent);

        var o: usize = 0;
        var y = rect.y0;
        while (y <= rect.y1) : (y += 1) {
            const row = @as(usize, y) * self.width;
            var x = rect.x0;
            while (x <= rect.x1) : (x += 8) {
                var byte: u8 = 0;
                var b: u3 = 0;
                while (true) : (b += 1) {
                    const v = self.pixels[row + x + b];
                    const bit: u8 = switch (plane) {
                        .black => if (v == black) 0 else 1,
                        .accent => if (v == accent) 1 else 0,
                    };
                    byte |= bit << (7 - b);
                    if (b == 7) break;
                }
                out[o] = byte;
                o += 1;
            }
        }
    }
};

const testing = std.testing;

test "fresh framebuffer is fully dirty and coalesces to one rect" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();

    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    const n = try fb.collectRegions(testing.allocator, &rects);

    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(Rect{ .x0 = 0, .y0 = 0, .x1 = 399, .y1 = 299 }, rects.items[0]);
}

test "single pixel dirties exactly one 8px cell" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();

    fb.setPixel(100, 50, .black);

    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    _ = try fb.collectRegions(testing.allocator, &rects);

    try testing.expectEqual(@as(usize, 1), rects.items.len);
    // x=100 lives in cell 12, spanning pixels 96..103.
    try testing.expectEqual(Rect{ .x0 = 96, .y0 = 50, .x1 = 103, .y1 = 50 }, rects.items[0]);
    try testing.expectEqual(@as(usize, 1), rects.items[0].byteCount());
}

test "writing an unchanged value leaves the frame clean" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();

    fb.setPixel(10, 10, .white); // already white

    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), try fb.collectRegions(testing.allocator, &rects));
}

test "vertical merge turns a filled box into a single rect" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();

    fb.fillRect(16, 20, 32, 40, .black);

    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    _ = try fb.collectRegions(testing.allocator, &rects);

    try testing.expectEqual(@as(usize, 1), rects.items.len);
    try testing.expectEqual(Rect{ .x0 = 16, .y0 = 20, .x1 = 47, .y1 = 59 }, rects.items[0]);
}

test "scattered pixels stay separate rects but share a bounding box" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();
    fb.clearDirty();

    fb.setPixel(0, 0, .black);
    fb.setPixel(399, 299, .accent);

    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    _ = try fb.collectRegions(testing.allocator, &rects);

    try testing.expectEqual(@as(usize, 2), rects.items.len);
    // Two 1-byte RAM writes, but one activation over the whole panel.
    try testing.expectEqual(@as(usize, 2), rects.items[0].byteCount() + rects.items[1].byteCount());
    const bb = Framebuffer.boundingBox(rects.items).?;
    try testing.expectEqual(Rect{ .x0 = 0, .y0 = 0, .x1 = 399, .y1 = 299 }, bb);
}

test "packing is MSB-first with black as zero" {
    var fb = try Framebuffer.init(testing.allocator, 400, 300);
    defer fb.deinit();

    fb.setPixel(0, 0, .black); // MSB of byte 0
    fb.setPixel(7, 0, .accent);

    const rect = Rect{ .x0 = 0, .y0 = 0, .x1 = 7, .y1 = 0 };
    var buf: [1]u8 = undefined;

    fb.packRegion(rect, .black, &buf);
    try testing.expectEqual(@as(u8, 0b0111_1111), buf[0]);

    fb.packRegion(rect, .accent, &buf);
    try testing.expectEqual(@as(u8, 0b0000_0001), buf[0]);
}

test "copyDirtyInto only propagates real changes" {
    var a = try Framebuffer.init(testing.allocator, 400, 300);
    defer a.deinit();
    var b = try Framebuffer.init(testing.allocator, 400, 300);
    defer b.deinit();

    a.clearDirty();
    b.clearDirty();

    a.setPixel(5, 5, .black);
    try testing.expectEqual(@as(usize, 1), a.copyDirtyInto(&b));
    try testing.expectEqual(Colour.black, b.getPixel(5, 5));
    try testing.expect(b.isCellDirty(0, 5));

    // Redrawing identical content must not dirty the destination again.
    b.clearDirty();
    a.setPixel(5, 5, .white);
    a.setPixel(5, 5, .black);
    try testing.expectEqual(@as(usize, 0), a.copyDirtyInto(&b));
    try testing.expect(!b.isCellDirty(0, 5));
}
