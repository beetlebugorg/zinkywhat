//! A 2D canvas over a `Framebuffer`, following the HTML canvas model: a
//! graphics state you can save and restore, a current path you build then fill
//! or stroke, and immediate-mode helpers for rectangles, text and images.

const std = @import("std");
const fbuf = @import("framebuffer.zig");
const font_mod = @import("font.zig");
const draw = @import("draw.zig");
const image = @import("image.zig");
const png = @import("png.zig");

const Framebuffer = fbuf.Framebuffer;
pub const Colour = fbuf.Colour;
pub const Font = font_mod.Font;

pub const Point = struct { x: f32, y: f32 };

pub const TextAlign = enum { left, center, right };
pub const TextBaseline = enum { top, middle, bottom };

/// Everything `save` and `restore` carry.
pub const State = struct {
    fill_style: Colour = .black,
    stroke_style: Colour = .black,
    line_width: i32 = 1,
    font: *const Font = &font_mod.regular,
    font_scale: i32 = 1,
    text_align: TextAlign = .left,
    text_baseline: TextBaseline = .top,
    translate_x: f32 = 0,
    translate_y: f32 = 0,
    scale_x: f32 = 1,
    scale_y: f32 = 1,
};

const SubPath = struct {
    start: usize,
    count: usize,
    closed: bool = false,
};

