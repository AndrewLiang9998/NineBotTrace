#!/usr/bin/env python3
"""Read-only PKLG + ReturnKeyLab-v2 audit. Does not output raw private BLE payloads.
Requires explicit target identity (verified by owner) and clock offset.
Does not assume a return HID bit; reports actual incoming mapped HID reports only.
Supports PacketLogger files (ordered by input), classic basic L2CAP and fixed ATT.
Not an EATT/LE CoC or SDP descriptor decoder. Unknown channels are retained as counts.
"""
import argparse, bisect, collections, datetime, hashlib, json, pathlib, struct, sys, os, stat
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "tools"))
from trace_file_identity import path_stat, fd_stat
MAX_FILE=256*1024*1024
MAX_RECORD=1024*1024

class SourceRecord(tuple):
    """Keep physical source/record order without changing the legacy tuple API."""
    def __new__(cls,t,kind,data,source_index,record_index):
        row=super().__new__(cls,(t,kind,data))
        row.source_index=source_index;row.record_index=record_index
        return row

class ACLPacket(tuple):
    """Connection/channel generations are assigned while reading, not by clock."""
    def __new__(cls,values,connection_generation,channel_generation=None):
        row=super().__new__(cls,values)
        row.connection_generation=connection_generation
        row.channel_generation=channel_generation
        return row

def records(paths):
    out=[]; stats=[]; seen=set(); duplicate=0; within_duplicates=0; cross_duplicates=0
    if not 1<=len(paths)<=12:raise ValueError('expected 1 to 12 independent PKLG files')
    for source_index,path in enumerate(paths):
        p=pathlib.Path(path)
        initial=path_stat(p)
        if not stat.S_ISREG(initial.st_mode) or initial.st_size>MAX_FILE: raise ValueError('PKLG file type/size limit')
        def identity(st):return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns
        order='>'
        count=0; types=collections.Counter(); times=collections.defaultdict(list); h=hashlib.sha256(); file_seen=set();retained_repeats=0
        with p.open('rb') as f:
            if identity(fd_stat(f.fileno()))!=identity(initial):raise ValueError('PKLG replaced')
            first=f.read(13);f.seek(0)
            if first:
                if len(first)!=13:raise ValueError('truncated record header')
                def plausible(o):
                    n,_,u,_=struct.unpack(o+'IIIB',first)
                    return 9<=n<=min(MAX_RECORD,initial.st_size-4) and u<1000000
                if not plausible('>'):
                    if not plausible('<'):raise ValueError('invalid PKLG header')
                    order='<'
            while True:
                header=f.read(13)
                if not header: break
                if len(header)!=13: raise ValueError('truncated record header')
                n,s,u,k=struct.unpack(order+'IIIB',header)
                if n<9 or n>MAX_RECORD or u>=1000000: raise ValueError('invalid record header')
                d=f.read(n-9)
                if len(d)!=n-9: raise ValueError('truncated record body')
                h.update(header);h.update(d);count+=1
                if count>600000:raise ValueError('PKLG record limit')
                types[k]+=1;t=s+u/1e6;times[k].append(t)
                key=(s,u,k,d)
                repeated=False
                if key in file_seen:within_duplicates+=1;duplicate+=1;repeated=True
                elif key in seen:cross_duplicates+=1;duplicate+=1;repeated=True
                file_seen.add(key)
                # Equal bytes at an equal timestamp do not prove that two HCI
                # observations are duplicates (coarse clocks and repeated presses).
                # In particular, never discard a connection/reset boundary.
                if repeated:
                    if k not in (0,1,2,3):continue
                    retained_repeats+=1
                if len(out)>=600000:raise ValueError('aggregate PKLG record limit')
                out.append(SourceRecord(t,k,d,source_index,count))
            if identity(fd_stat(f.fileno()))!=identity(initial) or identity(path_stat(p))!=identity(initial):raise ValueError('PKLG changed during read')
        seen.update(file_seen)
        acl=times[2]+times[3]
        stats.append(dict(file=p.name,sha256=h.hexdigest(),records=count,types=dict(types),endian='big' if order=='>' else 'little',acl_first=min(acl,default=None),acl_last=max(acl,default=None),identicalHCIRecordsRetained=retained_repeats))
    # Files stay independent. Timestamp equality is never an identity proof.
    return out,stats,dict(total=duplicate,within_files=within_duplicates,cross_files=cross_duplicates)

def address(b): return b[::-1].hex(':')

