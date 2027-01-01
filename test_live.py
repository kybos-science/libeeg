import asyncio
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch

import live


class FakeClient:
    is_connected = True

    def __init__(self):
        self.services = SimpleNamespace(get_characteristic=bool)
        self.callbacks = {}
        self.writes = []

    async def start_notify(self, char, callback):
        self.callbacks[char] = callback

    async def write_gatt_char(self, char, value, response):
        self.writes.append(value)
        if value == b"\x03L1\n":
            for n in (19, 20):
                key = live.uuid(n)
                packet = bytearray(42)
                packet[0], packet[9] = 42, 0x12
                self.callbacks[key](SimpleNamespace(uuid=key), packet)


class TestLive(unittest.TestCase):
    @patch("live.asyncio.sleep", new_callable=AsyncMock)
    def test_stream(self, _):
        client = FakeClient()
        result = asyncio.run(live.stream(client, live.load(), 1))
        self.assertEqual(result, dict(frames=4, messages=2, malformed=0, replies=0))
        self.assertEqual(client.writes[-1], b"\x02h\n")
        self.assertEqual(len(client.writes), 10)
