---
id: getting-started
title: Getting started
sidebar_position: 2
---

# Getting started

## Requirements

- A Raspberry Pi with an Inky wHAT fitted to the 40-pin header
- Zig 0.16
- SPI and I²C enabled

## Enable the buses

SPI carries the picture. I²C is used once at startup to read the panel's ID
chip, which is how zinkywhat knows what it is talking to.

```sh
sudo raspi-config nonint do_spi 0
sudo raspi-config nonint do_i2c 0
sudo reboot
```

Your user needs to be in the `spi`, `gpio` and `i2c` groups. On Raspberry Pi OS
this is already the case.

## Check the panel

```sh
zig build -Doptimize=ReleaseSmall
./zig-out/bin/zinky probe
```

You should see something like:

```
Buses
  /dev/spidev0.0     present
  /dev/i2c-1         present

Panel
  variant        Black wHAT (#3)
  resolution     400x300
  controller     ssd1675
  pcb revision   1.2
  programmed     2019-09-06
```

If a bus is missing, `probe` tells you what to add to `/boot/firmware/config.txt`.

## Your first program

Add the module in `build.zig`, then:

```zig
const std = @import("std");
const zinkywhat = @import("zinkywhat");

pub fn main(init: std.process.Init) !void {
    var dev = try zinkywhat.Display.open(init.gpa, .{});
    defer dev.deinit();

    dev.fb.fill(.white);
    _ = zinkywhat.draw.textOpaque(
        &dev.fb, 20, 100, "hello", .black, .white, &zinkywhat.font.large,
    );

    dev.fb.markAllDirty();
    _ = try dev.refreshFull();
    try dev.sleep();
}
```

`refreshFull` repaints everything with the manufacturer's waveform. It is slow,
but it is the right way to start from a known clean screen.

## Updating without the wait

After that first full repaint, use `flush`. It sends only what changed:

```zig
while (true) {
    _ = zinkywhat.draw.textOpaque(
        &dev.fb, 20, 100, timeString(), .black, .white, &zinkywhat.font.large,
    );
    _ = try dev.flush();
}
```

Use `textOpaque` rather than `text` for anything that changes. `text` draws only
the ink of each letter and leaves the background alone, so old text stays behind
and new text lands on top of it. `textOpaque` paints the background too, which
clears what was there. It costs nothing extra, because writing a pixel the same
colour it already was does not mark anything as changed.

## Drawing at your own pace

If you want to draw continuously without waiting for the display, use a
[Presenter](./api/presenter.md). It hands frames to a background worker and
merges any that pile up while the panel is busy.

```zig
var pres = try zinkywhat.Presenter.init(gpa, &dev);
defer pres.deinit();

drawEverything(&pres.canvas);
pres.prime();
_ = try dev.refreshFull();
try pres.start();

while (running) {
    drawEverything(&pres.canvas);
    try pres.present();   // returns immediately
}
```
