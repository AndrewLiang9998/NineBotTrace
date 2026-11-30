#!/usr/bin/env python3
"""Offline ATT service/characteristic/descriptor inventory from authorized PKLG.
Only observed discovery metadata and notification counts. No value decryption,
connection, private keys, active probes or identity inference across log rotation.
Fixed ATT CID 4 only; dynamic EATT is explicitly not decoded here.
"""
from __future__ import annotations
import argparse,bisect,collections,json,pathlib,struct,sys
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'legacy'))
from audit_return_packets import records,acl_packets

def u16(b,i=0):return int.from_bytes(b[i:i+2],'little')
def uuid(b):
    if len(b)==2:return f'{u16(b):04X}'
    if len(b)==16:
        s=b[::-1].hex().upper()
        if s.startswith('0000') and s[8:]=='00001000800000805F9B34FB':return s[4:8]
        return '-'.join((s[:8],s[8:12],s[12:16],s[16:20],s[20:]))
    raise ValueError('UUID width')

def parse_discovery(req,p):
    """Return discovery rows, only after matching request type/range/direction."""
    op=req[0]; a,b=u16(req,1),u16(req,3)
    if not 0<a<=b:raise ValueError('bad request range')
    if op in (8,16):
        if len(req) not in (7,21):raise ValueError('bad discovery request')
        kind=uuid(req[5:]); expected=9 if op==8 else 17
        if p[0]!=expected or len(p)<2:raise ValueError('wrong discovery response')
        n=p[1]; body=p[2:]
        if n==0 or not body or len(body)%n:raise ValueError('bad list size')
        if op==16 and kind in ('2800','2801'):
            if n not in (6,20):raise ValueError('bad service entry')
            out=[('service',u16(x),u16(x,2),uuid(x[4:])) for x in (body[i:i+n] for i in range(0,len(body),n))]
            if any(not a<=r[1]<=r[2]<=b for r in out):raise ValueError('service range')
        elif op==8 and kind=='2803':
            if n not in (7,21):raise ValueError('bad characteristic entry')
            out=[('characteristic',u16(x),u16(x,3),uuid(x[5:]),x[2]) for x in (body[i:i+n] for i in range(0,len(body),n))]
            if any(not a<=r[1]<r[2]<=b for r in out):raise ValueError('characteristic range')
        else:return [] # never interpret arbitrary characteristic read results
    elif op==4:
        if len(req)!=5 or p[0]!=5 or len(p)<2 or p[1] not in (1,2):raise ValueError('bad find info')
        n=4 if p[1]==1 else 18;body=p[2:]
        if not body or len(body)%n:raise ValueError('bad info list')
        out=[('attribute',u16(x),uuid(x[2:])) for x in (body[i:i+n] for i in range(0,len(body),n))]
        if any(not a<=r[1]<=b for r in out):raise ValueError('attribute range')
    elif op==6:
        if len(req)<7 or p[0]!=7:raise ValueError('bad find-by-value')
        if u16(req,5) not in (0x2800,0x2801) or len(req) not in (9,23):return []
        body=p[1:];n=4
        if not body or len(body)%n:raise ValueError('bad service value list')
        out=[('service',u16(x),u16(x,2),uuid(req[7:])) for x in (body[i:i+n] for i in range(0,len(body),n))]
        if any(not a<=r[1]<=r[2]<=b for r in out):raise ValueError('service range')
    else: return []
    if any(x[1]>=y[1] for x,y in zip(out,out[1:])):raise ValueError('unordered/duplicate handles')
    return out