pub const Canvas = struct {
    fb: *Framebuffer,
    allocator: std.mem.Allocator,
    state: State = .{},
    stack: std.ArrayList(State) = .empty,
    points: std.ArrayList(Point) = .empty,
    subpaths: std.ArrayList(SubPath) = .empty,

    pub fn init(allocator: std.mem.Allocator, fb: *Framebuffer) Canvas {
        return .{ .fb = fb, .allocator = allocator };
    }

    pub fn deinit(self: *Canvas) void {
        self.stack.deinit(self.allocator);
        self.points.deinit(self.allocator);
        self.subpaths.deinit(self.allocator);
        self.* = undefined;
    }

    // -------------------------------------------------------------- state

    pub fn save(self: *Canvas) !void {
        try self.stack.append(self.allocator, self.state);
    }

    /// Restores the last saved state. Does nothing if none was saved.
    pub fn restore(self: *Canvas) void {
        if (self.stack.pop()) |s| self.state = s;
    }

    pub fn translate(self: *Canvas, dx: f32, dy: f32) void {
        self.state.translate_x += dx * self.state.scale_x;
        self.state.translate_y += dy * self.state.scale_y;
    }

    pub fn scale(self: *Canvas, sx: f32, sy: f32) void {
        self.state.scale_x *= sx;
        self.state.scale_y *= sy;
    }

    pub fn resetTransform(self: *Canvas) void {
        self.state.translate_x = 0;
        self.state.translate_y = 0;
        self.state.scale_x = 1;
        self.state.scale_y = 1;
    }

    fn mapX(self: *const Canvas, x: f32) f32 {
        return x * self.state.scale_x + self.state.translate_x;
    }

    fn mapY(self: *const Canvas, y: f32) f32 {
        return y * self.state.scale_y + self.state.translate_y;
    }

    // --------------------------------------------------------------- path

    pub fn beginPath(self: *Canvas) void {
        self.points.clearRetainingCapacity();
        self.subpaths.clearRetainingCapacity();
    }

    pub fn moveTo(self: *Canvas, x: f32, y: f32) !void {
        try self.points.append(self.allocator, .{ .x = self.mapX(x), .y = self.mapY(y) });
        try self.subpaths.append(self.allocator, .{ .start = self.points.items.len - 1, .count = 1 });
    }

    pub fn lineTo(self: *Canvas, x: f32, y: f32) !void {
        if (self.subpaths.items.len == 0) return self.moveTo(x, y);
        try self.points.append(self.allocator, .{ .x = self.mapX(x), .y = self.mapY(y) });
        self.subpaths.items[self.subpaths.items.len - 1].count += 1;
    }

    pub fn closePath(self: *Canvas) void {
        if (self.subpaths.items.len == 0) return;
        self.subpaths.items[self.subpaths.items.len - 1].closed = true;
    }

    /// Adds a closed rectangle as its own subpath.
    pub fn rect(self: *Canvas, x: f32, y: f32, w: f32, h: f32) !void {
        try self.moveTo(x, y);
        try self.lineTo(x + w, y);
        try self.lineTo(x + w, y + h);
        try self.lineTo(x, y + h);
        self.closePath();
    }

    /// Adds an arc, flattened into line segments. Angles are radians, zero at
    /// three o'clock, increasing clockwise.
    pub fn arc(self: *Canvas, cx: f32, cy: f32, r: f32, start: f32, end: f32) !void {
        const sweep = @abs(end - start);
        // One segment per ~3 pixels of arc keeps curves smooth without
        // generating points the panel cannot resolve.
        const steps: usize = @max(6, @as(usize, @intFromFloat(@max(1, r * sweep / 3))));
        var i: usize = 0;
        while (i <= steps) : (i += 1) {
            const t = start + (end - start) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const px = cx + r * @cos(t);
            const py = cy + r * @sin(t);
            if (i == 0) try self.moveTo(px, py) else try self.lineTo(px, py);
        }
    }

    pub fn circle(self: *Canvas, cx: f32, cy: f32, r: f32) !void {
        try self.arc(cx, cy, r, 0, std.math.tau);
        self.closePath();
    }

    // ------------------------------------------------------------ painting

    /// Strokes the current path with `stroke_style` at `line_width`.
    pub fn stroke(self: *Canvas) void {
        for (self.subpaths.items) |sp| {
            if (sp.count < 2) continue;
            const pts = self.points.items[sp.start..][0..sp.count];
            var i: usize = 0;
            while (i + 1 < pts.len) : (i += 1) {
                self.thickLine(pts[i], pts[i + 1]);
            }
            if (sp.closed) self.thickLine(pts[pts.len - 1], pts[0]);
        }
    }

    fn thickLine(self: *Canvas, a: Point, b: Point) void {
        const colour = self.state.stroke_style;
        const w = @max(1, self.state.line_width);
        if (w == 1) {
            draw.line(self.fb, r2i(a.x), r2i(a.y), r2i(b.x), r2i(b.y), colour);
            return;
        }
        // Offset copies along the normal. Good enough for the two colours a
        // panel has, where anti-aliasing is not an option anyway.
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len == 0) {
            self.fb.fillRect(r2i(a.x), r2i(a.y), w, w, colour);
            return;
        }
        const nx = -dy / len;
        const ny = dx / len;
        var i: i32 = 0;
        while (i < w) : (i += 1) {
            const off = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(w - 1)) / 2.0;
            draw.line(
                self.fb,
                r2i(a.x + nx * off),
                r2i(a.y + ny * off),
                r2i(b.x + nx * off),
                r2i(b.y + ny * off),
                colour,
            );
        }
    }

    /// Fills the current path with `fill_style`, using the even-odd rule.
    pub fn fill(self: *Canvas) !void {
        if (self.points.items.len == 0) return;

        var min_y: f32 = std.math.floatMax(f32);
        var max_y: f32 = -std.math.floatMax(f32);
        for (self.points.items) |p| {
            min_y = @min(min_y, p.y);
            max_y = @max(max_y, p.y);
        }

        const y0 = @max(0, r2i(min_y));
        const y1 = @min(@as(i32, @intCast(self.fb.height)) - 1, r2i(max_y));
        if (y1 < y0) return;

        var xs: std.ArrayList(f32) = .empty;
        defer xs.deinit(self.allocator);

        var y = y0;
        while (y <= y1) : (y += 1) {
            xs.clearRetainingCapacity();
            const scan = @as(f32, @floatFromInt(y)) + 0.5;

            for (self.subpaths.items) |sp| {
                if (sp.count < 2) continue;
                const pts = self.points.items[sp.start..][0..sp.count];
                var i: usize = 0;
                while (i < pts.len) : (i += 1) {
                    // Every subpath is treated as closed when filling, which is
                    // what the canvas model does.
                    const a = pts[i];
                    const b = pts[(i + 1) % pts.len];
                    if ((a.y <= scan and b.y > scan) or (b.y <= scan and a.y > scan)) {
                        const t = (scan - a.y) / (b.y - a.y);
                        try xs.append(self.allocator, a.x + t * (b.x - a.x));
                    }
                }
            }

            if (xs.items.len < 2) continue;
            std.mem.sort(f32, xs.items, {}, std.sort.asc(f32));

            var k: usize = 0;
            while (k + 1 < xs.items.len) : (k += 2) {
                const xa = r2i(xs.items[k]);
                const xb = r2i(xs.items[k + 1]);
                var x = xa;
                while (x <= xb) : (x += 1) {
                    self.fb.setPixel(x, y, self.state.fill_style);
                }
            }
        }
    }

    // ------------------------------------------------------ immediate mode

    pub fn fillRect(self: *Canvas, x: f32, y: f32, w: f32, h: f32) void {
        self.fb.fillRect(
            r2i(self.mapX(x)),
            r2i(self.mapY(y)),
            r2i(w * self.state.scale_x),
            r2i(h * self.state.scale_y),
            self.state.fill_style,
        );
    }

    /// Paints a rectangle white, the panel's equivalent of erasing.
    pub fn clearRect(self: *Canvas, x: f32, y: f32, w: f32, h: f32) void {
        self.fb.fillRect(
            r2i(self.mapX(x)),
            r2i(self.mapY(y)),
            r2i(w * self.state.scale_x),
            r2i(h * self.state.scale_y),
            .white,
        );
    }

    pub fn strokeRect(self: *Canvas, x: f32, y: f32, w: f32, h: f32) !void {
        self.beginPath();
        try self.rect(x, y, w, h);
        self.stroke();
    }

    // --------------------------------------------------------------- text

    pub fn setFont(self: *Canvas, f: *const Font, font_scale: i32) void {
        self.state.font = f;
        self.state.font_scale = @max(1, font_scale);
    }

    pub fn measureText(self: *const Canvas, text: []const u8) i32 {
        return @as(i32, @intCast(text.len)) * @as(i32, self.state.font.width) * self.state.font_scale;
    }

    /// Draws text in `fill_style` on a background of `bg`. Painting the
    /// background is what lets a changing value overwrite the old one.
    pub fn fillText(self: *Canvas, text: []const u8, x: f32, y: f32, bg: Colour) void {
        const s = self.state;
        const w = self.measureText(text);
        const h = @as(i32, s.font.height) * s.font_scale;

        var px = r2i(self.mapX(x));
        var py = r2i(self.mapY(y));

        px -= switch (s.text_align) {
            .left => 0,
            .center => @divTrunc(w, 2),
            .right => w,
        };
        py -= switch (s.text_baseline) {
            .top => 0,
            .middle => @divTrunc(h, 2),
            .bottom => h,
        };

        if (s.font_scale == 1) {
            _ = draw.textOpaque(self.fb, px, py, text, s.fill_style, bg, s.font);
        } else {
            _ = draw.textScaled(self.fb, px, py, text, s.fill_style, bg, s.font, s.font_scale);
        }
    }

    // -------------------------------------------------------------- image

    /// Scales an image into a rectangle and reduces it to the panel's colours.
    pub fn drawImage(
        self: *Canvas,
        img: *const png.Image,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        fit: image.Fit,
        dither: image.Dither,
    ) !void {
        try image.draw(self.allocator, self.fb, img, .{
            .x = r2i(self.mapX(x)),
            .y = r2i(self.mapY(y)),
            .width = @intCast(@max(1, r2i(w * self.state.scale_x))),
            .height = @intCast(@max(1, r2i(h * self.state.scale_y))),
            .fit = fit,
            .dither = dither,
        });
    }
};

