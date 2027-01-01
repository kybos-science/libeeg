//! Per-person reference statistics. Feed only accepted, non-overlapping feature
//! windows, in the same feature order and units used for later observations.
const std = @import("std");

const Values = [6]f64;
const zeros: Values = @splat(0);

pub const Baseline = struct {
    n: u32 = 0,
    mean: Values = zeros,
    m2: Values = zeros,

    /// Update all six independent population moments together using Welford's
    /// method. A nonfinite window cannot contribute to any of the features.
    /// The caller stops adding observations when calibration is complete.
    pub fn add(self: *Baseline, values: Values) void {
        if (self.n == std.math.maxInt(u32)) return;
        for (values) |value| {
            if (!std.math.isFinite(value)) return;
        }
        self.n += 1;
        const n: f64 = @floatFromInt(self.n);
        for (values, 0..) |value, i| {
            const delta = value - self.mean[i];
            self.mean[i] += delta / n;
            self.m2[i] += delta * (value - self.mean[i]);
        }
    }

    /// Population standard deviations, in the original units.
    pub fn deviation(self: *const Baseline) Values {
        if (self.n < 2) return zeros;
        const n: f64 = @floatFromInt(self.n);
        var result: Values = undefined;
        for (self.m2, 0..) |sum, i| result[i] = @sqrt(@max(0, sum) / n);
        return result;
    }

    /// A zero score for a constant or uncalibrated feature means no scale
    /// estimate is available. Consult deviation() to distinguish this case.
    pub fn normalize(self: *const Baseline, values: Values) Values {
        var result = zeros;
        for (self.deviation(), 0..) |scale, i| {
            if (scale > 0) result[i] = (values[i] - self.mean[i]) / scale;
        }
        return result;
    }
};

test "empty, single and constant baselines have no usable scale" {
    var b: Baseline = .{};
    try std.testing.expectEqual(zeros, b.deviation());
    try std.testing.expectEqual(zeros, b.normalize(@splat(4)));
    b.add(@splat(5));
    try std.testing.expectEqual(zeros, b.normalize(@splat(-10)));
    b.add(@splat(5));
    try std.testing.expectEqual(zeros, b.deviation());
    try std.testing.expectEqual(zeros, b.normalize(@splat(99)));
}

test "population z scores use each feature's own scale and do not update the baseline" {
    var b: Baseline = .{};
    b.add(.{ 1, 10, 4, 20, 7, 1e12 - 1 });
    b.add(.{ 3, 4, 4, 10, 9, 1e12 + 1 });
    try std.testing.expectEqual(Values{ 2, 7, 4, 15, 8, 1e12 }, b.mean);
    try std.testing.expectEqual(Values{ 1, 3, 0, 5, 1, 1 }, b.deviation());
    const reference = b;
    try std.testing.expectEqual(Values{ 2, -1, 0, 0.5, 0, -3 }, b.normalize(.{ 4, 4, 100, 17.5, 8, 1e12 - 3 }));
    try std.testing.expectEqualDeep(reference, b);
}

test "reject the entire nonfinite window before updating any moment" {
    var b: Baseline = .{};
    b.add(@splat(1));
    const reference = b;
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |bad| {
        b.add(.{ 2, 3, 4, 5, 6, bad });
        try std.testing.expectEqualDeep(reference, b);
    }
}

/// Bounded recent statistics independent of the frozen personal reference.
/// Rebuilding from eight windows avoids accumulating subtraction error.
pub const Recent = struct {
    history: [8]Values = undefined,
    count: usize = 0,
    next: usize = 0,

    pub fn update(self: *Recent, values: Values) Baseline {
        self.history[self.next] = values;
        self.next = (self.next + 1) % self.history.len;
        self.count = @min(self.history.len, self.count + 1);
        var stats: Baseline = .{};
        for (self.history[0..self.count]) |window| stats.add(window);
        return stats;
    }
};

test "recent statistics evict the oldest feature window" {
    var recent: Recent = .{};
    var stats: Baseline = .{};
    for (1..11) |n| stats = recent.update(@splat(@floatFromInt(n)));
    try std.testing.expectEqual(8, stats.n);
    try std.testing.expectEqual(6.5, stats.mean[2]);
    try std.testing.expectApproxEqAbs(@sqrt(@as(f64, 5.25)), stats.deviation()[4], 1e-12);
}
