---
id: zig-api
title: API reference
sidebar_position: 4
---

# API reference

Everything is reached through the `eink` module:

```zig
const eink = @import("eink");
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
var dev = try eink.Display.open(gpa, .{});
defer dev.deinit();

// Draw into its framebuffer.
dev.fb.fill(.white);
dev.fb.fillRect(10, 10, 100, 40, .black);
_ = eink.draw.textOpaque(&dev.fb, 20, 20, "hi", .white, .black, &eink.font.bold);

// Send it.
_ = try dev.refreshFull();   // clean, slow, whole panel
_ = try dev.flush();         // only what changed
try dev.sleep();             // power down; picture stays
```

## Exports

| Name | What it is |
|---|---|
| `eink.Display` | The panel |
| `eink.Framebuffer` | Pixels and change tracking |
| `eink.Colour` | `.white`, `.black`, `.accent` |
| `eink.Rect` | A rectangle of changed pixels |
| `eink.Presenter` | Background updates and frame merging |
| `eink.draw` | Text, lines, rectangles |
| `eink.font` | `regular`, `bold`, `large` |
| `eink.clock` | Wall-clock time with the system timezone |
| `eink.sysinfo` | CPU, memory, disk, temperature readings |
| `eink.Bus` | SPI and GPIO transport |
| `eink.eeprom` | Panel ID chip |
| `eink.ssd1675`, `eink.ssd1683` | Controller command sets |

## Colours

```zig
pub const Colour = enum(u8) { white, black, accent };
```

`accent` is red or yellow depending on the panel. On a black-and-white panel it
behaves as black. Check with `dev.variant.hasAccent()`.
