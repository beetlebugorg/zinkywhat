//! Command-line front end: panel probing, a system-status display, and a
//! hardware-free benchmark of the render path.

const std = @import("std");
const eink = @import("zinkywhat");

const Colour = eink.Colour;
const draw = eink.draw;
const sysinfo = eink.sysinfo;
const font = eink.font;
const wallclock = eink.clock;
const image = eink.image;

const usage =
    \\inky - Zig driver for the Pimoroni Inky wHAT
    \\
    \\Usage: inky <command> [options]
    \\
    \\Commands:
    \\  probe            Report bus availability and the detected panel
    \\  status           Live system-status display (partial refresh loop)
    \\  clock            Large clock, updated once a second
    \\  sweep            Animated bar, refreshed as fast as the panel allows
    \\  image FILE       Show a PNG or Netpbm image
    \\  preview WHAT     Render status/clock/sweep to a PNG; no panel needed
    \\  clear            Blank the panel with a full refresh
    \\  version          Print the version
    \\  bench            Benchmark the render path (no hardware needed)
    \\
    \\Options:
    \\  --spi PATH       SPI device        (default /dev/spidev0.0)
    \\  --i2c PATH       I2C bus           (default /dev/i2c-1)
    \\  --interval MS    Status update period (default 1000)
    \\  --count N        Stop after N updates; 0 means run forever (default 0)
    \\  --full-every N   Full de-ghosting refresh every N updates (default 30)
    \\  --controller C   Force ssd1675 or ssd1683 instead of probing the EEPROM
    \\  --colour C       Force black, red or yellow (with --controller)
    \\  --cs MODE        hardware (default) or gpio; gpio needs dtoverlay=spi0-0cs
    \\  --waveform W     fast (default, ghosts) or quality (vendor waveform, banded)
    \\  --scale N        clock digit scale (default 3); smaller updates faster and cleaner
    \\  --png FILE       Also write the finished frame to FILE as a PNG
    \\  --png-scale N    Magnify the exported PNG by N (default 1)
    \\  --fit MODE       contain (default), cover, stretch or none
    \\  --dither MODE    floyd (default), atkinson or none
    \\  --tgate N        gate line width (default 4); lower is faster, may drive weakly
    \\  --dummy N        dummy line periods per frame (default 7)
    \\
;

const Args = struct {
    cmd: []const u8 = "probe",
    arg: []const u8 = "",
    spi: []const u8 = "/dev/spidev0.0",
    i2c: []const u8 = "/dev/i2c-1",
    interval_ms: u64 = 1000,
    count: u64 = 0,
    full_every: u64 = 30,
    controller: ?[]const u8 = null,
    colour: []const u8 = "black",
    cs: []const u8 = "hardware",
    waveform: []const u8 = "fast",
    scale: i32 = 3,
    tgate: ?u8 = null,
    png_out: []const u8 = "",
    fit: []const u8 = "contain",
    dither: []const u8 = "floyd",
    png_scale: u32 = 1,
    dummy: ?u8 = null,
};

