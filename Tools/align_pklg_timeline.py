#!/usr/bin/env python3
"""Mac-side offline aligner for NineBotTrace sanitized JSON + Apple PacketLogger (.pklg).

Strictly metadata-only: aligns PacketLogger record timestamps, HCI/ACL packet types,
fixed-channel ATT opcodes and standard Classic HID input metadata against NineBotTrace wizard timeline stages (baseline,
operation window, after-projection window). Never extracts or prints raw payload bytes,
keys, or device addresses.

Usage:
    python3 Tools/align_pklg_timeline.py --report diagnostic-summary.json --pklg bluetooth.pklg
"""
from __future__ import annotations

import argparse
import datetime
import json
import math
import struct
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from b50_media import wire_summary, observe_wire, sanitize_media_capture, correlate_marks
from b53_guided import correlate_guided

MAX_PKLG_BYTES = 128 * 1024 * 1024
MAX_PKLG_RECORDS = 300_000

PACKET_TYPES = {
    0x00: "HCI_CMD",
    0x01: "HCI_EVT",
    0x02: "ACL_TX",
    0x03: "ACL_RX",
    0x08: "SCO_TX",
    0x09: "SCO_RX",
    0x0A: "NEW_HCI_CMD",
    0x0B: "NEW_HCI_EVT",
    0x0C: "NEW_ACL_TX",
    0x0D: "NEW_ACL_RX",
}

ATT_OPCODES = {
    0x02: "ATT_EXCHANGE_MTU_REQ",
    0x03: "ATT_EXCHANGE_MTU_RSP",
    0x04: "ATT_FIND_INFO_REQ",
    0x08: "ATT_READ_BY_TYPE_REQ",
    0x09: "ATT_READ_BY_TYPE_RSP",
    0x0A: "ATT_READ_REQ",
    0x0B: "ATT_READ_RSP",
    0x10: "ATT_READ_BY_GROUP_TYPE_REQ",
    0x11: "ATT_READ_BY_GROUP_TYPE_RSP",
    0x12: "ATT_WRITE_REQ",
    0x13: "ATT_WRITE_RSP",
    0x1B: "ATT_NOTIFICATION",
    0x1D: "ATT_INDICATION",
    0x1E: "ATT_CONFIRMATION",
    0x52: "ATT_WRITE_CMD",
}


def _fmt_ts(epoch: Optional[float]) -> str:
    if epoch is None:
        return "未知"
    dt = datetime.datetime.fromtimestamp(epoch, tz=datetime.timezone.utc).astimezone()
    return dt.strftime("%Y-%m-%d %H:%M:%S")


def _classify_att_opcode(pkt_type: int, payload: bytes) -> Optional[str]:
    """Classify fixed-channel (CID 0x0004) ATT opcode from complete ACL packet metadata only.

    Matches Core/PacketLogger.swift strict checks: only raw ACL (0x02/0x03), non-fragmented,
    exact ACL and L2CAP lengths, fixed ATT CID 0x0004.
    """
    if pkt_type not in (0x02, 0x03) or len(payload) < 9:
        return None
    handle_flags, acl_len = struct.unpack_from("<HH", payload, 0)
    pb_flag = (handle_flags >> 12) & 0x03
    if pb_flag == 0x01:  # continuation fragment
        return None
    if acl_len != len(payload) - 4 or acl_len < 5:
        return None
    l2cap_len, cid = struct.unpack_from("<HH", payload, 4)
    if cid != 0x0004 or l2cap_len != acl_len - 4 or l2cap_len < 1:
        return None
    opcode = payload[8]
    return ATT_OPCODES.get(opcode, f"ATT_0x{opcode:02X}")


def _generation_boundary(typ, data):
    if typ == 0xfe or (typ == 0 and data == b'\x03\x0c\x00'):
        return "all"
    if typ != 1:
        return None
    # A reset completion may be absent, and a malformed event may conceal a
    # connection boundary. Neither permits channel or fragment state to carry on.
    if len(data) < 2 or data[1] != len(data)-2:
        return "all"
    if data[:2] == b'\x10\x01':
        return "all"
    if len(data) == 6 and data[0] == 0x0e and data[3:6] == b'\x03\x0c\x00':
        return "all"
    if len(data) >= 6 and data[2] == 0 and data[:2] in (b'\x05\x04', b'\x03\x0b'):
        return struct.unpack_from('<H',data,3)[0] & 0xfff
    if len(data) >= 6 and data[0] == 0x3e and data[3] == 0 and (data[2],data[1]) in ((1,19),(10,31)):
        return struct.unpack_from('<H',data,4)[0] & 0xfff
    return None


