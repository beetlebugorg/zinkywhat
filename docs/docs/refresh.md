---
id: refresh
title: How refreshing works
sidebar_position: 7
---

# How refreshing works

:::warning Panels wear out

Every refresh moves physical pigment. E-paper panels are rated for a limited
number of updates, and partial refresh makes it easy to update far more often
than the panel was designed for. Pimoroni advise no more than one update every
180 seconds on color panels.

How often you refresh is your decision. This software comes with no warranty,
and its authors are not liable for damage to your display.

:::

## Why a full repaint is slow

Changing a pixel means applying a shaped sequence of voltages to move pigment.
The manufacturer's waveform flashes every pixel between black and white several
times before settling it, which clears any trace of the previous image. On a
400×300 panel that takes about seven seconds.

## What this driver does

**Sends only what changed.** Drawing is tracked per pixel and grouped into
rectangles. On the status screen that is around 124 bytes per update instead of
15,000.

**Drives only the rows involved.** The controller scans a band of rows and
ignores the rest. Skipped rows keep their image, because e-paper holds a picture
without power. Update time is proportional to rows scanned, so a short band is
much quicker than a full screen.

**Compares frames on the controller.** On a black-and-white panel the spare red
memory plane holds the previous picture. The controller then knows, per pixel,
whether it went black to white, white to black, or did not change, and leaves
unchanged pixels alone.

## Modes

| Mode | Time | Use for |
|---|---|---|
| `.fast` | ~230 ms | Clocks, counters, gauges |
| `.quality` | proportional to rows | Dashboards, anything that must look clean |

`.fast` uses a cut-down waveform and leaves faint traces that build up over many
updates. `.quality` uses the manufacturer's waveform over only the changed rows.

```zig
var dev = try zinkywhat.Display.open(gpa, .{ .refresh_mode = .quality });
```

Or `--waveform quality` on the command line.

## Clearing residue

Repaint fully every so often:

```zig
if (updates % 30 == 0) {
    pres.canvas.markAllDirty();
    pres.requestFull();
}
```

Text that changes in place tolerates more updates between full repaints than
pictures do.

## Measured

Black wHAT, 400×300, SSD1675:

| Update | Rows | Time |
|---|---|---|
| Progress bar, fast | 40 | 275 ms |
| Clock, fast | 72 | 230 ms |
| Clock, quality | 72 | 752 ms |
| Full status screen, fast | ~240 | 470 ms |
| Full repaint | 300 | 6890 ms |

Only the row count affects waveform time. Narrowing the changed area
horizontally saves bytes on the wire but not time in the panel.

## Tuning

`Tuning` holds the waveform settings. Defaults come from the SSD1675 and
SSD1683 datasheets and from Pimoroni's driver.

| Field | Default | Meaning |
|---|---|---|
| `gate_line_width` | `4` | TGate. Update time is phases × (rows + dummy) × TGate |
| `dummy_lines` | `7` | Dummy line periods per frame |
| `keep_analog_on` | `true` | Leave the charge pump up between partial updates |
| `hold_border_on_partial` | `true` | Hold the border at VCOM so it does not flash |
| `use_differential_partial` | `true` | Let the controller compare frames |
| `restrict_gate_scan` | `true` | Scan only the changed rows |
| `use_fast_mono_lut` | `true` | Use the cut-down waveform on mono panels |
| `busy_timeout_ms` | `30000` | Give up on an update after this long |

Lowering `gate_line_width` shortens every update. Below about 3 the source
drivers get less time to settle and the ink may be driven weakly.

The fast and differential waveform tables are derived from the datasheet, not
supplied by Pimoroni, who never shipped a partial-refresh mode for this panel.
Set `use_fast_mono_lut = false` to use only the manufacturer's waveform.
