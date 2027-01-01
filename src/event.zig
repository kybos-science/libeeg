pub const Kind = enum(u32) { samples = 1, auxiliary, rejected };
pub const Reason = enum(u32) {
    none,
    invalid_packet_length,
    truncated_packet,
    truncated_header,
    truncated_payload,
    unknown_tag,
};
pub const has_sequence: u32 = 1;
pub const has_tag: u32 = 2;
pub const motion: u32 = 4;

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
    kind: Kind,
    sequence: u32 = 0,
    tag: u32 = 0,
    channels: u32 = 0,
    frames: u32 = 0,
    packet_offset: usize,
    reason: Reason = .none,
    flags: u32 = 0,
};
pub const Emit = *const fn (?*anyopaque, *const Event) callconv(.c) void;