class ACLAssembler:
    """At most 64 incomplete direction/handle streams; max 65535-byte L2CAP SDU."""
    def __init__(self):
        self.pending = {}
        self.counts = dict.fromkeys(('complete','reassembled','fragmentStarts','continuations','discarded','malformed','limitDrops'),0)

    def discard(self,key):
        if self.pending.pop(key,None) is not None:
            self.counts['discarded'] += 1

    def observe(self,typ,data):
        boundary = _generation_boundary(typ,data)
        if boundary is not None:
            for key in list(self.pending):
                if boundary == 'all' or key[0] == boundary:
                    self.discard(key)
        if typ not in (2,3):
            return None
        if len(data)<4:
            self.counts['malformed']+=1
            return None
        flags,n=struct.unpack_from('<HH',data)
        key=(flags&0xfff,typ);pb=(flags>>12)&3
        if n!=len(data)-4:
            self.counts['malformed']+=1;self.discard(key)
            return None
        body=data[4:]
        if pb==1:
            self.counts['continuations']+=1
            pending=self.pending.get(key)
            if pending is None:
                self.counts['discarded']+=1
                return None
            expected,buffer=pending
            if not body or len(body)>expected-len(buffer):
                self.counts['malformed']+=1;self.discard(key)
                return None
            buffer.extend(body)
            if len(buffer)<expected:
                return None
            del self.pending[key];body=bytes(buffer);self.counts['reassembled']+=1
        else:
            self.discard(key)
            if len(body)<4:
                self.counts['malformed']+=1
                return None
            expected=int.from_bytes(body[:2],'little')+4
            if len(body)>expected:
                self.counts['malformed']+=1
                return None
            if len(body)<expected:
                self.counts['fragmentStarts']+=1
                if len(self.pending)>=64:
                    self.counts['limitDrops']+=1
                else:
                    self.pending[key]=(expected,bytearray(body))
                return None
        self.counts['complete']+=1
        return (key[0],typ,int.from_bytes(body[2:4],'little'),body[4:])

    def diagnostics(self):
        return dict(self.counts,pending=len(self.pending))


class ClassicHIDObserver:
    """Confirm only matched successful L2CAP HID Interrupt channel setup.
    No exported payload, device identifier, or key. Unknown channels stay candidates.
    """
    def __init__(self):
        self.pending = {}
        self.channels = {}
        self.media_channels = {}
        self.media_wire = wire_summary()
        self.media_sample_epochs = []
        self.assembler = ACLAssembler()
        self.last_sdu = None
        self.source_aliases = {};self.channel_aliases = {};self.patterns = {};self.last_payloads = {}
        self.record_count = 0;self.first_hid_time = None;self.hid_details = [];self.sample_epochs = []
        self.evidence = {'hidSamples':[],'omittedHIDSamples':0,'sourceCount':0,'channelCount':0,'patternCount':0}

    def remove_channel(self,key):
        peer=self.channels.pop(key,None)
        media_peer=self.media_channels.pop(key,None)
        for item in (key,peer,media_peer):
            if item is None:continue
            self.channels.pop(item,None);self.media_channels.pop(item,None)
            alias=self.channel_aliases.pop(item,None)
            if alias is not None:self.last_payloads.pop(alias,None)

    def observe(self, typ, data, epoch=None):
        self.record_count+=1
        boundary=_generation_boundary(typ,data)
        if boundary=='all':
            self.pending.clear();self.channels.clear();self.media_channels.clear();self.source_aliases.clear();self.channel_aliases.clear();self.last_payloads.clear()
        elif boundary is not None:
            self.pending={k:v for k,v in self.pending.items() if k[0]!=boundary}
            for key in set(self.channels)|set(self.media_channels)|set(self.channel_aliases):
                if key[0]==boundary:self.remove_channel(key)
            self.source_aliases.pop(boundary,None)
        self.last_sdu=self.assembler.observe(typ,data)
        if self.last_sdu is None:
            return None
        handle,_,cid,data=self.last_sdu
        reverse=5-typ
        if cid == 1:
            i = 0
            while i+4 <= len(data):
                code, ident, length = struct.unpack_from("<BBH", data, i)
                start = i+4
                if start+length > len(data):
                    break
                if code == 2 and length == 4:
                    key = (handle, typ, ident)
                    self.pending.pop(key, None)
                    psm, source = struct.unpack_from("<HH", data, start)
                    if source >= 0x40:
                        if len(self.pending) >= 4096:
                            self.pending.clear()
                        self.pending[key] = (psm,source)
                elif code == 3 and length == 8:
                    key = (handle, reverse, ident)
                    dest, source, result, _ = struct.unpack_from("<HHHH", data, start)
                    setup=self.pending.get(key)
                    if setup is not None and setup[1] == source:
                        if result == 0 and dest >= 0x40:
                            a,b=(handle,reverse,dest),(handle,typ,source)
                            self.remove_channel(a);self.remove_channel(b)
                            if len(self.channels) >= 8192:
                                self.channels.clear()
                            if setup[0]==0x13:
                                self.channels[a]=b;self.channels[b]=a
                            if setup[0]==0x17:
                                if len(self.media_channels)>=8192:self.media_channels.clear()
                                self.media_channels[a]=b;self.media_channels[b]=a
                        if result != 1:
                            self.pending.pop(key, None)
                elif code==1 and length>=2:
                    self.pending.pop((handle,reverse,ident),None)
                elif code in (6, 7) and length == 4:
                    dest, source = struct.unpack_from("<HH", data, start)
                    request_direction = typ if code == 6 else reverse
                    a,b=(handle,request_direction,dest),(handle,5-request_direction,source)
                    if self.channels.get(a)==b or self.media_channels.get(a)==b:self.remove_channel(a)
                i = start+length
            return None
        if (handle,typ,cid) in self.media_channels:
            if observe_wire(self.media_wire,self.record_count,typ==3,data):self.media_sample_epochs.append(epoch)
            return None
        if typ == 3 and cid >= 0x40 and len(data) >= 2 and data[0] == 0xa1:
            key=(handle,typ,cid);kind="confirmed" if key in self.channels else "candidate"
            self._record_sample(key,data[1:],kind,epoch)
            return kind
        return None

    def _record_sample(self,key,data,kind,epoch):
        for mapping,item,field,limit in ((self.source_aliases,key[0],'sourceCount',256),(self.channel_aliases,key,'channelCount',1024)):
            if item not in mapping and self.evidence[field]<limit:
                self.evidence[field]+=1;mapping[item]=self.evidence[field]
        source=self.source_aliases.get(key[0],0);channel=self.channel_aliases.get(key,0)
        pattern=0;changed=None
        if channel and len(data)<=256:
            if channel in self.last_payloads:changed=self.last_payloads[channel]!=data
            self.last_payloads[channel]=bytes(data);pkey=(channel,bytes(data))
            if pkey not in self.patterns and self.evidence['patternCount']<512:
                self.evidence['patternCount']+=1;self.patterns[pkey]=self.evidence['patternCount']
            pattern=self.patterns.get(pkey,0)
        elif channel:self.last_payloads.pop(channel,None)
        relative=None
        if epoch is not None and math.isfinite(epoch):
            if self.first_hid_time is None:self.first_hid_time=epoch
            delta=epoch-self.first_hid_time
            if abs(delta)<=604800:relative=delta
        self.hid_details.append((epoch,kind,source))
        if len(self.evidence['hidSamples'])<512:
            sample={'recordIndex':self.record_count,'sourceAlias':source,'channelAlias':channel,'patternAlias':pattern,
                    'confirmed':kind=='confirmed','payloadBytes':len(data)}
            if changed is not None:sample['changed']=changed
            if relative is not None:sample['relativeSeconds']=relative
            self.evidence['hidSamples'].append(sample);self.sample_epochs.append(epoch)
        else:self.evidence['omittedHIDSamples']+=1

    def protocol_evidence(self):
        return dict(self.evidence,acl=self.assembler.diagnostics(),mediaWire=self.media_wire)


