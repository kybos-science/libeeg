"""Desktop BLE host for the Zig driver. Only reports aggregate statistics."""
import argparse
import asyncio
import ctypes as c
from pathlib import Path
import sys
from time import monotonic_ns

U, N, T, P = c.c_uint32, c.c_size_t, c.c_uint64, c.c_void_p


class Message(c.Structure):
    _fields_ = [("epoch", T), ("ordinal", T), ("arrival_ns", T),
                ("source", U), ("bytes", c.c_char_p), ("len", N)]


class Event(c.Structure):
    _fields_ = [("message", c.POINTER(Message)), ("counts", c.POINTER(c.c_int32)),
                ("offset", N), ("length", N), ("kind", U), ("sequence", U),
                ("tag", U), ("channels", U), ("frames", U), ("packet_offset", N),
                ("reason", U), ("flags", U)]


Emit = c.CFUNCTYPE(None, P, c.POINTER(Event))
Decode = c.CFUNCTYPE(c.c_int, c.POINTER(Message), Emit, P)
Command = c.CFUNCTYPE(c.c_int, U, P, N, c.POINTER(U))


class Driver(c.Structure):
    _fields_ = [("version", U), ("hz", U), ("decode", Decode), ("command", Command)]


def load():
    path = Path(__file__).resolve().parents[2] / "zig-out"
    name = {"darwin": "lib/libeeg.dylib", "win32": "bin/eeg.dll"}.get(
        sys.platform, "lib/libeeg.so")
    lib = c.CDLL(str(path / name))
    lib.eeg_athena.restype = c.POINTER(Driver)
    driver = lib.eeg_athena().contents
    if driver.version != 2:
        raise RuntimeError("Unexpected driver ABI")
    return driver


def uuid(n):
    return f"273e{n:04x}-4c4d-454d-96be-f03bac821358"


async def stream(client, driver, seconds, *, ready_timeout=8):
    """Measure only the requested window after fresh post-setup EEG arrives."""
    control = uuid(1)
    if not all(client.services.get_characteristic(uuid(n)) for n in (1, 19, 20)):
        raise RuntimeError("Missing Athena characteristics")
    frames = messages = rejected = replies = ordinal = 0
    ready = asyncio.Event()
    accepting = stalled = False
    end_ns = last_ns = None
    gap_ns = 1_000_000_000
    block_frames = 0

    @Emit
    def receive(_, ptr):
        nonlocal block_frames
        event = ptr.contents
        if event.kind == 1:
            # event.counts[:event.frames * event.channels] copies raw counts.
            block_frames += event.frames

    def data(sender, value):
        nonlocal block_frames, ordinal, messages, rejected, frames, last_ns, stalled
        now = monotonic_ns()
        if not accepting or (end_ns is not None and now >= end_ns):
            return
        msg = Message(1, ordinal, now, int(sender.uuid[4:8], 16), bytes(value), len(value))
        ordinal += 1
        block_frames = 0
        malformed = driver.decode(c.byref(msg), receive, None)
        if end_ns is None:
            if block_frames and not malformed:
                ready.set()
            return
        messages += 1
        rejected += bool(malformed)
        frames += block_frames
        if block_frames:
            # Detect late arrivals even when the event loop delays the watchdog.
            stalled |= now - last_ns >= gap_ns
            last_ns = now

    def reply(*_):
        nonlocal replies
        replies += 1

    async def write(index):
        buf, delay = c.create_string_buffer(7), U()
        n = driver.command(index, buf, len(buf), c.byref(delay))
        if n < 0:
            raise RuntimeError("Invalid command")
        if n:
            await asyncio.wait_for(client.write_gatt_char(control, buf.raw[:n], response=False), 3)
            if delay.value:
                await asyncio.sleep(delay.value / 1000)
        return n

    await client.start_notify(control, reply)
    for n in (19, 20):
        await client.start_notify(uuid(n), data)
    try:
        index = 0
        while await write(index):
            index += 1
        accepting = True
        try:
            await asyncio.wait_for(ready.wait(), ready_timeout)
        except asyncio.TimeoutError:
            if not client.is_connected:
                raise ConnectionError("Disconnected during setup") from None
            raise TimeoutError("No fresh EEG after setup") from None

        last_ns = monotonic_ns()
        end_ns = last_ns + int(seconds * 1_000_000_000)
        # One timer per watchdog interval, never one per sample or notification.
        while True:
            if not client.is_connected:
                raise ConnectionError("Disconnected during stream")
            now = min(monotonic_ns(), end_ns)
            if stalled or now - last_ns >= gap_ns:
                raise TimeoutError("EEG stream stalled")
            if now == end_ns:
                if not frames:
                    raise TimeoutError("No EEG during measurement")
                break
            await asyncio.sleep((min(last_ns + gap_ns, end_ns) - now) / 1e9)
    finally:
        accepting = False
        if client.is_connected:
            await write(255)
    return dict(messages=messages, frames=frames, malformed=rejected, control_replies=replies)


async def main():
    from bleak import BleakClient, BleakScanner
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", help="exact local device identifier from scan")
    parser.add_argument("--seconds", type=int, default=10, choices=range(1, 301), metavar="1..300")
    args = parser.parse_args()
    devices = await BleakScanner.discover(timeout=6, return_adv=True)
    for device, adv in devices.values():
        name = adv.local_name or device.name or ""
        if "muse" not in name.lower() and not any(
            x.startswith("0000fe8d") for x in adv.service_uuids
        ):
            continue
        if not args.device:
            print(name, device.address)
        elif device.address == args.device:
            driver = load()
            async with BleakClient(device, timeout=12) as client:
                print(await asyncio.wait_for(stream(client, driver, args.seconds), args.seconds + 40))
            return
    if args.device:
        raise SystemExit("Selected device unavailable")


if __name__ == "__main__":
    asyncio.run(main())
