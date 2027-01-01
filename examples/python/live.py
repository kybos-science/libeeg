"""Report aggregate EEG statistics using the optional libeeg BLE host."""
import argparse
import asyncio
from pathlib import Path
import sys
from time import monotonic_ns

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "python"))
from libeeg import ble
from libeeg.ble import uuid
from libeeg.native import load


async def stream(client, driver, seconds, *, ready_timeout=8):
    """Compatibility entry point for callers that already own a BLE client."""
    return await ble._session(client, driver, seconds, ready_timeout=ready_timeout,
                              clock=monotonic_ns)


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", help="exact local device identifier from scan")
    parser.add_argument("--seconds", type=int, default=10, choices=range(1, 301), metavar="1..300")
    args = parser.parse_args()
    if not args.device:
        for device in await ble.discover():
            print(device.name, device.address)
        return
    try:
        print(await asyncio.wait_for(
            ble.stream(args.device, lambda packet: None, seconds=args.seconds), args.seconds + 40))
    except ConnectionError as exc:
        raise SystemExit(str(exc)) from None


if __name__ == "__main__":
    asyncio.run(main())