def _finite_number(value):
    return isinstance(value,(int,float)) and not isinstance(value,bool) and math.isfinite(value)


def _session_spec(report):
    """Mirror B49 evidence eligibility. Legacy wall-only timelines stay unverified."""
    omitted=report.get('omittedEvents',0)
    if report.get('clockValid') is not True or not isinstance(omitted,int) or isinstance(omitted,bool) or omitted!=0:
        return None,'invalid_clock_or_omitted_events'
    operation=report.get('operationEvidence') or {}
    if not isinstance(operation,dict):return None,'invalid_operation_evidence'
    if operation.get('simulated') is True or any(isinstance(report.get(k),dict) and report[k].get('status')=='simulated' for k in ('beforeQuality','afterQuality')):
        return None,'simulated_session'
    timeline=report.get('timeline')
    if not isinstance(timeline,list) or not 1<=len(timeline)<=256:
        return None,'invalid_timeline'
    if any(not isinstance(e,dict) or not isinstance(e.get('stage'),str) or not _finite_number(e.get('epochSeconds')) for e in timeline):
        return None,'invalid_timeline'
    if any(a['epochSeconds']>b['epochSeconds'] for a,b in zip(timeline,timeline[1:])):
        return None,'nonmonotonic_timeline'
    starts=[e for e in timeline if e['stage']=='baselineStart'];ends=[e for e in timeline if e['stage']=='observationDone']
    if not starts or not ends:return None,'missing_window'
    anchor,end=starts[-1],ends[-1];start=anchor['epochSeconds'];end_epoch=end['epochSeconds']
    if not 0<end_epoch-start<=900:return None,'window_duration_out_of_range'
    has_elapsed=all('elapsedSeconds' in e for e in timeline)
    if any('elapsedSeconds' in e for e in timeline) and not has_elapsed:return None,'incomplete_elapsed_clock'
    if has_elapsed:
        if any(not _finite_number(e['elapsedSeconds']) or e['elapsedSeconds']<0 for e in timeline):return None,'invalid_elapsed_clock'
        if any(a['elapsedSeconds']>b['elapsedSeconds'] for a,b in zip(timeline,timeline[1:])):return None,'nonmonotonic_elapsed_clock'
        origin=start-anchor['elapsedSeconds']
        if any(abs(e['epochSeconds']-origin-e['elapsedSeconds'])>5 for e in timeline):return None,'clock_disagreement'
    else:origin=start
    probe=operation.get('inputProbe') or {};marks=probe.get('marks',[]) if isinstance(probe,dict) else None
    if not isinstance(marks,list) or len(marks)>64 or any(not isinstance(m,dict) or not _finite_number(m.get('elapsedSeconds')) or not 0<=m['elapsedSeconds']<900 or m.get('expected') not in ('up','down','left','right','enter','escape','space') for m in marks):
        return None,'invalid_manual_marks'
    if any(a['elapsedSeconds']>b['elapsedSeconds'] for a,b in zip(marks,marks[1:])):return None,'nonmonotonic_manual_marks'
    return {'start':start,'end':end_epoch,'origin':origin,'timeline':timeline,'marks':marks,'operation':operation,'eligible':has_elapsed},('eligible' if has_elapsed else 'legacy_missing_elapsed_clock')


