# zig-eink — Pimoroni Inky wHAT driver in Zig

A from-scratch Zig 0.16 driver for the 400×300 Inky wHAT e-paper HAT, talking
straight to `spidev`, the GPIO character device and `i2c-dev`. No libgpiod, no
Python, no C dependencies.

## Status

Running on hardware. The attached panel identifies itself as:

```
variant        Black wHAT (#3)
resolution     400x300
controller     ssd1675
pcb revision   1.2
programmed     2019-09-06
```

Measured on that panel:

| Operation | Time |
|---|---|
| Full refresh (vendor waveform, whole panel) | 6890 ms |
| Partial refresh (differential waveform) | ~470-860 ms |
| Quality refresh (vendor waveform, banded gate scan) | 5090 ms |

Partial updates run roughly **8-14x faster** than a full refresh, or about
1.2-2 fps sustained against 0.15 fps.

The differential waveform leaves unchanged pixels undriven, so residue builds
up far more slowly than a naive partial refresh -- but it still builds.
`--full-every N` schedules a periodic full refresh to clear it (default: every
30 updates).

### Enabling the buses

```sh
sudo raspi-config nonint do_spi 0      # or: dtparam=spi=on
sudo raspi-config nonint do_i2c 0      # or: dtparam=i2c_arm=on
sudo reboot
```

I²C is only used to read the Inky's variant EEPROM. You can skip it and pass
`--controller` / `--colour` instead.

## Quick start

```sh
zig build -Doptimize=ReleaseFast
./zig-out/bin/inky probe      # what is attached, and which controller
./zig-out/bin/inky status     # live system-status display
./zig-out/bin/inky bench      # render-path benchmark, no hardware needed
```

## Which wHAT do I have?

You don't need to know. The wHAT shipped with two different controllers and
they need different init sequences, so the driver reads the display-type
record from the EEPROM at `0x50` and picks the backend itself:

| EEPROM variant | Panel | Controller |
|---|---|---|
| 2, 3, 6, 7, 8 | original wHAT | SSD1675 (host-uploaded LUT, 488 kHz) |
| 17, 18, 19 | later wHAT respin | SSD1683 (OTP waveform, 10 MHz) |

`inky probe` prints the answer. `--controller ssd1675|ssd1683` overrides it.

## About 60 fps

It is not reachable, and no driver can make it so. On this hardware:

- A full refresh on this panel measures **6890 ms**. Pimoroni rate-limit the
  colour variants to roughly one update per 180 s for panel longevity.
- The differential waveform gets a partial update down to **~470-860 ms**,
  which is 1.2-2 fps and close to what the ink itself allows.
- On the SSD1675 at 488 kHz, two full 15,000-byte RAM buffers take **~0.49 s
  just to shift**, before any ink moves. Dirty-region flushing removes almost
  all of that.

60 fps is 16.7 ms/frame, so the target is off by 20–50× against the ink
itself. What this driver does instead is make the *API* honest at 60 fps:

```
  app draws at 60fps ──▶ canvas ──present()──▶ staging ──▶ panel (~1-3 fps)
                                   (never blocks)   (coalesces)
```

`Presenter` runs the panel on a worker thread. Frames produced while the panel
is busy coalesce, so you always see the newest frame and never a backlog of
stale ones. `Stats` reports `presented` vs `painted` vs `coalesced` so the gap
between draw rate and panel rate is measurable rather than hidden.

## Dirty regions

The SSD16xx can only address RAM in **8-pixel horizontal cells** and can only
refresh a **rectangle**. So per-pixel tracking is quantised to the smallest
unit the silicon can actually address, then coalesced:

1. `setPixel` marks the pixel's 8-px cell dirty — and only if the value really
   changed, so redrawing identical content is free.
2. Runs of dirty cells are collected per row, then merged vertically where
   consecutive rows share a span.
3. Each rectangle is written into RAM through its own window.
4. **One** waveform activation fires over the union of all rectangles.

Step 4 is the point. A waveform activation costs the same whether it repaints
one byte or the whole panel, so N separate updates would cost N × ~300 ms —
but N scattered RAM writes plus a single activation cost one waveform and only
transfer changed bytes. Untouched pixels inside the union do not move, because
the waveform is differential against what is already in RAM.

Measured on the status display (`inky bench`, Pi 5, ReleaseFast):

```
render path benchmark (600 frames, 400x300)
  total            73.5 ms
  per frame        0.123 ms  (8162 fps ceiling)
  mean regions     10.1
  mean dirty bytes 124  (full frame = 15000)
```

**124 dirty bytes against 15,000 for a full frame — a ~120× cut in SPI
traffic.** At the SSD1675's 488 kHz that is ~2 ms on the wire instead of
~246 ms per plane.

## Erasing, and who does the diffing

Two separate things have to be right for changing text to look clean.

**The framebuffer has to be correct.** `draw.text` paints only the ink pixels
of a glyph, so it cannot erase what it replaces -- and padding a string with
spaces does not help, because a space has no set bits and draws nothing. Stale
ink then survives *in the buffer*, where no amount of panel-side diffing can
remove it: the diff would correctly conclude those pixels are meant to be
black. `draw.textOpaque` paints the glyph cell background too. It costs
nothing extra, because `setPixel` ignores writes that do not change a pixel,
so unchanged background never dirties a cell.

**The controller can do the pixel diff itself.** Datasheet Table 6-4 picks the
LUT group from the (RED, B/W) RAM pair, and on a mono panel the RED plane is
otherwise unused. Loading it with the previous frame turns the four groups
into transition classes:

