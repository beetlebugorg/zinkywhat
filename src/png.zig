//! PNG decoding and encoding.
//!
//! Enough of the format to be useful, not all of it: bit depths 1, 2, 4, 8 and
//! 16, colour types greyscale, RGB, palette, greyscale+alpha and RGBA. Adam7
//! interlacing is rejected rather than silently mishandled; it is rare, and
//! `pngcrush -revert-iphone-optimizations` or any converter will remove it.
//!
//! Everything decodes to RGBA8, which keeps the callers simple at the cost of
//! four bytes a pixel. These images are a few hundred pixels across.

const std = @import("std");
const flate = std.compress.flate;

pub const signature = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };

pub const Error = error{
    NotPng,
    Truncated,
    BadChunk,
    BadHeader,
    UnsupportedColourType,
    UnsupportedBitDepth,
    InterlacingUnsupported,
    BadFilter,
    MissingPalette,
    NoImageData,
};

pub const ColourType = enum(u8) {
    grey = 0,
    rgb = 2,
    palette = 3,
    grey_alpha = 4,
    rgba = 6,

    fn channels(self: ColourType) u8 {
        return switch (self) {
            .grey, .palette => 1,
            .grey_alpha => 2,
            .rgb => 3,
            .rgba => 4,
        };
    }
};

/// Decoded image, always RGBA8.
pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Image) void {
        self.allocator.free(self.pixels);
        self.* = undefined;
    }

    pub fn at(self: *const Image, x: u32, y: u32) [4]u8 {
        const i = (@as(usize, y) * self.width + x) * 4;
        return .{ self.pixels[i], self.pixels[i + 1], self.pixels[i + 2], self.pixels[i + 3] };
    }
};

const Header = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    colour: ColourType,
    interlace: u8,
};

fn readU32(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .big);
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Image {
    if (bytes.len < signature.len or !std.mem.eql(u8, bytes[0..signature.len], &signature)) {
        return Error.NotPng;
    }

    var hdr: ?Header = null;
    var palette: []const u8 = &.{};
    var trns: []const u8 = &.{};

    // IDAT data is split across chunks and must be inflated as one stream.
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(allocator);

    var pos: usize = signature.len;
    while (pos + 8 <= bytes.len) {
        const len = readU32(bytes[pos..]);
        const kind = bytes[pos + 4 ..][0..4];
        const body_start = pos + 8;
        if (body_start + len + 4 > bytes.len) return Error.Truncated;
        const body = bytes[body_start .. body_start + len];

        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len < 13) return Error.BadHeader;
            const colour: ColourType = switch (body[9]) {
                0 => .grey,
                2 => .rgb,
                3 => .palette,
                4 => .grey_alpha,
                6 => .rgba,
                else => return Error.UnsupportedColourType,
            };
            if (body[12] != 0) return Error.InterlacingUnsupported;
            hdr = .{
                .width = readU32(body[0..]),
                .height = readU32(body[4..]),
                .bit_depth = body[8],
                .colour = colour,
                .interlace = body[12],
            };
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            palette = body;
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            trns = body;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(allocator, body);
        } else if (std.mem.eql(u8, kind, "IEND")) {
            break;
        }

        pos = body_start + len + 4; // skip CRC
    }

    const h = hdr orelse return Error.BadHeader;
    if (h.width == 0 or h.height == 0) return Error.BadHeader;
    if (idat.items.len == 0) return Error.NoImageData;
    switch (h.bit_depth) {
        1, 2, 4, 8, 16 => {},
        else => return Error.UnsupportedBitDepth,
    }
    if (h.colour == .palette and palette.len == 0) return Error.MissingPalette;

    const channels = h.colour.channels();
    const bits_per_pixel = @as(usize, channels) * h.bit_depth;
    const row_bytes = (@as(usize, h.width) * bits_per_pixel + 7) / 8;
    // Filters work on whole bytes, at least one.
    const filter_stride = @max(1, bits_per_pixel / 8);

    const raw = try allocator.alloc(u8, (row_bytes + 1) * h.height);
    defer allocator.free(raw);

    {
        var window: [flate.max_window_len]u8 = undefined;
        var src: std.Io.Reader = .fixed(idat.items);
        var dec = flate.Decompress.init(&src, .zlib, &window);
        try dec.reader.readSliceAll(raw);
    }

    // Undo per-scanline filtering in place.
    var y: u32 = 0;
    while (y < h.height) : (y += 1) {
        const filter = raw[y * (row_bytes + 1)];
        const row = raw[y * (row_bytes + 1) + 1 ..][0..row_bytes];
        const prev: ?[]const u8 = if (y == 0)
            null
        else
            raw[(y - 1) * (row_bytes + 1) + 1 ..][0..row_bytes];
        try unfilter(filter, row, prev, filter_stride);
    }

    const pixels = try allocator.alloc(u8, @as(usize, h.width) * h.height * 4);
    errdefer allocator.free(pixels);

    y = 0;
    while (y < h.height) : (y += 1) {
        const row = raw[y * (row_bytes + 1) + 1 ..][0..row_bytes];
        expandRow(h, row, palette, trns, pixels[@as(usize, y) * h.width * 4 ..]);
    }

    return .{
        .width = h.width,
        .height = h.height,
        .pixels = pixels,
        .allocator = allocator,
    };
}

