---
id: cli
title: Command-line tool
sidebar_position: 3
---

# Command-line tool

The `zinky` binary is a demo and a diagnostic. Build it with
`zig build -Doptimize=ReleaseSmall`.

## Commands

| Command | What it does |
|---|---|
| `probe` | Reports which buses are available and which panel is attached |
| `clock` | A large clock, updated once a second |
| `sweep` | A progress bar animated as fast as the panel allows |
| `status` | CPU, memory, disk, temperature and load |
| `clear` | Blanks the screen with a full repaint |
| `bench` | Measures the drawing path; needs no display |

## Options

| Option | Default | Meaning |
|---|---|---|
| `--spi PATH` | `/dev/spidev0.0` | SPI device |
| `--i2c PATH` | `/dev/i2c-1` | I²C bus used to read the panel ID |
| `--interval MS` | `1000` | How often `status` redraws |
| `--count N` | `0` | Stop after N updates; 0 runs forever |
| `--full-every N` | `30` | Full repaint every N updates, to clear residue |
| `--controller C` | auto | Force `ssd1675` or `ssd1683` instead of detecting |
| `--colour C` | `black` | Force `black`, `red` or `yellow`, with `--controller` |
| `--cs MODE` | `hardware` | `hardware` or `gpio` chip-select |
| `--waveform W` | `fast` | `fast` or `quality` |

## Reading the output

`status` and `clock` print a line per update:

```
frame    3  presented=4 painted=3 coalesced=0 empty=0 last=477ms regions=57
```

- **presented** — frames you handed over
- **painted** — frames that reached the display
- **coalesced** — frames merged into a later update because the panel was busy
- **empty** — frames that changed nothing and were dropped
- **last** — how long the most recent update took
- **regions** — rectangles sent, totalled over the run

A healthy fast run shows `painted` close to `presented`. A lot of `coalesced`
means you are drawing faster than the display can keep up, which is fine — that
is what the merging is for.

## Chip-select

Leave `--cs` alone unless you know you need it.

The default lets the kernel drive the chip-select line. With a standard
`dtparam=spi=on` the SPI driver owns that pin, so nothing else can.
`--cs gpio` drives it by hand instead, which needs the pin freed with
`dtoverlay=spi0-0cs` in place of `dtparam=spi=on`.
