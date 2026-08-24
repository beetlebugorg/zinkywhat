---
id: refresh
title: How refreshing works
sidebar_position: 7
---

# How refreshing works

Worth understanding if you care about speed, and worth skipping if you do not.

## Why a full repaint is slow

E-paper holds its picture by physically moving pigment inside each capsule. To
change a pixel the controller applies a shaped sequence of voltages, and that
sequence takes time — on this panel, about seven seconds for the whole screen.

Most of that is deliberate. The manufacturer's waveform flashes every pixel
between black and white a few times before settling it, which shakes the
pigment loose and stops old images from lingering. That flash is why a full
repaint looks like it is blinking, and it is also what makes the result clean.

## What zinkywhat does instead

Three things, stacking up.

**It only sends what changed.** Drawing is tracked per pixel and grouped into
rectangles. On a status screen that is around 124 bytes per update instead of
15,000 — the wire time drops from about a quarter of a second to almost
nothing.

**It only drives the rows involved.** The controller can be told to scan a band
of rows and ignore the rest. Rows it skips are not driven at all and simply keep
their picture, because e-paper needs no power to hold an image. Since the time
an update takes depends on how many rows are scanned, a small band is much
quicker than a full screen.

**It lets the controller compare frames.** On a black-and-white panel there is a
spare memory plane, normally used for red. zinkywhat fills it with the previous
picture. The controller then knows, per pixel, whether it went from black to
white, white to black, or did not change — and leaves the unchanged ones alone
entirely. Pixels that do not move do not accumulate residue.

Together, a small update lands in under 300 milliseconds instead of seven
seconds.

## The trade-off

Skipping the flash is what makes it fast, and the flash is what kept the picture
clean. Faint traces of old content build up over many updates.

The fix is to repaint fully now and then:

```zig
if (updates % 30 == 0) {
    pres.canvas.markAllDirty();
    pres.requestFull();
}
```

Every thirty updates is a reasonable starting point. Text that changes in place
tolerates more; pictures tolerate less.

## Choosing a mode

**`.fast`** — a few hundred milliseconds. Right for clocks, counters, gauges,
anything that updates often.

**`.quality`** — the manufacturer's waveform applied to only the rows that
changed. As clean as a full repaint, and costs in proportion to the rows
involved, so a couple of lines of text is far cheaper than the whole screen.
Right for a dashboard that updates every few minutes.

```zig
var dev = try zinkywhat.Display.open(gpa, .{ .refresh_mode = .quality });
```

or `--waveform quality` on the command line.

## Measured

On a Black wHAT (400×300, SSD1675):

| Update | Rows changed | Time |
|---|---|---|
| Progress bar | 40 | 284 ms |
| Clock | 72 | ~300 ms |
| Full status screen | ~240 | 470–860 ms |
| Quality mode, full screen | 300 | 5090 ms |
| Full repaint | 300 | 6890 ms |

Only the row count matters to the waveform. Narrowing the changed area
horizontally saves bytes on the wire but not time in the panel, because every
column is driven on each row that gets scanned.

## Where the numbers come from

The waveform tables for the fast and differential modes are not supplied by
Pimoroni, who never shipped a partial-refresh mode for this panel. They were
derived from the SSD1675 datasheet and tested on real hardware. They work, but
they are not manufacturer-sanctioned, and the timings in
`ssd1675.lut_differential_mono` are the thing to adjust if a particular panel
behaves differently. Setting `use_fast_mono_lut = false` falls back entirely to
the manufacturer's waveform.