def _capture_state(spec,epoch):
    capture=spec['operation'].get('inputCapture')
    if not isinstance(capture,dict) or capture.get('schemaVersion')!=1 or capture.get('omittedIntervals')!=0:return 'unknown'
    intervals=capture.get('intervals')
    if not isinstance(intervals,list) or len(intervals)>128:return 'unknown'
    previous=0
    for interval in intervals:
        if not isinstance(interval,dict):return 'unknown'
        start,end=interval.get('startSeconds'),interval.get('endSeconds')
        if not _finite_number(start) or not 0<=start<900 or start<previous:return 'unknown'
        if end is None:
            if interval is not intervals[-1]:return 'unknown'
        elif not _finite_number(end) or not start<=end<=900:return 'unknown'
        reasons=('active','baseline','afterObservation','inactive','background','notVisible','sessionStopped','expired','storageError','reconnecting')
        if interval.get('state') not in ('listening','paused') or interval.get('reason') not in reasons or (interval['state']=='listening')!=(interval.get('reason')=='active'):return 'unknown'
        previous=end if end is not None else 900
    elapsed=epoch-spec['origin']
    for interval in intervals:
        end=interval.get('endSeconds')
        if end is not None and interval['startSeconds']<=elapsed<end:
            return interval['state']
    return 'unknown'


def hid_timeline(report, records, clock_offset):
    """Unpadded full observation window; no double counting at phase boundaries."""
    result = {"confirmed": 0, "candidate": 0, "by_lifecycle": {"foreground": 0, "background": 0, "unknown": 0},
              "clock_offset_seconds": clock_offset, "alignment_valid": False, "first_confirmed_unix": None, "last_confirmed_unix": None}
    spec,reason=_session_spec(report);result['eligibility_reason']=reason
    result['by_capture']={'listening':0,'paused':0,'unknown':0}
    if spec is None or not _finite_number(clock_offset):return result
    stages=[(e['epochSeconds']+clock_offset,e['stage']) for e in spec['timeline']]
    start,end=spec['start']+clock_offset,spec['end']+clock_offset
    result["alignment_valid"] = spec['eligible']
    for ts, kind in records:
        if not start <= ts < end:
            continue
        result[kind] += 1
        if kind == "confirmed":
            life = "foreground"
            for epoch, stage in stages:
                if epoch < start: continue
                if epoch > ts: break
                if stage == "leftForeground": life = "background"
                elif stage == "returnedForeground": life = "foreground"
                elif stage in ("interrupted", "reopenedAfterBackground"): life = "unknown"
            result["by_lifecycle"][life] += 1
            result['by_capture'][_capture_state(spec,ts-clock_offset) if spec['eligible'] else 'unknown']+=1
            lo,hi = result["first_confirmed_unix"],result["last_confirmed_unix"]
            result["first_confirmed_unix"] = ts if lo is None else min(lo, ts)
            result["last_confirmed_unix"] = ts if hi is None else max(hi, ts)
    return result


