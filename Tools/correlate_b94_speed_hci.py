#!/usr/bin/env python3
"""Offline comparison of app write/notify windows with own iPhone PacketLogger.
Explicit shared clock anchor and uncertainty required; aggregate only, no keys,
addresses, HCI bytes or identity inference. Multiple devices may share the log.
"""
import argparse,json,math,bisect
from pathlib import Path
from collections import Counter
from analyze_b94_speed import analyze,clock
from align_pklg_timeline import parse_pklg_metadata

def correlate(groups,records,anchor_epoch,anchor_uptime,uncertainty):
    if not all(type(x) in (int,float) and math.isfinite(x) for x in (anchor_epoch,anchor_uptime,uncertainty)) or not 0<=anchor_epoch<=5e9 or not clock(anchor_uptime) or not 0<=uncertainty<=2:
        raise ValueError('invalid explicit clock anchor or uncertainty (0–2s)')
    ordered=sorted((ts,typ,op or 'unclassified') for ts,typ,op in records if math.isfinite(ts))
    ts=[r[0] for r in ordered];output=[]
    for g in groups:
        w=g.get('windowBoundsUptime')
        if not isinstance(w,list) or len(w)!=2 or not all(map(clock,w)) or w[0]>=w[1]:continue
        start,end=(anchor_epoch+v-anchor_uptime for v in w)
        lo=bisect.bisect_left(ts,start-uncertainty);hi=bisect.bisect_right(ts,end+uncertainty)
        innerlo=bisect.bisect_left(ts,start+uncertainty);innerhi=bisect.bisect_right(ts,end-uncertainty)
        def counts(a,b):return dict(Counter(op for _,_,op in ordered[a:b] if op.startswith('ATT_')))
        covered = bool(ts) and ts[0] <= start-uncertainty and ts[-1] >= end+uncertainty
        visible = hi > lo
        output.append(dict(coverage='within_log_extent' if covered else 'partial' if visible else 'unobserved',stage=g['stage'],stageRunID=g['stageRunID'],appWindowSeconds=w[1]-w[0],appUniqueReplies=g['accepted'],candidateATT=counts(lo,hi) if visible or covered else None,innerATT=counts(innerlo,max(innerlo,innerhi)) if visible or covered else None,allCandidateHCIRecords=hi-lo))
    return dict(clockAnchor='operatorSupplied',uncertaintySeconds=uncertainty,windows=output,warning='Shared-device and same-window counts do not establish vehicle identity, frame equivalence, MTU, or exact RTT. Unclassified and unsupported channels remain unknown.')

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('stream_folder',type=Path);p.add_argument('pklg',type=Path);p.add_argument('--anchor-epoch',type=float,required=True);p.add_argument('--anchor-uptime',type=float,required=True);p.add_argument('--uncertainty',type=float,required=True);a=p.parse_args()
    try:
        speed=analyze(a.stream_folder);hci=parse_pklg_metadata(a.pklg)
        if hci['integrity_status']!='valid':raise ValueError('PKLG incomplete or changed; retain original, not used for verified counts')
        print(json.dumps(correlate(speed['groups'],hci['records'],a.anchor_epoch,a.anchor_uptime,a.uncertainty),ensure_ascii=False,indent=2,allow_nan=False))
    except (ValueError,OSError,KeyError,TypeError) as e:p.exit(2,str(e)+'\n')
if __name__=='__main__':main()
