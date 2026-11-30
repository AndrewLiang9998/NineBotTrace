#!/usr/bin/env python3
"""File-only SDP/HID descriptor audit. No device connections or control writes.
Associates descriptors with mapped HID channels only inside a single recorded
HCI connection generation; never promotes a Usage or raw mask to a physical key.
Supports classic SDP ServiceAttribute request/response continuation and HID short
items for single-bit variable Input fields. Rotated logs are independent sources.
"""
from __future__ import annotations
import argparse, bisect, collections, hashlib, json, pathlib, struct, sys
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'legacy'))
from audit_return_packets import records, acl_packets
MAX_SDP=65536
MAX_DEPTH=12
NAMES={0xCD:'Play/Pause',0x183:'Consumer Control Application',0xB5:'Scan Next Track',0xB6:'Scan Previous Track',0xEA:'Volume Decrement',0xE9:'Volume Increment',0x225:'AC Forward',0x224:'AC Back'}

def element(b,i=0,depth=0):
    if depth>MAX_DEPTH or i>=len(b):raise ValueError('SDP element bounds')
    h=b[i];i+=1;typ,sz=h>>3,h&7
    if typ==0:
        if sz!=0:raise ValueError('invalid nil element')
        n=0
    elif sz<=4:n=1<<sz
    else:
        k=1<<(sz-5)
        if i+k>len(b):raise ValueError('SDP size bounds')
        n=int.from_bytes(b[i:i+k],'big');i+=k
    if n>MAX_SDP or i+n>len(b):raise ValueError('SDP data bounds')
    raw=b[i:i+n];end=i+n
    if typ in (6,7):
        items=[];j=0
        while j<len(raw):
            item,j=element(raw,j,depth+1);items.append(item)
            if len(items)>2048:raise ValueError('too many SDP elements')
        return (typ,items),end
    return (typ,raw),end

def scalar(e):
    if e[0] not in (1,3) or not isinstance(e[1],bytes):raise ValueError('expected SDP integer/UUID')
    return int.from_bytes(e[1],'big')

def sdp_descriptor(raw):
    root,end=element(raw)
    if end!=len(raw) or root[0]!=6 or len(root[1])%2:raise ValueError('invalid attribute list')
    attrs={}
    for i in range(0,len(root[1]),2):
        k,v=root[1][i:i+2]
        if k[0]!=1 or len(k[1])!=2:raise ValueError('invalid attribute ID')
        k=scalar(k)
        if k in attrs:raise ValueError('duplicate attribute')
        attrs[k]=v
    classes=attrs.get(1,(6,[]))
    if classes[0]!=6 or not any(e[0]==3 and scalar(e)==0x1124 for e in classes[1]):return None
    desc=attrs.get(0x206)
    if desc is None or desc[0]!=6:raise ValueError('missing descriptor list')
    reports=[]
    for item in desc[1]:
        if item[0]!=6 or len(item[1])!=2:raise ValueError('invalid descriptor entry')
        typ,val=item[1]
        if scalar(typ)==0x22 and val[0]==4:reports.append(val[1])
    if len(reports)!=1:raise ValueError('ambiguous report descriptor')
    name=attrs.get(0x100,(4,b''))
    # Do not print arbitrary device names; target service label only.
    return {'service':'ninebot HID' if name==(4,b'ninebot HID') else 'HID service','descriptor':reports[0]}