fn parseArgs(argv: []const []const u8) !Args {
    var a = Args{};
    if (argv.len > 1) a.cmd = argv[1];

    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        const next = if (i + 1 < argv.len) argv[i + 1] else null;
        if (std.mem.eql(u8, arg, "--spi")) {
            a.spi = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--i2c")) {
            a.i2c = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--interval")) {
            a.interval_ms = try std.fmt.parseInt(u64, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--count")) {
            a.count = try std.fmt.parseInt(u64, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--full-every")) {
            a.full_every = try std.fmt.parseInt(u64, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--tgate")) {
            a.tgate = try std.fmt.parseInt(u8, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--dummy")) {
            a.dummy = try std.fmt.parseInt(u8, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--scale")) {
            a.scale = try std.fmt.parseInt(i32, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--waveform")) {
            a.waveform = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--cs")) {
            a.cs = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--controller")) {
            a.controller = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--colour") or std.mem.eql(u8, arg, "--color")) {
            a.colour = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--png")) {
            a.png_out = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--fit")) {
            a.fit = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--dither")) {
            a.dither = next orelse return error.MissingValue;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--png-scale")) {
            a.png_scale = try std.fmt.parseInt(u32, next orelse return error.MissingValue, 10);
            i += 1;
        } else if (!std.mem.startsWith(u8, arg, "--")) {
            a.arg = arg;
        } else {
            std.debug.print("unknown option: {s}\n", .{arg});
            return error.UnknownOption;
        }
    }
    return a;
}

fn buildOptions(a: Args) !eink.display.Options {
    var opts = eink.display.Options{ .spi_path = a.spi, .i2c_path = a.i2c };
    opts.pins.cs_mode = if (std.mem.eql(u8, a.cs, "gpio")) .gpio else .hardware;
    opts.refresh_mode = if (std.mem.eql(u8, a.waveform, "quality")) .quality else .fast;
    if (a.tgate) |t| opts.tuning.gate_line_width = t;
    if (a.dummy) |d| opts.tuning.dummy_lines = d;
    if (a.controller) |c| {
        const ctrl: eink.eeprom.Controller = if (std.mem.eql(u8, c, "ssd1675"))
            .ssd1675
        else if (std.mem.eql(u8, c, "ssd1683"))
            .ssd1683
        else {
            std.debug.print("unknown controller '{s}' (expected ssd1675 or ssd1683)\n", .{c});
            return error.BadController;
        };
        const accent: eink.display.Accent = if (std.mem.eql(u8, a.colour, "red"))
            .red
        else if (std.mem.eql(u8, a.colour, "yellow"))
            .yellow
        else
            .black_only;
        opts.force = .{ .controller = ctrl, .accent = accent };
    }
    return opts;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    // Zig 0.16 hands the argument vector straight to main, so no allocation
    // is needed to read it.
    var argv_buf: [64][]const u8 = undefined;
    var argc: usize = 0;
    var it = init.minimal.args.iterate();
    while (it.next()) |arg| {
        if (argc >= argv_buf.len) break;
        argv_buf[argc] = arg;
        argc += 1;
    }
    const argv = argv_buf[0..argc];

    const a = parseArgs(argv) catch {
        std.debug.print("{s}", .{usage});
        return;
    };

    if (std.mem.eql(u8, a.cmd, "version")) {
        std.debug.print("zinkywhat {s}\n", .{eink.version});
        return;
    }
    if (std.mem.eql(u8, a.cmd, "bench")) return cmdBench(gpa);
    if (std.mem.eql(u8, a.cmd, "probe")) return cmdProbe(a);
    if (std.mem.eql(u8, a.cmd, "clear")) return cmdClear(gpa, a);
    if (std.mem.eql(u8, a.cmd, "status")) return cmdStatus(gpa, a);
    if (std.mem.eql(u8, a.cmd, "clock")) return cmdClock(gpa, a);
    if (std.mem.eql(u8, a.cmd, "sweep")) return cmdSweep(gpa, a);
    if (std.mem.eql(u8, a.cmd, "image")) return cmdImage(gpa, a);
    if (std.mem.eql(u8, a.cmd, "preview")) return cmdPreview(gpa, a);

    std.debug.print("{s}", .{usage});
}

// ---------------------------------------------------------------- probe

fn exists(path: []const u8) bool {
    const sys = eink.sys;
    const fd = sys.open(path, sys.rdonly) catch return false;
    sys.close(fd);
    return true;
}

fn cmdProbe(a: Args) void {
    std.debug.print("Buses\n", .{});
    const spi_ok = exists(a.spi);
    const i2c_ok = exists(a.i2c);
    std.debug.print("  {s:<18} {s}\n", .{ a.spi, if (spi_ok) "present" else "MISSING" });
    std.debug.print("  {s:<18} {s}\n", .{ a.i2c, if (i2c_ok) "present" else "MISSING" });

    if (!spi_ok) {
        std.debug.print(
            \\
            \\SPI is not enabled. Add 'dtparam=spi=on' to /boot/firmware/config.txt
            \\and reboot, then re-run this command.
            \\
        , .{});
    }
    if (!i2c_ok) {
        std.debug.print(
            \\
            \\I2C is not enabled, so the panel variant cannot be read from the
            \\Inky EEPROM. Add 'dtparam=i2c_arm=on' to /boot/firmware/config.txt
            \\and reboot, or pass --controller/--colour to skip detection.
            \\
        , .{});
    }

    std.debug.print("\nPanel\n", .{});
    var raw: [eink.eeprom.RECORD_LEN]u8 = undefined;
    const info = eink.eeprom.read(a.i2c, &raw) catch null;
    if (info) |i| {
        std.debug.print("  variant        {s} (#{d})\n", .{ i.variantName(), i.display_variant });
        std.debug.print("  resolution     {d}x{d}\n", .{ i.width, i.height });
        std.debug.print("  controller     {s}\n", .{@tagName(i.controller())});
        std.debug.print("  pcb revision   {d}.{d}\n", .{ i.pcb_variant / 10, i.pcb_variant % 10 });
        std.debug.print("  programmed     {s}\n", .{i.write_time});
    } else {
        std.debug.print("  no EEPROM response at 0x50 on {s}\n", .{a.i2c});
    }
}

// ---------------------------------------------------------------- clear

fn cmdClear(gpa: std.mem.Allocator, a: Args) !void {
    const opts = try buildOptions(a);
    var dev = try eink.Display.open(gpa, opts);
    defer dev.deinit();

    dev.fb.fill(.white);
    dev.fb.markAllDirty();
    const r = try dev.refreshFull();
    try dev.sleep();
    std.debug.print("cleared in {d} ms\n", .{r.elapsed_ns / std.time.ns_per_ms});
}

// ---------------------------------------------------------------- status

const Metrics = struct {
    host: []const u8,
    uptime: []const u8,
    cpu: f32,
    mem_frac: f32,
    mem_used: []const u8,
    mem_total: []const u8,
    disk_frac: f32,
    disk_used: []const u8,
    disk_total: []const u8,
    temp: ?f32,
    load: sysinfo.Load,
};

fn bar(fb: *eink.Framebuffer, x: i32, y: i32, w: i32, h: i32, frac: f32) void {
    draw.rect(fb, x, y, w, h, .black);
    const inner = w - 4;
    const filled_f = @as(f32, @floatFromInt(inner)) * std.math.clamp(frac, 0, 1);
    const filled: i32 = @intFromFloat(@round(filled_f));
    fb.fillRect(x + 2, y + 2, filled, h - 4, .black);
    // Clearing the remainder matters: without it the bar could only ever grow.
    fb.fillRect(x + 2 + filled, y + 2, inner - filled, h - 4, .white);
}

const BAR_X = 74;
const BAR_W = 186;
const BAR_H = 22;
const VAL_X = 268;

fn drawRow(
    fb: *eink.Framebuffer,
    y: i32,
    label: []const u8,
    frac: f32,
    detail: []const u8,
) void {
    _ = draw.textOpaque(fb, 8, y + 3, label, .black, .white, &font.bold);
    bar(fb, BAR_X, y, BAR_W, BAR_H, frac);
    // Pad to a fixed width so shrinking text cannot leave stale pixels behind.
    var buf: [24]u8 = undefined;
    const padded = std.fmt.bufPrint(&buf, "{s: <15}", .{detail}) catch detail;
    _ = draw.textOpaque(fb, VAL_X, y + 3, padded, .black, .white, &font.regular);
}

fn renderStatus(fb: *eink.Framebuffer, m: Metrics) void {
    const w: i32 = @intCast(fb.width);

    // Title bar.
    fb.fillRect(0, 0, fb.width, 34, .black);
    _ = draw.textOpaque(fb, 8, 5, m.host, .white, .black, &font.large);
    const up_x = w - draw.textWidth(m.uptime, &font.bold) - 8;
    _ = draw.textOpaque(fb, up_x, 9, m.uptime, .white, .black, &font.bold);

    var buf: [32]u8 = undefined;
    const cpu_pct = std.fmt.bufPrint(&buf, "{d:>3.0}%", .{m.cpu * 100}) catch "?";
    drawRow(fb, 48, "CPU", m.cpu, cpu_pct);

    var mbuf: [32]u8 = undefined;
    const mem_txt = std.fmt.bufPrint(&mbuf, "{s}/{s}", .{ m.mem_used, m.mem_total }) catch "?";
    drawRow(fb, 84, "MEM", m.mem_frac, mem_txt);

    var dbuf: [32]u8 = undefined;
    const disk_txt = std.fmt.bufPrint(&dbuf, "{s}/{s}", .{ m.disk_used, m.disk_total }) catch "?";
    drawRow(fb, 120, "DISK", m.disk_frac, disk_txt);

    draw.hLine(fb, 8, 158, w - 16, .black);

    var tbuf: [40]u8 = undefined;
    const temp_txt = if (m.temp) |t|
        std.fmt.bufPrint(&tbuf, "TEMP  {d:.1} C    ", .{t}) catch "?"
    else
        "TEMP  n/a       ";
    _ = draw.textOpaque(fb, 8, 172, temp_txt, .black, .white, &font.bold);

    var lbuf: [64]u8 = undefined;
    const load_txt = std.fmt.bufPrint(&lbuf, "LOAD  {d:.2} {d:.2} {d:.2}    ", .{
        m.load.one, m.load.five, m.load.fifteen,
    }) catch "?";
    _ = draw.textOpaque(fb, 8, 196, load_txt, .black, .white, &font.bold);
}

fn drawFooter(fb: *eink.Framebuffer, stats: eink.present.Stats) void {
    var buf: [64]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{d} paints  {d:.2} fps  {d}B      ", .{
        stats.painted,
        stats.panelFps(),
        stats.bytes_sent,
    }) catch "";
    _ = draw.textOpaque(fb, 8, @as(i32, @intCast(fb.height)) - 22, txt, .black, .white, &font.regular);
}

fn cmdStatus(gpa: std.mem.Allocator, a: Args) !void {
    const opts = try buildOptions(a);
    var dev = try eink.Display.open(gpa, opts);
    defer dev.deinit();

    std.debug.print("panel: {s} {d}x{d} accent={s}\n", .{
        @tagName(dev.variant.controller),
        dev.variant.width,
        dev.variant.height,
        @tagName(dev.variant.accent),
    });

    var pres = try eink.Presenter.init(gpa, &dev);
    defer pres.deinit();

    var cpu = sysinfo.CpuSampler{};
    _ = cpu.sample(); // prime the delta

    var host_buf: [64]u8 = undefined;
    var up_buf: [32]u8 = undefined;
    var mu_buf: [16]u8 = undefined;
    var mt_buf: [16]u8 = undefined;
    var du_buf: [16]u8 = undefined;
    var dt_buf: [16]u8 = undefined;

    // First frame goes out as a full refresh so the panel starts from a known,
    // ghost-free state.
    renderStatus(&pres.canvas, collect(
        &cpu,
        &host_buf,
        &up_buf,
        &mu_buf,
        &mt_buf,
        &du_buf,
        &dt_buf,
    ));
    pres.prime();
    _ = try dev.refreshFull();

    try pres.start();

    var n: u64 = 0;
    while (a.count == 0 or n < a.count) : (n += 1) {
        eink.sys.sleepNs(a.interval_ms * std.time.ns_per_ms);

        const m = collect(&cpu, &host_buf, &up_buf, &mu_buf, &mt_buf, &du_buf, &dt_buf);
        renderStatus(&pres.canvas, m);
        drawFooter(&pres.canvas, pres.snapshot());

        if (a.full_every > 0 and n > 0 and n % a.full_every == 0) {
            pres.canvas.markAllDirty();
            pres.requestFull();
        }
        try pres.present();

        const s = pres.snapshot();
        std.debug.print(
            "frame {d:>4}  presented={d} painted={d} coalesced={d} empty={d} last={d}ms regions={d}\n",
            .{ n, s.presented, s.painted, s.coalesced, s.empty, s.last_flush_ns / std.time.ns_per_ms, s.regions_total },
        );
    }

    pres.waitIdle();
    pres.stop();
    try dev.sleep();
}

fn collect(
    cpu: *sysinfo.CpuSampler,
    host_buf: []u8,
    up_buf: []u8,
    mu_buf: []u8,
    mt_buf: []u8,
    du_buf: []u8,
    dt_buf: []u8,
) Metrics {
    const mem = sysinfo.memory();
    const used_kb = mem.total_kb -| mem.available_kb;
    const mem_frac: f32 = if (mem.total_kb == 0)
        0
    else
        @as(f32, @floatFromInt(used_kb)) / @as(f32, @floatFromInt(mem.total_kb));

    const d = sysinfo.disk("/");
    const d_used = d.total_bytes -| d.free_bytes;
    const disk_frac: f32 = if (d.total_bytes == 0)
        0
    else
        @as(f32, @floatFromInt(d_used)) / @as(f32, @floatFromInt(d.total_bytes));

    return .{
        .host = sysinfo.hostname(host_buf),
        .uptime = sysinfo.formatUptime(up_buf, sysinfo.uptimeSecs()),
        .cpu = cpu.sample(),
        .mem_frac = mem_frac,
        .mem_used = sysinfo.humanBytes(mu_buf, used_kb * 1024),
        .mem_total = sysinfo.humanBytes(mt_buf, mem.total_kb * 1024),
        .disk_frac = disk_frac,
        .disk_used = sysinfo.humanBytes(du_buf, d_used),
        .disk_total = sysinfo.humanBytes(dt_buf, d.total_bytes),
        .temp = sysinfo.cpuTempC(),
        .load = sysinfo.loadAvg(),
    };
}

// ---------------------------------------------------------------- images

fn parseFit(s: []const u8) image.Fit {
    if (std.mem.eql(u8, s, "cover")) return .cover;
    if (std.mem.eql(u8, s, "stretch")) return .stretch;
    if (std.mem.eql(u8, s, "none")) return .none;
    return .contain;
}

fn parseDither(s: []const u8) image.Dither {
    if (std.mem.eql(u8, s, "atkinson")) return .atkinson;
    if (std.mem.eql(u8, s, "none")) return .none;
    return .floyd_steinberg;
}

fn savePng(gpa: std.mem.Allocator, fb: *const eink.Framebuffer, a: Args) !void {
    if (a.png_out.len == 0) return;
    try image.writePng(gpa, fb, a.png_out, .{ .scale = a.png_scale });
    std.debug.print("wrote {s}\n", .{a.png_out});
}

fn cmdImage(gpa: std.mem.Allocator, a: Args) !void {
    if (a.arg.len == 0) {
        std.debug.print("usage: inky image FILE [--fit MODE] [--dither MODE]\n", .{});
        return;
    }

    const opts = try buildOptions(a);
    var dev = try eink.Display.open(gpa, opts);
    defer dev.deinit();

    var img = try image.load(gpa, a.arg);
    defer img.deinit();

    std.debug.print("{s}: {d}x{d} -> {d}x{d}\n", .{
        a.arg, img.width, img.height, dev.fb.width, dev.fb.height,
    });

    dev.fb.fill(.white);
    try image.draw(gpa, &dev.fb, &img, .{
        .fit = parseFit(a.fit),
        .dither = parseDither(a.dither),
        .use_accent = dev.variant.hasAccent(),
        .accent_rgb = if (dev.variant.accent == .yellow)
            .{ 255, 255, 0 }
        else
            .{ 255, 0, 0 },
    });

    // A photograph changes almost every pixel, so a full refresh is both the
    // honest choice and no slower than a partial one would be.
    dev.fb.markAllDirty();
    const r = try dev.refreshFull();
    std.debug.print("shown in {d} ms\n", .{r.elapsed_ns / std.time.ns_per_ms});

    try savePng(gpa, &dev.fb, a);
    try dev.sleep();
}

/// Renders a screen to a PNG without touching the panel, so documentation and
/// checks work anywhere.
fn cmdPreview(gpa: std.mem.Allocator, a: Args) !void {
    var fb = try eink.Framebuffer.init(gpa, 400, 300);
    defer fb.deinit();
    fb.fill(.white);

    const what = if (a.arg.len == 0) "status" else a.arg;

    if (std.mem.eql(u8, what, "status")) {
        var cpu = sysinfo.CpuSampler{};
        var b: [6][32]u8 = undefined;
        var m = collect(&cpu, &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]);
        m.cpu = 0.37;
        renderStatus(&fb, m);
        drawFooter(&fb, .{ .painted = 12, .bytes_sent = 1488 });
    } else if (std.mem.eql(u8, what, "clock")) {
        var tbuf: [16]u8 = undefined;
        var dbuf: [32]u8 = undefined;
        drawClock(&fb, 400, a.scale, wallclock.localNow(), &tbuf, &dbuf);
    } else if (std.mem.eql(u8, what, "sweep")) {
        const title = "REFRESH RATE";
        _ = draw.textOpaque(
            &fb,
            @divTrunc(400 - draw.textWidth(title, &font.bold), 2),
            92,
            title,
            .black,
            .white,
            &font.bold,
        );
        draw.rect(&fb, 24, 128, 352, 44, .black);
        fb.fillRect(26, 130, 140, 40, .black);
    } else if (std.mem.eql(u8, what, "image")) {
        if (a.png_out.len == 0 or a.fit.len == 0) {}
        std.debug.print("preview image needs a source; use: inky preview image FILE\n", .{});
        return;
    } else {
        std.debug.print("unknown preview: {s} (status, clock, sweep)\n", .{what});
        return;
    }

    const out = if (a.png_out.len == 0) "preview.png" else a.png_out;
    try image.writePng(gpa, &fb, out, .{ .scale = a.png_scale });
    std.debug.print("wrote {s}\n", .{out});
}

// ---------------------------------------------------------------- clock

fn formatClock(buf: []u8, dt: wallclock.DateTime) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}:{d:0>2}", .{ dt.hour, dt.minute, dt.second }) catch "??:??:??";
}

