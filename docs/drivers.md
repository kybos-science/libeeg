# Driver contract

A driver describes one fixed acquisition profile. The transport discovers the device, chooses a profile, handles flow control and reassembles messages. Parsers borrow a complete message, emit events synchronously in wire order and keep no connection state. A transport owns one epoch per connection and assigns each message a unique ordinal across sources. Use a new epoch on reconnect or profile change.

## Consuming the library

The [downstream test](../tests/downstream/build.zig) shows a Zig package importing `dep.module("eeg")`. See [consumer.zig](../tests/downstream/consumer.zig) for a minimal callback. Zig consumers need no separate C library.

C consumers link the installed archive and use [eeg.h](../include/eeg.h). ABI 2 appends `packet_offset`, `reason` and `flags` to the event. Rebuild consumers against the new header. Check `driver->abi_version == EEG_ABI_VERSION` before decoding. A v1 library supplies shorter events. Reading the new fields from one is invalid.

## What to preserve

- Input timestamps are monotonic receive times. They cannot establish sampling time on their own.
- Every event references the original message. Count and message pointers are valid only during the callback. Copy data needed after return. A stable sample identifier can combine epoch, ordinal, event offset and frame index.
- Both offsets are absolute within the message. `packet_offset` locates the enclosing packet. `offset` and `length` locate the tagged block or rejected span. For a broken packet boundary the rejected span can include the remaining message.
- Check `EEG_HAS_SEQUENCE` and `EEG_HAS_TAG` before using the corresponding metadata. Zero is a possible value. A malformed length makes the boundary untrustworthy. A truncated packet can still carry a valid counter and tag.
- Each rejected span has a reason. Previously emitted events remain valid. Break continuity for downstream analysis and resume parsing only at a trusted boundary. An empty message returns a length error without a span.
- Multiple blocks may share a counter. Preserve late arrivals, duplicates and counter wrap. Keep any reordering or resampling outside raw acquisition.

## Adding another device

1. Add a directory under `src/drivers/` with the profile's framing, payload conversion and optional control commands. Keep platform Bluetooth APIs out of the parser.
2. Implement [Driver](../src/driver.zig) and emit [events](../src/event.zig). Set the command pointer to null for passive profiles. Supply frame-major raw counts. Document the channel layout, units and any timing assumptions.
3. Expose the profile from [root.zig](../src/root.zig). Add a C accessor in [c_api.zig](../src/c_api.zig) and the public header if needed.
4. Include synthetic fixtures for valid blocks, malformed boundaries, metadata presence and recovery. Exercise them through both a Zig consumer and the C callback. Run `./scripts/test` and `./scripts/bench` at the repository root.
