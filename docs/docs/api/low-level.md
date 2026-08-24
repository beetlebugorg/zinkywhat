---
id: low-level
title: Talking to the controller
sidebar_position: 5
---

# Talking to the controller

You only need this if you are driving the panel yourself — a waveform of your
own, or a display this driver does not know about.

## Bus

`Bus` carries bytes and the four control lines: reset, data/command,
chip-select and busy.

```zig
var bus = try zinkywhat.Bus.init("/dev/spidev0.0", 488_000, .{});
defer bus.deinit();

try bus.hardReset();
try bus.command(0x12);              // soft reset
try bus.waitBusy(2000);
try bus.cmd(0x44, &.{ 0x00, 0x31 }); // command with data
try bus.cmd1(0x3C, 0x01);            // command with one byte
try bus.data(pixels);                // raw data
```

`waitBusy` polls the busy line and returns `BusyTimeout` if the panel never
finishes.

### Pins

```zig
pub const Pins = struct {
    reset: u32 = 27,
    busy: u32 = 17,
    dc: u32 = 22,
    cs: u32 = 8,
    cs_mode: CsMode = .hardware,
};
```

Numbers are BCM, matching the Inky wHAT's fixed layout. `cs_mode` decides who
drives chip-select: `.hardware` leaves it to the kernel SPI driver, `.gpio`
drives it by hand and needs the pin freed with `dtoverlay=spi0-0cs`.

## Controllers

`zinkywhat.ssd1675` and `zinkywhat.ssd1683` hold the command sets and waveform tables.
Both expose the same shape:

```zig
try ssd1675.begin(&bus, .{ .accent = .black_only });
try ssd1675.setWindow(&bus, rect);
try ssd1675.setCursor(&bus, x, y);
try ssd1675.activate(&bus, 0xC7);
try ssd1675.sleep(&bus);
```

The SSD1675 additionally has:

```zig
try ssd1675.setLut(&bus, &ssd1675.lut_black);
try ssd1675.setGateRange(&bus, y0, row_count);
```

`setGateRange` restricts the update to a band of rows. Rows outside it are not
driven and keep whatever they were showing.

### Waveform tables

| Table | Purpose |
|---|---|
| `lut_black` | Manufacturer's black-and-white waveform |
| `lut_red`, `lut_red_ht`, `lut_yellow` | Manufacturer's colour waveforms |
| `lut_fast_mono` | Cut-down waveform: quicker, leaves residue |
| `lut_differential_mono` | Drives only pixels that changed |

The last two are derived from the datasheet rather than supplied by Pimoroni.
See [How refreshing works](../refresh.md).

## Panel ID chip

```zig
var raw: [zinkywhat.eeprom.RECORD_LEN]u8 = undefined;
if (try zinkywhat.eeprom.read("/dev/i2c-1", &raw)) |info| {
    std.debug.print("{s} {d}x{d} {s}\n", .{
        info.variantName(), info.width, info.height, @tagName(info.controller()),
    });
}
```

Returns `null` when nothing answers, which is normal on boards without one.

## Kernel access

`zinkywhat.gpio`, `zinkywhat.spidev`, `zinkywhat.i2c` and `zinkywhat.sys` wrap the character devices
and syscalls. `zinkywhat.gpio.Chip.openHeader()` finds the controller that owns the
40-pin header by name, so BCM pin numbers work the same on every Pi generation.
