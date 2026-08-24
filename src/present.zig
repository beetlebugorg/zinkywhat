//! Decouples draw rate from panel rate.
//!
//! The application draws into `canvas` as fast as it likes and calls
//! `present()`, which never blocks on the panel. A worker thread pushes the
//! latest accumulated state to the glass whenever the previous update
//! finishes. Frames produced while the panel is busy coalesce, so drawing at
//! 60 fps on a display that can sustain ~3 fps is well-defined rather than
//! merely slow: you always see the newest frame, never a backlog of stale ones.

const std = @import("std");
const fbuf = @import("framebuffer.zig");
const display = @import("display.zig");
const sys = @import("linux/sys.zig");

const Framebuffer = fbuf.Framebuffer;
const Display = display.Display;

pub const Stats = struct {
    /// Frames handed to `present()`.
    presented: u64 = 0,
    /// Frames that reached the panel. Always <= presented.
    painted: u64 = 0,
    /// Frames absorbed into a later update because the panel was busy.
    coalesced: u64 = 0,
    /// Frames that changed nothing and were dropped before touching the panel.
    empty: u64 = 0,
    last_flush_ns: u64 = 0,
    total_flush_ns: u64 = 0,
    bytes_sent: u64 = 0,
    regions_total: u64 = 0,

    pub fn meanFlushNs(self: Stats) u64 {
        if (self.painted == 0) return 0;
        return self.total_flush_ns / self.painted;
    }

    /// Sustained panel refresh rate, as opposed to the draw rate.
    pub fn panelFps(self: Stats) f64 {
        const mean = self.meanFlushNs();
        if (mean == 0) return 0;
        return @as(f64, @floatFromInt(std.time.ns_per_s)) / @as(f64, @floatFromInt(mean));
    }
};

pub const Presenter = struct {
    allocator: std.mem.Allocator,
    dev: *Display,
    /// The buffer the application draws into. Owned by the calling thread.
    canvas: Framebuffer,
    /// Accumulates presented frames until the worker picks them up.
    staging: Framebuffer,

    mutex: sys.Mutex = .{},
    thread: ?std.Thread = null,
    running: bool = false,
    pending: bool = false,
    /// Set when the worker hits an error; the next `present()` reports it.
    worker_error: ?anyerror = null,
    /// Asks the worker to run a full vendor-waveform refresh next time round,
    /// which is how accumulated ghosting gets cleared.
    want_full: bool = false,

    stats: Stats = .{},

    pub fn init(allocator: std.mem.Allocator, dev: *Display) !Presenter {
        var canvas = try Framebuffer.init(allocator, dev.fb.width, dev.fb.height);
        errdefer canvas.deinit();
        var staging = try Framebuffer.init(allocator, dev.fb.width, dev.fb.height);
        errdefer staging.deinit();

        // Both start clean: the first real frame decides what gets painted.
        canvas.clearDirty();
        staging.clearDirty();

        return .{
            .allocator = allocator,
            .dev = dev,
            .canvas = canvas,
            .staging = staging,
        };
    }

    pub fn deinit(self: *Presenter) void {
        self.stop();
        self.canvas.deinit();
        self.staging.deinit();
    }

    pub fn start(self: *Presenter) !void {
        if (self.thread != null) return;
        self.running = true;
        self.thread = try std.Thread.spawn(.{}, worker, .{self});
    }

    pub fn stop(self: *Presenter) void {
        if (self.thread) |t| {
            self.mutex.lock();
            self.running = false;
            self.mutex.unlock();
            t.join();
            self.thread = null;
        }
    }

    /// Publishes the current canvas. Returns without waiting for the panel.
    pub fn present(self: *Presenter) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.worker_error) |e| {
            self.worker_error = null;
            return e;
        }

        const changed = self.canvas.copyDirtyInto(&self.staging);
        self.stats.presented += 1;

        if (changed == 0) {
            self.stats.empty += 1;
            return;
        }
        if (self.pending) self.stats.coalesced += 1;

        self.pending = true;
    }

    /// Copies the current canvas straight through to the display buffer
    /// without painting, so an explicit `refreshFull()` by the caller leaves
    /// all three buffers agreeing on what is on the glass.
    pub fn prime(self: *Presenter) void {
        _ = self.canvas.copyDirtyInto(&self.staging);
        _ = self.staging.copyDirtyInto(&self.dev.fb);
    }

    /// Schedules a full refresh. Cheap to call; the worker picks it up.
    pub fn requestFull(self: *Presenter) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.want_full = true;
        self.pending = true;
    }

    /// Blocks until the panel has caught up with everything presented so far.
    pub fn waitIdle(self: *Presenter) void {
        while (true) {
            self.mutex.lock();
            const busy = self.pending;
            self.mutex.unlock();
            if (!busy) return;
            sys.sleepNs(2 * std.time.ns_per_ms);
        }
    }

    fn worker(self: *Presenter) void {
        while (true) {
            self.mutex.lock();
            if (!self.running) {
                self.mutex.unlock();
                return;
            }
            if (!self.pending) {
                self.mutex.unlock();
                // A 1 ms idle poll is invisible beside a waveform measured in
                // hundreds of milliseconds, and avoids needing a condvar.
                sys.sleepNs(1 * std.time.ns_per_ms);
                continue;
            }
            // Take ownership of the accumulated frame while holding the lock,
            // so the panel write itself runs unlocked and `present()` stays
            // non-blocking for the whole duration of the update.
            _ = self.staging.copyDirtyInto(&self.dev.fb);
            const full = self.want_full;
            self.want_full = false;
            self.mutex.unlock();

            const result = (if (full) self.dev.refreshFull() else self.dev.flush()) catch |e| {
                self.mutex.lock();
                self.worker_error = e;
                self.pending = false;
                self.mutex.unlock();
                continue;
            };

            self.mutex.lock();
            if (result.painted) {
                self.stats.painted += 1;
                self.stats.last_flush_ns = result.elapsed_ns;
                self.stats.total_flush_ns += result.elapsed_ns;
                self.stats.bytes_sent += result.bytes;
                self.stats.regions_total += result.regions;
            }
            self.pending = false;
            self.mutex.unlock();
        }
    }

    pub fn snapshot(self: *Presenter) Stats {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.stats;
    }
};
