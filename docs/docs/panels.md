---
id: panels
title: Supported panels
sidebar_position: 6
---

# Supported panels

## What is supported

| Panel | Size | Colours | Controller |
|---|---|---|---|
| Inky wHAT (original) | 400×300 | black, red, yellow | SSD1675 |
| Inky wHAT (later revision) | 400×300 | black, red, yellow | SSD1683 |

## How detection works

Every Inky board carries a small ID chip on the I²C bus at address `0x50`. It
holds the panel size, its colour, and a variant number. zinkywhat reads it when
you open the display and configures the matching controller.

This matters because the wHAT quietly changed controller partway through its
life, and the two need different setup. You do not have to know which one you
have.

```sh
./zig-out/bin/zinky probe
```

| Variant | Panel | Controller |
|---|---|---|
| 2, 3, 6, 7, 8 | Original wHAT | SSD1675 |
| 17, 18, 19 | Later wHAT | SSD1683 |

## Skipping detection

If I²C is switched off, or the chip does not answer, tell the driver what it is
looking at:

```zig
var dev = try zinkywhat.Display.open(gpa, .{
    .force = .{
        .controller = .ssd1675,
        .width = 400,
        .height = 300,
        .accent = .black_only,
    },
});
```

or on the command line:

```sh
./zig-out/bin/zinky status --controller ssd1675 --colour black
```

## Colour and speed

The fast refresh modes only apply to black-and-white panels.

A colour panel has to move two kinds of ink particle to different places, which
takes a long and carefully shaped waveform. There is no shortcut, and Pimoroni
recommend not refreshing colour panels more often than about once every three
minutes to avoid wearing them out. On those panels zinkywhat always uses the
manufacturer's waveform.

Check what you have at runtime:

```zig
if (dev.variant.hasAccent()) {
    // .accent draws red or yellow; expect several seconds per update
}
```

## Other panels

The wiring and command sets here are specific to the Inky wHAT. The smaller
Inky pHAT uses the same controller family at a different resolution and would
mostly work, but it is untested. Waveshare panels use different pins and
different waveform tables.
