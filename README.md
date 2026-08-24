<h1 align="center">zinkywhat</h1>

<p align="center">
  <b>🖤 A fast, dependency-free driver for the Pimoroni Inky wHAT.</b><br>
  Draw to your e-paper display from Zig or C and only pay for the pixels that
  actually changed. It works out which panel you have on its own, redraws in a
  fraction of a second instead of seven, and gives you a canvas API to draw
  with.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License"></a>
  &nbsp;·&nbsp;
  <img src="https://img.shields.io/badge/platform-linux%2Farm64-lightgrey" alt="Linux arm64">
  &nbsp;·&nbsp;
  📚 <b><a href="docs/docs/intro.md">Docs →</a></b>
  &nbsp;·&nbsp;
  <a href="docs/docs/zig-api.md">API reference</a>
</p>

<p align="center">
  <img src="docs/docs/img/status.png" alt="The status screen rendered on a 400x300 Inky wHAT" width="500">
</p>

---

> [!WARNING]
> **Panels wear out.** Every refresh moves physical pigment, and panels are
> rated for a limited number of updates. Partial refresh makes it easy to update
> far more often than the panel was designed for — Pimoroni advise no more than
> one update every 180 seconds on color panels. How often you refresh is your
> decision. This software comes with no warranty, and its authors are not liable
> for damage to your display.

---

E-paper is slow. Redrawing a 400×300 Inky wHAT the normal way takes about seven
seconds, which is fine for a daily dashboard and hopeless for anything that
moves. Most of that time is wasted: the panel repaints all 120,000 pixels even
when three digits changed.

zinkywhat only repaints what changed. It tracks every pixel you touch, groups
the changes into rectangles, sends just those bytes, and asks the controller to
drive only the rows involved. A clock updates in about a third of a second. A
moving progress bar runs at nearly four frames a second.

There is nothing to install alongside it. No Python, no libgpiod, no C
libraries — it talks to the kernel directly.

## Why it is different

- **It knows your panel.** The Inky wHAT shipped with two different display
  controllers over its life, and they need different setup. zinkywhat reads the
  panel's own ID chip and picks the right one. You never have to look it up.
- **It only redraws what moved.** Change one digit and one digit is what gets
  sent to the display. On the status demo that is 124 bytes instead of 15,000.
- **It is genuinely fast.** A small update lands in under 300ms, against about
  seven seconds for a full repaint. That is fast enough for a ticking clock.
- **Your drawing code never waits.** Draw as often as you like. Frames drawn
  while the panel is busy quietly merge, so you always see the newest one and
  never a queue of stale ones.
- **Clean or quick, your choice.** Use the fast waveform for smooth updates, or
  ask for the manufacturer's waveform applied to just the rows that changed
  when you want the crispest possible result.
- **A canvas API.** Paths, fills, strokes, transforms, and text, following the
  HTML canvas model. Available from Zig and from C.
- **Zig or C.** The C ABI ships as a static and a shared library with a header.
- **Pictures, in and out.** Show a PNG or Netpbm image with Floyd-Steinberg or
  Atkinson dithering, and write what the panel is showing back out as a PNG.
- **Nothing else to install.** One Zig module, no external dependencies.

## Install

```sh
brew install beetlebugorg/tap/zinkywhat
```

Or grab a `.tar.gz` or `.deb` from
[Releases](https://github.com/beetlebugorg/zinkywhat/releases), or build from
source with Zig 0.16.

Raspberry Pi only — the driver talks to Linux device nodes directly, so
`linux/arm64` is the only build there is.

## See it run

```sh
zig build -Doptimize=ReleaseSmall

./zig-out/bin/zinky probe     # what panel is attached
./zig-out/bin/zinky clock     # big clock, ticking once a second
./zig-out/bin/zinky sweep     # progress bar, as fast as the panel goes
./zig-out/bin/zinky status    # CPU, memory, disk, temperature
./zig-out/bin/zinky image photo.png   # show a picture, dithered
./zig-out/bin/zinky clear     # blank the screen
```

`zinky bench` measures the drawing side on its own, and `zinky preview status
--png out.png` renders a screen to a PNG file. Neither needs a display
attached — the screenshots in these docs are produced that way.

## How fast

Measured on a Black wHAT (400×300, SSD1675):

| What | Time | Rate |
|---|---|---|
| Moving progress bar | 284 ms | 3.9 per second |
| Ticking clock | ~300 ms | 3.3 per second |
| Busy status screen | 470–860 ms | 1.2–2 per second |
| Full repaint of the screen | 6890 ms | 0.15 per second |

The drawing side itself runs at over 6,000 frames a second, so the display is
always the limit — never your code.

## Getting started

You need a Raspberry Pi with SPI and I²C switched on:

```sh
sudo raspi-config nonint do_spi 0
sudo raspi-config nonint do_i2c 0
sudo reboot
```

Then check the panel is talking:

```sh
./zig-out/bin/zinky probe
```

Drawing something of your own takes about ten lines:

```zig
const zinkywhat = @import("zinkywhat");

var dev = try zinkywhat.Display.open(gpa, .{});
defer dev.deinit();

var c = zinkywhat.Canvas.init(gpa, &dev.fb);
defer c.deinit();

c.state.fill_style = .black;
c.beginPath();
try c.circle(200, 150, 60);
try c.fill();

_ = try dev.flush();
```

See [Getting started](docs/docs/getting-started.md), the
[Canvas](docs/docs/canvas.md) page, and the
[Zig API](docs/docs/zig-api.md) reference.

## From C

The C ABI is built alongside the Zig module, as both a static and a shared
library.

```
zig-out/lib/libzinkywhat.a
zig-out/lib/libzinkywhat.so -> libzinkywhat.so.0.1.0
zig-out/include/zinkywhat.h
```

```c
#include <zinkywhat.h>

zw_display *d;
if (zw_open(NULL, &d) != ZW_OK) return 1;

zw_canvas *c = zw_canvas_create(d);
zw_fill(d, ZW_WHITE);

zw_canvas_set_fill(c, ZW_BLACK);
zw_canvas_begin_path(c);
zw_canvas_circle(c, 200, 150, 60);
zw_canvas_fill(c);

zw_canvas_set_font(c, ZW_FONT_LARGE, 3);
zw_canvas_set_text_align(c, ZW_ALIGN_CENTER);
zw_canvas_fill_text(c, "12:34", 200, 240, ZW_WHITE);

zw_mark_all_dirty(d);
zw_refresh_full(d, NULL);

zw_canvas_destroy(c);
zw_close(d);
```

```sh
cc app.c -I/usr/local/include -L/usr/local/lib -lzinkywhat -o app
```

Passing `NULL` for the config accepts every default. Every function taking a
handle tolerates `NULL`, and functions returning `int` return a status code
that `zw_strerror` describes.

Full reference: [C API](docs/docs/c-api.md).

## Supported displays

| Panel | Colours | Controller |
|---|---|---|
| Inky wHAT (original) | black, red, yellow | SSD1675 |
| Inky wHAT (later revision) | black, red, yellow | SSD1683 |

Both are 400×300 and both are detected automatically. The fastest refresh modes
are available on black-and-white panels; colour panels use the manufacturer's
waveform, which is slower by design.

## A note on speed

E-paper moves real ink. No driver can make it move faster than physics allows,
and a colour panel genuinely does need several seconds per update. What this
driver does is stop wasting the time you have: it never redraws a pixel that did
not change, and never repaints a row it does not have to.
