//! Streaming analysis. One instance per channel and acquisition source.
const std = @import("std");
const Quality = @import("quality.zig").Quality;
const Baseline = @import("calibration.zig").Baseline;
const Spectrum = @import("spectrum.zig").Spectrum;
const events = @import("event.zig");
const driver_api = @import("driver.zig");

pub const Config = extern struct {
    rate: u32 = 256,
    slot: u32 = 0,
    window: u32 = 256,
    baseline_windows: u32 = 4,
    low: i32 = 0,
    high: i32 = 16383,
    max_step: f64 = 1024,
    min_rms: f64 = 1,
    max_rms: f64 = 1024,
    stale_ns: u64 = 500_000_000,
    counter_modulus: u32 = 256,

    pub fn valid(c: Config) bool {
        for ([_]f64{ c.min_rms, c.max_rms, c.max_step }) |v| {
            if (!std.math.isFinite(v) or v < 0) return false;
        }
        return c.rate >= 128 and c.rate <= 1024 and c.window >= 2 and c.window <= 1024 and
            (c.window < c.rate or std.math.isPowerOfTwo(c.window)) and c.baseline_windows != 1 and
            c.high > c.low and c.min_rms < c.max_rms and c.stale_ns > 0 and c.counter_modulus != 1;
    }
};

pub const Status = enum(u32) {
    clean,
    rail,
    step,
    flat,
    excess_power,
    contact,
    malformed,
    counter_gap,
    arrival_gap,
    stale,
    late,
    epoch_change,
    layout_change,
    missing_slot,
    reordered,
    motion,
};
pub const Ref = extern struct {
    epoch: u64 = 0,
    ordinal: u64 = 0,
    offset: usize = 0,
    index: u32 = 0,
};
pub const Features = extern struct {
    quality: Status = .clean,
    spectral: u32 = 0,
    baseline_count: u32 = 0,
    normalized: u32 = 0,
    first: Ref = .{},
    last: Ref = .{},
    values: [6]f64 = @splat(0),
    mean: [6]f64 = @splat(0),
    deviation: [6]f64 = @splat(0),
    z: [6]f64 = @splat(0),
    recent_count: u32 = 0,
    recent_mean: [6]f64 = @splat(0),
    recent_deviation: [6]f64 = @splat(0),
};
pub const Emit = *const fn (?*anyopaque, *const Features) callconv(.c) void;

