#!/usr/bin/env python3
"""NineBotTrace MultiEndpoint: local, file-only, read-only evidence fusion.
No capture device is opened. No commands are sent to vehicles or remote apps.
Epoch conversion is explicit per source; a source's file extent is not link coverage.
"""
from __future__ import annotations
import argparse, collections, csv, hashlib, html, json, math, os, pathlib, re, shutil, stat, struct, sys, tempfile
from trace_file_identity import path_stat, fd_stat
from bisect import bisect_left
from decimal import Decimal, InvalidOperation
from dataclasses import dataclass, field

SCHEMA = 'NineBotTrace-Fusion-v1'
MAX_FILE = 128 * 1024**2
MAX_RECORD = 1024**2
MAX_EVENTS = 300_000
MAX_TOTAL = 600_000
MAX_SOURCES = 24
MAX_WINDOWS = 256
NS = 1_000_000_000
SAFE_ID = re.compile(r'[A-Za-z0-9_.-]{1,64}\Z')
HEX = re.compile(r'(?:[0-9a-fA-F]{2})*\Z')
KINDS = {'input','indirect','navigation','notification','raw_packet','bus_frame','sdk_event','network','context','manual','selftest','synthetic'}
MODES = {'unknown','home','settings','music','officialProjection','ninebotPlay','carplay','projectionEnded'}
ACTIONS = {'baseline','knownKey','physicalBack','up','down','left','right','enter','escape','back','other','observationChange'}
FORMATS = {'return_lab','gatt_jsonl','play_json','pklg','pcap','pcapng','tshark_csv','vehicle_csv','candump','authorized_jsonl','root_status'}
ENDPOINTS = {'NoRoot','Root','Mac','Vehicle'}

def fail(s): raise ValueError(s)
def obj(v):
    if not isinstance(v,dict): fail('expected JSON object')
    return v
def arr(v):
    if not isinstance(v,list): fail('expected JSON array')
    return v
def ident(v):
    if not isinstance(v,str) or not SAFE_ID.fullmatch(v): fail('invalid source/experiment ID')
    return v
def word(v, limit=120):
    if not isinstance(v,str) or not v or len(v)>limit or any(ord(c)<32 for c in v): fail('invalid text field')
    return v
def time_ns(v):
    if isinstance(v,bool) or not isinstance(v,(str,int,float,Decimal)): fail('invalid time')
    if isinstance(v,str) and len(v)>128:fail('time text too long')
    try: d=Decimal(str(v))
    except InvalidOperation: fail('invalid time')
    if not d.is_finite() or d.copy_abs()>Decimal('1e11'): fail('time outside supported range')
    return int((d*NS).to_integral_value())
def number(v):
    if type(v) is not int or v<0: fail('invalid nonnegative count')
    return v
def pairs(p):
    d={}
    for k,v in p:
        if k in d: fail('duplicate JSON key')
        d[k]=v
    return d
def jload(s):
    try:return json.loads(s,object_pairs_hook=pairs,parse_constant=lambda x:fail('nonfinite JSON'))
    except RecursionError:fail('JSON nesting exceeds parser limit')

def json_document(path,limit=16*1024**2):
    with path.open('rb') as f:data=f.read(limit+1)
    if len(data)>limit:fail('JSON document size limit')
    return obj(jload(data.decode('utf-8-sig')))

def file_signature(st):return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns
def check_file(p):
    p=pathlib.Path(p)
    st=path_stat(p)
    if not stat.S_ISREG(st.st_mode) or st.st_size>MAX_FILE: fail('not a regular file or size exceeds limit')
    return p,st

def stable_hash(p,st):
    h=hashlib.sha256()
    with p.open('rb') as f:
        if file_signature(fd_stat(f.fileno()))!=file_signature(st):fail('input replaced during analysis')
        for b in iter(lambda:f.read(1024**2),b''): h.update(b)
        if file_signature(fd_stat(f.fileno()))!=file_signature(st):fail('input changed during analysis')
    s=path_stat(p)
    if file_signature(s)!=file_signature(st) or not stat.S_ISREG(s.st_mode): fail('input changed during analysis')
    return h.hexdigest()

def payload_digest(v):
    if v is None or v=='': return None
    if not isinstance(v,str) or len(v)>8192: fail('invalid payload length')
    v=v.replace(' ','')
    if not HEX.fullmatch(v): fail('invalid hexadecimal payload')
    return hashlib.sha256(bytes.fromhex(v)).hexdigest()

def text_lines(p):
    with p.open('rb') as f:
        while True:
            raw=f.readline(MAX_RECORD+1)
            if not raw: break
            if len(raw)>MAX_RECORD: fail('line too long')
            yield raw.decode('utf-8-sig')

def read_jsonl(p):
    for i,line in enumerate(text_lines(p),1):
        if line.strip(): yield i,obj(jload(line))

@dataclass
class Event:
    t:int; kind:str; code:str; channel:str; ref:str; digest:str|None=None; dispatched:str|None=None
@dataclass
class Source:
    sid:str; endpoint:str; fmt:str; path:pathlib.Path; offset:int; anchored:bool; clock_note:str; target:str
    events:list[Event]=field(default_factory=list); coverage:list[tuple[int,int,bool]]=field(default_factory=list)
    windows:list[dict]=field(default_factory=list); extents:list[tuple[int,int]]=field(default_factory=list)
    warnings:list[str]=field(default_factory=list); loss:dict=field(default_factory=dict); meta:dict=field(default_factory=dict)
    hash:str=''; size:int=0
    def add(self,t,kind,code,channel,ref,digest=None,dispatched=None):
        if len(self.events)>=MAX_EVENTS: fail('source event limit')
        if kind not in KINDS: fail('unknown event class')
        self.events.append(Event(time_ns(t)+self.offset,kind,word(str(code)),word(str(channel)),str(ref),digest,dispatched))
    def add_window(self,a,b,action,mode='unknown',basis='manual',**extra):
        lo,hi=time_ns(a)+self.offset,time_ns(b)+self.offset
        if hi<=lo or len(self.windows)>=MAX_WINDOWS: fail('invalid/excessive test range')
        if action not in ACTIONS or mode not in MODES:fail('unknown test action/mode')
        self.windows.append(dict(start_ns=lo,end_ns=hi,action=word(action),mode=word(mode),basis=basis,source=self.sid,**extra))