def project_protocol_evidence(report,meta,clock_offset):
    evidence=meta.get('protocol_evidence')
    if not isinstance(evidence,dict):return None
    result={**evidence,'hidSamples':[dict(x) for x in evidence['hidSamples']]}
    if isinstance(evidence.get('mediaWire'),dict):
        result['mediaWire']={**evidence['mediaWire'],'samples':[dict(x) for x in evidence['mediaWire']['samples']]}
    if meta.get('truncated') is True:return result
    spec,_=_session_spec(report)
    if spec is None or not spec['eligible'] or not _finite_number(clock_offset) or int(clock_offset)!=clock_offset or not -50400<=clock_offset<=50400:
        return result
    for sample,epoch in zip(result['hidSamples'],meta.get('hid_sample_epochs',[])):
        if epoch is None:continue
        t=epoch-clock_offset;elapsed=t-spec['origin']
        sample['windows']=([{'offsetSeconds':int(clock_offset),'elapsedSeconds':elapsed,'captureState':_capture_state(spec,t)}]
                           if spec['start']<=t<spec['end'] and 0<=elapsed<900 else [])
    for sample,epoch in zip(result.get('mediaWire',{}).get('samples',[]),meta.get('media_sample_epochs',[])):
        if epoch is None:continue
        t=epoch-clock_offset;elapsed=t-spec['origin']
        sample['positions']=([{'offsetSeconds':int(clock_offset),'elapsedSeconds':elapsed}] if spec['start']<=t<spec['end'] and 0<=elapsed<900 else [])
    if spec['marks']:
        checks=[]
        for index,mark in enumerate(spec['marks']):
            item={'markIndex':index,'offsetSeconds':int(clock_offset),'matchedReports':0,'sourceAliases':[],'omittedSourceAliases':0}
            sources=set();nearest=None
            for epoch,_,source in meta.get('hid_details',[]):
                if epoch is None:continue
                delta=epoch-clock_offset-spec['origin']-mark['elapsedSeconds']
                if abs(delta)<=2:
                    item['matchedReports']+=1;sources.add(source)
                    if nearest is None or abs(delta)<abs(nearest):nearest=delta
            if nearest is not None:item['nearestDeltaSeconds']=nearest
            item['sourceAliases']=sorted(sources)[:16];item['omittedSourceAliases']=max(0,len(sources)-16)
            checks.append(item)
        result['markChecks']=checks
    return result


def parse_pklg_metadata(path: Path) -> Dict[str, Any]:
    """Stream-parse Apple PacketLogger (.pklg) into metadata records (timestamp, type, ATT opcode)."""
    initial = path.stat();size = initial.st_size
    if path.is_symlink() or not path.is_file():
        raise ValueError("仅检查普通本地文件。")
    if size < 13:
        raise ValueError(f"PKLG 文件过小（{size} 字节），不是有效 PacketLogger 文件。")
    if size > MAX_PKLG_BYTES:
        raise ValueError(f"PKLG 文件超过 128 MiB 上限（{size} 字节）。")

    records: List[Tuple[float, str, Optional[str]]] = []
    endian: Optional[str] = None
    hid_observer = ClassicHIDObserver()
    hid_records = []
    truncated = False
    integrity_status = 'valid'

    with path.open("rb") as f:
        while True:
            if f.tell() >= size:
                break
            if len(records) >= MAX_PKLG_RECORDS:
                truncated = True;integrity_status = 'record_limit';break
            len_bytes = f.read(4)
            if not len_bytes:
                break
            if len(len_bytes) < 4:
                truncated = True
                break
            if endian is None:
                be = struct.unpack(">I", len_bytes)[0]
                le = struct.unpack("<I", len_bytes)[0]
                if 9 <= be <= 65535:
                    endian = ">"
                elif 9 <= le <= 65535:
                    endian = "<"
                else:
                    raise ValueError("无法识别 PKLG 记录长度字节序，文件可能已损坏或非 Apple .pklg 格式。")
            rec_len = struct.unpack(endian + "I", len_bytes)[0]
            if not (9 <= rec_len <= 65535):
                truncated = True
                break
            if f.tell()+rec_len > size:
                truncated = True
                break
            body = f.read(rec_len)
            if len(body) < rec_len:
                truncated = True
                break
            ts_sec, ts_usec = struct.unpack_from(endian + "II", body, 0)
            if ts_usec >= 1_000_000:
                truncated = True
                break
            pkt_type = body[8]
            payload = body[9:]
            ts = float(ts_sec) + float(ts_usec) / 1_000_000.0
            type_name = PACKET_TYPES.get(pkt_type, f"TYPE_0x{pkt_type:02X}")
            hid = hid_observer.observe(pkt_type, payload,epoch=ts)
            sdu = hid_observer.last_sdu
            att_op = ATT_OPCODES.get(sdu[3][0],f"ATT_0x{sdu[3][0]:02X}") if sdu is not None and sdu[2] == 4 and sdu[3] else None
            records.append((ts, type_name, att_op))
            if hid: hid_records.append((ts, hid))

    try:
        final=path.stat()
        if final.st_size!=size or final.st_mtime_ns!=initial.st_mtime_ns:
            truncated=True;integrity_status='source_changed'
    except OSError:
        truncated=True;integrity_status='source_changed'
    if truncated and integrity_status=='valid':integrity_status='truncated_or_invalid_record'

    return {
        "file": path.name,
        "bytes": size,
        "endian": "big" if endian == ">" else "little",
        "record_count": len(records),
        "truncated": truncated,
        "integrity_status": integrity_status,
        "min_ts": min((r[0] for r in records), default=None),
        "max_ts": max((r[0] for r in records), default=None),
        "records": records,
        "hid_records": hid_records,
        "protocol_evidence": hid_observer.protocol_evidence(),
        "hid_details": hid_observer.hid_details,
        "hid_sample_epochs": hid_observer.sample_epochs,
        "media_sample_epochs": hid_observer.media_sample_epochs,
    }


