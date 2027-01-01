//! Zero-copy Athena notification reader. All slices borrow the original
//! notification. Offsets are byte indices from the start of that notification.
//! Tag sizes are protocol observations from the OpenMuse sensor table:
//! https://github.com/DominiqueMakowski/OpenMuse/blob/a9be252188321e269537eabf609bc207be293f8c/OpenMuse/decode.py
const std = @import("std");
const decoder = @import("athena_eeg.zig");

pub const Block = struct {
    packet_offset: usize,
    packet: []const u8,
    counter: u8,
    offset: usize,
    tag: u8,
    metadata: [4]u8,
    payload: []const u8,

    /// Non-EEG blocks remain available as raw bytes.
    pub fn eeg(self: Block) !?decoder.Block {
        return switch (self.tag) {
            0x11, 0x12 => try decoder.decode(self.tag, self.payload),
            else => null,
        };
    }
};

pub const Error = error{
    InvalidPacketLength,
    TruncatedPacket,
    TruncatedHeader,
    TruncatedPayload,
    UnknownTag,
};

pub const Iterator = struct {
    bytes: []const u8,
    start: usize = 0,
    cursor: usize = 0,
    end: usize = 0,
    rejected: []const u8 = &.{},
    rejected_offset: usize = 0,

    pub fn init(notification: []const u8) Iterator {
        return .{ .bytes = notification };
    }

    fn reject(self: *Iterator, cause: Error) Error {
        self.rejected_offset = self.cursor;
        self.rejected = self.bytes[self.cursor..self.end];
        self.cursor = self.end;
        return cause;
    }

    /// On error inspect rejected and rejected_offset before calling next again.
    /// A block error skips to the packet boundary. Invalid packet lengths end
    /// the notification because there is no trustworthy boundary to resume at.
    pub fn next(self: *Iterator) Error!?Block {
        self.rejected = &.{};
        if (self.cursor == self.end) {
            if (self.cursor == self.bytes.len) return null;
            self.start = self.cursor;
            self.end = self.bytes.len;
            const size = self.bytes[self.start];
            if (size < 14) return self.reject(error.InvalidPacketLength);
            if (size > self.end - self.start) return self.reject(error.TruncatedPacket);
            self.end = self.start + size;
            // Keep the 7 bytes after the counter opaque, including any clock.
            self.cursor += 9;
        }
        const tail = self.bytes[self.cursor..self.end];
        if (tail.len < 5) return self.reject(error.TruncatedHeader);
        const available = tail.len - 5;
        const size: usize = switch (tail[0]) {
            0x11, 0x12 => 28,
            0x34 => 30,
            0x35, 0x36 => 40,
            0x47 => 36,
            0x53 => 24,
            0x98 => 20,
            // Variable-length status. Preserve the entire remaining tail.
            // Do not infer sensor boundaries within this opaque field.
            0x88 => if (available > 0) available else return self.reject(error.TruncatedPayload),
            else => return self.reject(error.UnknownTag),
        };
        if (size > available) return self.reject(error.TruncatedPayload);
        const block: Block = .{
            .packet_offset = self.start,
            .packet = self.bytes[self.start..self.end],
            .counter = self.bytes[self.start + 1],
            .offset = self.cursor,
            .tag = tail[0],
            .metadata = tail[1..5].*,
            .payload = tail[5..][0..size],
        };
        self.cursor += 5 + size;
        return block;
    }
};

const expect = std.testing.expect;
const expectError = std.testing.expectError;
const sample = [_]u8{ 42, 0, 1, 2, 3, 4, 5, 6, 7, 0x12, 0, 0, 0, 8 } ++ (@as([28]u8, @splat(255)));

test "mixed sensors, both EEG layouts, counter wrap and repeat stay in wire order" {
    const packet = [_]u8{ 128, 255, 0, 0, 0, 0, 0, 0, 0 } ++
        [_]u8{ 0x36, 1, 2, 3, 4 } ++ (@as([40]u8, @splat(0x12))) ++
        [_]u8{ 0x47, 0, 0, 0, 0 } ++ (@as([36]u8, @splat(0))) ++
        [_]u8{ 0x11, 1, 2, 3, 9 } ++ (@as([28]u8, @splat(0)));
    const bytes = packet ++ sample ++ sample;
    var it = Iterator.init(&bytes);
    const optics = (try it.next()).?;
    try expect(optics.counter == 255 and optics.offset == 9 and try optics.eeg() == null);
    const motion = (try it.next()).?;
    try expect(motion.offset == 54 and motion.tag == 0x47);
    const four = (try it.next()).?;
    try expect(four.offset == 95 and four.metadata[3] == 9);
    try expect((try four.eeg()).?.eeg4[3][3] == 0);
    for (0..2) |i| {
        const eight = (try it.next()).?;
        try expect(eight.packet_offset == packet.len + i * sample.len);
        try expect(eight.counter == 0 and eight.metadata[3] == 8);
        try expect((try eight.eeg()).?.eeg8[1][7] == 16383);
    }
    try expect(try it.next() == null);
}

test "all invalid declared lengths terminate without scanning for a new packet" {
    var bytes = sample;
    for (0..256) |n| {
        if (n == sample.len) continue;
        bytes[0] = @intCast(n);
        var it = Iterator.init(&bytes);
        if (n < 14 or n > bytes.len) {
            try expectError(if (n < 14) error.InvalidPacketLength else error.TruncatedPacket, it.next());
            try expect(it.rejected.len == bytes.len);
            try expect(try it.next() == null);
        } else {
            try expectError(error.TruncatedPayload, it.next());
            try expect(it.rejected_offset == 9 and it.rejected.len == n - 9);
        }
    }
}

test "a short trailing header cannot borrow bytes from the next packet" {
    var bytes = sample ++ [_]u8{ 0x12, 0, 0, 0 } ++ sample;
    bytes[0] += 4;
    var it = Iterator.init(&bytes);
    _ = try it.next();
    try expectError(error.TruncatedHeader, it.next());
    try expect(it.rejected_offset == 42 and it.rejected.len == 4);
    try expect((try it.next()).?.packet_offset == 46);
}

test "unknown tails are preserved, even if they contain plausible EEG headers" {
    var bytes = sample ++ sample[9..].* ++ sample;
    bytes[0] += 33;
    bytes[9] = 0xee;
    var it = Iterator.init(&bytes);
    try expectError(error.UnknownTag, it.next());
    try std.testing.expectEqualSlices(u8, bytes[9..75], it.rejected);
    try expect((try it.next()).?.packet_offset == 75);
    try expect(try it.next() == null);
}

test "variable status stays within the declared packet" {
    const status = [_]u8{ 215, 8, 0, 0, 0, 0, 0, 0, 0, 0x88, 0, 0, 0, 0 } ++ (@as([201]u8, @splat(0x11)));
    const bytes = status ++ sample;
    var it = Iterator.init(&bytes);
    try expect((try it.next()).?.payload.len == 201);
    try expect((try it.next()).?.packet_offset == 215);
    try expect(try it.next() == null);
}

test "short opaque status tails on Athena firmware" {
    for ([_]usize{ 20, 86 }) |n| {
        var bytes: [142]u8 = @splat(0);
        const len = n + 14;
        bytes[0] = @intCast(len);
        bytes[9] = 0x88;
        @memcpy(bytes[len..][0..sample.len], &sample);
        var it = Iterator.init(bytes[0 .. len + sample.len]);
        try expect((try it.next()).?.payload.len == n);
        try expect((try it.next()).?.tag == 0x12);
        try expect(try it.next() == null);
    }
}
