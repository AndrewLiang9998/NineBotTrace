#!/usr/bin/env python3
"""Five independent synthetic file/analysis workloads. Prints one result per run."""
import argparse
import hashlib
import json
from pathlib import Path
import resource
import tempfile
import time

from analyze_b95_speed import AnalysisError, analyze
from test_b95_speed_analysis import observed, packets, marker, segmented


def generated(n):
    return (observed(i+1,100+(i+.25)/5) for i in range(n))


def stream_fixture(root, speed, packet_rows, windows):
    segmented(root, [("VehicleSpeed",speed),("VehicleBLEPackets",packet_rows),("BluetoothTiming",windows)],8192)


def eight_hours(root):
    n=144_000
    windows=[marker("Begin",100),marker("End",100+8*3600)]
    windows=[dict(w,targetHz=5) for w in windows]
    rows=lambda:(dict(r,targetHz=5) for r in generated(n))
    stream_fixture(root,rows(),(p for r in rows() for p in packets(r)),windows)
    out=analyze(root)
    g=out["groups"][0]
    assert g["accepted"]==g["distinctReceiptTimes"]==n and g["fullWindowReplyHz"]==5
    assert g["lastWriteToReplyMS"]["p99"]<4.001 and g["valueChanges"]==0
    return dict(eligible=g["accepted"],recordedSeconds=g["windowSeconds"],sessionHz=g["fullWindowReplyHz"],
                segments=sum(s["segments"] for s in out["verifiedStreams"].values()),wraps=2)


def conflicts(root):
    n=16000
    def speed():
        for r in generated(n):
            yield r
            yield dict(r,value=30,raw=[44,1])
            yield r
    stream_fixture(root,speed(),(p for r in generated(n) if r["id"]%2 for p in packets(r)),
                   [marker("Begin",100),marker("End",100+n)])
    out=analyze(root)
    assert out["uniqueRequestIDs"]==out["conflictingRequestIDs"]==out["exactDuplicates"]==n
    assert out["rawResolvedConflicts"]==out["groups"][0]["accepted"]==n//2
    return dict(conflicts=n,resolved=n//2,unresolved=n//2,exactDuplicates=n)


def overlapping_windows(root):
    n=4000
    def boundaries():
        for i in range(n):
            yield marker("Begin",100+i,f"stage-{i}")
            yield marker("End",102+i,f"stage-{i}")
    rows=lambda:(observed(i+1,100+i+.25,stageRunID=f"stage-{i}") for i in range(n))
    stream_fixture(root,rows(),(p for r in rows() for p in packets(r)),boundaries())
    out=analyze(root)
    assert out["windowErrors"]["overlappingWindows"]==len(out["groups"])==n
    assert sum(g["accepted"] for g in out["groups"])==0
    return dict(overlappingWindows=n,eligible=0)


def packet_burst(root):
    n=18_000
    # Explicitly colliding host timestamps. Every pair disagrees about value.
    def rows():
        for i in range(n):
            value=20 if i%2==0 else 30
            yield observed(i+1,100+i//2*.1,raw=[value*10%256,value*10//256],value=value)
    stream_fixture(root,rows(),(p for r in rows() for p in packets(r)),[marker("Begin",99),marker("End",100+n)])
    g=analyze(root)["groups"][0]["semanticObservations"]
    assert g["receiptEvents"]==n and g["ambiguousValueTimestamps"]==n//2 and g["observedValueChangeHz"] is None
    return dict(receiptEvents=n,batchTimestamps=n//2,changeHz=g["observedValueChangeHz"])


def invalid_rows(root):
    count=100_001
    data=b"[]\n"*count
    path=root/"VehicleSpeed.jsonl"
    path.write_bytes(data)
    entry=dict(name="VehicleSpeed",file=path.name,bytes=len(data),records=0,invalidLines=0,trailingBytes=0,
               sha256=hashlib.sha256(data).hexdigest())
    (root/"Manifest.json").write_text(json.dumps(dict(schema="SpeedStreams-v2",sessionID="synthetic",complete=False,entries=[entry])))
    try:
        analyze(root)
    except AnalysisError as e:
        assert e.code=="stream_limit"
        return dict(physicalRows=count,rejection=e.code)
    raise AssertionError("invalid stream passed")


CASES={f.__name__:f for f in (eight_hours,conflicts,overlapping_windows,packet_burst,invalid_rows)}

if __name__=="__main__":
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("case",choices=CASES)
    args=ap.parse_args()
    with tempfile.TemporaryDirectory() as d:
        started=time.monotonic()
        result=CASES[args.case](Path(d))
        print(json.dumps(dict(case=args.case,status="pass",fixtureBytes=sum(p.stat().st_size for p in Path(d).iterdir()),
            wallSeconds=round(time.monotonic()-started,3),peakRSSPlatformUnits=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
            **result)),flush=True)
