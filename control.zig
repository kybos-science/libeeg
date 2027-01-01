//! Athena p1041 profile. Subscribe to control and both data characteristics
//! before writing. The transport handles BLE flow control, replies and timeouts.
//! Delays are observed pacing hints after each write. Use asynchronous timers.
const std = @import("std");

pub const service_uuid = "0000fe8d-0000-1000-8000-00805f9b34fb";
pub const control_uuid = "273e0001-4c4d-454d-96be-f03bac821358";
pub const data_uuids = [_][]const u8{
    "273e0013-4c4d-454d-96be-f03bac821358",
    "273e0014-4c4d-454d-96be-f03bac821358",
};
pub const stop_index = 255;

pub const Command = struct {
    bytes: []const u8,
    delay_ms: u32,
};

// The prefix counts all bytes after itself, including the line feed.
fn command(comptime token: []const u8, delay_ms: u32) Command {
    const prefix = [_]u8{token.len + 1};
    return .{ .bytes = (prefix ++ token ++ "\n"), .delay_ms = delay_ms };
}

pub const startup = [_]Command{
    command("v6", 200),
    command("s", 200),
    command("h", 200),
    command("p1041", 200),
    command("s", 200),
    command("dc001", 50),
    command("dc001", 100),
    command("L1", 300),
    command("s", 200),
};
pub const stop = command("h", 0);

/// Returns the encoded length (up to 7 bytes), 0 at the end of startup, or
/// -1 for invalid arguments. Both outputs are required and written only when
/// returning a positive length. The stop command is independent of startup.
pub export fn eeg_athena_command(index: u32, dst: ?[*]u8, capacity: usize, delay_ms: ?*u32) c_int {
    const step = switch (index) {
        0...startup.len - 1 => startup[index],
        startup.len => return 0,
        stop_index => stop,
        else => return -1,
    };
    if (dst == null or delay_ms == null or capacity < step.bytes.len) return -1;
    @memcpy(dst.?[0..step.bytes.len], step.bytes);
    delay_ms.?.* = step.delay_ms;
    return @intCast(step.bytes.len);
}

test "p1041 write sequence, pacing and stop" {
    const writes = [_][]const u8{
        "\x03v6\n",    "\x02s\n",     "\x02h\n",  "\x06p1041\n", "\x02s\n",
        "\x06dc001\n", "\x06dc001\n", "\x03L1\n", "\x02s\n",     "\x02h\n",
    };
    const delays = [_]u32{ 200, 200, 200, 200, 200, 50, 100, 300, 200, 0 };
    for (writes, delays, 0..) |expected, delay, i| {
        var buf: [8]u8 = @splat(0xff);
        var ms: u32 = 999;
        const index: u32 = if (i == 9) 255 else @intCast(i);
        const len = eeg_athena_command(index, &buf, expected.len, &ms);
        try std.testing.expectEqual(@as(c_int, @intCast(expected.len)), len);
        try std.testing.expectEqualSlices(u8, expected, buf[0..expected.len]);
        try std.testing.expectEqual(0xff, buf[expected.len]);
        try std.testing.expectEqual(delay, ms);
    }
}

test "end marker and invalid arguments leave outputs untouched" {
    var buf: [7]u8 = @splat(0xab);
    var ms: u32 = 123;
    try std.testing.expectEqual(0, eeg_athena_command(9, &buf, 7, &ms));
    try std.testing.expectEqual(-1, eeg_athena_command(10, &buf, 7, &ms));
    try std.testing.expectEqual(-1, eeg_athena_command(3, &buf, 6, &ms));
    try std.testing.expectEqual(-1, eeg_athena_command(3, null, 7, &ms));
    try std.testing.expectEqual(-1, eeg_athena_command(3, &buf, 7, null));
    try std.testing.expectEqual(123, ms);
    for (buf) |b| try std.testing.expectEqual(0xab, b);
}
