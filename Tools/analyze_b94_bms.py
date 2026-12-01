#!/usr/bin/env python3
"""Check normalized BMS samples and independently decode supported raw status evidence."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path

from analyze_b94_speed import parse, finite, percentile
from trace_ant_bms import PROFILE, decode_status

FIELDS={'voltageV':(0,300),'currentA':(-1000,1000),'socPercent':(0,100),'temperatureC':(-80,150),'cellVoltageV':(0,6)}


def analyze(path):
    path=Path(path)
    if path.is_symlink() or not path.is_file() or path.stat().st_size>128*1024*1024:
        raise ValueError("invalid or oversized input")
    counts=Counter()
    raw_requests={}
    uncertain_ticks=set()
    data={}
    with path.open("rb") as stream:
        for i in range(100001):
            line=stream.readline(65537)
            if not line:
                break
            if i==100000 or len(line)>65536:
                raise ValueError("input budget exceeded")
            try:
                row=parse(line)
            except (ValueError,UnicodeError,RecursionError):
                counts["invalidJSON"]+=1
                continue
            if not isinstance(row,dict):
                counts["invalidRecord"]+=1
                continue
            src,t,domain=row.get("source"),row.get("timestampSec"),row.get("clockDomain","unspecified")
            if not isinstance(src,str) or not 1<=len(src)<=64 or not finite(t) or not 0<=t<=5e9 or not isinstance(domain,str) or domain not in ("unspecified","collector_monotonic","unix_epoch"):
                counts["invalidSourceOrTime"]+=1
                continue
            values={}
            for k,(lo,hi) in FIELDS.items():
                v=row.get(k)
                if v is None:
                    counts[k+"Missing"]+=1
                elif not finite(v) or not lo<=v<=hi:
                    counts[k+"Invalid"]+=1
                else:
                    values[k]=v
            raw="rawStatusHex" in row or "rawSHA256" in row or row.get("profile")==PROFILE
            if raw:
                try:
                    blob=row.get("rawStatusHex")
                    if row.get("profile")!=PROFILE or not isinstance(blob,str) or len(blob)>530:
                        raise ValueError()
                    seq, submitted = row.get("sequence"), row.get("requestSubmittedUptime")
                    if type(seq) is not int or not 1 <= seq <= 100000 or not finite(submitted) or not 0 <= submitted <= t:
                        raise ValueError()
                    frame=bytes.fromhex(blob)
                    evidence=decode_status(frame)
                    if domain!="collector_monotonic" or hashlib.sha256(frame).hexdigest()!=row.get("rawSHA256") or any(row.get(k)!=v for k,v in evidence.items()) or set(values)-set(evidence):
                        raise ValueError()
                except ValueError:
                    counts["rawMismatch"]+=1
                    continue
            if not values:
                counts["noValidFields"]+=1
                continue
            key=(src,domain)
            if key not in data and len(data)>=128:
                raise ValueError("too many sources")
            if raw:
                request=(key,seq)
                observation=(t,row["rawSHA256"],submitted)
                previous=raw_requests.setdefault(request,observation)
                if previous != observation:
                    uncertain_ticks.add((key,previous[0]))
                    uncertain_ticks.add((key,t))
            ticks=data.setdefault(key,{})
            if t in ticks:
                counts["duplicateOrNonMonotonic"]+=1
            at_time=ticks.setdefault(t,{})
            for k,v in values.items():
                if k not in at_time:
                    at_time[k]=(v,raw)
                elif at_time[k] is not None:
                    old,confirmed=at_time[k]
                    at_time[k]=(v,confirmed or raw) if old==v else None
    sources=[]
    for ix,(key,ticks) in enumerate(sorted(data.items()),1):
        _,domain=key
        fields=defaultdict(list)
        backed=0
        for ts,tick in ticks.items():
            if (key,ts) in uncertain_ticks:
                counts["conflictedRequestTimestamps"]+=1
                continue
            if any(observation is not None for observation in tick.values()):
                counts["observations"]+=1
            for k,observation in tick.items():
                if observation is None:
                    counts["conflictingFields"]+=1
                else:
                    value,confirmed=observation
                    fields[k].append(value)
                    backed+=int(confirmed)
        sources.append(dict(sourceIndex=ix,clockDomain=domain,rawCorroboratedFields=backed,
                            fields={k:dict(samples=len(v),minimum=min(v),maximum=max(v),**percentile(v)) for k,v in fields.items()}))
    return dict(schema="B95-normalized-bms-analysis-v2",counts=dict(counts),sources=sources,
                warning="Source identity is local. CRC and field agreement support frame consistency. They do not establish battery health.")


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("file",type=Path)
    a=p.parse_args()
    try:
        print(json.dumps(analyze(a.file),indent=2,ensure_ascii=False,allow_nan=False))
    except (ValueError,OSError,TypeError) as e:
        p.exit(2,str(e)+"\n")