fn r2i(v: f32) i32 {
    return @intFromFloat(@round(v));
}

const testing = std.testing;

test "fill draws a closed rectangle path" {
    var fb = try Framebuffer.init(testing.allocator, 64, 64);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.state.fill_style = .black;
    c.beginPath();
    try c.rect(10, 10, 20, 20);
    try c.fill();

    try testing.expectEqual(Colour.black, fb.getPixel(20, 20));
    try testing.expectEqual(Colour.white, fb.getPixel(5, 5));
    try testing.expectEqual(Colour.white, fb.getPixel(40, 40));
}

test "save and restore roll back state" {
    var fb = try Framebuffer.init(testing.allocator, 32, 32);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.state.fill_style = .black;
    try c.save();
    c.state.fill_style = .white;
    c.state.line_width = 7;
    c.restore();

    try testing.expectEqual(Colour.black, c.state.fill_style);
    try testing.expectEqual(@as(i32, 1), c.state.line_width);
}

test "translate offsets what is drawn" {
    var fb = try Framebuffer.init(testing.allocator, 64, 64);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.translate(10, 10);
    c.state.fill_style = .black;
    c.fillRect(0, 0, 4, 4);

    try testing.expectEqual(Colour.black, fb.getPixel(11, 11));
    try testing.expectEqual(Colour.white, fb.getPixel(2, 2));
}

test "a filled circle is solid at the centre and clear outside" {
    var fb = try Framebuffer.init(testing.allocator, 64, 64);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.state.fill_style = .black;
    c.beginPath();
    try c.circle(32, 32, 12);
    try c.fill();

    try testing.expectEqual(Colour.black, fb.getPixel(32, 32));
    try testing.expectEqual(Colour.black, fb.getPixel(32, 25));
    try testing.expectEqual(Colour.white, fb.getPixel(32, 5));
    try testing.expectEqual(Colour.white, fb.getPixel(5, 32));
}

test "line width thickens a stroke" {
    var fb = try Framebuffer.init(testing.allocator, 64, 64);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.state.stroke_style = .black;
    c.state.line_width = 5;
    c.beginPath();
    try c.moveTo(10, 32);
    try c.lineTo(50, 32);
    c.stroke();

    var thickness: usize = 0;
    for (0..64) |y| {
        if (fb.getPixel(30, @intCast(y)) == .black) thickness += 1;
    }
    try testing.expectEqual(@as(usize, 5), thickness);
}

test "text alignment shifts the run" {
    var fb = try Framebuffer.init(testing.allocator, 128, 32);
    defer fb.deinit();
    var c = Canvas.init(testing.allocator, &fb);
    defer c.deinit();

    c.state.text_align = .center;
    try testing.expectEqual(@as(i32, 8 * 5), c.measureText("hello"));
    c.fillText("hello", 64, 0, .white);

    // Centred on x=64 means the run starts 20px to its left.
    var any: bool = false;
    for (44..84) |x| {
        for (0..16) |y| {
            if (fb.getPixel(@intCast(x), @intCast(y)) == .black) any = true;
        }
    }
    try testing.expect(any);
}