fn unfilter(filter: u8, row: []u8, prev: ?[]const u8, stride: usize) !void {
    switch (filter) {
        0 => {},
        1 => for (row, 0..) |*p, i| {
            if (i >= stride) p.* +%= row[i - stride];
        },
        2 => if (prev) |up| for (row, 0..) |*p, i| {
            p.* +%= up[i];
        },
        3 => for (row, 0..) |*p, i| {
            const a: u16 = if (i >= stride) row[i - stride] else 0;
            const b: u16 = if (prev) |up| up[i] else 0;
            p.* +%= @intCast((a + b) / 2);
        },
        4 => for (row, 0..) |*p, i| {
            const a: i16 = if (i >= stride) row[i - stride] else 0;
            const b: i16 = if (prev) |up| up[i] else 0;
            const c: i16 = if (i >= stride and prev != null) prev.?[i - stride] else 0;
            p.* +%= @intCast(paeth(a, b, c));
        },
        else => return Error.BadFilter,
    }
}

fn paeth(a: i16, b: i16, c: i16) i16 {
    const p = a + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Reads sample `i` from a packed row at the header's bit depth, scaled to 8 bits.
fn sample(row: []const u8, i: usize, depth: u8) u8 {
    return switch (depth) {
        8 => row[i],
        16 => row[i * 2], // high byte is plenty for a two-colour panel
        1, 2, 4 => blk: {
            const per_byte = @as(usize, 8 / depth);
            const byte = row[i / per_byte];
            const shift: u3 = @intCast(8 - depth * (@as(u8, @intCast(i % per_byte)) + 1));
            const mask: u8 = (@as(u8, 1) << @intCast(depth)) - 1;
            const v = (byte >> shift) & mask;
            // Scale so the maximum value becomes 255.
            break :blk @intCast(@as(u16, v) * 255 / mask);
        },
        else => 0,
    };
}

/// Raw index for palette lookups, unscaled.
fn rawSample(row: []const u8, i: usize, depth: u8) u8 {
    return switch (depth) {
        8 => row[i],
        16 => row[i * 2],
        1, 2, 4 => blk: {
            const per_byte = @as(usize, 8 / depth);
            const byte = row[i / per_byte];
            const shift: u3 = @intCast(8 - depth * (@as(u8, @intCast(i % per_byte)) + 1));
            const mask: u8 = (@as(u8, 1) << @intCast(depth)) - 1;
            break :blk (byte >> shift) & mask;
        },
        else => 0,
    };
}

fn expandRow(h: Header, row: []const u8, palette: []const u8, trns: []const u8, out: []u8) void {
    var x: u32 = 0;
    while (x < h.width) : (x += 1) {
        const o = @as(usize, x) * 4;
        switch (h.colour) {
            .grey => {
                const g = sample(row, x, h.bit_depth);
                out[o] = g;
                out[o + 1] = g;
                out[o + 2] = g;
                out[o + 3] = 255;
            },
            .grey_alpha => {
                const g = sample(row, x * 2, h.bit_depth);
                out[o] = g;
                out[o + 1] = g;
                out[o + 2] = g;
                out[o + 3] = sample(row, x * 2 + 1, h.bit_depth);
            },
            .rgb => {
                out[o] = sample(row, x * 3, h.bit_depth);
                out[o + 1] = sample(row, x * 3 + 1, h.bit_depth);
                out[o + 2] = sample(row, x * 3 + 2, h.bit_depth);
                out[o + 3] = 255;
            },
            .rgba => {
                out[o] = sample(row, x * 4, h.bit_depth);
                out[o + 1] = sample(row, x * 4 + 1, h.bit_depth);
                out[o + 2] = sample(row, x * 4 + 2, h.bit_depth);
                out[o + 3] = sample(row, x * 4 + 3, h.bit_depth);
            },
            .palette => {
                const idx = rawSample(row, x, h.bit_depth);
                const p = @as(usize, idx) * 3;
                if (p + 2 < palette.len) {
                    out[o] = palette[p];
                    out[o + 1] = palette[p + 1];
                    out[o + 2] = palette[p + 2];
                } else {
                    out[o] = 0;
                    out[o + 1] = 0;
                    out[o + 2] = 0;
                }
                out[o + 3] = if (idx < trns.len) trns[idx] else 255;
            },
        }
    }
}

// ------------------------------------------------------------------ encoding

fn writeChunk(w: *std.Io.Writer, kind: *const [4]u8, body: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(body.len), .big);
    try w.writeAll(&len);
    try w.writeAll(kind);
    try w.writeAll(body);

    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(body);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    try w.writeAll(&c);
}

