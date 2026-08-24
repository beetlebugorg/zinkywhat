/*
 * zinkywhat — driver for the Pimoroni Inky wHAT e-paper display.
 *
 * Open a display, draw into it, then flush. Drawing goes into a framebuffer
 * held inside the handle; flushing sends only the pixels that changed.
 *
 * Every function taking a handle tolerates NULL. Functions returning int
 * return a zw_status; anything other than ZW_OK means nothing was done.
 *
 * Linux on aarch64 only: the driver talks to spidev, the GPIO character
 * device and i2c-dev directly.
 *
 * SPDX-License-Identifier: MIT
 */
#ifndef ZINKYWHAT_H
#define ZINKYWHAT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zw_display zw_display;

typedef enum {
    ZW_OK = 0,
    ZW_ERR_NO_DEVICE = 1,          /* SPI or I2C not enabled */
    ZW_ERR_ACCESS_DENIED = 2,      /* not in the spi/gpio/i2c groups */
    ZW_ERR_DEVICE_BUSY = 3,        /* a pin is claimed by something else */
    ZW_ERR_PANEL_NOT_DETECTED = 4, /* no EEPROM answered */
    ZW_ERR_UNSUPPORTED_PANEL = 5,
    ZW_ERR_BUSY_TIMEOUT = 6, /* the panel never finished an update */
    ZW_ERR_OUT_OF_MEMORY = 7,
    ZW_ERR_IO = 8,
    ZW_ERR_INVALID_ARGUMENT = 9,
    ZW_ERR_UNSUPPORTED_FORMAT = 10
} zw_status;

typedef enum { ZW_WHITE = 0, ZW_BLACK = 1, ZW_ACCENT = 2 } zw_colour;

/* Which controller the panel uses. AUTO reads the panel's own EEPROM, which
 * is the right choice unless I2C is unavailable. */
typedef enum {
    ZW_CONTROLLER_AUTO = 0,
    ZW_CONTROLLER_SSD1675 = 1,
    ZW_CONTROLLER_SSD1683 = 2
} zw_controller;

typedef enum {
    ZW_ACCENT_NONE = 0,
    ZW_ACCENT_RED = 1,
    ZW_ACCENT_YELLOW = 2
} zw_accent;

/* FAST uses a cut-down waveform: a few hundred milliseconds, with residue that
 * a periodic full refresh clears. QUALITY uses the manufacturer's waveform
 * over only the rows that changed: clean, and costs in proportion to how many
 * rows those are. */
typedef enum { ZW_REFRESH_FAST = 0, ZW_REFRESH_QUALITY = 1 } zw_refresh_mode;

typedef enum {
    ZW_FONT_REGULAR = 0, /* Terminus 8x16 */
    ZW_FONT_BOLD = 1,    /* Terminus 8x16 bold */
    ZW_FONT_LARGE = 2    /* Terminus 12x24 bold */
} zw_font;

typedef enum {
    ZW_FIT_CONTAIN = 0, /* fits inside, proportions kept */
    ZW_FIT_COVER = 1,   /* covers, proportions kept, edges cropped */
    ZW_FIT_STRETCH = 2, /* fills exactly, proportions ignored */
    ZW_FIT_NONE = 3     /* no scaling */
} zw_fit;

typedef enum {
    ZW_DITHER_FLOYD = 0,
    ZW_DITHER_ATKINSON = 1, /* higher contrast; often better on e-paper */
    ZW_DITHER_NONE = 2
} zw_dither;

typedef struct {
    const char *spi_path;         /* NULL -> "/dev/spidev0.0" */
    const char *i2c_path;         /* NULL -> "/dev/i2c-1" */
    zw_controller controller;     /* AUTO reads the EEPROM */
    zw_accent accent;             /* only used when controller != AUTO */
    uint16_t width;               /* 0 -> 400 */
    uint16_t height;              /* 0 -> 300 */
    zw_refresh_mode refresh_mode; /* default FAST */
} zw_config;

typedef struct {
    size_t regions;      /* rectangles sent */
    size_t bytes;        /* bytes over the wire */
    uint64_t elapsed_ns; /* how long the update took */
    bool painted;        /* false when nothing needed doing */
} zw_flush_result;

/* ------------------------------------------------------------ lifecycle */

const char *zw_version(void);
const char *zw_strerror(int status);

/* Opens the panel. Pass NULL for cfg to accept every default. */
int zw_open(const zw_config *cfg, zw_display **out);
void zw_close(zw_display *d);

uint16_t zw_width(const zw_display *d);
uint16_t zw_height(const zw_display *d);
int zw_panel_accent(const zw_display *d);     /* zw_accent */
int zw_panel_controller(const zw_display *d); /* zw_controller */
const char *zw_panel_name(const zw_display *d);

/* -------------------------------------------------------------- drawing */

void zw_fill(zw_display *d, int colour);
void zw_set_pixel(zw_display *d, int32_t x, int32_t y, int colour);
int zw_get_pixel(const zw_display *d, uint16_t x, uint16_t y);
void zw_fill_rect(zw_display *d, int32_t x, int32_t y, int32_t w, int32_t h,
                  int colour);
