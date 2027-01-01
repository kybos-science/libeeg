const events = @import("event.zig");
const Message = events.Message;
const Emit = events.Emit;
pub const current_abi = 2;
pub const Driver = extern struct {
    abi_version: u32 = current_abi,
    nominal_hz: u32,
    decode: *const fn (?*const Message, ?Emit, ?*anyopaque) callconv(.c) c_int,
    command: ?*const fn (u32, ?[*]u8, usize, ?*u32) callconv(.c) c_int,
};