def acl_packets(rs):
    links={}; pending={}; requests={}; mapping={}; channels={};generations={};result=[]; timeline=[]; errors=collections.Counter()
    generation=0;channel_generation=0;source=None;first_record=True
    def clear(handle):
        for table in (pending,requests,mapping,channels):
            for key in list(table):
                if key[0]==handle: del table[key]
    def reset(reason):
        if pending:errors['discarded_fragments']+=len(pending)
        for table in (links,pending,requests,mapping,channels,generations):table.clear()
        errors[reason]+=1
    def close_channel(key):
        token=channels.get(key)
        if token is None:return
        for other in list(channels):
            if channels[other]==token:channels.pop(other,None);mapping.pop(other,None)
    for record in rs:
        t,k,d=record;record_source=getattr(record,'source_index',None)
        if not first_record and record_source!=source:reset('source_boundary_resets')
        source=record_source;first_record=False
        if k==0 and len(d)>=3 and d[:2]==b'\x03\x0c' and len(d)==3+d[2]:reset('controller_resets')
        if k==1:
            if len(d)<2 or d[1]!=len(d)-2:
                reset('malformed_hci_events');continue
            if d[0]==0x0e and len(d)>=6 and d[3:5]==b'\x03\x0c' and d[5]==0:reset('controller_resets')
            h=None; link=None
            if d[0]==3 and len(d)==13 and d[2]==0 and d[11]==1:
                h=int.from_bytes(d[3:5],'little')&4095;link=('classic',address(d[5:11]))
            elif d[0]==0x3e and len(d)>=4 and d[2] in (1,10,41) and len(d)>={1:21,10:33,41:36}[d[2]] and d[3]==0:
                h=int.from_bytes(d[4:6],'little')&4095;link=('le',address(d[8:14]))
            if link is not None:
                clear(h);generation+=1;generations[h]=generation;links[h]=link;timeline.append((t,'connect',link,h))
            elif d[0]==5 and len(d)==6 and d[2]==0:
                h=int.from_bytes(d[3:5],'little')&4095; link=links.pop(h,('unknown','unknown'));clear(h);generations.pop(h,None);timeline.append((t,'disconnect',link,h,d[5]))
        if k not in (2,3):continue
        if len(d)<4:errors['short_acl']+=1;continue
        hf,n=struct.unpack_from('<HH',d);h=hf&4095;pb=(hf>>12)&3;data=d[4:];key=(h,k)
        if n!=len(data):errors['acl_length']+=1;pending.pop(key,None);continue
        if pb==1:
            if key not in pending:errors['orphan_continuation']+=1;continue
            st,need,first=pending.pop(key);data=first+data;t=st
        else:
            if key in pending:errors['interrupted_pdu']+=1;del pending[key]
            if len(data)<4:errors['short_l2cap']+=1;continue
            need=int.from_bytes(data[:2],'little')+4
        if len(data)<need:pending[key]=(t,need,data);continue
        if len(data)>need:errors['l2cap_length']+=1;continue
        _,cid=struct.unpack_from('<HH',data);p=data[4:];link=links.get(h,('unknown','unknown'))
        if cid==1 and link[0]=='classic':
            i=0;commands=[]
            while i+4<=len(p):
                cmd,ident,n=struct.unpack_from('<BBH',p,i);v=p[i+4:i+4+n];i+=4+n
                if len(v)!=n:break
                commands.append((cmd,ident,n,v))
            if i!=len(p):errors['short_signal']+=1;commands=[]
            for cmd,ident,n,v in commands:
                if cmd==2 and n==4 and ident:
                    psm,scid=struct.unpack('<HH',v)
                    if scid<0x40 or not psm&1:errors['invalid_channel_request']+=1;continue
                    requests[h,k,ident]=(psm,scid)
                    timeline.append((t,'psm_request',link,h,psm))
                elif cmd==3 and n==8:
                    dcid,scid,status,_=struct.unpack('<HHHH',v);req=requests.get((h,5-k,ident))
                    if req and scid==req[1] and status==0 and dcid>=0x40 and scid>=0x40:
                        psm,_=req
                        for key2 in ((h,5-k,dcid),(h,k,scid)):close_channel(key2)
                        channel_generation+=1
                        for key2 in ((h,5-k,dcid),(h,k,scid)):mapping[key2]=psm;channels[key2]=channel_generation
                        requests.pop((h,5-k,ident),None)
                        timeline.append((t,'psm_open',link,h,psm))
                    elif req and status!=1:
                        requests.pop((h,5-k,ident),None);timeline.append((t,'psm_failed',link,h,req[0],status))
                elif cmd in (6,7) and n==4:
                    dcid,scid=struct.unpack('<HH',v)
                    a,b=(k,5-k) if cmd==6 else (5-k,k)
                    close_channel((h,a,dcid));close_channel((h,b,scid))
        result.append(ACLPacket((t,k,h,link,cid,mapping.get((h,k,cid)),p),generations.get(h),channels.get((h,k,cid))))
    errors['unfinished_fragments']=len(pending)
    return result,timeline,dict(errors)

