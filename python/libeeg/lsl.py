"""Publish Muse S Athena counts and analysis on a trusted LSL network."""
import argparse
import asyncio
import ctypes as c
import json
import math
import re
import time

from . import native
from .analysis import Analyzer, LABELS, QUALITY
from .ble import Notification, stream


class Publisher:
    """One serialized producer per connection. Only this bridge needs pylsl."""

    def __init__(self, session, *, synthetic=False, slot=0, lsl=None):
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", session):
            raise ValueError("Invalid public session label")
        if lsl is None:
            import pylsl as lsl
        self.driver = native.load()
        self.session, self.synthetic, self.slot = session, synthetic, slot
        self.clock = lsl.local_clock
        self.seq, self.epoch = 0, None
        self.frames = {4: 0, 8: 0}

        def outlet(name, kind, fmt, channels, hz=0):
            info = lsl.StreamInfo("Kybos." + name, kind, len(channels), hz, fmt,
                                  f"kybos.libeeg.{session}.{name.lower()}")
            desc = info.desc()
            desc.append_child_value("synthetic", str(synthetic).lower())
            desc.append_child_value("session", session)
            desc.append_child_value("timing", "host receipt, not acquisition")
            if kind in ("Features", "Normalized"):
                desc.append_child_value("slot", str(slot))
            metadata = desc.append_child("channels")
            for label, unit in channels:
                ch = metadata.append_child("channel")
                ch.append_child_value("label", label)
                ch.append_child_value("unit", unit)
            return lsl.StreamOutlet(info)

        self.markers = outlet("libeeg", "Markers", "string", [("event", "json")])
        self.features = outlet("Features", "Features", "double64",
                               [(key, "counts" if i == 0 else "counts^2")
                                for i, key in enumerate(LABELS)])
        self.normalized = outlet("Normalized", "Normalized", "double64", [(k, "z") for k in LABELS])
        self.raw = {n: outlet(f"Counts{n}", "EEGCounts", "int32",
                              [(f"slot{i}", "counts") for i in range(n)], self.driver.hz)
                    for n in self.frames}
        self.analyzer = Analyzer(self.driver, slot)

    def mark(self, event, timestamp=None, **fields):
        self.seq += 1
        data = dict(schema="kybos.events.v1", session=self.session, source="libeeg",
                    event=event, seq=self.seq, synthetic=self.synthetic, epoch=self.epoch,
                    **fields)
        self.markers.push_sample([json.dumps(data, allow_nan=False)],
                                 timestamp=self.clock() if timestamp is None else timestamp)

    def feed(self, notification):
        now = time.monotonic_ns()
        stamp = self.clock() - (now - notification.arrival_ns) / 1e9
        if notification.epoch != self.epoch:
            self.epoch = notification.epoch
            self.mark("connected", stamp)
        message = notification.message()
        chunks = {4: [], 8: []}
        blocks = []

        @native.Emit
        def copy(_, ptr):
            e = ptr.contents
            if e.kind == 1:
                samples = chunks[e.channels]
                start = self.frames[e.channels] + len(samples)
                for i in range(e.frames):
                    samples.append(e.counts[i * e.channels:(i + 1) * e.channels])
                blocks.append([e.channels, start, e.frames, e.offset, e.sequence])

        status = self.driver.decode(c.byref(message), copy, None)
        for width, rows in chunks.items():
            if rows:
                # The last sample in a chunk gets the notification receipt time.
                self.raw[width].push_chunk(rows, timestamp=stamp)
                self.frames[width] += len(rows)
        if blocks or status:
            self.mark("packet", stamp, ordinal=message.ordinal, characteristic=message.source,
                      arrival_ns=message.arrival_ns, blocks=blocks, malformed=bool(status))
        for feature in self.analyzer.feed(message, now):
            self.mark("quality", stamp, slot=self.slot, quality=QUALITY[feature.quality],
                      first=feature.first.fields(), last=feature.last.fields(),
                      baseline_windows=feature.baseline_count)
            if not feature.quality and feature.spectral:
                self.features.push_sample(list(feature.values), timestamp=stamp)
                z = [v if feature.normalized and sd > 0 else math.nan
                     for v, sd in zip(feature.z, feature.deviation)]
                self.normalized.push_sample(z, timestamp=stamp)
            else:
                self.invalidate(stamp)

    def invalidate(self, stamp):
        for outlet in (self.features, self.normalized):
            outlet.push_sample([math.nan] * len(LABELS), timestamp=stamp)

    def close(self):
        self.analyzer.close()


def simulated(index):
    """Two frames of a 10 Hz tone in the native p1041 packet layout."""
    amplitude = (64, 96, 64, 96, 160, 32)[(index // 128) % 6]
    values = [8192 + round(amplitude * math.sin(math.tau * 10 * (2 * index + j) / 256))
              for j in range(2) for _ in range(8)]
    payload = sum(v << (14 * i) for i, v in enumerate(values)).to_bytes(28, "little")
    packet = bytes([42, index % 256]) + bytes(7) + b"\x12" + bytes(4) + payload
    return Notification(1, index, time.monotonic_ns(), 19, packet)


async def run(args):
    pub = Publisher(args.lsl_session, synthetic=args.synthetic, slot=args.slot)
    try:
        if args.wait and not await asyncio.to_thread(pub.markers.wait_for_consumers, args.wait):
            raise TimeoutError("No subscriber for Kybos.libeeg")
        pub.mark("start")
        if args.synthetic:
            begin = time.monotonic()
            for index in range(args.seconds * 128):
                await asyncio.sleep(max(0, begin + index / 128 - time.monotonic()))
                pub.feed(simulated(index))
        else:
            await live(pub, args)
    finally:
        pub.close()
        pub.invalidate(pub.clock())
        pub.mark("end")
        await asyncio.sleep(0.25)


async def live(pub, args):
    # Bluetooth callbacks only enqueue. Stop on overflow rather than hiding loss.
    queue = asyncio.Queue(maxsize=256)
    producer = asyncio.create_task(stream(args.device, queue.put_nowait, seconds=args.seconds,
                                          retries=args.retries, driver=pub.driver))
    try:
        while not producer.done() or not queue.empty():
            try:
                item = await asyncio.wait_for(queue.get(), 0.25)
            except asyncio.TimeoutError:
                pass
            else:
                pub.feed(item)
            # Auxiliary traffic may continue after the EEG channel stalls.
            if pub.analyzer.stale(time.monotonic_ns()):
                pub.invalidate(pub.clock())
                pub.mark("quality", slot=pub.slot, quality="stale")
        await producer
    finally:
        if not producer.done():
            producer.cancel()
            await asyncio.gather(producer, return_exceptions=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lsl-session", required=True, help="public run label, no identifiers")
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--slot", type=int, choices=range(8), default=0)
    parser.add_argument("--retries", type=int, default=0)
    parser.add_argument("--wait", type=float, default=0, help="seconds to wait for a marker inlet")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--device", help="exact identifier from discovery")
    mode.add_argument("--synthetic", action="store_true")
    args = parser.parse_args()
    if args.seconds <= 0 or args.retries < 0 or args.wait < 0 or not math.isfinite(args.wait):
        parser.error("Use positive seconds and nonnegative retries and wait")
    asyncio.run(run(args))


if __name__ == "__main__":
    main()
