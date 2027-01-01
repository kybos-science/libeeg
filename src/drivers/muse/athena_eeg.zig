//! Experimental Muse S Athena EEG subpacket decoder. Input is exactly
//! one payload following its tag and four metadata bytes. No transport,
//! clock inference, centering or voltage conversion occurs here.

const std = @import("std");

pub const Block = union(enum) {
    eeg4: [4][4]u16,
    eeg8: [2][8]u16,
};

pub fn decode(tag: u8, payload: []const u8) error{ UnknownTag, InvalidLength }!Block {
    if (tag != 0x11 and tag != 0x12) return error.UnknownTag;
    if (payload.len != 28) return error.InvalidLength;

    var raw: [16]u16 = undefined;
    @import("../../packing.zig").unpack(payload, &raw) catch unreachable;
    return switch (tag) {
        0x11 => .{ .eeg4 = @bitCast(raw) },
        0x12 => .{ .eeg8 = @bitCast(raw) },
        else => unreachable,
    };
}

test "sample-major frames retain midpoint, rails and auxiliary slots" {
    // Synthetic vector packed independently as a little-endian 224-bit integer.
    const wire = [_]u8{
        0, 64, 0, 240, 255, 1, 128, 255, 127, 85, 165, 170, 2, 16,
        7, 64, 4, 16,  2,   4, 1,   129, 64,  64, 16,  32,  4, 16,
    };
    const expected = [_]u16{
        0, 1,  8191, 8192, 16383, 0x1555, 0x2aaa, 1024,
        7, 17, 33,   65,   129,   257,    513,    1025,
    };
    const four = (try decode(0x11, &wire)).eeg4;
    const eight = (try decode(0x12, &wire)).eeg8;
    for (expected, 0..) |value, i| {
        try std.testing.expectEqual(value, four[i / 4][i % 4]);
        try std.testing.expectEqual(value, eight[i / 8][i % 8]);
    }
}

test "every wire bit contributes to precisely one count" {
    for (0..224) |bit| {
        var wire = std.mem.zeroes([28]u8);
        wire[bit / 8] = @as(u8, 1) << @intCast(bit % 8);
        const four = (try decode(0x11, &wire)).eeg4;
        const eight = (try decode(0x12, &wire)).eeg8;
        for (0..16) |i| {
            const expected: u16 = if (bit / 14 == i) @as(u16, 1) << @intCast(bit % 14) else 0;
            try std.testing.expectEqual(expected, four[i / 4][i % 4]);
            try std.testing.expectEqual(expected, eight[i / 8][i % 8]);
        }
    }
}

test "unknown tags and malformed lengths cannot masquerade as EEG" {
    const bytes = std.mem.zeroes([29]u8);
    try std.testing.expectError(error.UnknownTag, decode(0x47, bytes[0..28]));
    for (0..28) |n| try std.testing.expectError(error.InvalidLength, decode(0x11, bytes[0..n]));
    try std.testing.expectError(error.InvalidLength, decode(0x12, &bytes));
}