fn formatDate(buf: []u8, dt: wallclock.DateTime) []const u8 {
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    const name = if (dt.month >= 1 and dt.month <= 12) months[dt.month - 1] else "???";
    return std.fmt.bufPrint(buf, "{d} {s} {d}", .{ dt.day, name, dt.year }) catch "";
}

fn drawClock(
    fb: *eink.Framebuffer,
    w: i32,
    scale: i32,
    dt: wallclock.DateTime,
    tbuf: []u8,
    dbuf: []u8,
) void {
    const time_txt = formatClock(tbuf, dt);
    const tx = @divTrunc(w - draw.scaledWidth(time_txt, &font.large, scale), 2);
    _ = draw.textScaled(fb, tx, 96, time_txt, .black, .white, &font.large, scale);

    const date_txt = formatDate(dbuf, dt);
    var padded: [40]u8 = undefined;
    const dp = std.fmt.bufPrint(&padded, "{s: ^24}", .{date_txt}) catch date_txt;
    const dx = @divTrunc(w - draw.textWidth(dp, &font.bold), 2);
    _ = draw.textOpaque(fb, dx, 190, dp, .black, .white, &font.bold);
}

fn cmdClock(gpa: std.mem.Allocator, a: Args) !void {
    const opts = try buildOptions(a);
    var dev = try eink.Display.open(gpa, opts);
    defer dev.deinit();

    var pres = try eink.Presenter.init(gpa, &dev);
    defer pres.deinit();

    const w: i32 = @intCast(dev.fb.width);
    const scale: i32 = a.scale;

    var tbuf: [16]u8 = undefined;
    var dbuf: [32]u8 = undefined;

    var dt = wallclock.localNow();
    drawClock(&pres.canvas, w, scale, dt, &tbuf, &dbuf);
    pres.prime();
    _ = try dev.refreshFull();
    try pres.start();

    var last_second = dt.second;
    var n: u64 = 0;
    while (a.count == 0 or n < a.count) {
        // Poll rather than sleeping a flat second, so the display flips on the
        // tick instead of drifting away from it.
        eink.sys.sleepNs(50 * std.time.ns_per_ms);
        dt = wallclock.localNow();
        if (dt.second == last_second) continue;
        last_second = dt.second;
        n += 1;

        drawClock(&pres.canvas, w, scale, dt, &tbuf, &dbuf);

        if (a.full_every > 0 and n % a.full_every == 0) {
            pres.canvas.markAllDirty();
            pres.requestFull();
        }
        try pres.present();

        const st = pres.snapshot();
        var pbuf: [16]u8 = undefined;
        std.debug.print("{s}  painted={d} coalesced={d} last={d}ms\n", .{
            formatClock(&pbuf, dt), st.painted, st.coalesced, st.last_flush_ns / std.time.ns_per_ms,
        });
    }

    pres.waitIdle();
    pres.stop();
    try dev.sleep();
}

