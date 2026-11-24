#!/usr/bin/env python3
"""Offline PacketLogger -> complete fixed-channel ATT payloads and timing evidence.
Never writes to Bluetooth. Application ciphertext remains ciphertext.
"""
import argparse
import collections
import hashlib
import json
import pathlib
import struct

def records(path):
    with pathlib.Path(path).open("rb") as stream:
        index = 0
        while True:
            prefix = stream.read(4)
            if not prefix:
                return
            if len(prefix) != 4:
                raise ValueError("Truncated record length")
            length = struct.unpack(">I", prefix)[0]
            if not 9 <= length <= 16*1024*1024:
                raise ValueError("Unsupported/corrupt PacketLogger record length")
            data = stream.read(length)
            if len(data) != length:
                raise ValueError("Truncated record")
            seconds, micros, kind = struct.unpack(">IIB", data[:9])
            if micros >= 1_000_000:
                raise ValueError("Invalid timestamp")
            yield index, seconds+micros/1_000_000, kind, data[9:]
            index += 1

def analyze(path, output):
    pending, counters, groups = {}, collections.Counter(), {}
    # Caller-selected output is exclusive; errors preserve partial evidence.
    with pathlib.Path(output).open("x", encoding="utf-8") as target:
        for index, stamp, kind, body in records(path):
            counters["records"] += 1
            if kind == 1 and len(body) >= 5 and body[0] == 5:  # HCI disconnection complete
                handle = int.from_bytes(body[3:5], "little") & 0xFFF
                for key in list(pending):
                    if key[0] == handle:
                        del pending[key]; counters["fragmentsDroppedOnDisconnect"] += 1
            if kind not in (2, 3):
                counters["nonACL"] += 1; continue
            if len(body) < 4:
                counters["malformedACL"] += 1; continue
            flags, length = struct.unpack("<HH", body[:4])
            if length != len(body)-4:
                counters["malformedACL"] += 1; continue
            handle, pb = flags & 0xFFF, (flags >> 12) & 3
            direction = "outbound" if kind == 2 else "inbound"
            key = (handle, direction)
            data = body[4:]
            if pb in (0, 2):
                if key in pending:
                    counters["incompleteReplaced"] += 1
                pending[key] = (index, stamp, bytearray(data))
            elif pb == 1 and key in pending:
                pending[key][2].extend(data)
            else:
                counters["orphanOrUnsupportedFragment"] += 1; continue
            first, start, packet = pending[key]
            if len(packet) < 4:
                continue
            size, cid = struct.unpack("<HH", packet[:4])
            if len(packet) < size+4:
                continue
            del pending[key]
            if len(packet) != size+4 or not size:
                counters["malformedL2CAP"] += 1; continue
            if cid != 4:
                counters["otherChannel"] += 1; continue
            att = bytes(packet[4:])
            row = {"firstRecord":first,"lastRecord":index,"unixSeconds":start,"completedUnix":stamp,
                   "connectionHandle":handle,"direction":direction,"attOpcode":att[0],
                   "attHex":att.hex(),"bytes":len(att),"identity":"UNVERIFIED"}
            target.write(json.dumps(row, separators=(",",":"))+"\n")
            counters["completeATT"] += 1
            signature = (handle, direction, att[0], len(att), hashlib.sha256(att).hexdigest())
            groups.setdefault(signature, []).append(start)
    counters["incompleteAtEOF"] = len(pending)
    repetitions = []
    for (handle,direction,opcode,size,digest), times in groups.items():
        if len(times) < 3:
            continue
        intervals = [round((b-a)*1000,3) for a,b in zip(times,times[1:])]
        repetitions.append({"connectionHandle":handle,"direction":direction,"opcode":opcode,"bytes":size,
                            "payloadSHA256":digest,"count":len(times),"intervalsMs":intervals,
                            "meaning":"repeated payload candidate only; not verified keepalive"})
    return {"coverage":dict(counters),"repetitions":repetitions,
            "limitations":["No verified vehicle identity","Fixed ATT CID 0x0004 only; other channels counted",
                           "Application ciphertext is not decrypted","Operator marks are not protocol acknowledgements"]}

if __name__ == "__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("pklg",type=pathlib.Path);p.add_argument("att_jsonl",type=pathlib.Path)
    args=p.parse_args()
    result=analyze(args.pklg,args.att_jsonl)
    summary=args.att_jsonl.with_suffix(".summary.json")
    with summary.open("x",encoding="utf-8") as f:
        json.dump(result,f,indent=2)
    print(json.dumps(result["coverage"],indent=2))
