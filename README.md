<h1 align="center">zinkywhat</h1>

<p align="center">
  <b>🖤 A fast, dependency-free driver for the Pimoroni Inky wHAT.</b><br>
  Draw to your e-paper display from Zig and only pay for the pixels that
  actually changed. It works out which panel you have on its own, redraws in a
  fraction of a second instead of seven, and lets you keep a 60fps drawing loop
  on hardware that refreshes a few times a second.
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
zig build -Doptimize=ReleaseFast

./zig-out/bin/inky probe     # what panel is attached
./zig-out/bin/inky clock     # big clock, ticking once a second
./zig-out/bin/inky sweep     # progress bar, as fast as the panel goes
./zig-out/bin/inky status    # CPU, memory, disk, temperature
./zig-out/bin/inky image photo.png   # show a picture, dithered
./zig-out/bin/inky clear     # blank the screen
```

`inky bench` measures the drawing side on its own, and `inky preview status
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
./zig-out/bin/inky probe
```

Drawing something of your own takes about ten lines:

```zig
const zinkywhat = @import("zinkywhat");

var dev = try zinkywhat.Display.open(gpa, .{});
defer dev.deinit();

_ = zinkywhat.draw.textOpaque(&dev.fb, 8, 8, "hello", .black, .white, &zinkywhat.font.regular);
_ = try dev.flush();
```

See [Getting started](docs/docs/getting-started.md) for the longer version, and
the [API reference](docs/docs/zig-api.md) for everything else.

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
