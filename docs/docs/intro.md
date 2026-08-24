---
id: intro
title: Introduction
slug: /
sidebar_position: 1
---

# zinkywhat

**zinkywhat** drives the Pimoroni Inky wHAT, a 400×300 e-paper display for the
Raspberry Pi. It talks to the kernel directly through `spidev`, the GPIO
character device, and `i2c-dev`. There is nothing else to install.

Repainting the whole panel takes about seven seconds. Most of that is wasted
when only a few characters changed. zinkywhat tracks what you drew, sends only
the bytes that differ, and drives only the rows involved. Small updates take
under a third of a second.

Zig and C are both first-class: the C ABI ships as a static and a shared
library with a header.

:::warning Panels wear out

Every refresh moves physical pigment, and panels are rated for a limited number
of updates. Partial refresh makes it easy to update far more often than the
panel was designed for. How often you refresh is your decision. This software
comes with no warranty, and its authors are not liable for damage to your
display. See [How refreshing works](./refresh.md).

:::

## What you get

- **Automatic panel detection.** The wHAT shipped with two different display
  controllers. zinkywhat reads the panel's ID chip and configures the right one.
- **A framebuffer that tracks changes.** Draw whatever you like; only what
  actually changed is sent.
- **Drawing that never blocks.** A background worker owns the display, so your
  loop keeps running at whatever rate you want.
- **Two update styles.** A fast waveform for smooth updates, or the
  manufacturer's waveform applied to only the rows that changed when you want
  the cleanest result.
- **A canvas API.** Paths, fills, strokes, transforms, and text, following the
  HTML canvas model.
- **Bitmap fonts included.** Three Terminus sizes, ready to draw.
- **Images both ways.** Show a PNG or Netpbm file with dithering, and write the
  framebuffer back out as a PNG.
- **C ABI.** Static and shared libraries with a header.

## Where to go next

- [Getting started](./getting-started.md) — setup and a first program
- [Command-line tool](./cli.md) — commands and options
- [Canvas](./canvas.md) — paths, transforms, text
- [Zig API](./zig-api.md) — the full Zig surface
- [C API](./c-api.md) — header, libraries, reference
- [Images](./images.md) — showing pictures and saving screenshots
- [Supported panels](./panels.md) — what is detected
- [How refreshing works](./refresh.md) — modes, tuning, and wear