def hid_fields(b):
    if len(b)>4096:raise ValueError('descriptor limit')
    glob={'page':0,'size':0,'count':0,'id':0};stack=[];local=[];umin=None;umax=None;offsets=collections.defaultdict(int);fields=[];i=0
    while i<len(b):
        tag=b[i];i+=1
        if tag==0xFE:
            if i+2>len(b):raise ValueError('truncated long item')
            n=b[i];i+=2
            if i+n>len(b):raise ValueError('truncated long data')
            i+=n;continue
        n=(0,1,2,4)[tag&3];typ=(tag>>2)&3;kind=tag>>4
        if i+n>len(b):raise ValueError('truncated HID item')
        value=int.from_bytes(b[i:i+n],'little');i+=n
        if typ==1:
            key={0:'page',7:'size',8:'id',9:'count'}.get(kind)
            if key:
                if key=='id' and not 1<=value<=255:raise ValueError('invalid report ID')
                glob[key]=value
            elif kind==10:stack.append(glob.copy())
            elif kind==11:
                if not stack:raise ValueError('HID global stack underflow')
                glob=stack.pop()
            if len(stack)>16:raise ValueError('HID stack limit')
        elif typ==2:
            usage=(value>>16,value&0xffff) if n==4 else (glob['page'],value)
            if kind==0:local.append(usage)
            elif kind==1:umin=usage
            elif kind==2:umax=usage
        elif typ==0:
            if kind==8:
                size,count,rid=glob['size'],glob['count'],glob['id']
                if size>64 or count>4096 or offsets[rid]+size*count>32768:raise ValueError('HID report limit')
                # Data/Variable single-bit usages, including relative flags; do not infer physical press.
                if size==1 and value&3==2:
                    usages=list(local)
                    if not usages and umin and umax and umin[0]==umax[0] and 0<=umax[1]-umin[1]<4096:
                        usages=[(umin[0],x) for x in range(umin[1],umax[1]+1)]
                    if len(usages)==count:
                        for j,(page,usage) in enumerate(usages):
                            bit=offsets[rid]+j
                            fields.append({'reportID':rid,'bit':bit,'page':page,'usage':usage,'relative':bool(value&4),'meaning':NAMES.get(usage,'other') if page==12 else 'other'})
                offsets[rid]+=size*count
            local=[];umin=None;umax=None
    if stack:raise ValueError('unclosed HID global stack')
    if 0 in offsets and len(offsets)>1:raise ValueError('mixed report ID framing')
    return fields,dict(offsets)

def request(p):
    if len(p)<8:raise ValueError('short SDP request')
    handle=int.from_bytes(p[:4],'big');attrs,end=element(p,6)
    if not handle or int.from_bytes(p[4:6],'big')<7 or attrs[0]!=6 or not attrs[1]:raise ValueError('invalid SDP attribute request')
    for item in attrs[1]:
        if item[0]!=1 or len(item[1]) not in (2,4):raise ValueError('invalid SDP attribute selector')
        if len(item[1])==4 and item[1][:2]>item[1][2:]:raise ValueError('reversed SDP attribute range')
    if end>=len(p) or end+1+p[end]!=len(p):raise ValueError('request continuation bounds')
    return handle,p[end+1:]

def response(p):
    if len(p)<3:raise ValueError('short SDP response')
    n=int.from_bytes(p[:2],'big');end=2+n
    if end>=len(p) or end+1+p[end]!=len(p):raise ValueError('response continuation bounds')
    return p[2:end],p[end+1:]