class Session:
    def __init__(self):
        self.pending={};self.entries={};self.conflicts=set();self.issues=collections.Counter();self.notifications=collections.Counter();self.opcodes=collections.Counter();self.first=None;self.last=None;self.reads={};self.readConflicts=set();self.invalidated=False;self.serviceChanges=0;self.readHandle=None
    def ingest(self,t,k,p):
        if not p:return
        self.first=t if self.first is None else min(t,self.first);self.last=t if self.last is None else max(t,self.last)
        op=p[0];self.opcodes[f'{op:02X}']+=1
        # Only phone -> peripheral discovery and peer -> phone notifications.
        # Other directions counted, never treated as vehicle inputs.
        # Remember a read only long enough to identify an already observed
        # standard Report Reference descriptor. No arbitrary value is exported.
        if k==2 and op in (0x02,0x04,0x06,0x08,0x0A,0x0C,0x0E,0x10,0x12,0x16,0x18,0x20):
            self.readHandle=u16(p,1) if op==0x0A and len(p)==3 and u16(p,1)>0 else None
        if k==3 and op==0x0B:
            h=self.readHandle;self.readHandle=None
            if h is not None and self.entries.get(('attribute',h))==('attribute',h,'2908') and ('attribute',h) not in self.conflicts:
                if len(p)!=3 or p[2] not in (1,2,3):self.issues['invalidReportReference']+=1
                else:
                    value=(p[1],p[2]);old=self.reads.get(h)
                    if old is not None and old!=value:self.readConflicts.add(h)
                    self.reads[h]=value
        if k==3 and op==1 and len(p)>=2 and p[1]==0x0A:self.readHandle=None
        if k==2 and op in (0x02,0x0A,0x0C,0x0E,0x12,0x16,0x18,0x20):
            # Other ATT requests supersede an outstanding discovery in a partial capture.
            if self.pending: self.issues['supersededRequest']+=1;self.pending.clear()
        if k==2 and op in (4,6,8,16):
            if len(p)<5:self.issues['shortRequest']+=1;return
            if self.pending:self.issues['supersededRequest']+=1
            self.pending={op:p};return
        if k==3 and op in (5,7,9,17,1):
            expected={5:4,7:6,9:8,17:16}.get(op,p[1] if len(p)>1 else -1)
            req=self.pending.pop(expected,None)
            if req is None:
                if op!=1:self.issues['unmatchedDiscoveryResponse']+=1
                return
            if op==1:return
            try:rows=parse_discovery(req,p)
            except ValueError:self.issues['invalidDiscoveryResponse']+=1;return
            for r in rows:
                key=(r[0],r[1]);old=self.entries.get(key)
                if old is not None and old!=r:self.conflicts.add(key)
                self.entries[key]=r
        if k==3 and op in (0x1B,0x1D):
            if len(p)<3 or not u16(p,1):self.issues['invalidNotification']+=1;return
            h=u16(p,1);self.notifications[h]+=1
            # A known GATT Service Changed indication invalidates the cached
            # topology. Do not retrospectively map old notifications to new handles.
            if op==0x1D and any(r[0]=='characteristic' and r[2]==h and r[3]=='2A05' for key,r in self.entries.items() if key not in self.conflicts):
                self.invalidated=True;self.serviceChanges+=1;self.pending.clear();self.readHandle=None
        elif k==3 and op==0x23:
            # Multiple Handle Value Notification: validate whole frame first.
            i=1;handles=[]
            while i<len(p):
                if len(p)-i<4:self.issues['invalidMultipleNotification']+=1;return
                h,n=u16(p,i),u16(p,i+2);i+=4
                if h==0 or n>len(p)-i:self.issues['invalidMultipleNotification']+=1;return
                handles.append(h);i+=n
            if not handles:self.issues['invalidMultipleNotification']+=1;return
            self.notifications.update(handles)
    def summary(self):
        rows=[r for key,r in self.entries.items() if key not in self.conflicts]
        services=sorted((r for r in rows if r[0]=='service'),key=lambda r:r[1]);chars=sorted((r for r in rows if r[0]=='characteristic'),key=lambda r:r[1]);attrs=sorted((r for r in rows if r[0]=='attribute'),key=lambda r:r[1]);
        # A value handle belongs to a service only when the declaration and value
        # are in exactly one discovered service range. Never infer from UUID alone.
        mapping={};ambiguous=set()
        for _,decl,val,uid,props in chars:
            candidates=[s for s in services if s[1]<=decl<val<=s[2]]
            if len(candidates)!=1:continue
            if val in mapping:ambiguous.add(val)
            mapping[val]={'declarationHandle':decl,'valueHandle':val,'uuid':uid,'serviceUUID':candidates[0][3],'properties':props}
        for h in ambiguous:mapping.pop(h,None)
        references=[]
        for _,h,uid in attrs:
            if uid!='2908' or h not in self.reads or h in self.readConflicts:continue
            # Find the preceding declaration, with the descriptor before the next
            # declaration in the same uniquely identified HID service range.
            owners=[v for val,v in mapping.items() if val<h and v['serviceUUID']=='1812' and v['uuid']=='2A4D' and any(s[1]<=v['declarationHandle']<h<=s[2] and s[3]=='1812' for s in services)]
            if not owners:continue
            owner=max(owners,key=lambda x:x['valueHandle'])
            if any(owner['declarationHandle']<c[1]<=h for c in chars):continue
            if any(key[1]>owner['declarationHandle'] and key[1]<=h for key in self.conflicts if key[0]=='characteristic'):continue
            rid,kind=self.reads[h];references.append(dict(descriptorHandle=h,candidateValueHandle=owner['valueHandle'],association='nearestObservedDeclarationOnly',reportID=rid,reportType={1:'input',2:'output',3:'feature'}[kind]))
        if self.invalidated:
            # Counts still retained, but attribution is unsafe after topology change.
            mapping={};references=[]
        hid=[dict(v,notificationCount=self.notifications.get(h,0)) for h,v in sorted(mapping.items()) if v['serviceUUID']=='1812']
        return {'firstATT':self.first,'lastATT':self.last,'opcodes':dict(self.opcodes),'discoveryIssues':dict(self.issues),'conflictingMetadataKeys':len(self.conflicts),'pendingDiscoveryRequests':len(self.pending),'serviceRanges':[{'start':r[1],'end':r[2],'uuid':r[3]} for r in services],'characteristicsDiscovered':len(chars),'attributesDiscovered':len(attrs),'reportReferenceDescriptorHandles':[r[1] for r in attrs if r[2]=='2908'],'hidServiceObserved':any(r[3]=='1812' for r in services),'hidCharacteristics':hid,'incomingNotifications':sum(self.notifications.values()),'mappedNotificationCount':sum(n for h,n in self.notifications.items() if h in mapping),'unmappedNotificationCount':sum(n for h,n in self.notifications.items() if h not in mapping),'hidReportCharacteristicNotifications':sum(self.notifications.get(h,0) for h,v in mapping.items() if v['serviceUUID']=='1812' and v['uuid']=='2A4D'),'reportReferencesObserved':references,'reportReferenceConflicts':len(self.readConflicts),'serviceChangedIndications':self.serviceChanges,'topologyInvalidated':self.invalidated,'physicalBackConfirmed':False}

