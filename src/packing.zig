const std = @import("std");

pub fn unpack(src: []const u8, dst: []u16) error{ Length, Capacity }!void {
    if (src.len % 7 != 0) return error.Length;
    const groups = src.len / 7;
    if (dst.len < groups * 4) return error.Capacity;
    for (0..groups) |group| {
        const bits = std.mem.readInt(u56, src[group * 7 ..][0..7], .little);
        inline for (0..4) |i| {
            dst[4 * group + i] = @intCast((bits >> (14 * i)) & 0x3fff);
        }
    }
}

test "each wire bit maps to precisely one count" {
    for (0..224) |bit| {
        var wire = std.mem.zeroes([28]u8);
        wire[bit / 8] = @as(u8, 1) << @intCast(bit % 8);
        var out: [16]u16 = undefined;
        try unpack(&wire, &out);
        for (out, 0..) |value, i| {
            const expected: u16 = if (bit / 14 == i) @as(u16, 1) << @intCast(bit % 14) else 0;
            try std.testing.expectEqual(expected, value);
        }
    }
}
