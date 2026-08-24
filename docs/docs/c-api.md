---
id: c-api
title: C API
sidebar_position: 9
---

# C API

A C ABI is built alongside the Zig module, as both a static and a shared
library.

```
zig-out/lib/libzinkywhat.a
zig-out/lib/libzinkywhat.so -> libzinkywhat.so.0.1.0
zig-out/include/zinkywhat.h
```

```sh
cc app.c -I/usr/local/include -L/usr/local/lib -lzinkywhat -o app
```

## Model

Open a display, draw into it, flush. The framebuffer lives inside the handle,
so nothing but the handle itself needs freeing.

```c
#include <zinkywhat.h>

zw_display *d;
if (zw_open(NULL, &d) != ZW_OK) return 1;

zw_fill(d, ZW_WHITE);
zw_draw_text(d, 8, 8, "hello", ZW_BLACK, ZW_WHITE, ZW_FONT_LARGE);

zw_mark_all_dirty(d);
zw_refresh_full(d, NULL);
zw_close(d);
```

Passing `NULL` for `zw_config` accepts every default: `/dev/spidev0.0`,
`/dev/i2c-1`, panel detected from its EEPROM, fast refresh.

Every function taking a handle tolerates `NULL`. Functions returning `int`
return a `zw_status`; anything but `ZW_OK` means nothing was done.

## Configuration

```c
zw_config cfg = {0};
cfg.spi_path = "/dev/spidev0.1";
cfg.controller = ZW_CONTROLLER_SSD1675;   /* skip EEPROM detection */
cfg.accent = ZW_ACCENT_RED;
cfg.refresh_mode = ZW_REFRESH_QUALITY;

zw_display *d;
int rc = zw_open(&cfg, &d);
```

Leave `controller` at `ZW_CONTROLLER_AUTO` unless I²C is unavailable. `accent`,
`width`, and `height` are read only when a controller is forced.

## Status codes

| Code | Meaning |
|---|---|
| `ZW_OK` | Success |
| `ZW_ERR_NO_DEVICE` | SPI or I²C not enabled |
| `ZW_ERR_ACCESS_DENIED` | Not in the `spi`, `gpio`, `i2c` groups |
| `ZW_ERR_DEVICE_BUSY` | A pin is claimed by something else |
| `ZW_ERR_PANEL_NOT_DETECTED` | No EEPROM answered |
| `ZW_ERR_UNSUPPORTED_PANEL` | Panel not supported |
| `ZW_ERR_BUSY_TIMEOUT` | The panel never finished an update |
| `ZW_ERR_OUT_OF_MEMORY` | Allocation failed |
| `ZW_ERR_IO` | I/O error |
| `ZW_ERR_INVALID_ARGUMENT` | Bad argument |
| `ZW_ERR_UNSUPPORTED_FORMAT` | Image format not supported |

`zw_strerror(rc)` returns a description.

## Reference

### Lifecycle

```c
const char *zw_version(void);
const char *zw_strerror(int status);

int  zw_open(const zw_config *cfg, zw_display **out);
void zw_close(zw_display *d);

uint16_t zw_width(const zw_display *d);
uint16_t zw_height(const zw_display *d);
int zw_panel_accent(const zw_display *d);      /* zw_accent */
int zw_panel_controller(const zw_display *d);  /* zw_controller */
const char *zw_panel_name(const zw_display *d);
```

`zw_panel_name` stays valid until `zw_close`.

### Drawing

```c
void zw_fill(zw_display *d, int colour);
void zw_set_pixel(zw_display *d, int32_t x, int32_t y, int colour);
int  zw_get_pixel(const zw_display *d, uint16_t x, uint16_t y);
void zw_fill_rect(zw_display *d, int32_t x, int32_t y, int32_t w, int32_t h, int colour);
void zw_draw_rect(zw_display *d, int32_t x, int32_t y, int32_t w, int32_t h, int colour);
void zw_draw_line(zw_display *d, int32_t x0, int32_t y0, int32_t x1, int32_t y1, int colour);

int32_t zw_draw_text(zw_display *d, int32_t x, int32_t y, const char *text,
                     int fg, int bg, int font);
int32_t zw_draw_text_scaled(zw_display *d, int32_t x, int32_t y, const char *text,
                            int fg, int bg, int font, int32_t scale);
int32_t zw_text_width(const char *text, int font);

void zw_mark_all_dirty(zw_display *d);
```

Text is drawn with its background, so a changing value erases the old one.
Both text calls return the x coordinate just past the last glyph.

Out-of-bounds pixels are dropped, not clamped.

### Updates

```c
int zw_flush(zw_display *d, zw_flush_result *out);
int zw_refresh_full(zw_display *d, zw_flush_result *out);
int zw_sleep(zw_display *d);
```

`zw_flush` sends only what changed and succeeds without doing anything if
nothing did. `zw_refresh_full` repaints everything with the manufacturer's
waveform. `out` may be `NULL`.

```c
typedef struct {
    size_t regions;
    size_t bytes;
    uint64_t elapsed_ns;
    bool painted;
} zw_flush_result;
```

### Images

```c
int zw_draw_image_file(zw_display *d, const char *path, int fit, int dither);
int zw_write_png(const zw_display *d, const char *path, uint32_t scale);
```

`zw_draw_image_file` reads PNG and Netpbm. Follow it with `zw_mark_all_dirty`
and `zw_refresh_full`.

`zw_write_png` writes what the framebuffer holds. `scale` magnifies by whole
pixels; `0` and `1` both mean actual size.

### Canvas

See [Canvas](./canvas.md) for the model. The C calls mirror the Zig ones.

```c
zw_canvas *zw_canvas_create(zw_display *d);
void zw_canvas_destroy(zw_canvas *c);
```

The canvas borrows the display. Destroy it first.

## Threads

The library allocates through a thread-safe allocator, but a `zw_display` is
not itself synchronized. Use one from one thread at a time.

## Complete example

```c
#include <stdio.h>
#include <zinkywhat.h>

int main(void) {
    zw_display *d;
    int rc = zw_open(NULL, &d);
    if (rc != ZW_OK) {
        fprintf(stderr, "open: %s\n", zw_strerror(rc));
        return 1;
    }

    zw_canvas *c = zw_canvas_create(d);
    zw_fill(d, ZW_WHITE);

    zw_canvas_set_fill(c, ZW_BLACK);
    zw_canvas_fill_rect(c, 0, 0, zw_width(d), 34);

    zw_canvas_set_font(c, ZW_FONT_LARGE, 1);
    zw_canvas_fill_text(c, "zinkywhat", 8, 5, ZW_BLACK);

    zw_canvas_set_font(c, ZW_FONT_LARGE, 3);
    zw_canvas_set_text_align(c, ZW_ALIGN_CENTER);
    zw_canvas_set_fill(c, ZW_BLACK);
    zw_canvas_fill_text(c, "12:34", zw_width(d) / 2, 120, ZW_WHITE);

    zw_mark_all_dirty(d);

    zw_flush_result r;
    rc = zw_refresh_full(d, &r);
    if (rc != ZW_OK) fprintf(stderr, "refresh: %s\n", zw_strerror(rc));
    else printf("%zu bytes in %llu ms\n", r.bytes,
                (unsigned long long)(r.elapsed_ns / 1000000));

    zw_canvas_destroy(c);
    zw_sleep(d);
    zw_close(d);
    return 0;
}
```
