"""Exercise the real native decoder and a fake BLE radio without Bleak installed."""
import asyncio
import ctypes
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from libeeg import ble
from libeeg.native import Emit, load


def candidate(name, address, *uuids):
    device = SimpleNamespace(name=name, address=address)
    return device, SimpleNamespace(local_name=name, service_uuids=uuids)


class Client:
    def __init__(self):
        self.is_connected = False
        self.services = SimpleNamespace(get_characteristic=bool)
        self.subscribed = {}
        self.commands = []
        self.stopped = []
        self.on_ready = self.burst
        self.fail_at = None
        self.exited = False

    async def __aenter__(self):
        self.is_connected = True
        return self

    async def __aexit__(self, *_):
        self.exited = True
        self.is_connected = False

    async def start_notify(self, char, callback):
        if char == self.fail_at:
            raise OSError("subscribe failed")
        self.subscribed[char] = callback

    async def stop_notify(self, char):
        self.stopped.append(char)

    async def write_gatt_char(self, char, data, response):
        assert len(self.subscribed) == 3 and not response
        self.commands.append(data)
        self.subscribed[char](None, b"ack")
        self.emit(19)  # Neither setup nor stop notifications belong to the stream.

    def emit(self, source, tag=0x12):
        packet = bytearray(42)
        packet[0], packet[9] = 42, tag
        char = ble.uuid(source)
        self.subscribed[char](SimpleNamespace(uuid=char), packet)
        packet[:] = bytes(len(packet))  # Bleak may reuse a mutable buffer.

    def burst(self):
        self.emit(19)
        self.emit(20)
        self.emit(19, 0xff)


class TestBle(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.clients = [Client()]
        self.opened = []
        self.scans = 0

        async def scan(timeout, return_adv):
            self.scans += 1
            return {"a": candidate("Muse", "a"), "b": candidate("", "b", "0000FE8D"),
                    "c": candidate("speaker", "c")}

        def connect(device, timeout):
            self.assertEqual(device.address, "b")
            client = self.clients.pop(0)
            self.opened.append(client)
            return client

        async def sleep(seconds):
            if self.opened:
                client = self.opened[-1]
                if client.is_connected and len(client.commands) == 9:
                    if client.on_ready:
                        asyncio.get_running_loop().call_soon(client.on_ready)
                        client.on_ready = None
                    else:
                        # During measurement, wait for task cancellation.
                        await asyncio.Event().wait()

        scanner = SimpleNamespace(discover=scan)
        transport = SimpleNamespace(BleakClient=connect, BleakScanner=scanner)
        patches = [
            patch.dict(sys.modules, {"bleak": transport,
                                     "bleak.exc": SimpleNamespace(BleakError=OSError)}),
            patch.object(ble.asyncio, "sleep", sleep),
        ]
        for mock in patches:
            mock.start()
            self.addCleanup(mock.stop)

    async def test_scan_filters_candidates_and_selects_exact_id(self):
        self.assertEqual(await ble.discover(), [ble.Device("Muse", "a"), ble.Device("", "b")])
        with self.assertRaisesRegex(ConnectionError, "unavailable"):
            await ble.stream("absent", self.fail)
        self.assertEqual(self.opened, [])

    async def test_owned_packets_and_cleanup_on_cancellation(self):
        records = []
        received = asyncio.Event()

        def collect(packet):
            records.append(packet)
            if len(records) == 3:
                received.set()

        task = asyncio.create_task(ble.stream("b", collect))
        await asyncio.wait_for(received.wait(), 1)
        self.assertEqual([p.ordinal for p in records], [0, 1, 2])
        self.assertEqual([p.source for p in records], [19, 20, 19])
        self.assertEqual([p.epoch for p in records], [1, 1, 1])
        self.assertLessEqual(records[0].arrival_ns, records[-1].arrival_ns)
        self.assertEqual(records[2].data[9], 0xff)
        frames = []

        @Emit
        def receive(_, event):
            frames.append(event.contents.frames)

        msg = records[0].message()
        self.assertEqual(load().decode(ctypes.byref(msg), receive, None), 0)
        self.assertEqual(frames, [2])
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task
        client = self.opened[0]
        self.assertTrue(client.exited)
        self.assertIn(b"\x06p1041\n", client.commands)
        self.assertEqual(client.commands[-1], b"\x02h\n")
        self.assertEqual(client.stopped, list(reversed(client.subscribed)))

    async def test_disconnect_retries_new_epoch_callback_failure_does_not_retry(self):
        first = self.clients[0]
        self.clients.append(Client())

        def disconnect():
            first.emit(20)
            first.is_connected = False

        first.on_ready = disconnect
        seen = []

        def consume(packet):
            seen.append((packet.epoch, packet.ordinal))
            if packet.epoch == 2:
                raise OSError("consumer")

        with self.assertRaisesRegex(OSError, "consumer"):
            await asyncio.wait_for(ble.stream("b", consume, retries=2), 1)
        self.assertEqual(seen, [(1, 0), (2, 0)])
        self.assertEqual(self.scans, 2)
        self.assertTrue(all(c.exited for c in self.opened))
        self.assertEqual(len(first.commands), 9)

    async def test_partial_subscription_released(self):
        client = self.clients[0]
        client.fail_at = ble.uuid(20)
        with self.assertRaisesRegex(OSError, "subscribe failed"):
            await ble.stream("b", self.fail)
        self.assertEqual(client.stopped, [ble.uuid(19), ble.uuid(1)])
        self.assertTrue(client.exited)
        self.assertFalse(client.commands)

    async def test_invalid_args_before_radio(self):
        for kwargs in ({"seconds": 0}, {"seconds": float("inf")}, {"retries": -1},
                       {"ready_timeout": float("nan")}):
            with self.assertRaises(ValueError):
                await ble.stream("b", self.fail, **kwargs)
        with self.assertRaises(TypeError):
            await ble.stream("b", self.test_invalid_args_before_radio)
        self.assertEqual(self.scans, 0)
