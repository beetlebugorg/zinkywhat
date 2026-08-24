# zig-eink — Pimoroni Inky wHAT driver in Zig

A from-scratch Zig 0.16 driver for the 400×300 Inky wHAT e-paper HAT, talking
straight to `spidev`, the GPIO character device and `i2c-dev`. No libgpiod, no
Python, no C dependencies.

## Status

**The driver has never been run against the panel.** SPI and I²C are disabled
on this Pi, so `/dev/spidev0.0` and `/dev/i2c-1` do not exist yet. Everything
that can be verified without hardware has been:

- All unit tests pass (`zig build test`), including kernel-ABI struct sizes.
- The render path is benchmarked end-to-end (`inky bench`).
- Every register value is cross-checked against the SSD1675 / SSD1683
  datasheets — see [Waveform opcodes](#waveform-opcodes).

What remains unverified is anything that requires ink to move: the actual
partial-refresh behaviour and the experimental fast mono waveform.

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

- A full refresh takes **~3–5 s** mono and **~15 s** for the red/yellow
  waveform. Pimoroni rate-limit the colour panels to roughly one update per
  180 s for panel longevity.
- The fastest waveform this controller family supports lands around
  **250–300 ms**, i.e. ~3 fps, windowed, with ghosting.
- On the SSD1675 at 488 kHz, two full 15,000-byte RAM buffers take **~0.49 s
  just to shift**, before any ink moves.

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
partial LUT for this panel, so these timings are a **starting point to tune on
real glass**, not a sanctioned table. Disable with
`Tuning.use_fast_mono_lut = false`.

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
| `src/draw.zig`, `src/font.zig` | primitives and an 8×16 DejaVu font |
| `src/sysinfo.zig` | procfs/sysfs metrics for the demo |

Chip-select is driven over GPIO rather than by the SPI controller (the bus is
opened `SPI_NO_CS`), matching Pimoroni's reference driver. This keeps CS
asserted across a whole command+payload even when spidev splits the payload
into 4 KB transfers.

## Library use

```zig
var dev = try eink.Display.open(gpa, .{});
defer dev.deinit();

var pres = try eink.Presenter.init(gpa, &dev);
defer pres.deinit();

eink.draw.text(&pres.canvas, 8, 8, "hello", .black);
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
