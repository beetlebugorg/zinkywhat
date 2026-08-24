---
id: troubleshooting
title: Troubleshooting
sidebar_position: 10
---

# Troubleshooting

## `NoDevice` when opening

SPI or I²C is not enabled.

```sh
sudo raspi-config nonint do_spi 0
sudo raspi-config nonint do_i2c 0
sudo reboot
```

`zinky probe` tells you which one is missing.

## `DeviceBusy`

Something else holds a pin. Almost always chip-select: with a standard
`dtparam=spi=on` the kernel SPI driver owns GPIO 8 and nothing else can claim
it.

Use the default `--cs hardware`, which lets the kernel drive it. Only use
`--cs gpio` if you have replaced `dtparam=spi=on` with `dtoverlay=spi0-0cs`.

Check what holds a pin:

```sh
gpioinfo | grep -E "line +(8|17|22|27):"
```

## `AccessDenied`

Add yourself to the right groups and log in again:

```sh
sudo usermod -aG spi,gpio,i2c "$USER"
```

## `PanelNotDetected`

Nothing answered on I²C at `0x50`. Either I²C is off, or the board has no ID
chip. Pass `--controller` and `--colour`, or `force` in `Options`.

## Old text showing through new text

Use `draw.textOpaque`, not `draw.text`. `text` draws only the ink of each
letter, so whatever was underneath stays. See
[Drawing](./api/drawing.md#text).

## Faint traces of old content

Normal for fast updates. Repaint fully now and then — `--full-every 30`, or
`requestFull()` in your own loop. Lower the number if it bothers you.

## The screen goes entirely black or entirely white

A waveform problem. Fall back to the manufacturer's waveform:

```zig
dev.tuning.use_fast_mono_lut = false;
```

If that fixes it, the fast tables need adjusting for your panel. See
[How refreshing works](./refresh.md#where-the-numbers-come-from).

## Updates take longer than expected

Check the `regions` count. A high count means changes are scattered across the
screen, so the band of rows being scanned covers most of it. Grouping things
that change into the same area of the screen makes updates noticeably quicker.

## Nothing happens at all

`flush` does nothing when nothing changed — that is deliberate. If you expect a
change and get `painted=false`, you probably drew the same picture again. Force
it with:

```zig
dev.fb.markAllDirty();
```
