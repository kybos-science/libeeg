[![libeeg](docs/mark.svg)](https://kybos.science/#libeeg)

# libeeg

libeeg is a high-performance, cross-platform Zig library for EEG acquisition and real-time signal analysis. The first driver targets **Muse S Athena** with preset `p1041`. Embed the decoder using Zig or the C ABI. The decoder uses no heap, worker threads or polling. Analysis allocates its workspace at setup.

**Performance.** On an Apple M3, decoding synthetic Athena packets and analyzing one channel at 256 Hz took about **7 microseconds of CPU time per second of EEG**. [Reproduce the benchmark](#performance-and-portability).

## Connect a headset

- [Python Bluetooth](docs/bluetooth.md) handles discovery, connection, streaming and retries on macOS, Windows and Linux.
- [Android Bluetooth GATT](android/README.md) connects from Java or Kotlin using the native Zig decoder through JNI.
- [Swift and CoreBluetooth](apple/README.md) connect directly from an iOS or macOS app.
- [Lab Streaming Layer](docs/lsl.md) lets a single desktop connection feed Farfield, LabRecorder and other research tools. Test the complete flow with synthetic data before connecting a headset.

These adapters are optional. Hosts that already own the radio can feed notifications directly.

Zig consumers can import `dep.module("eeg")` as shown in the [downstream project](tests/downstream/build.zig). C and Python consumers should rebuild with **ABI 2** for rejection diagnostics. See the [driver contract](docs/drivers.md) for migration and event lifetimes.

## Signal analysis

The optional [analysis API](docs/analysis.md) accepts driver messages or already ordered counts. It reports quality failures, RMS, five band powers, a per-person calibration and recent statistics. It leaves downstream actions to the host. Include [eeg_analysis.h](include/eeg_analysis.h) for C or use `eeg.analysis` in Zig.

## Try it

Use Zig 0.17.1. The default build installs a static library and [eeg.h](include/eeg.h) under `zig-out`.

```sh
zig build test
zig build -Doptimize=ReleaseFast
cc -std=c11 -O2 -Izig-out/include examples/c/host.c zig-out/lib/libeeg.a -lm -o host
./host
```

[host.c](examples/c/host.c) runs a synthetic stream through the C interface. For a live desktop session, build the shared library and use the optional [Bleak host](examples/python/live.py). Power on the headset, disconnect other clients and give the terminal Bluetooth permission. The first command below builds the library, the second lists nearby candidates and the last opens only the selected identifier.

```sh
zig build -Dshared=true -Doptimize=ReleaseFast
uv run --with bleak examples/python/live.py
uv run --with bleak examples/python/live.py --device 'IDENTIFIER' --seconds 10
```

The example reports aggregate counts and saves no recordings. It counts control replies without interpreting firmware-specific response codes. It waits up to eight seconds for fresh EEG after setup. It measures only the requested window and fails on a one-second EEG stall or disconnect. Control replies cover the whole connection. It requests a stop on exit when still connected. The example uses one connection per run.

## Implement a host

1. Use the OS Bluetooth stack. Discover service FE8D and verify the characteristics in [control.zig](src/drivers/muse/control.zig). Subscribe to control and both data characteristics before sending commands. Feed the two data streams separately in arrival order.
2. Get the immutable descriptor from `eeg_athena()`. Call its command function with increasing indices starting at zero. Write the returned bytes to control without response, respecting host flow control and the returned pacing delay. Stop setup on zero and fail on negative results. Command 255 stops streaming. Use timers while setting up and notifications while streaming.
3. For each data notification, call `driver->decode(&message, callback, context)`. Supply an incrementing arrival ordinal, a monotonic receive timestamp in nanoseconds, a source ID and a new connection epoch on reconnect. Keep the original bytes alive through the call. Copy anything needed after the callback returns.
4. Each sample event contains `frames * channels` signed 32-bit slots in frame-major order. Athena fills them with unscaled unsigned 14-bit counts. Index with `counts[frame * channels + channel]`. Tag 0x11 has four frames of four values and 0x12 has two frames of eight, including auxiliary slots. Channel names, scaling and referencing belong to a verified profile.
5. Auxiliary events reference the original tagged bytes. Status tag 0x88 consumes the remaining packet tail as opaque data. Rejected spans signal incomplete decoding. Valid earlier events have already been delivered. Resume only at a trusted packet boundary and invalidate any window spanning the error.

The 8-bit packet counter can wrap, repeat or cover several blocks. Preserve repeats. The driver never fabricates samples or reorders packets. Arrival timestamps are host observations. Header fields with uncertain timing semantics remain available in the original message. BLE delivery and exact sampling times cannot be guaranteed.

## Development

The [Zig module](src/root.zig) exposes the shared event and driver types. The [Athena implementation](src/drivers/muse/athena.zig) supplies one device profile. See [adding a device](docs/drivers.md#adding-another-device) for the extension points.

On macOS or Linux with a C11 compiler, Python 3 and Zig installed, run `./scripts/test` for the full synthetic suite. It covers Debug and ReleaseFast, a separate Zig package, C with assertions disabled, and the desktop host using simulated Bluetooth notifications.

## Performance and portability

```sh
./scripts/bench
zig build -Dtarget=aarch64-ios -Dcpu=baseline -Doptimize=ReleaseFast
```

The [analysis benchmark](benchmarks/analysis.c) measured 6.987 µs of CPU time per second of synthetic input on Apple M3 with Zig 0.17.1 in ReleaseFast. It decodes eight-channel Athena packets and performs quality checks, FFT and calibration on one channel in 256-frame windows. This measures processing cost. Bluetooth delivery, window accumulation time and device battery use are outside the measurement.

The separate [driver benchmark](benchmarks/bench.c) first checks unpacking, event order and sample values against a bit-by-bit reference. It times eight unpacking batch sizes and four 256 Hz profiles with two EEG blocks per message. The timed callback checksums every count, including in the mixed motion and rejected-tail cases. It excludes BLE, dispatch, feature extraction and energy use. To minimize wakeups, process delivered batches directly and avoid per-sample timers. Measure battery drain with the actual host, radio and workload.

CI runs native tests on Linux and builds archives for ARM64 iOS, iOS Simulator, macOS, Android and Linux, plus x86-64 Windows GNU. Cross-compilation checks the library only. Live validation is limited to a single Athena with the macOS host. Other models, firmware variants and native mobile transports remain unverified.

## License and credits

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for protocol references, including OpenMuse. This independent project is unaffiliated with Interaxon. The license covers this code and grants no rights to third-party services, firmware or trademarks.