// ---------------------------------------------------------------- sweep

fn cmdSweep(gpa: std.mem.Allocator, a: Args) !void {
    const opts = try buildOptions(a);
    var dev = try eink.Display.open(gpa, opts);
    defer dev.deinit();

    const w: i32 = @intCast(dev.fb.width);
    const bar_x: i32 = 24;
    const bar_y: i32 = 128;
    const bar_w: i32 = w - 48;
    const bar_h: i32 = 44;

    const track_x = bar_x + 2;
    const track_y = bar_y + 2;
    const track_w = bar_w - 4;
    const track_h = bar_h - 4;
    const block_w: i32 = 56;

    dev.fb.fill(.white);
    const title = "REFRESH RATE";
    _ = draw.textOpaque(
        &dev.fb,
        @divTrunc(w - draw.textWidth(title, &font.bold), 2),
        92,
        title,
        .black,
        .white,
        &font.bold,
    );
    draw.rect(&dev.fb, bar_x, bar_y, bar_w, bar_h, .black);
    dev.fb.markAllDirty();
    _ = try dev.refreshFull();

    var frames: u64 = 0;
    var pos: i32 = 0;
    var dir: i32 = 1;
    const step: i32 = 16;
    const t0 = eink.sys.monotonicNs();

    while (a.count == 0 or frames < a.count) {
        // Clearing the whole track costs nothing: repainting a pixel the colour
        // it already is does not mark it changed, so only the block's leading
        // and trailing edges are actually sent.
        dev.fb.fillRect(track_x, track_y, track_w, track_h, .white);
        dev.fb.fillRect(track_x + pos, track_y, block_w, track_h, .black);

        const r = try dev.flush();
        frames += 1;

        const elapsed = eink.sys.monotonicNs() - t0;
        const fps = @as(f64, @floatFromInt(frames)) /
            (@as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(std.time.ns_per_s)));
        std.debug.print("frame {d:>4}  {d}ms  {d} regions  {d}B  {d:.2} fps\n", .{
            frames, r.elapsed_ns / std.time.ns_per_ms, r.regions, r.bytes, fps,
        });

        pos += dir * step;
        if (pos + block_w >= track_w) {
            pos = track_w - block_w;
            dir = -1;
        } else if (pos <= 0) {
            pos = 0;
            dir = 1;
        }
    }

    try dev.sleep();
}