def lab_kind(e):
    src=e.get('source'); c=e.get('channel'); ph=e.get('phase'); code=e.get('code'); d=obj(e.get('details',{}))
    if src=='observedInput':
        if d.get('isTrusted') is False or d.get('isTrusted')=='false': return 'synthetic'
        if d.get('timeBasis')=='callbackArrival': return 'context'
        if (c=='media' and code=='volume') or ph in {'move','scroll','stationary','changed','cancelled','pointermove','pointercancel'}: return 'indirect'
        return 'input'
    if src=='softwareSelfTest': return 'selftest'
    if src=='manual': return 'manual'
    if src=='synthetic': return 'synthetic'
    if src!='context': fail('unknown lab provenance')
    if code=='accessibilityPerformEscape' or (c=='webkit' and code in {'popstate','hashchange'} and d.get('isTrusted')=='true'): return 'navigation'
    if c=='gcMouse' and ph in {'move','scroll'}: return 'indirect'
    return 'context'

def parse_lab(s):
    d=json_document(s.path)
    if d.get('schema')!='ReturnKeyLab-v2': fail('unsupported lab schema')
    anchor=obj(d['clockAnchor']); ae,au=time_ns(anchor['epochSeconds']),time_ns(anchor['uptime'])
    def anchored(e,ek='epochSeconds',uk='uptime'):
        t=time_ns(e[ek]); u=time_ns(e[uk]);
        if abs((t-ae)-(u-au))>2*NS: fail('lab clock anchor mismatch')
        return t
    s.meta['build']=word(d.get('build','unknown')); s.meta['status']=word(d['status'])
    if d['status'] not in {'recording','closed','recoveredInterrupted'}: fail('invalid lab status')
    if d['status']!='closed': s.loss['incompleteSession']=1
    for k in ('droppedEvents','droppedCoverage','droppedMarkers','clockDiscontinuities'): s.loss[k]=number(d.get(k,0))
    if len(arr(d['coverage']))>256 or len(arr(d['groups']))>48 or len(arr(d['events']))>4096: fail('lab format budget exceeded')
    events=arr(d['events']); total=number(d['totalEvents'])
    if len(events)+s.loss['droppedEvents']!=total: fail('lab event accounting mismatch')
    prior=0; marks=[]; reactions=collections.defaultdict(list)
    for e in events:
        e=obj(e); i=number(e['id']); t=anchored(e)
        if i<=prior or i>total: fail('invalid event ordering')
        prior=i; k=lab_kind(e); dt=obj(e.get('details',{})); disp=e.get('dispatchID')
        s.add(e['epochSeconds'],k,e['code'],e['channel'],i,dispatched=word(disp,160) if disp else None)
        if k=='manual' and e.get('phase')=='marker' and dt.get('scope')=='freeCapture': marks.append((t,i,e))
        if k=='manual' and e.get('phase')=='dashboardReaction' and dt.get('meaning')=='operatorReportedDashboardState': reactions[str(dt.get('markerID'))].append((t,dt.get('dashboardMode'),e['code']))
    for c in arr(d['coverage']):
        c=obj(c)
        a=anchored(c,'startEpoch','startUptime'); b=anchored(c,'endEpoch','endUptime')
        if b<a or type(c['active']) is not bool: fail('invalid lab coverage')
        s.coverage.append((a+s.offset,b+s.offset,c['active']))
    if not s.coverage:
        s.loss['missingForegroundCoverage']=1
    if s.loss['clockDiscontinuities']:
        s.warnings.append('clock discontinuity: no usable test ranges'); s.anchored=False; return
    for g in arr(d['groups']):
        g=obj(g)
        if g.get('status')!='confirmed' or g.get('valid') is not True: continue
        ws=[obj(w) for w in arr(g['windows'])]
        if len(ws)!=3 or sorted(number(w['attempt']) for w in ws)!=[1,2,3]: fail('invalid confirmed test group')
        if g.get('scope') not in {'foregroundWindow','externalTimeline'}: fail('invalid lab group scope')
        ordered=sorted(ws,key=lambda w:w['attempt'])
        if any(time_ns(x['endEpoch'])>time_ns(y['startEpoch']) for x,y in zip(ordered,ordered[1:])): fail('overlapping/reversed attempts')
        for w in ordered:
            expected_state='externalPlanned' if g['scope']=='externalTimeline' else 'foregroundObserved'
            if w.get('valid') is not True or w.get('captureState')!=expected_state: fail('invalid confirmed window')
            anchored(w,'startEpoch','startUptime'); anchored(w,'endEpoch','endUptime')
            s.add_window(w['startEpoch'],w['endEpoch'],g['key'],g.get('mode','unknown'),'operator_confirmed_window',attempt=w['attempt'],scope=g.get('scope','unknown'),pattern=g.get('pressPattern','unknown'))
    marks.sort(key=lambda x:(x[0],x[1])); end=max((b-s.offset for _,b,_ in s.coverage),default=0)
    segment=0
    for i,(a,marker_id,m) in enumerate(marks):
        if m['code']=='observationChange':
            segment+=1
            continue
        b=marks[i+1][0] if i+1<len(marks) else end
        if a<b<=end and m['code'] in ACTIONS:
            dt=m['details']; mode=dt.get('dashboardMode','unknown')
            if mode not in MODES: fail('invalid lab dashboard mode')
            if dt.get('meaning')!='operatorIntentionOnly': fail('invalid lab marker provenance')
            # An inactive gap invalidates continuity even when the mode string is unchanged.
            if i and any(not active and lo-s.offset<a and hi-s.offset>marks[i-1][0] for lo,hi,active in s.coverage): segment+=1
            rr=[word(code) for t,md,code in reactions[str(marker_id)] if a<=t<b and md==mode]
            s.add_window(Decimal(a)/NS,Decimal(b)/NS,m['code'],mode,'operator_intent_marker',scope='freeCapture',observationSegment=segment,operator_reported_reactions=rr)
    if d['status']!='closed': s.warnings.append('session not closed')