void zw_draw_rect(zw_display *d, int32_t x, int32_t y, int32_t w, int32_t h,
                  int colour);
void zw_draw_line(zw_display *d, int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                  int colour);

/* Draws text and returns the x coordinate just past the last glyph. The glyph
 * background is painted too, so redrawing a changing value erases the old one
 * rather than overlaying it. */
int32_t zw_draw_text(zw_display *d, int32_t x, int32_t y, const char *text,
                     int fg, int bg, int font);
int32_t zw_draw_text_scaled(zw_display *d, int32_t x, int32_t y,
                            const char *text, int fg, int bg, int font,
                            int32_t scale);
int32_t zw_text_width(const char *text, int font);

/* Forces the whole framebuffer to be resent on the next update. */
void zw_mark_all_dirty(zw_display *d);

/* -------------------------------------------------------------- updates */

/* Sends only what changed. Does nothing, successfully, if nothing did.
 * out may be NULL. */
int zw_flush(zw_display *d, zw_flush_result *out);

/* Repaints everything with the manufacturer's waveform. Several seconds, and
 * the only thing that fully clears residue. Use it for the first frame and
 * periodically after that. */
int zw_refresh_full(zw_display *d, zw_flush_result *out);

/* Powers the panel down. The picture stays; the next update pays for a full
 * restart, so do not call this between frames. */
int zw_sleep(zw_display *d);

/* --------------------------------------------------------------- canvas */

/* A 2D canvas over the display's framebuffer, following the HTML canvas
 * model. It borrows the display: destroy the canvas before closing it. */
typedef struct zw_canvas zw_canvas;

typedef enum {
    ZW_ALIGN_LEFT = 0,
    ZW_ALIGN_CENTER = 1,
    ZW_ALIGN_RIGHT = 2
} zw_text_align;

typedef enum {
    ZW_BASELINE_TOP = 0,
    ZW_BASELINE_MIDDLE = 1,
    ZW_BASELINE_BOTTOM = 2
} zw_text_baseline;

zw_canvas *zw_canvas_create(zw_display *d);
void zw_canvas_destroy(zw_canvas *c);

/* Graphics state. */
int zw_canvas_save(zw_canvas *c);
void zw_canvas_restore(zw_canvas *c);
void zw_canvas_translate(zw_canvas *c, float dx, float dy);
void zw_canvas_scale(zw_canvas *c, float sx, float sy);
void zw_canvas_reset_transform(zw_canvas *c);
void zw_canvas_set_fill(zw_canvas *c, int colour);
void zw_canvas_set_stroke(zw_canvas *c, int colour);
void zw_canvas_set_line_width(zw_canvas *c, int32_t w);
void zw_canvas_set_font(zw_canvas *c, int font, int32_t scale);
void zw_canvas_set_text_align(zw_canvas *c, int align_);
void zw_canvas_set_text_baseline(zw_canvas *c, int baseline);

/* Path building. Angles are radians, zero at three o'clock. */
void zw_canvas_begin_path(zw_canvas *c);
int zw_canvas_move_to(zw_canvas *c, float x, float y);
int zw_canvas_line_to(zw_canvas *c, float x, float y);
void zw_canvas_close_path(zw_canvas *c);
int zw_canvas_rect(zw_canvas *c, float x, float y, float w, float h);
int zw_canvas_arc(zw_canvas *c, float cx, float cy, float r, float start,
                  float end);
int zw_canvas_circle(zw_canvas *c, float cx, float cy, float r);

/* Painting the current path. fill uses the even-odd rule. */
int zw_canvas_fill(zw_canvas *c);
void zw_canvas_stroke(zw_canvas *c);

/* Immediate mode. clear_rect paints white. */
void zw_canvas_fill_rect(zw_canvas *c, float x, float y, float w, float h);
void zw_canvas_clear_rect(zw_canvas *c, float x, float y, float w, float h);
int zw_canvas_stroke_rect(zw_canvas *c, float x, float y, float w, float h);

/* Text is drawn on a background of bg, so redrawing a changing value erases
 * the old one. */
void zw_canvas_fill_text(zw_canvas *c, const char *text, float x, float y,
                         int bg);
int32_t zw_canvas_measure_text(const zw_canvas *c, const char *text);

/* --------------------------------------------------------------- images */

/* Loads a PNG or Netpbm file, scales it and reduces it to the panel's
 * colours. Follow with zw_mark_all_dirty and zw_refresh_full. */
int zw_draw_image_file(zw_display *d, const char *path, int fit, int dither);

/* Writes what the framebuffer holds to a PNG. scale magnifies by whole
 * pixels; 0 and 1 both mean actual size. */
int zw_write_png(const zw_display *d, const char *path, uint32_t scale);

#ifdef __cplusplus
}
#endif

#endif /* ZINKYWHAT_H */