/// Encodes 8-bit RGB. `rgb` is `width * height * 3` bytes.
pub fn encodeRgb(
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    rgb: []const u8,
) ![]u8 {
    std.debug.assert(rgb.len >= @as(usize, width) * height * 3);

    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;

    try w.writeAll(&signature);

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = @intFromEnum(ColourType.rgb);
    ihdr[10] = 0; // deflate
    ihdr[11] = 0; // adaptive filtering
    ihdr[12] = 0; // no interlacing
    try writeChunk(w, "IHDR", &ihdr);

    // Filter byte 0 (none) on every scanline. These images are flat colour, so
    // deflate handles them well without predictive filtering.
    const raw_len = (@as(usize, width) * 3 + 1) * height;
    const raw = try allocator.alloc(u8, raw_len);
    defer allocator.free(raw);
    {
        var y: u32 = 0;
        while (y < height) : (y += 1) {
            const dst = raw[y * (@as(usize, width) * 3 + 1) ..];
            dst[0] = 0;
            @memcpy(dst[1 .. @as(usize, width) * 3 + 1], rgb[@as(usize, y) * width * 3 ..][0 .. @as(usize, width) * 3]);
        }
    }

    // Compress.init asserts its output has a real buffer to drain into.
    var idat: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    defer idat.deinit();
    {
        var window: [flate.max_window_len]u8 = undefined;
        var comp = try flate.Compress.init(&idat.writer, &window, .zlib, .default);
        try comp.writer.writeAll(raw);
        try comp.finish();
    }
    try writeChunk(w, "IDAT", idat.written());

    try writeChunk(w, "IEND", &.{});
    return out.toOwnedSlice();
}

const testing = std.testing;

test "round-trips an encoded image" {
    const gpa = testing.allocator;
    const w: u32 = 7;
    const h: u32 = 5;

    var rgb: [7 * 5 * 3]u8 = undefined;
    for (0..h) |y| {
        for (0..w) |x| {
            const i = (y * w + x) * 3;
            rgb[i] = @intCast(x * 30);
            rgb[i + 1] = @intCast(y * 50);
            rgb[i + 2] = if ((x + y) % 2 == 0) 255 else 0;
        }
    }

    const bytes = try encodeRgb(gpa, w, h, &rgb);
    defer gpa.free(bytes);

    var img = try decode(gpa, bytes);
    defer img.deinit();

    try testing.expectEqual(w, img.width);
    try testing.expectEqual(h, img.height);
    for (0..h) |y| {
        for (0..w) |x| {
            const got = img.at(@intCast(x), @intCast(y));
            const i = (y * w + x) * 3;
            try testing.expectEqual(rgb[i], got[0]);
            try testing.expectEqual(rgb[i + 1], got[1]);
            try testing.expectEqual(rgb[i + 2], got[2]);
            try testing.expectEqual(@as(u8, 255), got[3]);
        }
    }
}

test "rejects a non-PNG" {
    try testing.expectError(Error.NotPng, decode(testing.allocator, "not a png at all"));
}