def parse_gatt(s):
    start=None; end=None; count=0; lastseq=0; marks=[]; closed=False; active=set(); loss=0; last_t=None; previous_elapsed=None;inventory_rows=[]; service_rows=[]
    for i,e in read_jsonl(s.path):
        k=e.get('type')
        if closed: fail('data after session_end')
        if k=='session_start':
            if start is not None or i!=1: fail('duplicate/misplaced GATT session')
            start=time_ns(e['epochSeconds']); s.meta['build']=word(e.get('candidateRevision',e.get('tool','unknown')))
        if k=='session_resume':fail('resumed GATT segment requires its original session_start and clock anchor')
        if start is None: fail('missing GATT session header')
        if 'elapsedSeconds' not in e:
            if k in {'notification','operator_marker','subscription','session_end','restoration_gap','baseline_start','group_start','gatt_service_inventory','gatt_characteristic_inventory','subscription_coverage_lost','gatt_services_invalidated'}: fail('missing GATT record time')
            continue
        elapsed=time_ns(e['elapsedSeconds']); t=Decimal(start+elapsed)/NS
        if elapsed<0: fail('negative elapsed')
        if previous_elapsed is not None and elapsed<previous_elapsed:
            s.loss['recordTimeReversals']=s.loss.get('recordTimeReversals',0)+1
        previous_elapsed=elapsed
        last_t=t if last_t is None else max(last_t,t)
        if 'epochSeconds' in e and abs(time_ns(e['epochSeconds'])-(start+elapsed))>2*NS:
            s.anchored=False
            if 'GATT epoch/elapsed clock mismatch' not in s.warnings: s.warnings.append('GATT epoch/elapsed clock mismatch')
        if k=='subscription' and isinstance(e.get('subscribed'),bool):
            instance=str(e.get('charInstanceId','unknown'))
            if e['subscribed']: active.add(instance)
            else: active.discard(instance)
        if k in {'gatt_service_inventory','gatt_characteristic_inventory'}:
            import re
            def norm_uuid(v):
                if not isinstance(v,str) or not re.fullmatch(r'(?:[0-9a-fA-F]{4}|[0-9a-fA-F]{8}|[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})',v):fail('invalid GATT inventory UUID')
                v=v.upper()
                if re.fullmatch(r'0000[0-9A-F]{4}-0000-1000-8000-00805F9B34FB',v):v=v[4:8]
                return v
            svc=norm_uuid(e.get('serviceUUID'))
            if len(inventory_rows)+len(service_rows)>=4096:fail('GATT inventory limit')
            if k=='gatt_service_inventory':
                n=number(e['characteristicsDiscovered'])
                if n<0 or n>4096:fail('invalid GATT inventory count')
                service_rows.append({'serviceUUID':svc,'characteristicsDiscovered':n,'record':i,'discoveryError':bool(e.get('discoveryError'))})
            else:
                char=norm_uuid(e.get('characteristicUUID')); pos=number(e['serviceCallbackPosition']); props=number(e['propertiesRaw'])
                if not 0<=pos<4096 or not 0<=props<=65535 or e.get('valueRead') is not False:fail('invalid GATT characteristic metadata')
                if any(type(e.get(x)) is not bool for x in ('readable','notify','indicate','alreadyNotifying')):fail('invalid GATT property metadata')
                inventory_rows.append({'serviceUUID':svc,'characteristicUUID':char,'serviceCallbackPosition':pos,'propertiesRaw':props,'notify':e['notify'],'indicate':e['indicate'],'record':i})
            s.add(t,'context',k,'gatt',i)
        if k=='notification':
            count+=1; seq=number(e['sequence']);
            if seq<=lastseq: fail('GATT sequence reversal')
            loss+=seq-lastseq-1;lastseq=seq
            raw=e.get('hex','')
            if not isinstance(raw,str):fail('GATT hex must be a string')
            dg=payload_digest(raw); size=number(e.get('byteCount',0)); raw=raw.replace(' ','')
            if len(raw)//2!=size: fail('GATT payload length mismatch')
            import base64
            try: decoded=base64.b64decode(e['base64'],validate=True)
            except Exception: fail('invalid GATT base64')
            if decoded.hex()!=raw.lower(): fail('GATT hex/base64 mismatch')
            inst=str(e.get('charInstanceId','unknown'))
            if inst not in active: s.loss['unverifiedSubscriptionRecords']=s.loss.get('unverifiedSubscriptionRecords',0)+1
            # Same UUID may occur in different characteristic instances.
            if inst=='unknown': s.loss['missingCharacteristicInstance']=s.loss.get('missingCharacteristicInstance',0)+1
            s.add(t,'notification',inst,'gatt',i,dg)
        elif k=='operator_marker':
            if e.get('marker') not in ACTIONS or e.get('meaning')!='operatorIntentionOnly': fail('invalid GATT marker')
            mode=e.get('dashboardMode','unknown')
            if mode not in MODES: fail('invalid dashboard mode')
            if marks and t<marks[-1][0]: fail('marker time reversal')
            marker_count=e.get('notificationCountAtMarker')
            if marker_count is None: s.loss['markerCountUnverified']=s.loss.get('markerCountUnverified',0)+1
            elif number(marker_count)!=count: s.loss['markerCountMismatch']=s.loss.get('markerCountMismatch',0)+1
            marks.append((t,e['marker'],mode)); s.add(t,'manual',e['marker'],'gatt',i)
        elif k in {'baseline_start','group_start','restoration_gap','session_end','subscription_coverage_lost','gatt_services_invalidated'}:
            if marks and t<marks[-1][0]: fail('GATT boundary time reversal')
            if k=='restoration_gap':
                active.clear();s.loss['restorationGaps']=s.loss.get('restorationGaps',0)+1
            if k=='subscription_coverage_lost':
                active.clear(); s.loss['subscriptionCoverageLost']=s.loss.get('subscriptionCoverageLost',0)+1
            if k=='gatt_services_invalidated':
                active.clear(); s.loss['serviceTopologyChanged']=s.loss.get('serviceTopologyChanged',0)+1
            marks.append((t,'observationChange','unknown')); s.add(t,'context',k,'gatt',i)
        elif k in {'subscription','notification_error','notification_empty','baseline_done','group_confirmed','group_cancelled','window_open','window_close'}: s.add(t,'context',k,'gatt',i)
        if k=='session_end':
            closed=True; end=t;s.meta['closed']=True
            if last_t!=t: s.loss['endTimeBeforeRecords']=1
            if e.get('complete') is not True: s.loss['completionNotVerified']=1
            s.loss['writeErrors']=number(e.get('writeErrors',0));
            if 'totalNotifications' in e and number(e['totalNotifications'])!=count:
                s.loss['notificationCountMismatch']=1
                s.warnings.append('GATT notification count mismatch')
    if start is None: fail('empty GATT file')
    s.loss['sequenceGaps']=loss
    if not closed:
        s.loss['incompleteSession']=1
        s.warnings.append('GATT session incomplete')
        # Preserve observed range of interrupted runs, but never call it complete.
        if last_t is not None and marks and last_t>marks[-1][0]: marks.append((last_t,'observationChange','unknown'))
    segment=0
    for (a,act,mode),(b,_,_) in zip(marks,marks[1:]):
        if act=='observationChange':
            segment+=1
            continue
        if b>a:s.add_window(a,b,act,mode,'operator_intent_marker',observationSegment=segment)
    s.meta['gattDiscoveryInventory']={'serviceRecords':service_rows,'characteristicRecords':inventory_rows,'hidServiceObserved':any(r['serviceUUID']=='1812' for r in service_rows+inventory_rows),'scope':'Public discovery metadata only; not value reads or confirmed button input.'}
    s.meta['integritySidecarVerified']=False
    s.meta['jsonlRecords']=i if start is not None else 0
    s.meta['declaredExpectedLines']=e.get('expectedLines') if closed else None

