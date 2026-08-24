---
id: display
title: Display
sidebar_position: 1
---

# Display

The panel itself. Opening one detects the hardware, sets up SPI and GPIO, and
gives you a framebuffer to draw into.

## Opening

```zig
var dev = try zinkywhat.Display.open(gpa, .{});
defer dev.deinit();
```

`Options` controls everything about the connection:

```zig
pub const Options = struct {
    spi_path: []const u8 = "/dev/spidev0.0",
    i2c_path: []const u8 = "/dev/i2c-1",
    pins: Pins = .{},
    force: ?Variant = null,      // skip detection
    tuning: Tuning = .{},
    refresh_mode: RefreshMode = .fast,
};
```

Detection reads the panel's ID chip over I²C. If I²C is off, or you have a board
without one, supply `force` yourself:

```zig
var dev = try zinkywhat.Display.open(gpa, .{
    .force = .{ .controller = .ssd1675, .accent = .black_only },
});
```

## Fields

| Field | Type | Meaning |
|---|---|---|
| `fb` | `Framebuffer` | Draw here |
| `variant` | `Variant` | What was detected |
| `info` | `?eeprom.Info` | Raw ID chip contents, if read |
| `tuning` | `Tuning` | Waveform settings, adjustable at runtime |
| `refresh_mode` | `RefreshMode` | `.fast` or `.quality` |

## Updating

### `refreshFull`

```zig
const r = try dev.refreshFull();
```

Repaints the whole panel with the manufacturer's waveform. Takes several
seconds. This is the only mode that fully clears residue, and the only one
supported on colour panels. Use it for the first frame, and periodically after
that.

### `flush`

```zig
const r = try dev.flush();
```

Sends only what changed since the last update. Returns immediately, having done
nothing, if nothing changed.

Both return a `FlushResult`:

```zig
pub const FlushResult = struct {
    regions: usize,     // rectangles sent
    bytes: usize,       // bytes over the wire
    elapsed_ns: u64,
    painted: bool,      // false when nothing needed doing
};
```

### `sleep`

```zig
try dev.sleep();
```

Powers the panel down. The picture stays on screen — e-paper needs no power to
hold an image. The next update pays for a full restart, so do not call this
between frames.

## Refresh modes

```zig
pub const RefreshMode = enum { fast, quality };
```

- **`.fast`** — a cut-down waveform. Updates in a few hundred milliseconds.
  Residue builds up slowly, so schedule an occasional `refreshFull`.
- **`.quality`** — the manufacturer's waveform, but applied only to the rows
  that changed. Clean like a full repaint, and costs roughly in proportion to
  how many rows are involved.

## Tuning

`Tuning` holds the waveform settings. The defaults are taken from the
controller datasheets and from Pimoroni's driver, and are what you want unless
you are experimenting.

| Field | Default | Meaning |
|---|---|---|
| `busy_timeout_ms` | `30000` | How long to wait for an update before giving up |
| `use_fast_mono_lut` | `true` | Use the cut-down waveform on mono panels |
| `use_differential_partial` | `true` | Let the controller drive only changed pixels |
| `restrict_gate_scan` | `true` | Scan only the rows that changed |

Turning `use_fast_mono_lut` off makes every update use the manufacturer's
waveform, which is slow but maximally clean.

## Errors

| Error | Cause |
|---|---|
| `PanelNotDetected` | No ID chip answered and no `force` given |
| `UnsupportedPanel` | Detected a panel this driver does not drive |
| `DeviceBusy` | A pin is claimed by something else — usually chip-select |
| `AccessDenied` | Not in the `spi`, `gpio` or `i2c` groups |
| `NoDevice` | SPI or I²C not enabled |
| `BusyTimeout` | The panel never finished an update |
