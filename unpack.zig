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