def iso(t): return datetime.datetime.fromtimestamp(t,datetime.timezone.utc).replace(tzinfo=None).isoformat(timespec='milliseconds') if t is not None else None

def read_json_file(path):
    p=pathlib.Path(path);st=path_stat(p)
    if not stat.S_ISREG(st.st_mode) or st.st_size>16*1024**2:raise ValueError('JSON input type/size limit')
    def unique_pairs(items):
        out={}
        for key,value in items:
            if key in out:raise ValueError('duplicate JSON key')
            out[key]=value
        return out
    def invalid_constant(value):raise ValueError('nonfinite JSON value')
    def identity(s):return s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns
    with p.open('rb') as f:
        if identity(fd_stat(f.fileno()))!=identity(st):raise ValueError('JSON input replaced')
        raw=f.read(16*1024**2+1)
        if len(raw)>16*1024**2 or identity(fd_stat(f.fileno()))!=identity(st) or identity(path_stat(p))!=identity(st):raise ValueError('JSON input changed/oversized')
    try:d=json.loads(raw.decode('utf-8-sig'),object_pairs_hook=unique_pairs,parse_constant=invalid_constant)
    except RecursionError:raise ValueError('JSON nesting exceeds parser limit') from None
    if not isinstance(d,dict):raise ValueError('expected JSON object')
    return d

def write_new_report(path,report):
    # Serialize before creating anything, and never overwrite an input/original.
    data=json.dumps(report,ensure_ascii=False,indent=2,allow_nan=False)+'\n'
    with pathlib.Path(path).open('x',encoding='utf-8') as f:f.write(data)

