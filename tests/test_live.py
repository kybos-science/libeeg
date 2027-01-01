import asyncio
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from examples.python import live


class FakeClient:
    is_connected = True

    def __init__(self):
        self.services = SimpleNamespace(get_characteristic=bool)
        self.callbacks = {}
        self.writes = []
        self.now = 0
        self.fresh = True
        self.started = False
        self.on_timer = lambda: None

    def emit(self, source=19, tag=0x12):
        key = live.uuid(source)
        packet = bytearray(42)
        packet[0], packet[9] = 42, tag
        self.callbacks[key](SimpleNamespace(uuid=key), packet)

    async def start_notify(self, char, callback):
        self.callbacks[char] = callback

    async def write_gatt_char(self, char, value, response):
        self.writes.append(value)
        # Both setup and stop may produce EEG that must not affect statistics.
        self.emit()
        self.callbacks[char](None, b"reply")

    async def sleep(self, seconds):
        if self.started:
            self.now += round(seconds * 1e9)
            self.on_timer()
        elif len(self.writes) == 9:
            self.started = True
            if self.fresh:
                asyncio.get_running_loop().call_soon(self.emit)


class TestLive(unittest.TestCase):
    def setUp(self):
        self.client = FakeClient()

    def measure(self, seconds=2):
        with patch.object(live.asyncio, "sleep", self.client.sleep), \
                patch.object(live, "monotonic_ns", lambda: self.client.now):
            return asyncio.run(live.stream(self.client, live.load(), seconds, ready_timeout=0.1))

    def test_counts_only_timed_messages(self):
        def packets():
            # Deliver just before the timer callback, then at the boundary.
            self.client.now -= 100_000_000
            self.client.emit(19)
            self.client.emit(20)
            self.client.emit(tag=0xff)
            self.client.now += 100_000_000
            if self.client.now == 2_000_000_000:
                self.client.emit()

        self.client.on_timer = packets
        result = self.measure()
        self.assertEqual(result, dict(frames=12, messages=9, malformed=3, control_replies=10))
        self.assertEqual(self.client.writes[-1], b"\x02h\n")

    def test_startup_only_does_not_establish_readiness(self):
        self.client.fresh = False
        with self.assertRaisesRegex(TimeoutError, "No fresh EEG"):
            self.measure()
        self.assertEqual(self.client.writes[-1], b"\x02h\n")

    def test_stalled_after_ready(self):
        with self.assertRaisesRegex(TimeoutError, "stalled"):
            self.measure()
        self.assertEqual(self.client.writes[-1], b"\x02h\n")

    def test_late_packet_does_not_hide_stall(self):
        self.client.on_timer = self.client.emit
        with self.assertRaisesRegex(TimeoutError, "stalled"):
            self.measure()

    def test_disconnected_before_deadline(self):
        self.client.on_timer = lambda: setattr(self.client, "is_connected", False)
        with self.assertRaises(ConnectionError):
            self.measure()
        self.assertEqual(len(self.client.writes), 9)
