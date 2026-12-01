#!/usr/bin/env python3
"""Large, deterministic multi-device and battery replay. Uses only synthetic clocks and public fixture data."""
import argparse
import hashlib
import json
from pathlib import Path
import tempfile
import time

from analyze_b94_bms import analyze
from correlate_b95_speed_hci import correlate, FIELDS
from trace_ant_bms import PROFILE, decode_status


def hci(directory):
    rows = 500_000
    path = directory / "metadata.tsv"
    with path.open("w") as stream:
        stream.write("\t".join(FIELDS)+"\n")
        for frame in range(1,rows+1):
            t = 1000+frame/1000
            # Alternating interfaces, generations and connection handles.
            conn = (frame//4)%2 + 1
            fields = [frame,t,frame%2,17+(frame//2)%2,conn if frame>2 else "",
                      (frame//8)%2,4 if (frame//16)%2 else 64,39,27]
            stream.write("\t".join(map(str,fields))+"\n")
    windows=[]
    for i in range(1,498):
        windows.append(dict(stageRunID=str(i),localLink="bound",windowStatus="verified",windowBoundsUptime=[i,i+1]))
    out=correlate(windows,path,dict(interface=1,handle=17,connectFrame=1,appLink="bound",
        anchors=[[0,1000],[250,1250],[500,1500]],uncertaintySeconds=.00001))
    assert len(out["windows"])==497 and all(w["status"]=="available" for w in out["windows"])
    assert out["rows"]["inputRows"]==rows and out["rows"]["boundAclRows"]==62499
    # From every eight frames exactly one is bound; the uncertainty may pull one endpoint in.
    assert all(124<=sum(w["interiorObserved"].values())<=125 for w in out["windows"])
    return dict(inputFrames=rows,boundFrames=out["rows"]["boundAclRows"],verifiedWindows=len(windows),bytes=path.stat().st_size)


def battery(directory):
    path=directory/"battery.ndjson"
    frame=bytes.fromhex((Path(__file__).parent/"fixtures/ant_bms_status.hex").read_text())
    base=dict(profile=PROFILE,rawStatusHex=frame.hex(),rawSHA256=hashlib.sha256(frame).hexdigest(),
              clockDomain="collector_monotonic",**decode_status(frame))
    count=40_000
    with path.open("w") as stream:
        for i in range(count):
            n=i//8+1
            row=dict(base,source=f"synthetic-{i%8}",sequence=n,timestampSec=n+.2,requestSubmittedUptime=n)
            if i%5==0:
                row["socPercent"]=99
            stream.write(json.dumps(row,separators=(",",":"))+"\n")
    out=analyze(path)
    assert len(out["sources"])==8 and out["counts"]["rawMismatch"]==count//5
    assert out["counts"]["observations"]==count-count//5
    return dict(inputRows=count,independentlyDecoded=out["counts"]["observations"],excluded=out["counts"]["rawMismatch"],bytes=path.stat().st_size)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case",choices=("hci","battery"))
    args=parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        start=time.monotonic()
        result={"hci":hci,"battery":battery}[args.case](Path(temp))
        print(json.dumps(dict(case=args.case,status="pass",wallSeconds=round(time.monotonic()-start,3),**result)))