// ---------------------------------------------------------------- bench

/// Exercises everything up to the SPI write: drawing, dirty tracking and
/// region coalescing. Runs without a panel attached.
fn cmdBench(gpa: std.mem.Allocator) !void {
    var fb = try eink.Framebuffer.init(gpa, 400, 300);
    defer fb.deinit();
    var rects: std.ArrayList(eink.Rect) = .empty;
    defer rects.deinit(gpa);

    var cpu = sysinfo.CpuSampler{};
    var host_buf: [64]u8 = undefined;
    var up_buf: [32]u8 = undefined;
    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    var b3: [16]u8 = undefined;
    var b4: [16]u8 = undefined;

    const frames = 600;
    const t0 = eink.sys.monotonicNs();
    var total_bytes: usize = 0;
    var total_regions: usize = 0;

    var i: usize = 0;
    while (i < frames) : (i += 1) {
        var m = collect(&cpu, &host_buf, &up_buf, &b1, &b2, &b3, &b4);
        // Sweep the bars so every frame genuinely changes something.
        m.cpu = @as(f32, @floatFromInt(i % 100)) / 100.0;
        renderStatus(&fb, m);

        rects.clearRetainingCapacity();
        _ = try fb.collectRegions(gpa, &rects);
        for (rects.items) |r| total_bytes += r.byteCount();
        total_regions += rects.items.len;
        fb.clearDirty();
    }

    const elapsed = eink.sys.monotonicNs() - t0;
    const per_frame = elapsed / frames;
    std.debug.print(
        \\render path benchmark ({d} frames, 400x300)
        \\  total            {d:.1} ms
        \\  per frame        {d:.3} ms  ({d:.0} fps ceiling)
        \\  mean regions     {d:.1}
        \\  mean dirty bytes {d:.0}  (full frame = 15000)
        \\
    , .{
        frames,
        @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_ms,
        @as(f64, @floatFromInt(per_frame)) / std.time.ns_per_ms,
        @as(f64, @floatFromInt(std.time.ns_per_s)) / @as(f64, @floatFromInt(per_frame)),
        @as(f64, @floatFromInt(total_regions)) / frames,
        @as(f64, @floatFromInt(total_bytes)) / frames,
    });
}
