---
id: zig-api
title: API reference
sidebar_position: 4
---

# API reference

Everything is reached through the `zinkywhat` module:

```zig
const zinkywhat = @import("zinkywhat");
```

## The shape of it

Three layers, and you can stop at whichever one suits you.

| Layer | Type | Use it when |
|---|---|---|
| Display | [`Display`](./api/display.md) | You want to draw and update the panel |
| Drawing | [`Framebuffer`](./api/framebuffer.md), [`draw`](./api/drawing.md) | You are putting pixels and text on screen |
| Pacing | [`Presenter`](./api/presenter.md) | You want a drawing loop that never blocks |
| Wire | [`Bus`](./api/low-level.md), `ssd1675`, `ssd1683` | You are talking to the controller yourself |

Most programs open a `Display`, draw into its `fb`, and call `flush`.

## Quick reference

```zig
// Open the panel; detects which one it is.
var dev = try zinkywhat.Display.open(gpa, .{});
defer dev.deinit();

// Draw into its framebuffer.
dev.fb.fill(.white);
dev.fb.fillRect(10, 10, 100, 40, .black);
_ = zinkywhat.draw.textOpaque(&dev.fb, 20, 20, "hi", .white, .black, &zinkywhat.font.bold);

// Send it.
_ = try dev.refreshFull();   // clean, slow, whole panel
_ = try dev.flush();         // only what changed
try dev.sleep();             // power down; picture stays
```

## Exports

| Name | What it is |
|---|---|
| `zinkywhat.Display` | The panel |
| `zinkywhat.Framebuffer` | Pixels and change tracking |
| `zinkywhat.Colour` | `.white`, `.black`, `.accent` |
| `zinkywhat.Rect` | A rectangle of changed pixels |
| `zinkywhat.Presenter` | Background updates and frame merging |
| `zinkywhat.draw` | Text, lines, rectangles |
| `zinkywhat.font` | `regular`, `bold`, `large` |
| `zinkywhat.clock` | Wall-clock time with the system timezone |
| `zinkywhat.sysinfo` | CPU, memory, disk, temperature readings |
| `zinkywhat.Bus` | SPI and GPIO transport |
| `zinkywhat.eeprom` | Panel ID chip |
| `zinkywhat.ssd1675`, `zinkywhat.ssd1683` | Controller command sets |

## Colours

```zig
pub const Colour = enum(u8) { white, black, accent };
```

`accent` is red or yellow depending on the panel. On a black-and-white panel it
behaves as black. Check with `dev.variant.hasAccent()`.
