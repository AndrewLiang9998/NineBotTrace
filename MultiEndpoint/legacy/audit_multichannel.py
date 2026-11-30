#!/usr/bin/env python3
"""Offline, read-only multi-channel coverage audit. No raw private BLE payloads or device addresses in output.
Operator ranges are intent only. PacketLogger ACL extent is not proven continuous radio coverage.
--offset is PKLG clock minus application epoch, verified for the session independently.
"""
import argparse, collections, datetime, json, math, pathlib, re
from audit_return_packets import records, acl_packets, iso, read_json_file, write_new_report


def avrcp_kind(payload):
    """AVCTP single packet, AVRCP PID, AV/C opcode and bounded operands only."""
    if len(payload) < 3 or ((payload[0] >> 2) & 3) != 0 or payload[0] & 1:
        return 'fragment_or_invalid_avctp', None
    if payload[1:3] != b'\x11\x0e':
        return 'other_profile', None
    if len(payload) < 6:
        return 'short_avc', None
    if payload[5] != 0x7c:
        return 'other_avc', None
    if len(payload) < 8 or len(payload) != 8 + payload[7]:
        return 'invalid_pass_through', None
    return 'pass_through_response' if payload[0] & 2 else 'pass_through_command', (payload[6] & 0x7f, bool(payload[6] & 0x80))


def extents(stats):
    merged = []
    for a,b in sorted((s['acl_first'],s['acl_last']) for s in stats if s['acl_first'] is not None):
        if merged and a <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(b,merged[-1][1]))
        else:
            merged.append((a,b))
    return merged


def coverage(spans, lo, hi):
    if not math.isfinite(lo) or not math.isfinite(hi) or hi <= lo:
        raise ValueError('invalid observation range')
    overlap = sum(max(0,min(hi,b)-max(lo,a)) for a,b in spans)
    hits = any(a < hi and b >= lo for a,b in spans)
    return {'acl_extent_overlap_seconds':round(overlap,3),
            'acl_extent_status': 'inside_observed_extent' if overlap >= hi-lo-1e-6 else 'partial_observed_extent' if overlap > 0 else 'point_or_boundary_only' if hits else 'outside_observed_extent',
            'continuous_capture_proven':False}


def lab_ranges(d):
    if d.get('schema')!='ReturnKeyLab-v2': raise ValueError('unsupported lab schema')
    cov=d.get('coverage',[])
    if not cov: return []
    start=min(c['startEpoch'] for c in cov);end=max(c['endEpoch'] for c in cov)
    if d.get('clockDiscontinuities',0): raise ValueError('lab clock discontinuity')
    rows=[]
    for g in d.get('groups',[]):
        if not g.get('valid') or g.get('status')!='confirmed':continue
        for w in g.get('windows',[]):
            if w.get('valid'): rows.append((f"{g['key']}/{g['pressPattern']}/{w['attempt']}",w['startEpoch'],w['endEpoch'],'operator_confirmed_window'))
    marks=sorted((e for e in d.get('events',[]) if e.get('source')=='manual' and e.get('phase')=='marker' and e.get('details',{}).get('scope')=='freeCapture' and start<=e['epochSeconds']<=end),key=lambda e:(e['epochSeconds'],e['id']))
    for i,m in enumerate(marks):
        lo=m['epochSeconds'];hi=marks[i+1]['epochSeconds'] if i+1<len(marks) else end
        if m['code'] in ('baseline','knownKey','physicalBack') and hi>lo: rows.append((m['code'],lo,hi,'operator_marker_only'))
    if len(rows)>1000: raise ValueError('too many ranges')
    return rows


def describe(rows):
    classic=collections.Counter(); att=collections.Counter(); media=collections.Counter(); passops=collections.Counter(); hid=collections.Counter(); le_dynamic=collections.Counter()
    for _,direction,_,link,cid,psm,p in rows:
        if link[0]=='classic':
            classic['unmapped' if psm is None else f'0x{psm:04x}']+=1
            if psm in (0x17,0x1b):
                kind,op=avrcp_kind(p) if psm==0x17 else ('avctp_browsing_unparsed',None)
                media[kind]+=1
                if op:passops[f'{kind}:0x{op[0]:02x}:{"release" if op[1] else "press"}']+=1
            if psm==0x13 and direction==3 and p[:1]==b'\xa1':
                hid[p[:3].hex() if len(p)==3 and p[1]==1 else f'other_report_length_{len(p)}']+=1
        elif link[0]=='le':
            if cid==4 and p: att[f'{"rx" if direction==3 else "tx"}:0x{p[0]:02x}']+=1
            elif cid>=0x40: le_dynamic[f'0x{cid:04x}']+=1
    return {'target_pdus':len(rows),'classic_psm_counts':dict(classic),'att_opcodes':dict(att),'avctp_categories':dict(media),'avrcp_pass_through_candidates':dict(passops),'classic_hid_reports':dict(hid),'le_dynamic_cids_unparsed':dict(le_dynamic),'physical_back_confirmed':False}


def run(paths,labs,classic,le,offset):
    rs,stats,dups=records(paths); pdus,timeline,errors=acl_packets(rs)
    target={('classic',classic.lower()),('le',le.lower())}; rows=[q for q in pdus if q[3] in target]; spans=extents(stats)
    out={'schema':'ReturnMultiChannelAudit-r2','clock_offset_pklg_minus_app':offset,'packetlogger':[{'file':s['file'],'records':s['records'],'acl_first':iso(s['acl_first']),'acl_last':iso(s['acl_last'])} for s in stats], 'duplicates':dups,'acl_parse_errors':errors,'target_all':describe(rows),'sessions':[],'physical_back_confirmed':False,'limitations':['ACL extent does not prove continuous capture or current connection state.','Target identity and clock offset must be independently verified.','ATT opcode counts do not decode private payloads or identify keys.','Dynamic LE CIDs are unparsed; no EATT/LE CoC or SDP association claims.','No simultaneous network capture evidence is inferred.']}
    for path in labs:
        d=read_json_file(path); ranges=[]
        for label,start,end,scope in lab_ranges(d):
            a,b=start+offset,end+offset
            x=[q for q in rows if a<=q[0]<b]
            ranges.append({'label':label,'scope':scope,'start_clock':iso(a),'end_clock':iso(b),**coverage(spans,a,b),**describe(x)})
        out['sessions'].append({'file':pathlib.Path(path).name,'ranges':ranges,'extent_status_counts':dict(collections.Counter(x['acl_extent_status'] for x in ranges))})
    return out


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--pklg',nargs='+',required=True);p.add_argument('--lab',nargs='+',required=True);p.add_argument('--classic',required=True);p.add_argument('--le',required=True);p.add_argument('--offset',type=float,required=True);p.add_argument('--output',required=True);a=p.parse_args()
    if not math.isfinite(a.offset) or abs(a.offset)>86400 or not all(re.fullmatch(r'(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}',x) for x in (a.classic,a.le)): p.error('invalid target or clock offset')
    if len(a.pklg)>12 or len(a.lab)>64:p.error('input count limit')
    try:
        out=run(a.pklg,a.lab,a.classic,a.le,a.offset);write_new_report(a.output,out)
    except (OSError,ValueError,KeyError,TypeError,IndexError,AttributeError,OverflowError) as e:p.exit(2,'Unable to audit supplied evidence: '+str(e)+'\n')

if __name__=='__main__':main()
