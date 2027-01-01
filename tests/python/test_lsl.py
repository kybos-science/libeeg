"""Run the Zig decoder and analyzer with in-memory LSL sinks."""
import dataclasses
import json
import math
import unittest
from unittest.mock import MagicMock
from libeeg.lsl import Publisher, simulated


class TestOutlets(unittest.TestCase):
    def setUp(self):
        fake = MagicMock()
        fake.StreamOutlet.side_effect = lambda _: MagicMock()
        fake.local_clock.return_value = 10.
        self.pub = Publisher("run_01", synthetic=True, lsl=fake)
        self.addCleanup(self.pub.close)

    def test_counts_calibration_and_gap(self):
        p = self.pub
        for i in range(640):
            p.feed(simulated(i))
        chunks = p.raw[8].push_chunk.call_args_list
        self.assertEqual(sum(len(x.args[0]) for x in chunks), 1280)
        self.assertEqual(chunks[0].args[0][0], [8192]*8)
        p.raw[4].push_chunk.assert_not_called()
        values = p.features.push_sample.call_args_list
        z = p.normalized.push_sample.call_args_list
        self.assertEqual(len(values), 5)
        self.assertGreater(values[-1].args[0][3], 10000)
        self.assertTrue(math.isnan(z[3].args[0][3]))
        self.assertGreater(z[4].args[0][3], 2)
        p.feed(simulated(641))
        for output in (values, z):
            self.assertTrue(all(map(math.isnan, output[-1].args[0])))
        events = [json.loads(x.args[0][0]) for x in p.markers.push_sample.call_args_list]
        self.assertTrue(any(e.get("quality") != "clean" and e["event"] == "quality" for e in events))
        for i, event in enumerate(events, 1):
            self.assertEqual(event["seq"], i)
            self.assertEqual(event["session"], "run_01")
            self.assertTrue(event["synthetic"])

    def test_layout_and_rejection(self):
        packet = simulated(0)
        data = bytearray(packet.data)
        data[9] = 0x11
        self.pub.feed(dataclasses.replace(packet, data=bytes(data)))
        rows = self.pub.raw[4].push_chunk.call_args.args[0]
        self.assertEqual((len(rows), len(rows[0])), (4, 4))
        self.pub.raw[8].push_chunk.assert_not_called()
        self.pub.feed(dataclasses.replace(simulated(1), data=b"\x2a"))
        self.assertTrue(any(json.loads(m.args[0][0]).get("malformed")
                            for m in self.pub.markers.push_sample.call_args_list))

    def test_session_validation_before_loading_lsl(self):
        with self.assertRaises(ValueError):
            Publisher("contains spaces")
