const std = @import("std");
const eeg = @import("root.zig");
const unpack = eeg.packing.unpack;

export fn eeg_athena() *const eeg.Driver {
    return &eeg.athena.driver;
}
export fn eeg_athena_command(index: u32, dst: ?[*]u8, capacity: usize, delay_ms: ?*u32) c_int {
    return eeg.athena.control.encode(index, dst, capacity, delay_ms);
}

export fn eeg_unpack_u14le(src: ?[*]const u8, len: usize, dst: ?[*]u16, capacity: usize) c_int {
    if (len == 0) return 0;
    if (src == null or dst == null) return 3;
    unpack(src.?[0..len], dst.?[0..capacity]) catch |err| return switch (err) {
        error.Length => 1,
        error.Capacity => 2,
    };
    return 0;
}

test "C boundaries and atomic rejection" {
    const src: [14]u8 = @splat(255);
    var out: [9]u16 = @splat(77);
    try std.testing.expectEqual(0, eeg_unpack_u14le(null, 0, null, 0));
    try std.testing.expectEqual(3, eeg_unpack_u14le(null, 14, &out, 8));
    try std.testing.expectEqual(3, eeg_unpack_u14le(&src, 14, null, 8));
    try std.testing.expectEqual(1, eeg_unpack_u14le(&src, 13, &out, 8));
    try std.testing.expectEqual(2, eeg_unpack_u14le(&src, 14, &out, 7));
    for (out) |value| try std.testing.expectEqual(77, value);
    try std.testing.expectEqual(0, eeg_unpack_u14le(&src, 14, &out, 9));
    for (out[0..8]) |value| try std.testing.expectEqual(16383, value);
    try std.testing.expectEqual(77, out[8]);
}

test {
    _ = eeg;
}

comptime {
    _ = @import("analysis_c.zig");
}
