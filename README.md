# libeeg

An experimental Zig library for event-driven EEG acquisition. It exposes the same synchronous interface to Zig and C hosts. The first driver targets **Muse S Athena** with preset `p1041`. The library has no runtime dependencies, background threads, heap allocations or polling. The host owns the radio and the buffers.

## Try it

Use Zig 0.17.1. The default build installs a static library and [eeg.h](eeg.h) under `zig-out`.

```sh
zig build test
zig build -Doptimize=ReleaseFast
cc -std=c11 -O2 host.c zig-out/lib/libeeg.a -o host
./host
```

[host.c](host.c) runs a synthetic stream through the C interface. For a live desktop session, build the shared library and use the optional [Bleak host](live.py). Power on the headset, disconnect other clients and give the terminal Bluetooth permission. The first command below builds the library, the second lists nearby candidates and the last opens only the selected identifier.

```sh
zig build -Dshared=true -Doptimize=ReleaseFast
uv run --with bleak live.py
uv run --with bleak live.py --device 'IDENTIFIER' --seconds 10
```

The example reports aggregate counts and saves no recordings. It counts control replies without interpreting firmware-specific response codes. It requires EEG to arrive within eight seconds after setup. It requests a stop on exit when still connected. The example uses one connection per run.

## Implement a host

1. Use the OS Bluetooth stack. Discover service FE8D and verify the characteristics in [control.zig](control.zig). Subscribe to control and both data characteristics before sending commands. Feed the two data streams separately in arrival order.
2. Get the immutable descriptor from `eeg_athena()`. Call its command function with increasing indices starting at zero. Write the returned bytes to control without response, respecting host flow control and the returned pacing delay. Stop setup on zero and fail on negative results. Command 255 stops streaming. Use timers while setting up and notifications while streaming.
3. For each data notification, call `driver->decode(&message, callback, context)`. Supply an incrementing arrival ordinal, a monotonic receive timestamp in nanoseconds, a source ID and a new connection epoch on reconnect. Keep the original bytes alive through the call. Copy anything needed after the callback returns.
4. Each sample event contains `frames * channels` signed 32-bit slots in frame-major order. Athena fills them with unscaled unsigned 14-bit counts. Index with `counts[frame * channels + channel]`. Tag 0x11 has four frames of four values and 0x12 has two frames of eight, including auxiliary slots. Channel names, scaling and referencing belong to a verified profile.
5. Auxiliary events reference the original tagged bytes. Status tag 0x88 consumes the remaining packet tail as opaque data. Rejected spans signal incomplete decoding. Valid earlier events have already been delivered. Resume only at a trusted packet boundary and invalidate any window spanning the error.

The 8-bit packet counter can wrap, repeat or cover several blocks. Preserve repeats. The driver never fabricates samples or reorders packets. Arrival timestamps are host observations. Header fields with uncertain timing semantics remain available in the original message. BLE delivery and exact sampling times cannot be guaranteed.

## Add a driver

Provide an `eeg_driver` descriptor with ABI version 1, nominal rate, a decoder and an optional command producer. Implement the parser against complete transport messages and emit borrowed blocks through `eeg_emit`. Keep connection state, fragmentation and per-source queues in the transport. Use a separate descriptor for each fixed profile. Add synthetic fixtures covering malformed input, packet boundaries and channel order. Consumers can switch descriptors without changing their sample callback.

## Performance and portability

```sh
cc -std=c11 -O3 bench.c zig-out/lib/libeeg.a -o bench
./bench
zig build -Dtarget=aarch64-ios -Dcpu=baseline -Doptimize=ReleaseFast
```

The benchmark checks packed values independently and times a synthetic 256 Hz stream with two EEG blocks per notification. It excludes BLE, dispatch, feature extraction and energy use. To minimize wakeups, process delivered batches directly and avoid per-sample timers. Measure battery drain with the actual host, radio and workload.

CI runs native tests on Linux and builds archives for ARM64 iOS, iOS Simulator, macOS, Android and Linux, plus x86-64 Windows GNU. Cross-compilation checks the library only. Live validation is limited to a single Athena with the macOS host. Other models, firmware variants and native mobile transports remain unverified.

## License and credits

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for protocol references, including OpenMuse. This independent project is unaffiliated with Interaxon. The license covers this code and grants no rights to third-party services, firmware or trademarks.