def parse_play(s):
    d=json_document(s.path); runs={}
    for i,e in enumerate(arr(d['events']),1):
        e=obj(e)
        k=word(e['kind']); run=word(e['run']); seq=number(e['sequence']); t=e['time']
        if run in runs and seq<=runs[run]: fail('Play run sequence reversal')
        runs[run]=seq
        kind='network' if k.startswith(('udp.','tcp.','rtsp.','wifi.','bonjour.','network.')) else 'notification' if k=='ble.rx' else 'context'
        if k.startswith('button.'): kind='context' # no inference from setting or mapping
        if e.get('truncated') is True: s.loss['truncated']=s.loss.get('truncated',0)+1
        s.add(t,kind,k,'play',i,payload_digest(e.get('payloadHex')) if not e.get('truncated') else None)
    s.meta['runs']=len(runs)

def exact(f,n):
    d=f.read(n)
    if len(d)!=n: fail('truncated binary record')
    return d

def parse_pklg(s):
    # Per-file parsing; no inherited handles, no guessed protocol mapping.
    nrec=0; first=None; last=None; types=collections.Counter(); endian='>'
    with s.path.open('rb') as f:
        initial=f.read(13)
        if initial:
            if len(initial)!=13: fail('truncated PKLG header')
            def plausible(order):
                n,_,usec,_=struct.unpack(order+'IIIB',initial)
                return 9<=n<=min(MAX_RECORD,s.size-4) and usec<1_000_000
            if not plausible('>'):
                if not plausible('<'): fail('invalid PKLG header in either byte order')
                endian='<'
        f.seek(0)
        while (h:=f.read(13)):
            if len(h)!=13: fail('truncated PKLG header')
            n,sec,usec,typ=struct.unpack(endian+'IIIB',h)
            if n<9 or n>MAX_RECORD or usec>=1_000_000: fail('invalid PKLG record')
            p=exact(f,n-9);nrec+=1;t=Decimal(sec)+Decimal(usec)/1_000_000;types[str(typ)]+=1
            if typ in (2,3):
                if len(p)<4 or int.from_bytes(p[2:4],'little')!=len(p)-4:s.loss['malformedACL']=s.loss.get('malformedACL',0)+1
                else:
                    tt=time_ns(t)+s.offset; first=tt if first is None else min(first,tt);last=tt if last is None else max(last,tt)
                    s.add(t,'raw_packet','acl_rx' if typ==3 else 'acl_tx','hci_acl',nrec)
            else: s.add(t,'context','pklg_type_'+str(typ),'pklg',nrec)
    if first is not None:s.extents.append((first,last))
    s.meta.update(records=nrec,recordTypes=dict(types),endian='big' if endian=='>' else 'little',extentBasis='observed_valid_ACL_records',protocolDecode='metadata_only')
    s.warnings.append('ACL extent is not continuous capture or target-device coverage; use scoped legacy HID/ATT analyzer or Wireshark for protocol decoding')

def parse_pcap(s):
    with s.path.open('rb') as f:
        magic=exact(f,4); opts={b'\xd4\xc3\xb2\xa1':('<',1_000_000),b'\xa1\xb2\xc3\xd4':('>',1_000_000),b'\x4d\x3c\xb2\xa1':('<',NS),b'\xa1\xb2\x3c\x4d':('>',NS)}
        if magic not in opts: fail('unsupported classic PCAP magic')
        endian,scale=opts[magic];major,minor,_,_,snap,link=struct.unpack(endian+'HHIIII',exact(f,20))
        if major!=2 or minor!=4 or not 0<snap<=MAX_RECORD: fail('unsupported PCAP header')
        i=0
        while (h:=f.read(16)):
            if len(h)!=16: fail('truncated PCAP header')
            sec,frac,cap,wire=struct.unpack(endian+'IIII',h)
            if frac>=scale or cap>snap or cap>wire:fail('invalid PCAP packet')
            exact(f,cap);i+=1
            if cap<wire:s.loss['truncatedPackets']=s.loss.get('truncatedPackets',0)+1
            s.add(Decimal(sec)+Decimal(frac)/scale,'raw_packet','packet','pcap_link_'+str(link),i)
    s.meta['protocolDecode']='metadata_only'