def file_audit(path):
    rs,stats,duplicates=records([path]);packets,timeline,errors=acl_packets(rs)
    # Bind protocol evidence to source-order generations. Equal/reversed wall
    # timestamps must never move a descriptor across a disconnect/reconnect.
    pending={};chains={};services={};counts=collections.Counter();unassociated=collections.Counter();problems=collections.Counter()
    for packet in packets:
        t,k,h,link,cid,psm,p=packet
        gen=(h,packet.connection_generation,link) if packet.connection_generation is not None and link[0]=='classic' else None
        if psm==1 and gen and len(p)>=5:
            typ,tx,n=struct.unpack_from('>BHH',p)
            if n!=len(p)-5:problems['badSDPLength']+=1;continue
            channel=packet.channel_generation;transaction=(gen,channel,tx)
            try:
                if k==2 and typ in (2,4,6):pending.pop(transaction,None)
                if k==2 and typ==4:
                    record,token=request(p[5:]);pending[transaction]=(record,token)
                elif k==3 and typ==5:
                    req=pending.pop(transaction,None)
                    if not req:problems['unmatchedSDPResponse']+=1;continue
                    record,oldtoken=req;part,token=response(p[5:]);previous=b''
                    if oldtoken:
                        previous=chains.pop((gen,channel,record,oldtoken),None)
                        if previous is None:problems['missingContinuation']+=1;continue
                    total=previous+part
                    if len(total)>MAX_SDP:raise ValueError('SDP continuation limit')
                    if token:chains[(gen,channel,record,token)]=total;continue
                    desc=sdp_descriptor(total)
                    if desc:
                        fields,bits=hid_fields(desc['descriptor'])
                        item={'service':desc['service'],'descriptorSHA256':hashlib.sha256(desc['descriptor']).hexdigest(),'descriptorBytes':len(desc['descriptor']),'attributeBytes':len(total),'reportFields':fields,'inputBits':bits}
                        if gen in services and services[gen]!=item:problems['conflictingDescriptor']+=1;services[gen]=None
                        elif gen not in services:services[gen]=item
            except ValueError:problems['invalidSDPOrHID']+=1
        if k==3 and p[:1]==b'\xa1':
            if gen and psm==0x13:counts[(gen,p)]+=1
            elif psm is None and len(p)==3 and p[1]==1:unassociated[p.hex(' ')]+=1
    results=[]
    for gen,svc in services.items():
        if not svc:continue
        local={p:n for (g,p),n in counts.items() if g==gen};fields=svc['reportFields']; report_sizes=svc['inputBits']
        by_usage=[];valid=0;invalid=0;raw_counts=collections.Counter()
        for p,n in local.items():
            rid=p[1] if len(p)>1 and any(report_sizes) else 0
            data=p[2:] if any(report_sizes) else p[1:]
            if rid not in report_sizes or len(data)!=(report_sizes[rid]+7)//8:invalid+=n;continue
            valid+=n
            if rid==1 and len(data)==1:raw_counts[p.hex(' ')]+=n
        for f in fields:
            hits=0
            for p,n in local.items():
                rid=p[1] if len(p)>1 and any(report_sizes) else 0
                data=p[2:] if any(report_sizes) else p[1:]
                if rid==f['reportID'] and len(data)==(report_sizes[rid]+7)//8 and (data[f['bit']//8]>>(f['bit']%8))&1:
                    hits+=n
            by_usage.append(dict(f,reportBitSetCount=hits))
        results.append({**svc,'reportFields':by_usage,'mappedHIDInputReports':sum(local.values()),'descriptorLengthMatchedReports':valid,'descriptorLengthMismatchReports':invalid,'reportID1OneByteCounts':dict(sorted(raw_counts.items())),'physicalKeyConfirmed':False})
    return {'file':stats[0]['file'],'sha256':stats[0]['sha256'],'rawRecordCount':stats[0]['records'],'deduplicatedRecords':len(rs),'withinFileExactDuplicates':duplicates['within_files'],'identicalHCIRecordsRetained':stats[0]['identicalHCIRecordsRetained'],'recordCountingPolicy':'Equal HCI bytes/timestamps are retained observations, not asserted unique transmissions; only repeated non-HCI context is removed.','aclParserIssues':errors,'sdpIssues':dict(problems),'services':results,'unassociatedHIDShapedBytes':dict(unassociated),'physicalBackConfirmed':False,'scope':'Single-file, confirmed classic channel and SDP descriptor only; no rotated-log identity inheritance.'}

def main(argv=None):
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('pklg',nargs='+',type=pathlib.Path);p.add_argument('--out',required=True,type=pathlib.Path);a=p.parse_args(argv)
    if len(a.pklg)>12:p.error('maximum 12 independent files')
    try:
        result={'schema':'NineBotTrace-HIDServiceAudit-v1','files':[file_audit(f) for f in a.pklg],'physicalBackConfirmed':False,'interpretation':'HID usage and bit observations are not physical button attribution. Absence is not proof of no transmission.'}
        with a.out.open('x',encoding='utf-8') as f:json.dump(result,f,ensure_ascii=False,indent=2);f.write('\n')
    except (OSError,ValueError) as e:p.exit(2,str(e)+'\n')
if __name__=='__main__':main()