def extract_stage_windows(report: Dict[str, Any], pad_seconds: float = 5.0) -> List[Dict[str, Any]]:
    """Build [start, end] wall-clock windows from NineBotTrace timeline stages.

    Handles interrupted/retried stages by pairing the latest start before each completion stage.
    """
    timeline = [
        (ev.get("stage"), float(ev["epochSeconds"]))
        for ev in (report.get("timeline") or [])
        if isinstance(ev, dict) and isinstance(ev.get("stage"), str) and _finite_number(ev.get("epochSeconds"))
    ]

    def last_before(target_stage: str, before_ts: Optional[float] = None) -> Optional[float]:
        matches = [ts for st, ts in timeline if st == target_stage and (before_ts is None or ts <= before_ts)]
        return matches[-1] if matches else None

    baseline_done = last_before("baselineDone")
    baseline_start = last_before("baselineStart", baseline_done) if baseline_done is not None else last_before("baselineStart")
    obs_done = last_before("observationDone")
    finishes=[(last_before(stage,obs_done),stage) for stage in ('userVisible','userMissing','userProjectionSkipped')]
    finish=max((x for x in finishes if x[0] is not None),default=(None,None),key=lambda x:x[0])
    op_end,finish_stage=finish

    windows: List[Dict[str, Any]] = []
    if baseline_start is not None and baseline_done is not None and baseline_done >= baseline_start:
        windows.append({
            "name": "冷车基线窗",
            "key": "baseline",
            "start": baseline_start - pad_seconds,
            "end": baseline_done + pad_seconds,
        })

    if baseline_done is not None and op_end is not None and op_end >= baseline_done:
        windows.append({
            "name": "车把专项操作窗" if finish_stage=="userProjectionSkipped" else "操作窗",
            "key": "operation",
            "start": baseline_done - pad_seconds,
            "end": op_end + pad_seconds,
        })

    if op_end is not None and obs_done is not None and obs_done >= op_end:
        windows.append({
            "name": "按键测试后复测窗" if finish_stage=="userProjectionSkipped" else "投屏后复测窗",
            "key": "after",
            "start": op_end - pad_seconds,
            "end": obs_done + pad_seconds,
        })

    if not windows and timeline:
        epochs = [ts for _, ts in timeline]
        windows.append({
            "name": "整轮观察窗",
            "key": "full",
            "start": min(epochs) - pad_seconds,
            "end": max(epochs) + pad_seconds,
        })
    return windows


