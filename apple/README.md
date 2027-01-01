# Muse S Athena over CoreBluetooth

`AthenaBluetooth.swift` is an optional foreground adapter for iOS and macOS. It scans, connects to a headset the user selects, subscribes, configures preset `p1041` and delivers individual notifications. It uses CoreBluetooth and the existing libeeg driver ABI. Python and Bleak are unnecessary on this path.

## Add it to an app

1. Build the static library from the repository root for the desired SDK and architecture. Use a separate output directory per target.
   ```sh
   zig build -Dtarget=aarch64-ios.15.0 -Dcpu=baseline -Doptimize=ReleaseFast --prefix zig-out/iphone
   zig build -Dtarget=aarch64-ios.15.0-simulator -Dcpu=baseline -Doptimize=ReleaseFast --prefix zig-out/simulator
   zig build -Dtarget=aarch64-macos.12.0 -Dcpu=baseline -Doptimize=ReleaseFast --prefix zig-out/mac
   ```
2. Add only `AthenaBluetooth.swift` to the Swift 6 app target. Add this checkout's `apple` directory to Swift Import Paths so the module map resolves `CLibEEG`. Link the matching `lib/libeeg.a` and CoreBluetooth. Keep the module map next to the repository's `include` directory as checked in. `Smoke.swift` is a standalone test executable.
3. Add a Bluetooth purpose string (`NSBluetoothAlwaysUsageDescription`) to Info.plist. Enable the Bluetooth hardware entitlement for sandboxed Mac apps. Request access through a deliberate user action.

## Use it

```swift
import Foundation
import CLibEEG

@MainActor
final class Headsets {
    let radio = AthenaBluetooth()
    var candidates: [UUID: String] = [:]

    func search() {
        candidates.removeAll()
        radio.onDevice = { [weak self] id, name in
            self?.candidates[id] = name ?? "Unnamed device"
        }
        radio.onPacket = { packet in
            // packet.data owns the raw bytes. Inspect the decoded sample blocks here.
            packet.withMessage { msg in
                _ = eeg_athena().pointee.decode(msg, { _, event in
                    if let event, event.pointee.kind == UInt32(EEG_SAMPLES) {
                        // Consume event.pointee.frames and copy any needed counts here.
                    }
                }, nil)
            }
        }
        radio.onEnd = { error in
            if let error { print(error) }
        }
        radio.scan()
    }

    func choose(_ id: UUID) -> Bool { radio.connect(id) }
    func stop() { radio.stop() }
}
```

Retain the host throughout the session. `scan()` starts only when idle and scans service FE8D for six seconds after Bluetooth becomes available. Pick a discovered UUID during or after the scan. Device names alone do not authenticate the headset. Call `stop()` before releasing the host, abandoning a scan or leaving the foreground. Stop requests are best effort. A new scan after an error is explicit.

Callbacks run on the main actor. Hand the owned, Sendable packet to a bounded serial consumer for heavier work. Preserve order and invalidate continuity after any skipped ordinal. The pointer from `withMessage` and any C callback pointers are borrowed for the synchronous call only. Each connection attempt increments the epoch. Ordinals start at zero per connection across both sources (19 and 20). Arrival time is host uptime in nanoseconds. See the [driver contract](../docs/drivers.md) and [analysis API](../docs/analysis.md).

Setup allows 15 seconds for Bluetooth availability and 20 seconds to connect and configure. After the native command sequence, missing EEG for eight seconds or a subsequent one-second interruption ends the attempt. The watchdog checks for decoded samples. It does not evaluate signal quality.

## No-radio verification

On a Mac with Xcode and Zig 0.17.1, run `./apple/test.sh`. It builds the matching Zig archives, links Swift for macOS, iPhoneOS and the arm64 iOS simulator, and runs a macOS smoke test for command encoding and notification decoding with no scan or physical device. Device discovery, permissions, streaming and cancellation still need hardware testing.
