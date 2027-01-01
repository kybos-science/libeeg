const std = @import("std");
const eeg = @import("eeg");

fn receive(ctx: ?*anyopaque, event: *const eeg.Event) callconv(.c) void {
    const frames: *u32 = @ptrCast(@alignCast(ctx.?));
    if (event.kind == .samples) frames.* += event.frames;
}

test "published module feeds a consumer without the C library" {
    const driver: eeg.Driver = eeg.athena.driver;
    try std.testing.expectEqual(eeg.abi_version, driver.abi_version);
    var bytes: [42]u8 = @splat(0);
    bytes[0] = bytes.len;
    bytes[9] = 0x12;
    const message = eeg.Message{ .epoch = 1, .ordinal = 0, .arrival_ns = 0, .source = 19, .bytes = &bytes, .len = bytes.len };
    var frames: u32 = 0;
    try std.testing.expectEqual(0, driver.decode(&message, receive, &frames));
    try std.testing.expectEqual(2, frames);
}

test "public analysis accepts raw samples from another source" {
    var a = eeg.analysis.Analyzer.init(.{ .window = 2, .baseline_windows = 0, .low = -32768, .high = 32767 }) orelse unreachable;
    try std.testing.expect(a.push(-12, true, .{ .ordinal = 1 }) == null);
    const f = a.push(12, true, .{ .ordinal = 2 }).?;
    try std.testing.expectEqual(.clean, f.quality);
    try std.testing.expectEqual(12, f.values[0]);
    try std.testing.expectEqual(0, f.spectral);
}
