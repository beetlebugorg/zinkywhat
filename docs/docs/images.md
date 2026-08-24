---
id: images
title: Images
sidebar_position: 5
---

# Images

## Showing a picture

```sh
zinky image photo.png
zinky image photo.png --fit cover --dither atkinson
```

PNG and Netpbm (`P5` greyscale, `P6` colour) are read directly. Anything else,
convert first:

```sh
magick photo.jpg photo.png
```

A photograph changes nearly every pixel, so `image` does a full repaint. That
takes about seven seconds and is no slower than a partial update would be for
that much change.

### Fitting

| `--fit` | What it does |
|---|---|
| `contain` (default) | Largest size that fits, proportions kept, blank edges |
| `cover` | Smallest size that covers the panel, proportions kept, edges cropped |
| `stretch` | Fills exactly, proportions ignored |
| `none` | No scaling; centred and cropped |

### Dithering

The panel has two colours (three on a colour panel), so a photograph has to be
approximated. Dithering scatters the error into neighbouring pixels so the eye
averages it back out.

| `--dither` | What it does |
|---|---|
| `floyd` (default) | Floyd-Steinberg. The usual choice; good tonal range |
| `atkinson` | Spreads only three quarters of the error, so contrast stays higher and highlights stay clean. Often better on e-paper |
| `none` | Nearest colour. Hard, posterised edges |

Try `atkinson` first for portraits and anything with bright areas; e-paper
white is not very white, and holding contrast helps.

## Saving what the panel shows

Add `--png` to any command to write the finished frame to a file:

```sh
zinky status --count 1 --png status.png
zinky image photo.png --png dithered.png --png-scale 2
```

`--png-scale` magnifies by whole pixels, which is useful for documentation:
400×300 is small on a web page.

## Rendering without a panel

`preview` draws a screen and writes it to a PNG without touching any hardware:

```sh
zinky preview status --png status.png --png-scale 2
zinky preview clock --png clock.png --scale 3
zinky preview sweep --png sweep.png
```

Every screenshot in this documentation is produced this way, in CI, so they
cannot drift from what the code actually draws.

![The status screen](./img/status.png)

## From Zig

```zig
const zinkywhat = @import("zinkywhat");

// Load and draw.
var img = try zinkywhat.image.load(gpa, "photo.png");
defer img.deinit();

try zinkywhat.image.draw(gpa, &dev.fb, &img, .{
    .fit = .cover,
    .dither = .atkinson,
    .use_accent = dev.variant.hasAccent(),
});
dev.fb.markAllDirty();
_ = try dev.refreshFull();

// Save what is on the panel.
try zinkywhat.image.writePng(gpa, &dev.fb, "out.png", .{ .scale = 2 });
```

`draw` scales into the framebuffer and reduces to the panel's palette in one
pass. `DrawOptions` also takes `x`, `y`, `width` and `height` if you want the
picture in part of the screen rather than all of it.

## Format support

Decoding covers PNG bit depths 1, 2, 4, 8 and 16, in greyscale, RGB, palette,
greyscale+alpha and RGBA. Adam7 interlaced PNGs are rejected rather than
mishandled; any converter will write a non-interlaced file. Transparency is
composited onto white, since the panel has no transparency of its own.

Encoding writes 8-bit RGB.
