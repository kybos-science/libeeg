const std = @import("std");
pub const unpack = @import("unpack.zig").unpack;

export fn eeg_unpack_u14le(src: ?[*]const u8, len: usize, dst: ?[*]u16, capacity: usize) c_int {
    if (len == 0) return 0;
    if (src == null or dst == null) return 3;
    unpack(src.?[0..len], dst.?[0..capacity]) catch |err| return switch (err) {
        error.Length => 1,
        error.Capacity => 2,
    };
    return 0;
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

pub const control = @import("control.zig");
pub const framing = @import("framing.zig");
pub const Message = extern struct {
    epoch: u64,
    ordinal: u64,
    arrival_ns: u64,
    source: u32,
    bytes: ?[*]const u8,
    len: usize,
};
pub const Event = extern struct {
    message: *const Message,
    counts: ?[*]const i32 = null,
    offset: usize,
    length: usize,
    kind: u32,
    sequence: u32 = 0,
    tag: u32 = 0,
    channels: u32 = 0,
    frames: u32 = 0,
};
pub const Emit = *const fn (?*anyopaque, *const Event) callconv(.c) void;
pub const Driver = extern struct {
    abi_version: u32 = 1,
    nominal_hz: u32,
    decode: *const fn (?*const Message, ?Emit, ?*anyopaque) callconv(.c) c_int,
    command: ?*const fn (u32, ?[*]u8, usize, ?*u32) callconv(.c) c_int,
};
const athena = Driver{ .nominal_hz = 256, .decode = decodeAthena, .command = control.eeg_athena_command };
pub export fn eeg_athena() *const Driver {
    return &athena;
}

fn decodeAthena(input: ?*const Message, callback: ?Emit, ctx: ?*anyopaque) callconv(.c) c_int {
    const msg = input orelse return 3;
    const emit = callback orelse return 3;
    if (msg.len == 0) return 1;
    const bytes = msg.bytes orelse return 3;
    var it = framing.Iterator.init(bytes[0..msg.len]);
    var result: c_int = 0;
    while (true) {
        const block = (it.next() catch {
            result = 1;
            emit(ctx, &.{ .message = msg, .offset = it.rejected_offset, .length = it.rejected.len, .kind = 3 });
            continue;
        }) orelse break;
        var event = Event{ .message = msg, .offset = block.offset, .length = 5 + block.payload.len, .kind = 2, .sequence = block.counter, .tag = block.tag };
        var counts: [16]i32 = undefined;
        if (block.eeg() catch {
            event.kind = 3;
            result = 1;
            emit(ctx, &event);
            continue;
        }) |samples| {
            const raw: [16]u16 = switch (samples) {
                .eeg4 => |v| @bitCast(v),
                .eeg8 => |v| @bitCast(v),
            };
            for (raw, 0..) |v, i| counts[i] = v;
            event.kind = 1;
            event.channels = if (block.tag == 0x11) 4 else 8;
            event.frames = 16 / event.channels;
            event.counts = &counts;
        }
        emit(ctx, &event);
    }
    return result;
}
test {
    _ = control;
    _ = framing;
    _ = @import("athena_eeg.zig");
}
