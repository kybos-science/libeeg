//! Single-channel signal checks in raw counts. These checks identify unusable
//! data and abrupt excursions. They cannot establish electrode impedance.
const std = @import("std");

pub const Quality = struct {
    n: u32 = 0,
    mean: f64 = 0,
    m2: f64 = 0,
    previous: ?f64 = null,

    /// Return 0 on success, 1 on/outside either rail, or 2 for a step greater
    /// than max_step. Zero disables step detection. Rejection leaves the
    /// accumulator untouched. Discard it with .{} after any discontinuity.
    pub fn push(self: *Quality, count: i32, low: i32, high: i32, max_step: f64) u32 {
        if (count <= low or count >= high) return 1;
        const value: f64 = @floatFromInt(count);
        if (self.previous) |prev| {
            if (max_step > 0 and @abs(value - prev) > max_step) return 2;
        }
        self.previous = value;
        self.n += 1;
        const delta = value - self.mean;
        self.mean += delta / @as(f64, @floatFromInt(self.n));
        self.m2 += delta * (value - self.mean);
        return 0;
    }

    /// Root mean square around the window mean, in counts.
    pub fn rms(self: *const Quality) f64 {
        if (self.n < 2) return 0;
        return @sqrt(@max(0, self.m2) / @as(f64, @floatFromInt(self.n)));
    }

    /// After a complete contiguous window, check the next step against the
    /// last accepted sample while starting the statistics from scratch.
    pub fn nextWindow(self: *Quality) void {
        self.* = .{ .previous = self.previous };
    }
};

test "both rails and out-of-range values are rejected before step detection" {
    var q: Quality = .{};
    try std.testing.expectEqual(0, q.push(8192, 0, 16383, 8));
    const reference = q;
    for ([_]i32{ -1, 0, 16383, 16384 }) |count| {
        try std.testing.expectEqual(1, q.push(count, 0, 16383, 8));
        try std.testing.expectEqualDeep(reference, q);
    }
}

test "centered RMS rejects DC offset and preserves steps across window boundaries" {
    var q: Quality = .{};
    try std.testing.expectEqual(0, q.rms());
    for ([_]i32{ 8190, 8194, 8194, 8190 }) |v| try std.testing.expectEqual(0, q.push(v, 0, 16383, 4));
    try std.testing.expectEqual(2, q.rms());
    q.nextWindow();
    try std.testing.expectEqual(0, q.n);
    try std.testing.expectEqual(0, q.rms());
    try std.testing.expectEqual(2, q.push(8185, 0, 16383, 4));
    try std.testing.expectEqual(2, q.push(8195, 0, 16383, 4));
    try std.testing.expectEqual(0, q.push(8194, 0, 16383, 4));
    try std.testing.expectEqual(0, q.push(8194, 0, 16383, 4));
    try std.testing.expectEqual(0, q.rms());
    q = .{};
    try std.testing.expectEqual(0, q.push(400, 0, 16383, 4));
}

test "step detection widens before subtraction and can be disabled" {
    const low = std.math.minInt(i32);
    const high = std.math.maxInt(i32);
    var q: Quality = .{};
    try std.testing.expectEqual(0, q.push(low + 1, low, high, 1));
    try std.testing.expectEqual(2, q.push(high - 1, low, high, 1));
    try std.testing.expectEqual(0, q.push(high - 1, low, high, 0));
    try std.testing.expectEqual(2147483646.5, q.rms());
}
