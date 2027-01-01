const events = @import("../../event.zig");
const Driver = @import("../../driver.zig").Driver;
const Message = events.Message;
const Emit = events.Emit;
const Event = events.Event;
pub const control = @import("control.zig");
pub const framing = @import("framing.zig");
pub const driver = Driver{ .nominal_hz = 256, .decode = decode, .command = control.encode };

// Athena 0x47: three little-endian records, each with acceleration XYZ
// followed by gyro XYZ. Conservative raw motion hint, not a diagnosis.
fn moving(payload: []const u8) bool {
    const std = @import("std");
    for (0..3) |frame| {
        for (3..6) |axis| {
            const offset = frame * 12 + axis * 2;
            if (@abs(std.mem.readInt(i16, payload[offset..][0..2], .little)) >= 4096) return true;
        }
    }
    return false;
}

fn rejection(msg: *const Message, it: *const framing.Iterator, err: framing.Error) Event {
    var event = Event{
        .message = msg,
        .kind = .rejected,
        .packet_offset = it.start,
        .offset = it.rejected_offset,
        .length = it.rejected.len,
        .reason = switch (err) {
            error.InvalidPacketLength => .invalid_packet_length,
            error.TruncatedPacket => .truncated_packet,
            error.TruncatedHeader => .truncated_header,
            error.TruncatedPayload => .truncated_payload,
            error.UnknownTag => .unknown_tag,
        },
    };
    // Without a valid length the remaining bytes may belong to a different packet.
    if (err == error.InvalidPacketLength) return event;
    const packet = it.bytes[it.start..it.end];
    if (packet.len >= 2) {
        event.sequence = packet[1];
        event.flags |= events.has_sequence;
    }
    const tag_offset = if (err == error.TruncatedPacket) it.start + 9 else it.rejected_offset;
    if (tag_offset < it.end) {
        event.tag = it.bytes[tag_offset];
        event.flags |= events.has_tag;
    }
    return event;
}

fn decode(input: ?*const Message, callback: ?Emit, ctx: ?*anyopaque) callconv(.c) c_int {
    const msg = input orelse return 3;
    const emit = callback orelse return 3;
    if (msg.len == 0) return 1;
    const bytes = msg.bytes orelse return 3;
    var it = framing.Iterator.init(bytes[0..msg.len]);
    var result: c_int = 0;
    while (true) {
        const block = (it.next() catch |err| {
            result = 1;
            emit(ctx, &rejection(msg, &it, err));
            continue;
        }) orelse break;
        var event = Event{
            .message = msg,
            .offset = block.offset,
            .length = 5 + block.payload.len,
            .kind = .auxiliary,
            .packet_offset = block.packet_offset,
            .flags = events.has_sequence | events.has_tag,
            .sequence = block.counter,
            .tag = block.tag,
        };
        if (block.tag == 0x47 and moving(block.payload)) event.flags |= events.motion;
        var counts: [16]i32 = undefined;
        // Framing has checked the exact EEG payload length.
        if (block.eeg() catch unreachable) |samples| {
            const raw: [16]u16 = switch (samples) {
                .eeg4 => |v| @bitCast(v),
                .eeg8 => |v| @bitCast(v),
            };
            for (raw, 0..) |v, i| counts[i] = v;
            event.kind = .samples;
            event.channels = switch (samples) {
                .eeg4 => 4,
                .eeg8 => 8,
            };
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
