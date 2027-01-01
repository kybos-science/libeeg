# Bluetooth from Python

The optional Python host handles discovery, connection, subscriptions, startup and teardown for Muse S Athena (preset `p1041`). It uses Bleak and the OS Bluetooth stack on macOS, Linux and Windows. Grant the terminal or Python process Bluetooth access. The Zig and C core still works without Python or a Bluetooth stack. Native mobile hosts can implement the [driver contract](drivers.md) with their platform APIs.

From the checkout, build the shared library and scan without connecting:

```sh
zig build -Dshared=true -Doptimize=ReleaseFast
uv run --with bleak examples/python/live.py
uv run --with bleak examples/python/live.py --device "IDENTIFIER_FROM_SCAN" --seconds 10
```

Use the exact local identifier, which can be a UUID on macOS. Advertised names and service UUIDs only identify candidates. Select your own Athena. The CLI reports aggregate counts without recording EEG. Its measurement starts after the first valid post-setup EEG notification. It counts control replies separately, including setup and stop.

## Embed the host

Install the optional host with `python -m pip install '.[ble]'` from the repository root. For an installed package, set `LIBEEG_LIBRARY` to the absolute path of the built shared object (`zig-out/lib/libeeg.dylib`, `zig-out/lib/libeeg.so` or `zig-out/bin/eeg.dll`). The Python package does not bundle a native binary.

```python
import asyncio
from libeeg.ble import discover, stream

async def main():
    for device in await discover():
        print(device.name, device.address)
    address = input("Your Athena identifier: ").strip()
    received = 0

    def consume(packet):
        nonlocal received
        received += len(packet.data)

    await stream(address, consume, seconds=10, retries=1)
    print("Data bytes received across all attempts", received)

asyncio.run(main())
```

- Omit `seconds` to stream until cancellation or a transport failure. Cancel and await the task to finish cleanup. The host attempts to stop the device while connected, unsubscribe and disconnect. It does not pair automatically or write to disk.
- Each `stream` call starts at epoch 1. Each retry rescans for the same identifier, increments the epoch and starts a fresh measurement window. The host defaults to zero retries. Backoff starts at one second and caps at eight. Reset downstream continuity across epochs. If you reuse a consumer across independent calls, give each call a new session identity.
- `consume` runs synchronously on the asyncio event loop. It receives every data notification after setup, including the readiness packet, auxiliary data and malformed packets. A failure in this callback stops the stream. Keep it short. For slower consumers use a bounded queue and detect gaps by ordinal. The returned statistics describe only the final measurement window.
- Each immutable `Notification` owns its `data` bytes. Its `ordinal` starts at zero within the epoch and increments across both sources (19 and 20). Its `arrival_ns` is the host monotonic time at callback entry. It does not measure electrode sampling time. Use `packet.message()` for a ctypes `Message` suitable for the decoder or analyzer. Keep the message alive during the native call. Read binary data from `packet.data` to preserve embedded zeros.
- Startup waits up to eight seconds for fresh EEG by default. A one-second gap between EEG arrivals ends the attempt. Shorter gaps and quality issues require [analysis](analysis.md) or application logic. A successful connection does not establish signal quality.
