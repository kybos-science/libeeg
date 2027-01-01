# Muse S Athena on Android

The foreground Java adapter targets API 26+ and uses Android Bluetooth GATT directly. Build with compileSdk 35 or newer. It handles discovery, connection, MTU negotiation, subscription, command pacing, notification ownership and shutdown. It uses the same Zig p1041 setup commands and packet decoder as the other hosts. The adapter does not publish to LSL or persist samples.

## Include in an app

1. Build the matching Android archive in the libeeg checkout. For an arm64 device run

   ```sh
   zig build -Dtarget=aarch64-linux-android -Dcpu=baseline -Doptimize=ReleaseFast --prefix zig-out/android/arm64-v8a
   ```

2. Add `android/src` to the app's Java source directories. Point the Android Gradle plugin's externalNativeBuild at `android/CMakeLists.txt` or include it with add_subdirectory. Pass the absolute path to `zig-out/android` as `-DLIBEEG_ROOT=...`. Limit ABI filters to arm64-v8a until corresponding archives are provided for other ABIs. Include `android/consumer-rules.pro` in release shrinking rules to preserve JNI method names.
3. Declare the permissions below. Ask for the runtime permissions before calling scan. On Android 12+ request BLUETOOTH_SCAN and BLUETOOTH_CONNECT. On older versions request ACCESS_FINE_LOCATION and check system location settings. Use neverForLocation only if the app never derives physical location from scan results. See [Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions).

```xml
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30"/>
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30"/>
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30"/>
<uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation"/>
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>
```

## Activity lifecycle

Create and retain a `science.kybos.libeeg.AthenaBluetooth` with a Context and Listener. Call `scan()` after a user action. The service-filtered scan runs for at most ten seconds. Add the candidates from `device(address, name)` to a picker. Names may be null. Call `connect(address)` only for the selected candidate. A scan result does not authenticate the device. Call `close()` in onStop and before rescanning. The listener receives `ended(null)` on deliberate stop and an error string on failure. A new connection on that client increments epoch and starts ordinal at zero.

All calls and listener callbacks run on the main thread. Each packet callback receives an owned byte array and the source characteristic number. Arrival time uses elapsedRealtimeNanos and reflects callback delivery. Immediately enqueue the packet and metadata together on a bounded serial worker for analysis. On overflow, report a discontinuity. A worker can obtain raw samples with

```java
int frames = AthenaNative.decode(bytes, (sequence, offset, channels, counts) -> {
    // counts[frame * channels + slot] is an unscaled sample.
    // Keep epoch, ordinal, source, arrivalNs and offset with each block.
});
```

The callback receives a fresh array per decoded block. Negative return means a malformed packet, possibly after valid blocks. Preserve the bytes for native analysis if needed. Avoid logging addresses or EEG. Setup has a 25-second deadline. The first valid samples must arrive within eight seconds after startup. A one-second gap during streaming ends the connection. Stop is best effort before disconnect.

## Verification

Run `./android/test.sh` with JAVA_HOME (JDK 17+), ANDROID_HOME (SDK platform 35) or ANDROID_JAR, and Zig 0.17.1. This compiles the Java adapter, runs host JNI tests against Zig and builds the arm64 archive. Set ANDROID_NDK_HOME for the Android shared-library link check. On-device verification should cover permission denial, scan timeout, explicit selection, channel counts, backgrounding, radio loss, reconnect and a release build with shrinking enabled.