def align_report_with_pklg(
    report: Dict[str, Any],
    pklg_meta: Dict[str, Any],
    pad_seconds: float = 5.0,
    clock_offset: float = 0.0,
) -> Dict[str, Any]:
    """Align PKLG metadata records into each NineBotTrace timeline window."""
    windows = extract_stage_windows(report, pad_seconds=pad_seconds)
    records = pklg_meta["records"]

    aligned_windows: List[Dict[str, Any]] = []
    for win in windows:
        w_start = win["start"] + clock_offset
        w_end = win["end"] + clock_offset
        type_counts: Counter = Counter()
        att_counts: Counter = Counter()
        total = 0
        for ts, pkt_type, att_op in records:
            if w_start <= ts <= w_end:
                total += 1
                type_counts[pkt_type] += 1
                if att_op:
                    att_counts[att_op] += 1
        aligned_windows.append({
            "key": win["key"],
            "name": win["name"],
            "start_unix": w_start,
            "end_unix": w_end,
            "duration_sec": round(max(0.0, w_end - w_start), 2),
            "total_records": total,
            "packet_types": dict(sorted(type_counts.items())),
            "att_opcodes": dict(sorted(att_counts.items())),
        })

    by_key = {w["key"]: w for w in aligned_windows}
    delta: Dict[str, Any] = {}
    if "baseline" in by_key and "operation" in by_key:
        b = by_key["baseline"]
        o = by_key["operation"]
        b_acl = b["packet_types"].get("ACL_TX", 0) + b["packet_types"].get("ACL_RX", 0)
        o_acl = o["packet_types"].get("ACL_TX", 0) + o["packet_types"].get("ACL_RX", 0)
        b_att = sum(b["att_opcodes"].values())
        o_att = sum(o["att_opcodes"].values())
        delta = {
            "baseline_records": b["total_records"],
            "operation_records": o["total_records"],
            "acl_delta": o_acl - b_acl,
            "att_delta": o_att - b_att,
            "baseline_att_per_second": round(b_att / b["duration_sec"], 3) if b["duration_sec"] > 0 else None,
            "operation_att_per_second": round(o_att / o["duration_sec"], 3) if o["duration_sec"] > 0 else None,
        }

    total_matched = sum(w["total_records"] for w in aligned_windows)
    overlap_warning = None
    if pklg_meta["record_count"] > 0 and total_matched == 0 and aligned_windows:
        overlap_warning = (
            f"PKLG 时间范围（{_fmt_ts(pklg_meta['min_ts'])} ~ {_fmt_ts(pklg_meta['max_ts'])}）"
            f"与报告时间线（{_fmt_ts(aligned_windows[0]['start_unix'])} ~ {_fmt_ts(aligned_windows[-1]['end_unix'])}）无重叠，"
            "请确认是否选错日志，或使用 --clock-offset 校正时钟偏移。"
        )

    hid_alignment = hid_timeline(report, pklg_meta.get("hid_records", []), clock_offset)
    # A valid timeline is not evidence that the chosen file covers it.
    full_windows = extract_stage_windows(report, pad_seconds=0.0)
    matched = any(w["start"]+clock_offset <= ts < w["end"]+clock_offset for w in full_windows for ts,_,_ in records)
    hid_alignment["records_overlap"] = matched
    hid_alignment["source_truncated"] = pklg_meta["truncated"]
    if not matched or pklg_meta["truncated"]:
        hid_alignment["alignment_valid"] = False
    protocol=project_protocol_evidence(report,pklg_meta,clock_offset)
    spec,_=_session_spec(report)
    live=None;media_error=None
    raw=(report.get("operationEvidence") or {}) if isinstance(report.get("operationEvidence"),dict) else {}
    if "mediaCapture" in raw:
        try:
            if raw.get("simulated") is True:raise ValueError("simulated")
            live=sanitize_media_capture(raw["mediaCapture"])
        except ValueError:media_error="invalid_media_metadata"
    media_associations=None
    if spec and spec["eligible"] and hid_alignment["alignment_valid"] and protocol and not media_error and _finite_number(clock_offset) and int(clock_offset)==clock_offset and -50400<=clock_offset<=50400:
        media_associations=correlate_marks(spec["marks"],live,protocol.get("mediaWire"),int(clock_offset))
    return {
        "tool": report.get("tool"),
        "clock_valid": report.get("clockValid"),
        "outcome": report.get("outcome"),
        "vehicle_profile": report.get("vehicleProfile"),
        "before_interfaces": (report.get("before") or {}).get("interfaces"),
        "after_interfaces": (report.get("after") or {}).get("interfaces"),
        "pklg_summary": {
            "file": pklg_meta["file"],
            "bytes": pklg_meta["bytes"],
            "endian": pklg_meta["endian"],
            "record_count": pklg_meta["record_count"],
            "truncated": pklg_meta["truncated"],
            "integrity_status": pklg_meta.get("integrity_status", "valid" if not pklg_meta["truncated"] else "truncated"),
            "min_ts": pklg_meta["min_ts"],
            "max_ts": pklg_meta["max_ts"],
        },
        "windows": aligned_windows,
        "classic_hid_in_observation": hid_alignment,
        "classic_hid_full_file": dict(Counter(kind for _,kind in pklg_meta.get("hid_records", []))),
        "protocol_evidence": protocol,
        "media_mark_associations":media_associations,
        "guided_key_associations":correlate_guided(report,pklg_meta,spec,clock_offset,hid_alignment["alignment_valid"]),
        "media_metadata_error":media_error,
        "protocol_note": "有界ACL重组：最多64条未完成流、每条65535字节L2CAP载荷；样本最多512，模式编号不解码物理键；手动标记关联仅为±2秒邻近，不证明因果。别名仅单文件有效，不跨旋转文件合并。",
        "window_note": "扩展阶段窗可能重叠；不可将各窗总量相加。HID 仅按不扩展的整轮时间窗计算。",
        "operation_vs_baseline_delta": delta,
        "overlap_warning": overlap_warning,
    }


