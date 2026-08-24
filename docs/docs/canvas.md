---
id: canvas
title: Canvas
sidebar_position: 4
---

# Canvas

A 2D canvas over the framebuffer. It follows the HTML canvas model: a graphics
state you save and restore, a current path you build then fill or stroke, and
immediate-mode calls for rectangles, text, and images.

```zig
var c = zinkywhat.Canvas.init(gpa, &dev.fb);
defer c.deinit();

c.state.fill_style = .black;
c.beginPath();
try c.circle(200, 150, 60);
try c.fill();

_ = try dev.flush();
```

## Graphics state

| Field | Default | Meaning |
|---|---|---|
| `fill_style` | `.black` | Color used by `fill`, `fillRect`, `fillText` |
| `stroke_style` | `.black` | Color used by `stroke` |
| `line_width` | `1` | Stroke width in pixels |
| `font` | `regular` | Font for text |
| `font_scale` | `1` | Whole-pixel text magnification |
| `text_align` | `.left` | `.left`, `.center`, `.right` |
| `text_baseline` | `.top` | `.top`, `.middle`, `.bottom` |

```zig
try c.save();       // push
c.state.fill_style = .white;
c.restore();        // pop
```

`restore` with an empty stack does nothing.

## Transforms

```zig
c.translate(20, 40);
c.scale(2, 2);
c.resetTransform();
```

Transforms apply when a call is made, not when the path is drawn. A point added
by `lineTo` is mapped immediately.

## Paths

```zig
c.beginPath();
try c.moveTo(10, 10);
try c.lineTo(90, 10);
try c.lineTo(50, 80);
c.closePath();
try c.fill();
c.stroke();
```

| Method | Notes |
|---|---|
| `beginPath()` | Discards the current path |
| `moveTo(x, y)` | Starts a subpath |
| `lineTo(x, y)` | Extends the current subpath |
| `closePath()` | Marks the current subpath closed |
| `rect(x, y, w, h)` | Adds a closed rectangle as its own subpath |
| `arc(cx, cy, r, start, end)` | Radians, zero at three o'clock |
| `circle(cx, cy, r)` | Closed full circle |

A path may hold several subpaths. `fill` and `stroke` handle them all.

`fill` uses the even-odd rule, so a circle inside a circle leaves a ring.
Subpaths are treated as closed when filling, whether or not `closePath` was
called.

## Immediate mode

```zig
c.fillRect(10, 10, 80, 40);
c.clearRect(10, 10, 80, 40);    // paints white
try c.strokeRect(10, 10, 80, 40);
```

These ignore the current path.

## Text

```zig
c.setFont(&zinkywhat.font.large, 3);
c.state.text_align = .center;
c.fillText("12:34", 200, 100, .white);

const w = c.measureText("12:34");
```

The last argument to `fillText` is the background color. It is painted along
with the glyphs, so redrawing a changing value erases the old one. Use the
color the text sits on.

`measureText` returns width in pixels, accounting for `font_scale`.

## Images

```zig
var img = try zinkywhat.image.load(gpa, "photo.png");
defer img.deinit();

try c.drawImage(&img, 20, 20, 360, 260, .cover, .atkinson);
```

The image is scaled into the given rectangle and reduced to the panel's
colors. See [Images](./images.md).

## From C

```c
zw_canvas *c = zw_canvas_create(d);

zw_canvas_set_fill(c, ZW_BLACK);
zw_canvas_begin_path(c);
zw_canvas_circle(c, 200, 150, 60);
zw_canvas_fill(c);

zw_canvas_set_font(c, ZW_FONT_LARGE, 2);
zw_canvas_set_text_align(c, ZW_ALIGN_CENTER);
zw_canvas_fill_text(c, "hello", 200, 240, ZW_WHITE);

zw_canvas_destroy(c);
```

The canvas borrows the display. Destroy it before closing the display.