def parse_pcapng(s):
    endian=None; interfaces=[]; i=0; sections=0; unknown=0
    with s.path.open('rb') as f:
        while (h:=f.read(8)):
            if len(h)!=8:fail('truncated PCAPNG block')
            if h[:4]==b'\x0a\x0d\x0d\x0a':
                bom=exact(f,4); endian={b'\x4d\x3c\x2b\x1a':'<',b'\x1a\x2b\x3c\x4d':'>'}.get(bom)
                if not endian:fail('invalid PCAPNG byte order')
                total=struct.unpack(endian+'I',h[4:])[0]
                if total<28 or total>MAX_RECORD or total%4:fail('invalid section block')
                tail=exact(f,total-12)
                if struct.unpack(endian+'I',tail[-4:])[0]!=total:fail('PCAPNG length mismatch')
                major,minor,section_length=struct.unpack_from(endian+'HHq',tail)
                if (major,minor)!=(1,0) or section_length < -1:fail('unsupported PCAPNG section header')
                interfaces=[]; sections+=1;continue
            if endian is None:fail('missing PCAPNG section')
            typ,total=struct.unpack(endian+'II',h)
            if total<12 or total>MAX_RECORD or total%4:fail('invalid PCAPNG block size')
            b=exact(f,total-8)
            if struct.unpack(endian+'I',b[-4:])[0]!=total:fail('PCAPNG length mismatch')
            body=b[:-4]
            if typ==1:
                if len(body)<8 or len(interfaces)>=64:fail('invalid interface block')
                link,_,snap=struct.unpack_from(endian+'HHI',body);res=Decimal('0.000001');ofs=0;p=8;clock_options=set()
                while p+4<=len(body):
                    opt,n=struct.unpack_from(endian+'HH',body,p);p+=4
                    if p+((n+3)//4)*4>len(body):fail('invalid PCAPNG option')
                    v=body[p:p+n];p+=((n+3)//4)*4
                    if opt==0:
                        if n:fail('bad end option')
                        if any(body[p:]):fail('data after PCAPNG end option')
                        p=len(body)
                        break
                    if opt in (9,14):
                        if opt in clock_options:fail('duplicate PCAPNG clock option')
                        clock_options.add(opt)
                    if opt==9:
                        if n!=1:fail('invalid tsresol')
                        res=Decimal(2 if v[0]&128 else 10)**-(v[0]&127)
                    if opt==14:
                        if n!=8:fail('invalid tsoffset')
                        ofs=struct.unpack(endian+'q',v)[0]
                if p!=len(body):fail('truncated PCAPNG interface option')
                interfaces.append((link,snap,res,ofs))
            elif typ==6:
                if len(body)<20:fail('short enhanced packet block')
                ix,hi,lo,cap,wire=struct.unpack_from(endian+'IIIII',body)
                if ix>=len(interfaces) or cap>wire or 20+((cap+3)//4)*4>len(body):fail('invalid enhanced packet')
                link,snap,res,ofs=interfaces[ix]
                if snap and cap>snap:fail('capture exceeds interface snaplen')
                i+=1
                if cap<wire:s.loss['truncatedPackets']=s.loss.get('truncatedPackets',0)+1
                s.add(Decimal((hi<<32)|lo)*res+ofs,'raw_packet','packet','pcapng_link_'+str(link),i)
            else:
                unknown+=1
                if typ in (2,3):s.loss['unparsedPacketBlocks']=s.loss.get('unparsedPacketBlocks',0)+1
    if not sections:fail('missing PCAPNG section')
    s.meta.update(sections=sections,unparsedBlocks=unknown,protocolDecode='metadata_only')
    if unknown:s.warnings.append('non-EPB blocks not interpreted, including possible untimed packets/statistics')

def csv_rows(p,fields):
    csv.field_size_limit(65536)
    r=csv.DictReader(text_lines(p))
    try:
        if not r.fieldnames or len(r.fieldnames)!=len(set(r.fieldnames)) or not fields.issubset(r.fieldnames):fail('CSV headers missing/duplicate')
        for i,e in enumerate(r,2):
            if None in e or any(v is None for v in e.values()):fail('invalid CSV row')
            yield i,e
    except csv.Error as e:fail('invalid CSV record: '+str(e))

def parse_vehicle(s):
    for i,e in csv_rows(s.path,{'epochSeconds','channel','kind','code','payloadHex'}):
        kind=e['kind']
        if kind not in {'bus_frame','sdk_event','context','manual'}:fail('unsupported vehicle event class')
        s.add(e['epochSeconds'],kind,e['code'],e['channel'],i,payload_digest(e['payloadHex']))
    s.warnings.append('manufacturer callback/event identity and external read-only setup must be independently verified')

CAN=re.compile(r'^\((\d+(?:\.\d+)?)\)\s+([A-Za-z0-9_.-]{1,32})\s+([0-9A-Fa-f]{3}|[0-9A-Fa-f]{8})#([0-9A-Fa-f]{0,16})$')
def parse_candump(s):
    for i,l in enumerate(text_lines(s.path),1):
        if not l.strip():continue
        m=CAN.fullmatch(l.strip())
        if not m:fail('unsupported candump row (only classical CAN data frames supported)')
        t,ch,cid,h=m.groups(); n=int(cid,16)
        if n>(0x7ff if len(cid)==3 else 0x1fffffff):fail('CAN identifier out of range')
        s.add(t,'bus_frame','can_id_'+cid.upper(),ch,i,payload_digest(h))
    s.warnings.append('offline classical CAN log only; no physical button mapping or bus direction inferred')

def parse_tshark(s):
    # Explicit export format, only protocol metadata, no IP/MAC identifiers.
    for i,e in csv_rows(s.path,{'frame.time_epoch','frame.number','frame.protocols','frame.cap_len','frame.len'}):
        cap=int(e['frame.cap_len']);wire=int(e['frame.len']);number(cap);number(wire)
        if cap>wire:fail('invalid capture length')
        if cap<wire:s.loss['truncatedPackets']=s.loss.get('truncatedPackets',0)+1
        s.add(e['frame.time_epoch'],'raw_packet',e['frame.protocols'] or 'unknown','tshark',i)
    s.warnings.append('CSV protocol names reported by source tool; no independent dissection or identity validation')

def parse_authorized(s):
    # An export contract for a real provider, not a provider implementation.
    for i,e in read_jsonl(s.path):
        if e.get('schema')!='NineBotTrace-AuthorizedEvent-v1':fail('unsupported authorized record')
        kind=e.get('kind')
        if kind not in {'sdk_event','bus_frame','raw_packet','context','manual'}:fail('invalid provider event class')
        s.add(e['epochSeconds'],kind,e['code'],e['channel'],i,payload_digest(e.get('payloadHex')))
    s.warnings.append('provider provenance is declared by importer, not authenticated by this tool')

def parse_root(s):
    d=json_document(s.path,1024**2)
    if d.get('schema')!=1 or 'generatedAt' not in d:fail('unsupported root status schema')
    fields=('appBuild','expectedServiceBuild','installation','startupReadIssue','startupRecent','statusReadIssue','phoneAuthorization','vehicleAuthorization','targetConfigured','rawDataIncluded','credentialsIncluded')
    for k in fields:
        if k in d and type(d[k]) in (bool,int,str):s.meta[k]=d[k]
    s.add(d['generatedAt'],'context','root_health_snapshot','root_health',1)
    s.warnings.append('status snapshot is not proof of running daemon or raw capture')

PARSERS={'return_lab':parse_lab,'gatt_jsonl':parse_gatt,'play_json':parse_play,'pklg':parse_pklg,'pcap':parse_pcap,'pcapng':parse_pcapng,'vehicle_csv':parse_vehicle,'candump':parse_candump,'tshark_csv':parse_tshark,'authorized_jsonl':parse_authorized,'root_status':parse_root}

def load_source(cfg,base):
    cfg=obj(cfg); sid=ident(cfg['id']); ep=cfg['endpoint']; fmt=cfg['format']
    if ep not in ENDPOINTS or fmt not in FORMATS:fail('unsupported endpoint/format')
    path=pathlib.Path(cfg['path']); p,st=check_file(path if path.is_absolute() else base/path)
    clock=obj(cfg['clock']); offset=time_ns(clock['offsetSecondsAdded']);
    if abs(offset)>30*86400*NS:fail('clock offset limit (convert relative clocks before import)')
    if type(clock.get('verified')) is not bool:fail('clock verification flag required')
    note=word(clock.get('basis','unverified'),240)
    if clock['verified'] and note in {'unverified','unknown'}:fail('verified clock needs explicit basis')
    target=cfg.get('targetScope','unverified')
    if target not in {'unverified','operator_selected','independently_scoped'}:fail('invalid target scope')
    s=Source(sid,ep,fmt,p,offset,clock['verified'],note,target);s.size=st.st_size
    PARSERS[fmt](s); s.hash=stable_hash(p,st)
    if fmt=='gatt_jsonl':
        side=pathlib.Path(str(p)+'.sha256.json')
        if side.exists() or side.is_symlink():
            try:
                side,ss=check_file(side)
                if ss.st_size>1024**2: fail('sidecar too large')
                sc=obj(jload(side.read_text(encoding='utf-8-sig')))
                stable_hash(side,ss)
                lines=s.meta['jsonlRecords']
                verified=(sc.get('expectedSHA256')==s.hash and type(sc.get('expectedLines')) is int
                          and sc['expectedLines']==lines and type(sc.get('writeErrors')) is int and sc['writeErrors']==0
                          and sc.get('verifiedAfterSync') is True and s.meta.get('declaredExpectedLines')==lines)
            except (OSError,ValueError,TypeError,KeyError,UnicodeError): verified=False
        else: verified=False
        s.meta['integritySidecarVerified']=verified
        if not verified:
            s.loss['sidecarNotVerified']=1
            s.warnings.append('GATT sidecar absent or inconsistent; raw observations retained, baseline candidate scoring withheld')
    s.events.sort(key=lambda e:e.t)
    s.timestamps=[e.t for e in s.events]
    if not s.extents and s.events and fmt!='pklg':s.extents.append((s.events[0].t,s.events[-1].t))
    if not s.anchored:s.warnings.append('unverified clock: no cross-source time association')
    if s.loss and any(s.loss.values()):s.warnings.append('loss/anomalies reported: negative findings inconclusive')
    return s

def coverage(intervals,a,b):
    pts=sorted({a,b}|{min(b,max(a,t)) for lo,hi,_ in intervals for t in (lo,hi)})
    return sum(y-x for x,y in zip(pts,pts[1:]) if any(lo<=x and y<=hi and act for lo,hi,act in intervals) and not any(lo<y and x<hi and not act for lo,hi,act in intervals))

def merge(spans):
    out=[]
    for a,b in sorted(spans):
        if out and a<=out[-1][1]:out[-1]=(out[-1][0],max(b,out[-1][1]))
        else:out.append((a,b))
    return out

def window_stats(s,w,origin):
    a,b=w['start_ns'],w['end_ns']; same=s.sid==origin
    if not same and not(s.anchored and w['originClockVerified']):return dict(source=s.sid,status='clock_unverified',continuousCaptureProven=False)
    ts=s.timestamps; ix=bisect_left(ts,a);iy=bisect_left(ts,b); hits=s.events[ix:iy]
    extent=sum(max(0,min(b,y)-max(a,x)) for x,y in merge(s.extents))
    point=any(a<=x<b or a<=y<b for x,y in s.extents)
    active=coverage(s.coverage,a,b) if s.coverage else None
    status='inside_observed_extent' if extent>=b-a else 'partial_observed_extent' if extent>0 else 'point_extent_only' if point else 'outside_observed_extent'
    seen=set(); counts=collections.Counter(); excluded=collections.Counter(); patterns=collections.Counter(); refs={}
    for e in hits:
        if s.fmt=='return_lab' and e.kind in {'input','indirect','navigation'}:
            active_at=any(lo<=e.t<hi and on for lo,hi,on in s.coverage) and not any(lo<=e.t<hi and not on for lo,hi,on in s.coverage)
            if not active_at:
                excluded[e.kind]+=1
                continue
        if e.dispatched and e.dispatched in seen:continue
        if e.dispatched:seen.add(e.dispatched)
        counts[e.kind]+=1
        if e.digest and e.kind in {'notification','bus_frame','sdk_event'}:
            key=(e.channel,e.code,e.digest); patterns[key]+=1; refs.setdefault(key,e.ref)
    # Counts are observations; no physical identity or key inference.
    meaningful=sum(counts[k] for k in ('input','notification','raw_packet','bus_frame','sdk_event','network','indirect','navigation'))
    if s.fmt=='return_lab' and (active is None or active<b-a):state='foreground_coverage_gap'
    elif status=='outside_observed_extent':state='outside_observed_extent'
    elif meaningful:state='observations_present'
    else:state='no_observations_in_range'
    return dict(source=s.sid,status=state,extentStatus=status,extentOverlapSeconds=round(extent/NS,6),foregroundSeconds=None if active is None else round(active/NS,6),counts=dict(counts),excludedInputCounts=dict(excluded),rawRecordCount=len(hits),targetScope=s.target,continuousCaptureProven=False,distinctPayloadPatterns=len(patterns),_patterns=set(patterns),_patternRefs=refs,_patternCounts=patterns)

def fuse(config,base):
    c=obj(config)
    if c.get('schema')!=SCHEMA:fail('invalid experiment schema')
    exp=ident(c['experimentId']); configs=arr(c['sources'])
    if not 0<len(configs)<=MAX_SOURCES:fail('source count limit')
    sources=[]; ids=set(); fingerprints=set(); warnings=[]; total=0
    for cfg in configs:
        # Reject duplicate IDs before parsing; duplicates are not silently double-counted.
        cfg=obj(cfg)
        if cfg.get('id') in ids:fail('duplicate source ID')
        s=load_source(cfg,base)
        if s.hash in fingerprints:fail('duplicate original bytes; remove duplicate source')
        ids.add(s.sid);fingerprints.add(s.hash);sources.append(s);total+=len(s.events)
        if total>MAX_TOTAL:fail('aggregate event limit')
    windows=[]
    for s in sources:
        for w in s.windows:windows.append(dict(w,originClockVerified=s.anchored))
    for w in arr(c.get('manualWindows',[])):
        w=obj(w);origin=ident(w['source']); match=next((s for s in sources if s.sid==origin),None)
        if not match:fail('manual window source missing')
        a,b=time_ns(w['startEpoch']),time_ns(w['endEpoch'])
        if b<=a:fail('invalid manual window')
        # Manual times are already in reference epoch, so use only a verified origin.
        if not match.anchored:fail('manual reference window requires verified origin clock')
        if w.get('action') not in ACTIONS or w.get('mode','unknown') not in MODES: fail('unknown manual window action/mode')
        windows.append(dict(start_ns=a,end_ns=b,action=word(w['action']),mode=word(w.get('mode','unknown')),source=origin,basis='operator_supplied_reference_window',originClockVerified=True))
    if len(windows)>MAX_WINDOWS:fail('combined window limit')
    windows.sort(key=lambda w:(w['start_ns'],w['end_ns'],w['source']))
    # Overlapping ranges from one origin cannot establish an independent baseline.
    by_origin=collections.defaultdict(list)
    for w in windows: by_origin[w['source']].append(w)
    for items in by_origin.values():
        for i,w in enumerate(items):
            for other in items[i+1:]:
                if other['start_ns']>=w['end_ns']: break
                w['overlappingOriginWindow']=other['overlappingOriginWindow']=True
    origin_sources={s.sid:s for s in sources}
    baseline={}; known=collections.defaultdict(set); known_seen=set(); rows=[]; last_mode={}
    for w in windows:
        rr=[]
        for s in sources:
            r=window_stats(s,w,w['source']); p=r.pop('_patterns',None); refs=r.pop('_patternRefs',{}); pc=r.pop('_patternCounts',{})
            if p is not None:
                # Only compare within identical origin + mode + data source. No cross-vehicle patterns.
                segment=w.get('observationSegment')
                key=(w['source'],w['mode'],segment,s.sid); track=(w['source'],s.sid)
                current_mode=(w['mode'],segment)
                if last_mode.get(track)!=current_mode:
                    baseline.pop(key,None); known[key].clear(); known_seen.discard(key)
                last_mode[track]=current_mode
                origin_source=origin_sources[w['source']]
                eligible=(s.anchored and w['originClockVerified'] and r['extentStatus']=='inside_observed_extent'
                          and r['status']!='foreground_coverage_gap' and not any(s.loss.values()) and s.target!='unverified'
                          and not any(origin_source.loss.values()) and not w.get('overlappingOriginWindow',False)
                          and w['mode'] in MODES-{'unknown'})
                # Clear both baseline and controls on any invalid range, including gaps.
                if not eligible:
                    baseline.pop(key,None); known[key].clear(); known_seen.discard(key)
                if w['action']=='baseline':
                    known[key].clear(); known_seen.discard(key); baseline.pop(key,None)
                    if eligible:baseline[key]=p
                if w['action'] in {'knownKey','enter','up','down','left','right'} and eligible:
                    known[key].update(p); known_seen.add(key)
                r['newVsPriorSameModeBaseline']=len(p-baseline[key]) if eligible and key in baseline else None
                r['sharedWithPriorKnownKey']=len(p&known[key]) if eligible and key in known_seen and w['action'] in {'physicalBack','escape','back'} else None
                r['baselineComparisonEligible']=bool(eligible)
                r['priorKnownControlAvailable']=key in known_seen
                if eligible and key in baseline and w['action'] in {'physicalBack','escape','back'}:
                    candidates=p-baseline[key]
                    # Local record references, not a physical key classification.
                    ordered=sorted(candidates,key=lambda k:(-pc[k],k))
                    r['candidatePatternReferences']=[{'patternAlias':hashlib.sha256(('\0'.join(k)).encode()).hexdigest()[:20], 'firstRecord':refs[k], 'count':pc[k], 'alsoSeenInKnownKey':k in known[key]} for k in ordered[:20]]
                    r['candidateReferencesOmitted']=max(0,len(ordered)-20)
            rr.append(r)
        rows.append(dict(w,observations=rr,physicalBackConfirmed=False))
    inventory=[]
    for s in sources:
        inventory.append(dict(id=s.sid,endpoint=s.endpoint,format=s.fmt,sha256=s.hash,bytes=s.size,records=len(s.events),counts=dict(collections.Counter(e.kind for e in s.events)),clockVerified=s.anchored,clockBasis=s.clock_note,offsetSecondsAdded=s.offset/NS,targetScope=s.target,observedExtentsNs=s.extents,loss=s.loss,meta=s.meta,warnings=s.warnings))
    return dict(schema=SCHEMA,experimentId=exp,physicalBackConfirmed=False,automaticVehicleAssociation=False,continuousCaptureProven=False,sources=inventory,windows=rows,limitations=['Manual marks describe operator intention or observation only.','Time association is enabled only for explicitly verified source clocks; verification is operator supplied.','File extents and record counts do not prove radio/bus continuity or a target link.','Original packet payloads and absolute source paths are not copied into this report. Pattern aliases and caller-provided labels are not anonymization; review reports before sharing.','PCAP/PKLG adapters are metadata only; protocol-specific analysis remains a separate scoped step.','No SDK integration or root daemon is activated by this tool.'])

def render_html(report):
    E=lambda x:html.escape(str(x),quote=True)
    rows=[]
    for s in report['sources']:
        rows.append('<tr>'+''.join('<td>'+E(v)+'</td>' for v in (s['id'],s['endpoint'],s['format'],s['records'],'已声明校准' if s['clockVerified'] else '未校准',s['targetScope'],', '.join(s['warnings'])))+'</tr>')
    wr=[]
    for w in report['windows']:
        for r in w['observations']:
            wr.append('<tr>'+''.join('<td>'+E(v)+'</td>' for v in (w['mode'],w['action'],r['source'],r['status'],r.get('counts','—'),r.get('newVsPriorSameModeBaseline','—')))+'</tr>')
    return '''<!doctype html><html lang="zh"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>NineBotTrace 多端联合诊断</title><style>body{font:15px system-ui,sans-serif;max-width:1250px;margin:32px auto;padding:0 18px;color:#1a2636;background:#f7f9fc}h1,h2{color:#17335c}table{border-collapse:collapse;width:100%;background:white;margin:16px 0}th,td{padding:10px;border-bottom:1px solid #dce2ea;vertical-align:top;text-align:left;overflow-wrap:anywhere}th{background:#e7edf5}p{line-height:1.65}.scroll{overflow:auto}.notice{background:#fff3de;padding:12px;border-left:4px solid #b77616}</style><h1>NineBotTrace · 多端联合诊断</h1><p class="notice">返回键：尚未确认。所有信号均为观测，不是实体按键归因。文件跨度不等于连续采集。</p><h2>来源与采集能力</h2><div class="scroll"><table><thead><tr><th>来源</th><th>端</th><th>格式</th><th>记录</th><th>时钟</th><th>目标范围</th><th>警告</th></tr></thead><tbody>'''+''.join(rows)+'''</tbody></table></div><h2>模式与按键时间窗口</h2><div class="scroll"><table><thead><tr><th>仪表模式</th><th>操作</th><th>来源</th><th>观察状态</th><th>记录分类</th><th>相比基线新增模式数</th></tr></thead><tbody>'''+''.join(wr)+'''</tbody></table></div><h2>解释边界</h2><ul>'''+''.join('<li>'+E(x)+'</li>' for x in report['limitations'])+'</ul></html>'

def main(argv=None):
    ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('manifest',type=pathlib.Path);ap.add_argument('--out',type=pathlib.Path,required=True,help='new output directory (must not exist)');a=ap.parse_args(argv)
    stage=None
    try:
        p,st=check_file(a.manifest)
        if st.st_size>1024**2:fail('manifest size limit')
        result=fuse(jload(p.read_text(encoding='utf-8-sig')),p.parent)
        stable_hash(p,st)
        if a.out.exists() or a.out.is_symlink():raise FileExistsError(a.out)
        a.out.parent.mkdir(parents=True,exist_ok=True)
        stage=pathlib.Path(tempfile.mkdtemp(prefix='.trace-fusion-',dir=a.out.parent))
        (stage/'report.json').write_text(json.dumps(result,ensure_ascii=False,indent=2,allow_nan=False)+'\n',encoding='utf-8')
        (stage/'report.html').write_text(render_html(result),encoding='utf-8')
        if a.out.exists() or a.out.is_symlink():raise FileExistsError(a.out)
        stage.rename(a.out)
        print(f"PASS: {len(result['sources'])} sources; {len(result['windows'])} operator ranges; physical Back NOT confirmed. Reports: {a.out}")
    except (OSError,ValueError,KeyError,TypeError,OverflowError,InvalidOperation,UnicodeError,struct.error) as e: ap.error(str(e))
    finally:
        if stage is not None and stage.exists():shutil.rmtree(stage,ignore_errors=True)
if __name__=='__main__':main()
