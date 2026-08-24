---
id: drawing
title: Drawing and fonts
sidebar_position: 3
---

# Drawing and fonts

`zinkywhat.draw` has text and simple shapes. Everything goes through `setPixel`, so
change tracking stays exact no matter what you draw.

## Text

There are two kinds, and picking the right one matters.

```zig
// Draws only the ink. Leaves the background alone.
_ = draw.text(&fb, x, y, "hello", .black, &font.regular);

// Draws the ink and the background behind it.
_ = draw.textOpaque(&fb, x, y, "hello", .black, .white, &font.regular);
```

**Use `textOpaque` for anything that changes.** `text` cannot erase what was
there before, so old letters stay on screen and new ones land on top. Padding a
string with spaces does not help — a space has no ink, so it draws nothing at
all.

`textOpaque` costs nothing extra. Background that was already the right colour
is not a change, so it does not get sent.

Use `text` when you deliberately want to overlay something onto a picture.

Both return the x coordinate just past the last letter, so you can chain them.

### Bigger text

```zig
_ = draw.textScaled(&fb, x, y, "12:34", .black, .white, &font.large, 3);
```

Scales by whole pixels. On a two-colour panel there is nothing to smooth, so
blocky edges are the correct result and stay sharp.

### Measuring

```zig
const w = draw.textWidth("hello", &font.regular);
const w2 = draw.scaledWidth("hello", &font.large, 3);
```

Handy for centring:

```zig
const x = @divTrunc(400 - draw.textWidth(s, &font.bold), 2);
```

## Shapes

```zig
draw.hLine(&fb, x, y, width, .black);
draw.vLine(&fb, x, y, height, .black);
draw.rect(&fb, x, y, w, h, .black);       // outline
draw.line(&fb, x0, y0, x1, y1, .black);   // any angle
fb.fillRect(x, y, w, h, .black);          // filled
```

`line` uses Bresenham, so diagonals stay one pixel thick.

## Fonts

Three Terminus bitmap fonts are built in. They are hand-drawn at each size
rather than scaled down from an outline font, which is why they stay legible on
e-paper.

| Font | Size | Good for |
|---|---|---|
| `font.regular` | 8×16 | Body text, values |
| `font.bold` | 8×16 | Labels, headings |
| `font.large` | 12×24 | Titles; scale it up for a clock |

All three cover printable ASCII, from space to `~`. Anything outside that draws
as a blank.

```zig
pub const Font = struct {
    width: u8,
    height: u8,
    stride: u8,           // bytes per glyph row
    data: []const u8,

    pub fn glyph(self: *const Font, c: u8) []const u8;
};
```

To add your own, rasterise a PSF console font into the same layout: `height`
rows per glyph, `stride` bytes per row, most significant bit leftmost.