def format_markdown(result: Dict[str, Any]) -> str:
    lines: List[str] = ["# NineBotTrace × PacketLogger (.pklg) 时间线对齐报告", ""]
    vp = result.get("vehicle_profile") or {}
    if vp:
        lines.append(
            f"- **车型与仪表**：{vp.get('series', '未知')} / {vp.get('dashboardSize', '未知')} "
            f"(备注: {vp.get('modelNote') or '无'}, 固件: {vp.get('firmwareNote') or '无'}, "
            f"支持投屏: {vp.get('supportsProjection')})"
        )
    lines.append(f"- **用户确认结果**：`{result.get('outcome')}` · 时钟有效：`{result.get('clock_valid')}`")
    b_if = result.get("before_interfaces")
    a_if = result.get("after_interfaces")
    if b_if or a_if:
        lines.append(f"- **热点/网卡快照**：冷车 `{b_if}` → 投屏后 `{a_if}`")
    ps = result["pklg_summary"]
    lines.append(
        f"- **PKLG 文件**：`{ps['file']}`（{ps['bytes']} 字节，{ps['record_count']} 条记录，"
        f"字节序 {ps['endian']}，截断={ps['truncated']}，时间 {_fmt_ts(ps.get('min_ts'))} ~ {_fmt_ts(ps.get('max_ts'))}）"
    )
    hid = result.get("classic_hid_in_observation", {})
    lines.append(f"- **经典 HID 离线证据**：全文件 {result.get('classic_hid_full_file', {})}；整轮窗口已确认通道 {hid.get('confirmed', 0)}，未知通道候选 {hid.get('candidate', 0)}，前后台 {hid.get('by_lifecycle', {})}；人工时钟偏移 {hid.get('clock_offset_seconds', 0)} 秒，时间线结构可用 {hid.get('alignment_valid', False)}。不是实时回调或物理键映射。")
    lines.append(f"- **实际输入监听覆盖**：{hid.get('by_capture', {})}；资格检查：{hid.get('eligibility_reason', 'unknown')}。缺失或截断的监听区间按未知处理，前台不自动等同正在监听。")
    protocol=result.get('protocol_evidence')
    if protocol:
        lines.append(f"- **重组与样本覆盖**：{protocol.get('acl', {})}；保留匿名HID样本 {len(protocol.get('hidSamples', []))}，省略 {protocol.get('omittedHIDSamples', 0)}。")
        lines.append("- "+result.get('protocol_note',''))
        if "mediaWire" in protocol:
            wire=protocol["mediaWire"];lines.append(f"- **已协商 AVCTP 通道媒体分类**：{wire['counts']}；省略样本 {wire['omitted']}。查询及响应不是物理按键。")
    if result.get("media_mark_associations") is not None:
        lines.append("- **多通道时间邻近**：详见 JSON 的 media_mark_associations；不是按键映射或去重依据。")
    if result.get("media_metadata_error"):lines.append("- 媒体字段校验失败；不进行关联。")
    if protocol:
        for mark in protocol.get('markChecks',[]):
            lines.append(f"- **手动标记 {mark['markIndex']+1} 的邻近报告**：±2秒内 {mark['matchedReports']} 条；最近偏差 {mark.get('nearestDeltaSeconds', '无匹配')} 秒。仅为时间邻近，不自动建立键位映射。")
    lines.append("- " + result.get("window_note", ""))
    if result.get("overlap_warning"):
        lines.append(f"- **时间重叠警告**：{result['overlap_warning']}")
    lines.append("")
    lines.append("| 阶段窗口 | 时长(s) | 总记录 | HCI/ACL 分类 | ATT 元数据计数 |")
    lines.append("|---|---:|---:|---|---|")
    for w in result["windows"]:
        pt = ", ".join(f"{k}:{v}" for k, v in w["packet_types"].items()) or "无"
        att = ", ".join(f"{k}:{v}" for k, v in w["att_opcodes"].items()) or "无"
        lines.append(f"| {w['name']} | {w['duration_sec']} | {w['total_records']} | {pt} | {att} |")
    delta = result.get("operation_vs_baseline_delta") or {}
    if delta:
        lines.append("")
        lines.append(
            f"**操作窗 vs 冷车基线增量**：总记录 {delta['baseline_records']} → {delta['operation_records']}，"
            f"ACL 增量 `{delta['acl_delta']:+d}`，ATT 元数据增量 `{delta['att_delta']:+d}`；ATT 每秒 {delta['baseline_att_per_second']} → {delta['operation_att_per_second']}。原始总量受窗口时长影响。"
        )
    return "\n".join(lines)


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="将 NineBotTrace 脱敏 JSON 时间线与 Apple .pklg 日志做离线元数据对齐分析")
    ap.add_argument("--report", required=True, type=Path, help="NineBotTrace 导出的 diagnostic-summary.json")
    ap.add_argument("--pklg", required=True, type=Path, help="Apple 官方蓝牙日志导出的 .pklg 文件")
    ap.add_argument("--pad-seconds", type=float, default=5.0, help="每个阶段窗口前后扩展秒数（默认 5.0）")
    ap.add_argument("--clock-offset", type=float, default=0.0, help="手动时钟偏移校正秒数（默认 0.0）")
    ap.add_argument("--json", action="store_true", help="输出结构化 JSON 而非 Markdown 报告")
    args = ap.parse_args(argv)

    if not math.isfinite(args.clock_offset) or not math.isfinite(args.pad_seconds) or not 0 <= args.pad_seconds <= 60:
        ap.error("时钟偏移必须有限，窗口扩展范围为 0–60 秒")
    try:
        report = json.loads(args.report.read_text(encoding="utf-8"))
        if not isinstance(report, dict):
            raise ValueError("报告文件顶层不是 JSON 对象。")
        pklg_meta = parse_pklg_metadata(args.pklg)
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 2

    result = align_report_with_pklg(report, pklg_meta, pad_seconds=args.pad_seconds, clock_offset=args.clock_offset)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(format_markdown(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
