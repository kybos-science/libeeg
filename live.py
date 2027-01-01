"""Desktop BLE host for the Zig driver. Only reports aggregate statistics."""
import argparse
import asyncio
import ctypes as c
from pathlib import Path
import sys
import time

U, N, T, P = c.c_uint32, c.c_size_t, c.c_uint64, c.c_void_p


class Message(c.Structure):
    _fields_ = [("epoch", T), ("ordinal", T), ("arrival_ns", T),
                ("source", U), ("bytes", c.c_char_p), ("len", N)]


class Event(c.Structure):
    _fields_ = [("message", c.POINTER(Message)), ("counts", c.POINTER(c.c_int32)),
                ("offset", N), ("length", N), ("kind", U), ("sequence", U),
                ("tag", U), ("channels", U), ("frames", U)]


Emit = c.CFUNCTYPE(None, P, c.POINTER(Event))
Decode = c.CFUNCTYPE(c.c_int, c.POINTER(Message), Emit, P)
Command = c.CFUNCTYPE(c.c_int, U, P, N, c.POINTER(U))


class Driver(c.Structure):
    _fields_ = [("version", U), ("hz", U), ("decode", Decode), ("command", Command)]


def load():
    path = Path(__file__).resolve().parent / "zig-out"
    name = {"darwin": "lib/libeeg.dylib", "win32": "bin/eeg.dll"}.get(
        sys.platform, "lib/libeeg.so")
    lib = c.CDLL(str(path / name))
    lib.eeg_athena.restype = c.POINTER(Driver)
    driver = lib.eeg_athena().contents
    if driver.version != 1:
        raise RuntimeError("Unexpected driver ABI")
    return driver


def uuid(n):
    return f"273e{n:04x}-4c4d-454d-96be-f03bac821358"


async def stream(client, driver, seconds):
    control = uuid(1)
    if not all(client.services.get_characteristic(uuid(n)) for n in (1, 19, 20)):
        raise RuntimeError("Missing Athena characteristics")
    frames = messages = rejected = replies = 0
    ready = asyncio.Event()

    @Emit
    def receive(_, ptr):
        nonlocal frames
        event = ptr.contents
        if event.kind == 1:
            # event.counts[:event.frames * event.channels] copies raw counts.
            frames += event.frames
            ready.set()

    def data(sender, value):
        nonlocal messages, rejected
        now = time.monotonic_ns()
        msg = Message(1, messages, now, int(sender.uuid[4:8], 16), bytes(value), len(value))
        messages += 1
        if driver.decode(c.byref(msg), receive, None):
            rejected += 1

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
            await asyncio.sleep(delay.value / 1000)
        return n

    await client.start_notify(control, reply)
    for n in (19, 20):
        await client.start_notify(uuid(n), data)
    try:
        index = 0
        while await write(index):
            index += 1
        await asyncio.wait_for(ready.wait(), 8)
        await asyncio.sleep(seconds)
        if not client.is_connected:
            raise ConnectionError("Disconnected during stream")
    finally:
        if client.is_connected:
            await write(255)
    return dict(messages=messages, frames=frames, malformed=rejected, replies=replies)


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
