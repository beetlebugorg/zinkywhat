---
id: intro
title: Introduction
slug: /
sidebar_position: 1
---

# zinkywhat

**zinkywhat** drives the Pimoroni Inky wHAT, a 400×300 e-paper display for the
Raspberry Pi, from Zig. It talks to the kernel directly through `spidev`, the
GPIO character device and `i2c-dev`. There is nothing else to install.

The point of it is speed. Repainting the whole panel takes about seven seconds,
because e-paper moves real ink and the manufacturer's waveform deliberately
flashes every pixel to keep the picture clean. Most of that work is wasted when
only a few characters changed. zinkywhat keeps track of what you drew, sends only
the bytes that differ, and asks the display controller to drive only the rows
involved. Small updates land in under a third of a second.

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
- **Bitmap fonts included.** Three Terminus sizes, ready to draw.

## Where to go next

- [Getting started](./getting-started.md) — wiring, setup, first program
- [Command-line tool](./cli.md) — the demos and what they show
- [API reference](./zig-api.md) — the full Zig surface
- [Supported panels](./panels.md) — what is detected and what it means
- [How refreshing works](./refresh.md) — why some updates cost more than others
