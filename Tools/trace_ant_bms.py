#!/usr/bin/env python3
"""Optional read-only ANT BLE24/3 status sampler for the desktop companion."""
import argparse
import asyncio
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import time
import uuid

PROFILE = "ant-status-7ea1-v1"
SERVICE = "0000ffe0-0000-1000-8000-00805f9b34fb"
CHARACTERISTIC = "0000ffe1-0000-1000-8000-00805f9b34fb"


def crc16(data):
    crc = 0xffff
    for octet in data:
        crc ^= octet
        for _ in range(8):
            crc = (crc >> 1) ^ (0xa001 if crc & 1 else 0)
    return crc


def status_request():
    header = bytes.fromhex("7ea1010000be")
    return header + crc16(header[1:]).to_bytes(2,"little") + b"\xaa\x55"


def decode_status(frame):
    if not 48 <= len(frame) <= 265 or frame[:3] != bytes.fromhex("7ea111") or frame[-2:] != b"\xaa\x55":
        raise ValueError("unexpected ANT status envelope")
    if len(frame) != 10 + frame[5] or crc16(frame[1:-4]) != int.from_bytes(frame[-4:-2],"little"):
        raise ValueError("invalid ANT status length or CRC")
    temp_count, cells = frame[8], frame[9]
    offset = (cells + temp_count)*2
    if not 1 <= cells <= 32 or temp_count > 6 or offset+44 > len(frame)-4:
        raise ValueError("invalid ANT sensor layout")
    def word(i, signed=False):
        return int.from_bytes(frame[i:i+2], "little", signed=signed)
    volts = [word(34+i*2)/1000 for i in range(cells)]
    value = dict(voltageV=word(offset+38)/100, currentA=word(offset+40, True)/10,
                 socPercent=word(offset+42), cellVoltagesV=volts)
    if value["socPercent"] > 100 or value["voltageV"] > 300 or abs(value["currentA"]) > 1000 or any(v>6 for v in volts):
        raise ValueError("ANT status outside supported telemetry range")
    return value


class StatusAssembler:
    """Keep only complete CRC-valid status frames, including split and merged callbacks."""
    def __init__(self):
        self.pending = bytearray()

    def feed(self, chunk):
        if len(chunk) > 1024:
            self.pending.clear()
            return
        self.pending.extend(chunk)
        signature = bytes.fromhex("7ea111")
        while self.pending:
            pos = self.pending.find(signature)
            if pos == -1:
                self.pending[:] = self.pending[-2:]
                return
            del self.pending[:pos]
            if len(self.pending) < 6:
                return
            size = self.pending[5]+10
            if len(self.pending) < size:
                return
            frame = bytes(self.pending[:size])
            try:
                fields = decode_status(frame)
            except ValueError:
                del self.pending[:1]
                continue
            del self.pending[:size]
            yield frame, fields


def matches(device, adv, target):
    return (device.address.casefold() == target.casefold() and
            any(fnmatch.fnmatchcase(adv.local_name or "", p) for p in ("ANT?BLE24*", "ANT?BLE3*")) and
            SERVICE in {s.lower() for s in adv.service_uuids})


async def capture(target, output, count, interval):
    from bleak import BleakClient, BleakScanner
    device = await BleakScanner.find_device_by_filter(lambda d,a: matches(d,a,target), timeout=12)
    if device is None:
        raise ValueError("selected local device did not advertise the supported ANT profile")
    async with BleakClient(device) as client:
        service = client.services.get_service(SERVICE)
        char = service.get_characteristic(CHARACTERISTIC) if service else None
        if char is None or "notify" not in char.properties or not ({"write","write-without-response"} & set(char.properties)):
            raise ValueError("required status characteristic or properties missing")
        alias, assembler = str(uuid.uuid4()), StatusAssembler()
        replies = asyncio.Queue(maxsize=8)
        def notified(_, chunk):
            for frame, fields in assembler.feed(chunk):
                if not replies.full():
                    replies.put_nowait((time.monotonic(), frame, fields))
        # Do not replace an earlier capture, and do not expose raw battery status to other local users.
        with os.fdopen(os.open(output, os.O_CREAT|os.O_EXCL|os.O_WRONLY, 0o600),"w",encoding="utf-8") as stream:
            await client.start_notify(char, notified)
            try:
                for seq in range(count):
                    while not replies.empty():
                        replies.get_nowait()
                    assembler.pending.clear()
                    start = time.monotonic()
                    await client.write_gatt_char(char, status_request(), response="write" in char.properties)
                    received, frame, fields = await asyncio.wait_for(replies.get(), timeout=8)
                    row = dict(source=alias, profile=PROFILE, sequence=seq+1,
                               clockDomain="collector_monotonic", timestampSec=received,
                               requestSubmittedUptime=start, rawStatusHex=frame.hex(),
                               rawSHA256=hashlib.sha256(frame).hexdigest(), **fields)
                    stream.write(json.dumps(row,allow_nan=False,separators=(",",":"))+"\n")
                    stream.flush()
                    os.fsync(stream.fileno())
                    if seq+1 < count:
                        await asyncio.sleep(interval)
            finally:
                await client.stop_notify(char)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--device", required=True, help="explicit local BLE address or macOS CoreBluetooth UUID")
    p.add_argument("--samples", type=int, default=10)
    p.add_argument("--interval", type=float, default=2)
    p.add_argument("output", type=Path)
    a=p.parse_args()
    if not 1 <= a.samples <= 100000 or not 1 <= a.interval <= 3600:
        p.error("samples must be 1..100000 and interval must be 1..3600 seconds")
    try:
        asyncio.run(capture(a.device,a.output,a.samples,a.interval))
    except ImportError:
        p.exit(2,"Install the optional desktop BLE dependency bleak==2.1.0.\n")
    except (ValueError,TimeoutError,OSError) as e:
        p.exit(2,f"Capture stopped ({type(e).__name__}); completed rows remain in the output.\n")
    except Exception as e:
        p.exit(2,f"Bluetooth session stopped ({type(e).__name__}).\n")


if __name__ == "__main__":
    main()