def audit(paths,labs,classic,le,offset,play=None):
    rs,stats,dups=records(paths); packets,timeline,errors=acl_packets(rs)
    target={('classic',classic.lower()),('le',le.lower())}
    p=[x for x in packets if x[3] in target]
    all_hid=[x for x in p if x[3][0]=='classic' and x[1]==3 and x[5]==0x13 and x[6][:1]==b'\xa1']
    # Distinguish arbitrary matching bytes from HID transport-proven records.
    unmapped=[x for x in p if x[3][0]=='classic' and x[1]==3 and x[5] is None and x[4]>=0x40 and x[6][:1]==b'\xa1']
    # Optional independent alignment check, using only exact observed characteristic bytes.
    alignment=None
    if play:
        data=read_json_file(play);rxindex=collections.defaultdict(list)
        for x in p:
            if x[1]==3 and x[3][0]=='le' and x[4]==4 and x[6][:1] in (b'\x1b',b'\x1d'):
                rxindex[x[6][3:]].append(x[0])
        deltas=[];unique_payloads=set()
        for e in data['events']:
            if e['kind']!='ble.rx' or e.get('truncated') or not e.get('payloadHex'): continue
            v=bytes.fromhex(e['payloadHex'])
            if len(v)<9:continue
            m=[t for t in rxindex.get(v,[]) if abs(t-e['time']-offset)<1]
            if len(m)==1:deltas.append(m[0]-e['time']);unique_payloads.add(v)
        alignment={'matches':len(deltas),'distinct_payloads':len(unique_payloads),'min_delta':min(deltas,default=None),'max_delta':max(deltas,default=None),'verified_within_one_second':len(unique_payloads)>=3}
    sessions=[]
    for path in labs:
        d=read_json_file(path)
        if d.get('schema')!='ReturnKeyLab-v2' or not isinstance(d.get('coverage'),list) or not d['coverage']:raise ValueError('lab schema/coverage missing')
        if d.get('clockDiscontinuities',0):raise ValueError('lab clock discontinuity')
        start=d['createdEpoch'];end=max(c['endEpoch'] for c in d['coverage']);a,b=start+offset,end+offset
        x=[q for q in p if a<=q[0]<b];att=[q for q in x if q[3][0]=='le' and q[4]==4 and q[6]]
        notify=[q for q in att if q[1]==3 and q[6][:1] in (b'\x1b',b'\x1d')];tx=sorted(q[0] for q in att if q[1]==2 and q[6][:1] in (b'\x52',b'\x12') and q[6][1:3]==b'\x2f\x00')
        deltas=[]
        for q in notify:
            i=bisect.bisect_right(tx,q[0]);deltas.append(q[0]-tx[i-1] if i else float('inf'))
        hid=[q for q in all_hid if a<=q[0]<b];windows=[]
        for group in d['groups']:
            if not group['valid'] or group['status']!='confirmed':continue
            for w in group['windows']:
                if not w['valid']:continue
                s,e=w['startEpoch'],w['endEpoch'];aa,bb=s+offset,e+offset
                overlap=sum(max(0,min(e,c['endEpoch'])-max(s,c['startEpoch'])) for c in d['coverage'] if c['active'])
                windows.append(dict(key=group['key'],pattern=group['pressPattern'],surface=group['surface'],attempt=w['attempt'],start_local_clock=iso(aa),end_local_clock=iso(bb),foreground_seconds=round(overlap,3),att=sum(aa<=q[0]<bb for q in att),notifications=sum(aa<=q[0]<bb for q in notify),classic_acl=sum(aa<=q[0]<bb and q[3][0]=='classic' for q in x),hid_reports=[{'time_local_clock':iso(q[0]),'hex':q[6].hex()} for q in hid if aa<=q[0]<bb]))
        # Optional free mode markers: evidence ranges, never proof of hardware operation.
        markers=sorted((e for e in d['events'] if e['source']=='manual' and e['phase']=='marker'),key=lambda e:e['epochSeconds'])
        free=[]
        for i,m in enumerate(markers):
            s=m['epochSeconds'];e=markers[i+1]['epochSeconds'] if i+1<len(markers) else end;aa,bb=s+offset,e+offset
            if not start<=s<e<=end:continue
            free.append(dict(marker=m['code'],start_local_clock=iso(aa),end_local_clock=iso(bb),observed_callbacks=sum(s<=q['epochSeconds']<e and q['source']=='observedInput' for q in d['events']),att=sum(aa<=q[0]<bb for q in att),classic_acl=sum(aa<=q[0]<bb and q[3][0]=='classic' for q in x),hid_reports=[dict(time_local_clock=iso(q[0]),hex=q[6].hex()) for q in hid if aa<=q[0]<bb]))
        sessions.append(dict(file=pathlib.Path(path).name,build=d['build'],events=dict(collections.Counter(e['source'] for e in d['events'])),foreground_seconds=round(sum(c['endEpoch']-c['startEpoch'] for c in d['coverage'] if c['active']),3),target_att=len(att),target_notifications=len(notify),last_att_local_clock=iso(att[-1][0]) if att else None,notify_within_ms={str(ms):sum(dt<=ms/1000 for dt in deltas) for ms in (10,50,100,200,500)},target_classic_acl=sum(q[3][0]=='classic' for q in x),hid_count=len(hid),windows=windows,free_marker_ranges=free))
    return dict(schema='ReturnPacketAudit-v1',offset_seconds=offset,offset_validation=alignment,packetlogger=stats,duplicates=dups,acl_pdus=len(packets),acl_errors=errors,target_classic_channel_counts={f'{k:04x}':v for k,v in collections.Counter(x[5] for x in p if x[3][0]=='classic' and x[5] is not None).items()},target_classic_connection_timeline=[dict(time_local_clock=iso(x[0]),event=x[1],handle=x[3],value=x[4] if len(x)>4 else None,status=x[5] if len(x)>5 else None) for x in timeline if x[2] in target and x[2][0]=='classic'],mapped_hid_reports_entire_capture=len(all_hid),unmapped_hid_like_entire_capture=len(unmapped),sessions=sessions,physical_return_confirmed=False,limitations=['Classic basic L2CAP and fixed ATT only; no EATT/LE CoC/SDP descriptor decoding','Manual windows and markers only describe operator intent','No report is not proof the device did not transmit; capture may omit data','No private BLE payloads or identities are exported; HID reports only on mapped target interrupt channel','Absolute raw PKLG timestamps shown on their encoded clock, not asserted UTC'])

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--pklg',nargs='+',required=True);p.add_argument('--lab',nargs='+',required=True);p.add_argument('--classic',required=True);p.add_argument('--le',required=True);p.add_argument('--offset',required=True,type=float);p.add_argument('--play');p.add_argument('--output',required=True);a=p.parse_args()
    import math,re
    if not math.isfinite(a.offset) or not all(re.fullmatch(r'(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}',x) for x in (a.classic,a.le)):p.error('invalid offset or target address')
    if len(a.pklg)>12 or len(a.lab)>64:p.error('input count limit')
    try:
        out=audit(a.pklg,a.lab,a.classic,a.le,a.offset,a.play);write_new_report(a.output,out)
    except (OSError,ValueError,KeyError,TypeError,IndexError,AttributeError,OverflowError) as e:p.exit(2,'Unable to audit supplied evidence: '+str(e)+'\n')
if __name__=='__main__': main()
