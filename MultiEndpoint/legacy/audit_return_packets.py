#!/usr/bin/env python3
"""Read-only PKLG + ReturnKeyLab-v2 audit. Does not output raw private BLE payloads.
Requires explicit target identity (verified by owner) and clock offset.
Does not assume a return HID bit; reports actual incoming mapped HID reports only.
Supports PacketLogger files (ordered by input), classic basic L2CAP and fixed ATT.
Not an EATT/LE CoC or SDP descriptor decoder. Unknown channels are retained as counts.
"""
import argparse, bisect, collections, datetime, hashlib, json, pathlib, struct, sys, os, stat
MAX_FILE=256*1024*1024
MAX_RECORD=1024*1024

def records(paths):
    out=[]; stats=[]; seen=set(); duplicate=0; within_duplicates=0; cross_duplicates=0
    for path in paths:
        p=pathlib.Path(path)
        initial=p.lstat()
        if not stat.S_ISREG(initial.st_mode) or initial.st_size>MAX_FILE: raise ValueError('PKLG file type/size limit')
        def identity(st):return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns
        order='>'
        count=0; types=collections.Counter(); times=collections.defaultdict(list); h=hashlib.sha256(); file_seen=set()
        with p.open('rb') as f:
            if identity(os.fstat(f.fileno()))!=identity(initial):raise ValueError('PKLG replaced')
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
                if count>600000 or len(out)>600000:raise ValueError('PKLG record limit')
                types[k]+=1;t=s+u/1e6;times[k].append(t)
                key=(s,u,k,d)
                if key in file_seen:within_duplicates+=1;duplicate+=1;continue
                file_seen.add(key)
                if key in seen:cross_duplicates+=1;duplicate+=1;continue
                out.append((t,k,d))
            if identity(os.fstat(f.fileno()))!=identity(initial) or identity(p.lstat())!=identity(initial):raise ValueError('PKLG changed during read')
        seen.update(file_seen)
        acl=times[2]+times[3]
        stats.append(dict(file=p.name,sha256=h.hexdigest(),records=count,types=dict(types),endian='big' if order=='>' else 'little',acl_first=min(acl,default=None),acl_last=max(acl,default=None)))
    # Preserve source record ordering for HCI state. Across rotating files exact duplicates are ignored.
    return out,stats,dict(total=duplicate,within_files=within_duplicates,cross_files=cross_duplicates)

def address(b): return b[::-1].hex(':')

def acl_packets(rs):
    links={}; pending={}; requests={}; mapping={}; result=[]; timeline=[]; errors=collections.Counter()
    def clear(handle):
        for table in (pending,requests,mapping):
            for key in list(table):
                if key[0]==handle: del table[key]
    for t,k,d in rs:
        if k==1 and len(d)>=3:
            h=None; link=None
            if d[0]==3 and len(d)>=13 and d[2]==0:
                h=int.from_bytes(d[3:5],'little')&4095;link=('classic',address(d[5:11]))
            elif d[0]==0x3e and len(d)>=14 and d[2] in (1,10,41) and d[3]==0:
                h=int.from_bytes(d[4:6],'little')&4095;link=('le',address(d[8:14]))
            if link is not None:
                clear(h);links[h]=link;timeline.append((t,'connect',link,h))
            elif d[0]==5 and len(d)>=6 and d[2]==0:
                h=int.from_bytes(d[3:5],'little')&4095; link=links.pop(h,('unknown','unknown'));clear(h);timeline.append((t,'disconnect',link,h,d[5]))
        if k not in (2,3):continue
        if len(d)<4:errors['short_acl']+=1;continue
        hf,n=struct.unpack_from('<HH',d);h=hf&4095;pb=(hf>>12)&3;data=d[4:];key=(h,k)
        if n!=len(data):errors['acl_length']+=1;continue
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
            i=0
            while i+4<=len(p):
                cmd,ident,n=struct.unpack_from('<BBH',p,i);v=p[i+4:i+4+n];i+=4+n
                if len(v)!=n:errors['short_signal']+=1;break
                if cmd==2 and n==4:
                    psm,scid=struct.unpack('<HH',v);requests[h,k,ident]=(psm,scid)
                    timeline.append((t,'psm_request',link,h,psm))
                elif cmd==3 and n==8:
                    dcid,scid,status,_=struct.unpack('<HHHH',v);req=requests.get((h,5-k,ident))
                    if req and scid==req[1] and status==0 and dcid>=0x40 and scid>=0x40:
                        psm,_=req;mapping[h,5-k,dcid]=psm;mapping[h,k,scid]=psm;requests.pop((h,5-k,ident),None)
                        timeline.append((t,'psm_open',link,h,psm))
                    elif req and status!=1:
                        requests.pop((h,5-k,ident),None);timeline.append((t,'psm_failed',link,h,req[0],status))
                elif cmd==7 and n==4:
                    dcid,scid=struct.unpack('<HH',v)
                    mapping.pop((h,5-k,dcid),None);mapping.pop((h,k,scid),None)
        result.append((t,k,h,link,cid,mapping.get((h,k,cid)),p))
    errors['unfinished_fragments']=len(pending)
    return result,timeline,dict(errors)

def iso(t): return datetime.datetime.fromtimestamp(t,datetime.timezone.utc).replace(tzinfo=None).isoformat(timespec='milliseconds') if t is not None else None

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
        data=json.load(open(play));rxindex=collections.defaultdict(list)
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
        d=json.load(open(path));start=d['createdEpoch'];end=d['coverage'][-1]['endEpoch'];a,b=start+offset,end+offset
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
    out=audit(a.pklg,a.lab,a.classic,a.le,a.offset,a.play);pathlib.Path(a.output).write_text(json.dumps(out,ensure_ascii=False,indent=2,allow_nan=False)+'\n',encoding='utf-8')
if __name__=='__main__': main()
