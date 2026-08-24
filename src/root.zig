//! zinkywhat - a Zig driver for the Pimoroni Inky wHAT (400x300 e-paper).

const std = @import("std");

/// Set from the git tag at build time. See `resolveVersion` in build.zig.
pub const version = @import("build_options").version;

pub const framebuffer = @import("framebuffer.zig");
pub const Framebuffer = framebuffer.Framebuffer;
pub const Color = framebuffer.Color;
pub const Rect = framebuffer.Rect;

pub const sysinfo = @import("sysinfo.zig");
pub const clock = @import("clock.zig");
pub const png = @import("png.zig");
pub const image = @import("image.zig");
pub const draw = @import("draw.zig");
pub const canvas = @import("canvas.zig");
pub const Canvas = canvas.Canvas;
pub const font = @import("font.zig");

pub const present = @import("present.zig");
pub const Presenter = present.Presenter;

pub const display = @import("display.zig");
pub const Display = display.Display;

pub const bus = @import("bus.zig");
pub const Bus = bus.Bus;
pub const Pins = bus.Pins;

pub const eeprom = @import("eeprom.zig");
pub const ssd1675 = @import("ssd1675.zig");
pub const ssd1683 = @import("ssd1683.zig");

pub const gpio = @import("linux/gpio.zig");
pub const i2c = @import("linux/i2c.zig");
pub const sys = @import("linux/sys.zig");
pub const spidev = @import("linux/spidev.zig");
pub const ioctl = @import("linux/ioctl.zig");

test {
    _ = framebuffer;
    _ = bus;
    _ = display;
    _ = present;
    _ = draw;
    _ = canvas;
    _ = sysinfo;
    _ = clock;
    _ = png;
    _ = image;
    _ = font;
    _ = eeprom;
    _ = ssd1675;
    _ = ssd1683;
    _ = gpio;
    _ = i2c;
    _ = sys;
    _ = spidev;
    _ = ioctl;
}