def audit_file(path):
    rs,stats,dups=records([path]);pkts,timeline,errors=acl_packets(rs)
    lifecycle=collections.defaultdict(list)
    for r in timeline:
        if r[1] in ('connect','disconnect'):lifecycle[r[3]].append(r)
    for a in lifecycle.values():a.sort(key=lambda r:r[0])
    times={h:[r[0] for r in a] for h,a in lifecycle.items()};sessions={};unassociated=0
    for t,k,h,link,cid,psm,p in pkts:
        if cid!=4:continue
        i=bisect.bisect_right(times.get(h,[]),t)-1
        if i<0 or link[0]!='le' or lifecycle[h][i][1]!='connect' or lifecycle[h][i][2]!=link:
            unassociated+=1;continue
        key=(h,i);sessions.setdefault(key,Session()).ingest(t,k,p)
    return {'file':stats[0]['file'],'sha256':stats[0]['sha256'],'rawRecords':stats[0]['records'],'aclParserIssues':errors,'unassociatedFixedATT':unassociated,'sessions':[dict(sessionIndex=i+1,**s.summary()) for i,s in enumerate(sessions.values())]}

def main(argv=None):
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('pklg',nargs='+',type=pathlib.Path);p.add_argument('--out',required=True,type=pathlib.Path);a=p.parse_args(argv)
    if len(a.pklg)>12:p.error('max 12 independent files')
    try:
        result={'schema':'NineBotTrace-ATTInventory-v1','scope':'Fixed ATT discovery metadata, per-file known LE connection generations, no address output or payload values; no EATT/physical key attribution.','files':[audit_file(x) for x in a.pklg],'physicalBackConfirmed':False}
        with a.out.open('x',encoding='utf-8') as f:json.dump(result,f,ensure_ascii=False,indent=2);f.write('\n')
    except (OSError,ValueError) as e:p.exit(2,str(e)+'\n')
if __name__=='__main__':main()
