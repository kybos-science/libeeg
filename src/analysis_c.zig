const std = @import("std");
const a = @import("analysis.zig");
const driver = @import("driver.zig");
const Message = @import("event.zig").Message;
const alloc = std.heap.page_allocator;

export fn eeg_analysis_version() u32 {
    return 1;
}
export fn eeg_athena_slot_name(slot: u32) ?[*:0]const u8 {
    // Candidate p1041 labels from the OpenMuse channel table (see NOTICE).
    const names = [_][*:0]const u8{ "TP9", "AF7", "AF8", "TP10", "AUX1", "AUX2", "AUX3", "AUX4" };
    return if (slot < names.len) names[slot] else null;
}
export fn eeg_athena_config(slot: u32) a.Config {
    return .{ .slot = slot };
}
export fn eeg_analyzer_open(config: ?*const a.Config) ?*a.Analyzer {
    const c = config orelse return null;
    if (!c.valid()) return null;
    const state = alloc.create(a.Analyzer) catch return null;
    state.* = a.Analyzer.init(c.*).?;
    return state;
}
export fn eeg_analyzer_close(ptr: ?*a.Analyzer) void {
    if (ptr) |state| alloc.destroy(state);
}
export fn eeg_analyzer_reset(ptr: ?*a.Analyzer, clear: c_int) void {
    if (ptr) |state| state.reset(clear != 0);
}
export fn eeg_analyzer_push(ptr: ?*a.Analyzer, count: i32, contact: c_int, out: ?*a.Features) c_int {
    const state = ptr orelse return -1;
    const result = out orelse return -1;
    result.* = state.push(count, contact != 0, .{ .ordinal = state.accepted }) orelse return 0;
    return 1;
}
export fn eeg_analyzer_feed(ptr: ?*a.Analyzer, d: ?*const driver.Driver, msg: ?*const Message, now: u64, contact: c_int, emit: ?a.Emit, ctx: ?*anyopaque) c_int {
    const state = ptr orelse return -1;
    const device = d orelse return -1;
    if (device.abi_version != driver.current_abi or device.nominal_hz != state.config.rate) return -1;
    state.feed(device, msg orelse return -1, now, contact != 0, emit orelse return -1, ctx);
    return 0;
}
export fn eeg_analyzer_tick(ptr: ?*a.Analyzer, now: u64) c_int {
    const state = ptr orelse return -1;
    return @intFromBool(state.tick(now));
}
export fn eeg_analyzer_samples(ptr: ?*const a.Analyzer) u64 {
    return if (ptr) |state| state.accepted else 0;
}