| RED | B/W | meaning | LUT | drive |
|---|---|---|---|---|
| 0 | 0 | was black, still black | LUT0 | none |
| 0 | 1 | was black, now white | LUT1 | white (VSL) |
| 1 | 0 | was white, now black | LUT2 | black (VSH1) |
| 1 | 1 | was white, still white | LUT3 | none |

Unchanged pixels get no drive at all, so residue stops accumulating, and both
transition directions get equal drive time. An asymmetry there is what leaves
old glyphs faintly visible under new ones. After each update the RED plane is
resynced to the frame just painted, otherwise those pixels would be re-driven
on every subsequent update.

Controlled by `Tuning.use_differential_partial` (SSD1675 mono only).

## Refreshing only part of the panel

`--waveform quality` runs the full vendor waveform but restricts the gate scan
to the band of rows that changed, via MUX ratio (`0x01`) and Gate Scan Start
(`0x0F`). Gates outside the band are not driven, and e-paper is bistable, so
those rows keep their image. Update time falls roughly in proportion to band
height, which makes a ghost-free waveform affordable over a few lines of text.

Measured on the status demo, whose dirty band happens to span most of the
panel: 5090 ms against 6890 ms for the whole screen. A tighter layout benefits
far more. Note that only the *row* count matters -- narrowing the X window
saves SPI traffic but not waveform time, since every source is driven on each
scanned gate.

## Waveform opcodes

Display Update Control 2 (`R22h`) values are taken from the datasheets, not
guessed. On the SSD1683 the byte selects colour mode *and* whether temperature
and the LUT are reloaded:

| Byte | Meaning |
|---|---|
| `0xF7` | load temp + LUT, then display — 3-colour |
| `0xFF` | load temp + LUT, then display — black/white |
| `0xC7` | display only, reusing the loaded LUT — 3-colour |
| `0xCF` | display only, reusing the loaded LUT — black/white |

Because the SSD1683 keeps its waveform in OTP and loads it as part of the
display sequence, the first update after a reset *must* use a LUT-loading
opcode; later updates take the cheap path. The driver tracks this
(`lut_loaded`).

The SSD1675 lists no separate partial opcode — `0xC7` is the entire documented
display sequence, and the saving there comes from the smaller RAM window and
the shorter LUT.

Both datasheets confirm the RAM encoding the packer relies on: RAM(BW) is `1`
for white and `0` for black; RAM(RED) is `1` for accent pixels.

### Experimental

`ssd1675.lut_fast_mono` strips the two anti-retention flash phases from the
vendor mono waveform to trade ghosting for latency. Pimoroni never shipped a
partial LUT for this panel, so it was derived from the datasheet: per Table
6-6 the LUT group is selected by the *target* pixel colour (LUT0 = black,
LUT1 = white), so a working fast table must keep a phase in which those two
rows differ. It drives white with VSL in step A and black with VSH1 in step B,
in separate steps to avoid opposing polarities at once.

It works on the panel here but is not a vendor-sanctioned table; timings are
the obvious thing to tune. Disable with `Tuning.use_fast_mono_lut = false` to
fall back to full refreshes.

## Layout

| File | Role |
|---|---|
| `src/linux/sys.zig` | syscall shim: open/read, monotonic clock, sleep, mutex |
| `src/linux/ioctl.zig` | `_IOC` request encoding |
| `src/linux/gpio.zig` | GPIO chardev v2; finds the header chip by pinctrl label |
| `src/linux/spidev.zig` | SPI mode/speed and chunked transfers |
| `src/linux/i2c.zig` | `I2C_RDWR` for the EEPROM |
| `src/eeprom.zig` | Inky display-type record → controller selection |
| `src/bus.zig` | CS/DC/RESET/BUSY sequencing |
| `src/ssd1675.zig` | original wHAT backend, with the vendor LUTs |
| `src/ssd1683.zig` | respin backend, OTP waveform |
| `src/framebuffer.zig` | pixels, dirty cells, region coalescing, packing |
| `src/display.zig` | variant detection, windowed flush, activation |
| `src/present.zig` | async worker, frame coalescing, stats |
| `src/draw.zig`, `src/font.zig` | primitives and Terminus bitmap fonts |
| `src/sysinfo.zig` | procfs/sysfs metrics for the demo |

### Chip-select

Default is `--cs hardware`: the kernel SPI controller drives CE0. With a stock
`dtparam=spi=on` the driver claims GPIO 8 as `spi0 CS0`, so requesting it as a
GPIO returns `EBUSY`. The SSD1675 explicitly permits CS# going high between
transfers (`tCSHIGH`, min 100 ns) and D/C# is held across the whole payload,
so letting spidev split a burst into 4 KB transfers is safe.

`--cs gpio` drives CE0 by hand with `SPI_NO_CS`, matching Pimoroni's reference
driver. It needs GPIO 8 free, i.e. `dtoverlay=spi0-0cs` instead of
`dtparam=spi=on`.

## Library use

```zig
var dev = try eink.Display.open(gpa, .{});
defer dev.deinit();

var pres = try eink.Presenter.init(gpa, &dev);
defer pres.deinit();

_ = eink.draw.text(&pres.canvas, 8, 8, "hello", .black, &eink.font.regular);
pres.prime();
_ = try dev.refreshFull();   // start from a known, ghost-free state
try pres.start();

while (running) {
    render(&pres.canvas);
    try pres.present();      // returns immediately
}
```

## References

- SSD1675 and SSD1683 datasheets (Solomon Systech)
- [pimoroni/inky](https://github.com/pimoroni/inky) — reference driver, LUTs
  and the EEPROM record layout
