# Lab Streaming Layer for libeeg

One desktop process connects to the headset. A recorder, Python notebook and Farfield can receive its output independently. Neither the Zig core nor native Bluetooth clients require LSL.

**Privacy.** This command advertises streams and sends raw counts, derived features and event metadata to subscribers on the network. Use a controlled lab network. The public session ID is a selector, not authentication. LSL discovery may expose the hostname. Recording with [LabRecorder](https://github.com/labstreaminglayer/App-LabRecorder) is a separate choice.

## Try a complete run

From libeeg, build with Zig 0.17.1. Install [liblsl](https://github.com/sccn/liblsl/releases) if your pylsl wheel requires it. For an installed Python package, point LIBEEG_LIBRARY to the shared library.

```sh
zig build -Dshared=true -Doptimize=ReleaseFast
uv run --extra lsl libeeg-lsl --synthetic --seconds 90 --lsl-session run_01
```

This sends a 10 Hz signal with changing amplitude through the native packet decoder and analyzer in real time. To use a headset instead, choose its exact identifier via [discovery](bluetooth.md).

```sh
uv run --extra ble --extra lsl libeeg-lsl --device "IDENTIFIER_FROM_SCAN" \
  --lsl-session run_01 --seconds 90 --slot 0 --retries 1
```

Choose a fresh anonymous label per run, with 1–64 ASCII letters, numbers, underscores or hyphens. To wait for a recorder before starting, add `--wait 30` and subscribe to Kybos.libeeg within 30 seconds. This checks only the marker outlet. Select the other streams too. An LSL subscriber cannot recover data published before it connected.

From the matching Farfield checkout while the publisher runs, try the optional feedback inlet. This command plays audio. Set a comfortable listening level first.

```sh
uv run --extra lsl farfield play presets/focus-10.yaml --bed --duration 30 \
  --lsl-input run_01 --eeg-feature alpha --lsl --lsl-session run_01
```

From QREG, use the same label. Subscribe to Kybos.QREG to trigger the synthetic marker pair. No board is required.

```sh
uv run --with pylsl host/lsl_draw.py --lsl --lsl-session run_01 --synthetic
```

## Stream contract

Source IDs are `kybos.libeeg.<session>.<suffix>`. Descriptors include session, synthetic flag, channel labels, units and the analyzed slot for feature streams.

| Name | Suffix | Type | Payload |
| --- | --- | --- | --- |
| Kybos.Counts4 | counts4 | EEGCounts | Four int32 slots, nominal 256 Hz |
| Kybos.Counts8 | counts8 | EEGCounts | Eight int32 slots, nominal 256 Hz |
| Kybos.Features | features | Features | Six irregular double64 values, RMS in counts and delta, theta, alpha, beta, gamma in counts squared |
| Kybos.Normalized | normalized | Normalized | Same channels in personal z scores |
| Kybos.libeeg | libeeg | Markers | One irregular string channel with a JSON object per event |

Counts are unscaled. Only the matching layout receives data for each block. Unverified slots may contain auxiliary signals. Do not assign scalp positions or convert to volts without a verified hardware profile.

The [analyzer](analysis.md) processes one slot in non-overlapping one-second windows. Normalized values are NaN for the initial four clean baseline windows and for components with zero baseline deviation. Both feature streams signal invalidation with NaNs on quality faults, stale input and shutdown. Treat missing values as unavailable and restore neutral feedback. Also enforce a receiver timeout if the publisher disappears.

All three applications use the JSON fields `schema` (kybos.events.v1), `session`, `source`, `event` and `seq` (starting at 1 per publisher). libeeg includes synthetic and epoch. Its events include start, connected, packet, quality and end. Packet metadata includes arrival ordinal, characteristic, host monotonic nanoseconds, malformed flag and a list of blocks. Each block contains [layout width, zero-based frame offset within that outlet, frame count, byte offset in notification, packet counter]. Quality events identify the first and last sample references when available.

The LSL timestamp of each raw chunk is the observed BLE notification arrival mapped onto the local LSL clock. LSL spaces earlier rows in the chunk at the nominal interval. Device buffering and jitter can cause overlapping or uneven timestamps. Retain the original arrival metadata and discontinuities. Feature times describe the notification completing the window. Neither these times nor Farfield's generated frames establish physical stimulus onset.

The BLE callback enqueues up to 256 notifications. Overflow ends the run with an error. For timing studies, verify acquisition and audio output latency independently using instrumentation.