pub const Analyzer = struct {
    config: Config,
    quality: Quality = .{},
    baseline: Baseline = .{},
    recent: @import("calibration.zig").Recent = .{},
    fft: ?Spectrum,
    samples: [1024]f64 = undefined,
    accepted: u64 = 0,
    first: Ref = .{},
    epoch: ?u64 = null,
    ordinal: ?u64 = null,
    last_ns: ?u64 = null,
    sequence: ?u32 = null,
    channels: ?u32 = null,

    pub fn init(c: Config) ?Analyzer {
        if (!c.valid()) return null;
        return .{ .config = c, .fft = if (c.window >= c.rate) Spectrum.init(c.window, c.rate) else null };
    }

    pub fn reset(self: *Analyzer, clear_baseline: bool) void {
        self.quality = .{};
        self.recent.count = 0;
        self.recent.next = 0;
        self.last_ns = null;
        self.sequence = null;
        if (clear_baseline) {
            self.baseline = .{};
            self.channels = null;
        }
    }

    fn fail(self: *Analyzer, status: Status, ref: Ref) Features {
        const first = if (self.quality.n == 0) ref else self.first;
        self.reset(status == .epoch_change or status == .layout_change or status == .missing_slot);
        return .{ .quality = status, .first = first, .last = ref, .baseline_count = self.baseline.n };
    }

    pub fn push(self: *Analyzer, count: i32, contact_ok: bool, ref: Ref) ?Features {
        if (!contact_ok) return self.fail(.contact, ref);
        const c = self.config;
        if (self.quality.n == 0) self.first = ref;
        switch (self.quality.push(count, c.low, c.high, c.max_step)) {
            1 => return self.fail(.rail, ref),
            2 => return self.fail(.step, ref),
            else => {},
        }
        self.accepted +|= 1;
        self.samples[self.quality.n - 1] = @floatFromInt(count);
        if (self.quality.n != c.window) return null;
        const rms = self.quality.rms();
        if (rms < c.min_rms) return self.fail(.flat, ref);
        if (rms > c.max_rms) return self.fail(.excess_power, ref);
        self.quality.nextWindow();
        var out = Features{ .first = self.first, .last = ref };
        out.values[0] = rms;
        if (self.fft) |*fft| {
            out.spectral = 1;
            out.values[1..6].* = fft.powers(self.samples[0..c.window]);
        }
        if (self.baseline.n < c.baseline_windows) {
            self.baseline.add(out.values);
        } else if (c.baseline_windows > 0) {
            out.normalized = 1;
            out.z = self.baseline.normalize(out.values);
        }
        const recent = self.recent.update(out.values);
        out.recent_count = recent.n;
        out.recent_mean = recent.mean;
        out.recent_deviation = recent.deviation();
        out.baseline_count = self.baseline.n;
        out.mean = self.baseline.mean;
        out.deviation = self.baseline.deviation();
        return out;
    }

    pub fn tick(self: *Analyzer, now: u64) bool {
        const last = self.last_ns orelse return false;
        if (now -| last < self.config.stale_ns) return false;
        self.reset(false);
        return true;
    }

    /// Validate every packet before allowing a single sample to update the baseline.
    pub fn feed(self: *Analyzer, driver: *const driver_api.Driver, msg: *const events.Message, now: u64, contact_ok: bool, emit: Emit, ctx: ?*anyopaque) void {
        const ref = Ref{ .epoch = msg.epoch, .ordinal = msg.ordinal };
        if (self.epoch) |epoch| {
            if (msg.epoch < epoch) return emit(ctx, &self.fail(.reordered, ref));
            if (msg.epoch != epoch) {
                emit(ctx, &self.fail(.epoch_change, ref));
            } else if (self.ordinal) |ordinal| {
                if (msg.ordinal <= ordinal) return emit(ctx, &self.fail(.reordered, ref));
                if (msg.ordinal - ordinal != 1) emit(ctx, &self.fail(.arrival_gap, ref));
            }
        }
        self.epoch = msg.epoch;
        self.ordinal = msg.ordinal;
        if (!contact_ok) return emit(ctx, &self.fail(.contact, ref));
        if (msg.arrival_ns > now or now - msg.arrival_ns >= self.config.stale_ns)
            return emit(ctx, &self.fail(.late, ref));
        if (self.last_ns) |last| {
            if (msg.arrival_ns < last) return emit(ctx, &self.fail(.reordered, ref));
            if (msg.arrival_ns - last >= self.config.stale_ns) emit(ctx, &self.fail(.stale, ref));
        }
        var batch = Batch{ .a = self, .msg = msg, .emit = emit, .ctx = ctx, .sequence = self.sequence, .channels = self.channels };
        if (driver.decode(msg, Batch.check, &batch) != 0 or batch.status == .malformed or batch.packet == null)
            return emit(ctx, &self.fail(.malformed, ref));
        if (batch.status != .clean) {
            emit(ctx, &self.fail(batch.status, ref));
            return;
        }
        self.sequence = batch.sequence;
        self.channels = batch.channels;
        if (driver.decode(msg, Batch.consume, &batch) != 0) emit(ctx, &self.fail(.malformed, ref));
    }
};

const Batch = struct {
    a: *Analyzer,
    msg: *const events.Message,
    emit: Emit,
    ctx: ?*anyopaque,
    sequence: ?u32,
    channels: ?u32,
    packet: ?usize = null,
    status: Status = .clean,

    fn check(ptr: ?*anyopaque, event: *const events.Event) callconv(.c) void {
        const b: *Batch = @ptrCast(@alignCast(ptr.?));
        if (b.status != .clean) return;
        if (event.kind == .rejected) {
            b.status = .malformed;
            return;
        }
        const modulus = b.a.config.counter_modulus;
        if (b.packet != event.packet_offset) {
            b.packet = event.packet_offset;
            if (modulus != 0) {
                if (event.flags & events.has_sequence == 0 or event.sequence >= modulus or
                    (b.sequence != null and event.sequence != (b.sequence.? + 1) % modulus))
                    b.status = .counter_gap;
                b.sequence = event.sequence;
            }
        }
        if (event.flags & events.motion != 0) b.status = .motion;
        if (event.kind != .samples) return;
        if (b.channels != null and b.channels.? != event.channels) {
            b.status = .layout_change;
        } else if (event.channels <= b.a.config.slot) {
            b.status = .missing_slot;
        } else {
            b.channels = event.channels;
        }
    }

    fn consume(ptr: ?*anyopaque, event: *const events.Event) callconv(.c) void {
        const b: *Batch = @ptrCast(@alignCast(ptr.?));
        if (b.status != .clean or event.kind != .samples) return;
        const a = b.a;
        for (0..event.frames) |i| {
            const count = event.counts.?[i * event.channels + a.config.slot];
            const ref = Ref{ .epoch = b.msg.epoch, .ordinal = b.msg.ordinal, .offset = event.offset, .index = @intCast(i) };
            a.last_ns = b.msg.arrival_ns;
            if (a.push(count, true, ref)) |features| {
                b.emit(b.ctx, &features);
                b.status = features.quality;
                if (b.status != .clean) return;
            }
        }
    }
};

test {
    _ = @import("quality.zig");
    _ = @import("calibration.zig");
    _ = @import("spectrum.zig");
}
