"""Optional asyncio/Bleak host for Muse S Athena. No Bluetooth I/O on import."""
import asyncio
import ctypes as c
from dataclasses import dataclass
import inspect
import math
from time import monotonic_ns

from .native import Emit, Message, load


@dataclass(frozen=True)
class Device:
    name: str
    address: str


@dataclass(frozen=True)
class Notification:
    """One owned data notification. Arrival is a host observation in ns."""
    epoch: int
    ordinal: int
    arrival_ns: int
    source: int
    data: bytes

    def message(self):
        return Message(self.epoch, self.ordinal, self.arrival_ns,
                       self.source, self.data, len(self.data))


def uuid(n):
    return f"273e{n:04x}-4c4d-454d-96be-f03bac821358"


async def _scan(timeout):
    from bleak import BleakScanner
    devices = await BleakScanner.discover(timeout=timeout, return_adv=True)
    found = {}
    for device, adv in devices.values():
        name = adv.local_name or device.name or ""
        if "muse" in name.lower() or any(
            x.lower().startswith("0000fe8d") for x in adv.service_uuids
        ):
            found[device.address] = (Device(name, device.address), device)
    return found


async def discover(timeout=6):
    """Return local identifiers of nearby Muse candidates, without connecting."""
    if not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("timeout must be positive and finite")
    return [info for info, _ in (await _scan(timeout)).values()]


class _CallbackFailure(Exception):
    """Keep application errors out of the transport retry path."""


async def stream(address, on_notification, *, seconds=None, retries=0,
                 driver=None, ready_timeout=8):
    """Connect to a specific local identifier and call a synchronous consumer.

    By default run until cancelled or disconnected. Each retry starts a new
    epoch and measurement window. The return value describes the final window.
    """
    if not isinstance(address, str) or not address:
        raise ValueError("Select an exact device address from discover()")
    if not callable(on_notification) or inspect.iscoroutinefunction(on_notification):
        raise TypeError("on_notification must be a synchronous callable")
    if not isinstance(retries, int) or retries < 0:
        raise ValueError("retries must be a nonnegative integer")
    if seconds is not None and (not math.isfinite(seconds) or seconds <= 0):
        raise ValueError("seconds must be positive and finite")
    if not math.isfinite(ready_timeout) or ready_timeout <= 0:
        raise ValueError("ready_timeout must be positive and finite")
    from bleak import BleakClient
    from bleak.exc import BleakError
    if driver is None:
        driver = load()
    for attempt in range(retries + 1):
        try:
            match = (await _scan(6)).get(address)
            if match is None:
                raise ConnectionError("Selected device unavailable")
            async with BleakClient(match[1], timeout=12) as client:
                return await _session(client, driver, seconds, epoch=attempt + 1,
                                      on_notification=on_notification,
                                      ready_timeout=ready_timeout)
        except _CallbackFailure as exc:
            raise exc.__cause__ from None
        except (BleakError, OSError, asyncio.TimeoutError):
            if attempt == retries:
                raise
            await asyncio.sleep(min(2 ** min(attempt, 3), 8))


async def _session(client, driver, seconds, *, epoch=1, on_notification=None,
                   ready_timeout=8, clock=monotonic_ns):
    """Subscribe, run the native setup sequence and monitor EEG continuity."""
    control = uuid(1)
    if not all(client.services.get_characteristic(uuid(n)) for n in (1, 19, 20)):
        raise RuntimeError("Missing Athena characteristics")
    frames = messages = rejected = replies = ordinal = 0
    ready = asyncio.Event()
    accepting = stalled = False
    last_ns = end_ns = callback_error = None
    gap_ns = 1_000_000_000
    block_frames = 0

    @Emit
    def receive(_, ptr):
        nonlocal block_frames
        event = ptr.contents
        if event.kind == 1:
            block_frames += event.frames

    def data(sender, value):
        nonlocal block_frames, ordinal, messages, rejected, frames, last_ns, stalled
        nonlocal callback_error
        now = clock()
        if not accepting or callback_error or (end_ns is not None and now >= end_ns):
            return
        packet = Notification(epoch, ordinal, now, int(sender.uuid[4:8], 16), bytes(value))
        ordinal += 1
        block_frames = 0
        malformed = driver.decode(c.byref(packet.message()), receive, None)
        if on_notification is not None:
            try:
                # Forward even auxiliary and malformed notifications in order.
                on_notification(packet)
            except Exception as exc:
                callback_error = exc
                ready.set()
                return
        if last_ns is None:
            if block_frames and not malformed:
                ready.set()
            return
        messages += 1
        rejected += bool(malformed)
        frames += block_frames
        if block_frames:
            stalled |= now - last_ns >= gap_ns
            last_ns = now

    def reply(*_):
        nonlocal replies
        replies += 1

    async def write(index):
        buf, delay = c.create_string_buffer(7), c.c_uint32()
        n = driver.command(index, buf, len(buf), c.byref(delay))
        if n < 0 or n > len(buf):
            raise RuntimeError("Invalid command")
        if n:
            await asyncio.wait_for(client.write_gatt_char(control, buf.raw[:n], response=False), 3)
            if delay.value:
                await asyncio.sleep(delay.value / 1000)
        return n

    subscribed = []
    try:
        for char, callback in ((control, reply), (uuid(19), data), (uuid(20), data)):
            await asyncio.wait_for(client.start_notify(char, callback), 5)
            subscribed.append(char)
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

        last_ns = clock()
        if seconds is not None:
            end_ns = last_ns + int(seconds * 1_000_000_000)
        # One timer per watchdog interval, never one per sample or notification.
        while True:
            if callback_error is not None:
                raise _CallbackFailure from callback_error
            if not client.is_connected:
                raise ConnectionError("Disconnected during stream")
            now = clock()
            wake = last_ns + gap_ns
            if end_ns is not None:
                now = min(now, end_ns)
                wake = min(wake, end_ns)
            if stalled or now - last_ns >= gap_ns:
                raise TimeoutError("EEG stream stalled")
            if now == end_ns:
                if not frames:
                    raise TimeoutError("No EEG during measurement")
                break
            await asyncio.sleep((wake - now) / 1e9)
    finally:
        accepting = False
        # The enclosing client context disconnects even if cleanup fails.
        # Avoid masking a cancellation or causing a retry of completed work.
        if len(subscribed) == 3 and client.is_connected:
            try:
                await write(255)
            except Exception:
                pass
        for char in reversed(subscribed):
            if client.is_connected:
                try:
                    await asyncio.wait_for(client.stop_notify(char), 3)
                except Exception:
                    pass
    return dict(messages=messages, frames=frames, malformed=rejected, control_replies=replies)
