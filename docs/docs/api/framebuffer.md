---
id: framebuffer
title: Framebuffer
sidebar_position: 2
---

# Framebuffer

One byte per pixel, plus a record of what changed. `Display` owns one as
`dev.fb`; you can also make your own.

```zig
var fb = try zinkywhat.Framebuffer.init(gpa, 400, 300);
defer fb.deinit();
```

## Drawing

```zig
fb.setPixel(x, y, .black);      // ignores out-of-bounds
fb.fill(.white);
fb.fillRect(10, 10, 100, 40, .black);
const c = fb.getPixel(20, 20);
```

`setPixel` takes signed coordinates and quietly drops anything off-screen, so
you can draw shapes that run past the edge without clipping them yourself.

## How change tracking works

Writing a pixel the colour it already is does nothing at all. That is what makes
redrawing the same screen free — an unchanged frame costs nothing to send.

Changes are recorded per **cell** of 8 pixels across, because that is the
smallest unit the display controller can address. You still set individual
pixels; the rounding happens underneath.

```zig
fb.markAllDirty();   // force a complete resend
fb.clearDirty();     // forget what changed
```

`markAllDirty` before a `refreshFull` guarantees the whole picture is sent.

## Regions

`collectRegions` turns the changed cells into rectangles: runs along each row,
merged downwards where consecutive rows match.

```zig
var rects: std.ArrayList(zinkywhat.Rect) = .empty;
defer rects.deinit(gpa);
_ = try fb.collectRegions(gpa, &rects);

const box = zinkywhat.Framebuffer.boundingBox(rects.items);
```

`Rect` covers a range of pixels, with `x0` and `x1` snapped to cell edges:

```zig
rect.widthPx(); rect.heightPx(); rect.widthBytes(); rect.byteCount();
rect.unionWith(other);
```

You rarely need this directly — `flush` does it for you. It is useful when you
want to know how much a frame will cost before sending it.

## Copying between buffers

```zig
const changed = src.copyDirtyInto(&dst);
```

Copies only the cells `src` recorded as changed, marks them in `dst` where the
pixels genuinely differ, and clears `src`'s record. Returns how many cells
actually moved. This is how `Presenter` passes frames along without copying the
whole screen each time.

## Packing

```zig
fb.packRegion(rect, .black, buffer);
```

Packs a rectangle into the bit layout the controller expects: one bit per pixel,
most significant bit leftmost. `.black` produces the black-and-white plane,
`.accent` the red or yellow one.
