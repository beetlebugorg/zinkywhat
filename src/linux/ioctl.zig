//! Linux `_IOC` request-number encoding (asm-generic layout, which is what
//! arm64 uses). Mirrors include/uapi/asm-generic/ioctl.h.

const NRBITS: u5 = 8;
const TYPEBITS: u5 = 8;
const SIZEBITS: u5 = 14;

const NRSHIFT: u5 = 0;
const TYPESHIFT: u5 = NRSHIFT + NRBITS;
const SIZESHIFT: u5 = TYPESHIFT + TYPEBITS;
const DIRSHIFT: u5 = SIZESHIFT + SIZEBITS;

const DIR_NONE: u32 = 0;
const DIR_WRITE: u32 = 1;
const DIR_READ: u32 = 2;

pub fn IOC(dir: u32, typ: u32, nr: u32, size: u32) u32 {
    return (dir << DIRSHIFT) | (size << SIZESHIFT) | (typ << TYPESHIFT) | (nr << NRSHIFT);
}

pub fn IO(typ: u32, nr: u32) u32 {
    return IOC(DIR_NONE, typ, nr, 0);
}

pub fn IOR(typ: u32, nr: u32, comptime T: type) u32 {
    return IOC(DIR_READ, typ, nr, @sizeOf(T));
}

pub fn IOW(typ: u32, nr: u32, comptime T: type) u32 {
    return IOC(DIR_WRITE, typ, nr, @sizeOf(T));
}

pub fn IOWR(typ: u32, nr: u32, comptime T: type) u32 {
    return IOC(DIR_READ | DIR_WRITE, typ, nr, @sizeOf(T));
}

/// Same as IOW but with an explicit byte count, for the variable-length
/// `SPI_IOC_MESSAGE(N)` family.
pub fn IOW_SIZE(typ: u32, nr: u32, size: u32) u32 {
    return IOC(DIR_WRITE, typ, nr, size);
}

test "encoding matches known kernel constants" {
    const std = @import("std");
    // SPI_IOC_WR_MAX_SPEED_HZ = _IOW('k', 4, __u32) = 0x40046b04
    try std.testing.expectEqual(@as(u32, 0x40046b04), IOW('k', 4, u32));
    // SPI_IOC_RD_MODE = _IOR('k', 1, __u8) = 0x80016b01
    try std.testing.expectEqual(@as(u32, 0x80016b01), IOR('k', 1, u8));
    // I2C_SLAVE is a plain number, not _IOC-encoded, so nothing to check there.
}
