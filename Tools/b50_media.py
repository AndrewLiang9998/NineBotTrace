"""Metadata-only AVRCP classification and live/PKLG report field validation."""
import math
from collections import Counter

LIVE_KINDS=frozenset('observing suspended volume route testStarted testStopped testBlocked testFailed interruption interruptionEnded secondaryAudioSilenced secondaryAudioResumed play pause toggle next previous stop skipForward skipBackward seekForward seekBackward like dislike bookmark changeRepeatMode changeShuffleMode changePlaybackRate changePlaybackPosition'.split())
ROUTES=frozenset('speaker receiver bluetoothA2DP bluetoothHFP bluetoothLE headphones carAudio airPlay usb other'.split())
WIRE_KINDS=frozenset('passPress passRelease passResponse volumeSet volumeResponse volumeChanged volumeRegistration playStatusQuery playStatusResponse notificationOther other unparsed'.split())
SAMPLE_KINDS=frozenset('passPress passRelease volumeSet volumeChanged'.split())
WIRE_KEYS=frozenset(d+k for d in ('in.','out.') for k in WIRE_KINDS)


def classify_avrcp(b):
    """Only invoke on a negotiated AVCTP control channel. No payload exported."""
    bad=('unparsed',None);other=('other',None)
    if len(b)<3 or b[0]&12:return bad
    if b[0]&1 or b[1:3]!=bytes([0x11,0x0e]):return other
    if len(b)<6 or b[3]&0xf0:return bad
    response=bool(b[0]&2);ctype=b[3]&15
    if b[5]==0x7c:
        if b[4]!=0x48 or len(b)<8 or len(b)!=8+b[7]:return bad
        if response:return 'passResponse',None
        if ctype!=0:return bad
        return ('passRelease' if b[6]&128 else 'passPress'),b[6]&127
    if b[5]!=0:return other
    if len(b)<13:return bad
    if b[4]!=0x48 or b[6:9]!=bytes([0,0x19,0x58]):return other
    if b[10]!=0 or len(b)!=13+(b[11]<<8)+b[12]:return bad
    pdu=b[9]
    if pdu==0x30:
        if not response and ctype==1 and len(b)==13:return 'playStatusQuery',None
        if response and ctype==12 and len(b)==22:return 'playStatusResponse',None
    elif pdu==0x50:
        if len(b)!=14 or b[13]&128:return other
        if not response and ctype==0:return 'volumeSet',None
        if response and ctype==9:return 'volumeResponse',None
    elif pdu==0x31:
        if len(b)<14:return bad
        if b[13]==13:
            if not response and ctype==3 and len(b)==18:return 'volumeRegistration',None
            if response and ctype==13 and len(b)==15 and not b[14]&128:return 'volumeChanged',None
        return 'notificationOther',None
    return other


def wire_summary():return {'total':0,'counts':{},'samples':[],'omitted':0}


def observe_wire(summary,record,incoming,data):
    kind,op=classify_avrcp(data); key=('in.' if incoming else 'out.')+kind
    summary['total']+=1; summary['counts'][key]=summary['counts'].get(key,0)+1
    if kind not in SAMPLE_KINDS:return False
    if summary['omitted'] or len(summary['samples'])>=16:
        summary['omitted']+=1;return False
    event={'recordIndex':record,'incoming':incoming,'kind':kind}
    if op is not None:event['operation']=op
    summary['samples'].append(event);return True


def integer(v,lo,hi):return type(v) is int and lo<=v<=hi

def number(v,lo,hi):return type(v) in (int,float) and lo<=v<=hi and math.isfinite(v)

def require(ok):
    if not ok:raise ValueError('b50_media_invalid')


def counts_valid(value,keys,total):
    require(isinstance(value,dict) and set(value)<=keys and all(integer(v,1,total) for v in value.values()) and sum(value.values())==total)
    return dict(value)


def clean_live_event(item):
    require(isinstance(item,dict))
    kind=item.get('kind'); seq=item.get('sequence'); t=item.get('elapsedSeconds')
    require(isinstance(kind,str) and kind in LIVE_KINDS and integer(seq,1,1000000) and number(t,0,900) and t<900)
    row={'kind':kind,'sequence':seq,'elapsedSeconds':t}
    if kind=='volume':
        a,b=item.get('before'),item.get('after')
        require(number(a,0,1) and number(b,0,1) and a!=b and item.get('routes') is None)
        row.update(before=a,after=b)
    elif kind in ('observing','route'):
        routes=item.get('routes')
        require(item.get('before') is None and item.get('after') is None and isinstance(routes,list) and len(routes)<=10 and all(isinstance(r,str) and r in ROUTES for r in routes) and len(set(routes))==len(routes))
        row['routes']=routes
    else:require(all(item.get(k) is None for k in ('before','after','routes')))
    level=item.get('volumeLevel')
    if level is not None:
        require(kind in ('observing','route') and number(level,0,1));row['volumeLevel']=level
    phase=item.get('seekPhase')
    if kind in ('seekForward','seekBackward'):
        require(phase in ('begin','end','unknown'));row['seekPhase']=phase
    else:require(phase is None)
    skip=item.get('skipSeconds')
    if skip is not None:
        require(kind in ('skipForward','skipBackward') and number(skip,0,3600));row['skipSeconds']=skip
    return row


def sanitize_media_capture(value):
    require(isinstance(value,dict))
    total=value.get('total'); omitted=value.get('omitted'); events=value.get('events')
    require(integer(total,0,1000000) and integer(omitted,0,total) and isinstance(events,list) and len(events)<=128 and len(events)==total-omitted)
    counts=counts_valid(value.get('counts'),LIVE_KINDS,total)
    clean=[clean_live_event(e) for e in events]
    require(all(e['sequence']==i+1 for i,e in enumerate(clean)))
    result={'total':total,'omitted':omitted,'counts':counts,'events':clean}
    if total:
        last=clean_live_event(value.get('last'));require(last['sequence']==total and (omitted>0 or last==clean[-1]));result['last']=last
    else:require(value.get('last') is None)
    retained={e['sequence']:e for e in clean}
    if 'recentEvents' in value:
        recent=value['recentEvents'];require(isinstance(recent,list) and 1<=len(recent)<=min(24,total));recent=[clean_live_event(e) for e in recent]
        require(recent[-1]==result.get('last') and all(e['sequence']==total-len(recent)+i+1 for i,e in enumerate(recent)))
        for e in recent:
            require(e['sequence'] not in retained or retained[e['sequence']]==e);retained[e['sequence']]=e
        result['recentEvents']=recent
    if total:
        last=result['last'];require(last['sequence'] not in retained or retained[last['sequence']]==last);retained[last['sequence']]=last
    if 'lastVolume' in value:
        require(number(value['lastVolume'],0,1));result['lastVolume']=value['lastVolume']
    if 'lastRoutes' in value:
        routes=value['lastRoutes'];require(isinstance(routes,list) and len(routes)<=10 and all(isinstance(r,str) and r in ROUTES for r in routes) and len(set(routes))==len(routes));result['lastRoutes']=routes
    if 'volumeDirections' in value:
        d=value['volumeDirections'];require(isinstance(d,dict) and set(d)=={'up','down'} and all(integer(v,0,1000000) for v in d.values()) and sum(d.values())<=counts.get('volume',0));result['volumeDirections']=d
    require(all(n<=counts.get(k,0) for k,n in Counter(e['kind'] for e in retained.values()).items()))
    return result


def sanitize_media_wire(value,records):
    require(isinstance(value,dict) and integer(records,0,100000000))
    total=value.get('total');omitted=value.get('omitted');samples=value.get('samples')
    require(integer(total,0,records) and integer(omitted,0,total) and isinstance(samples,list) and len(samples)<=16)
    counts=counts_valid(value.get('counts'),WIRE_KEYS,total)
    require(len(samples)+omitted==sum(n for k,n in counts.items() if k.split('.',1)[1] in SAMPLE_KINDS))
    clean=[];previous=0
    for item in samples:
        require(isinstance(item,dict));kind=item.get('kind');idx=item.get('recordIndex');incoming=item.get('incoming');op=item.get('operation')
        require(isinstance(kind,str) and kind in SAMPLE_KINDS and integer(idx,previous+1,records) and type(incoming) is bool)
        row={'kind':kind,'recordIndex':idx,'incoming':incoming};previous=idx
        if kind in ('passPress','passRelease'):require(integer(op,0,127));row['operation']=op
        else:require(op is None)
        if item.get('positions') is not None:
            positions=item['positions'];require(isinstance(positions,list) and len(positions)<=5);cleanpos=[];seen=set()
            for pos in positions:
                require(isinstance(pos,dict));off=pos.get('offsetSeconds');t=pos.get('elapsedSeconds')
                require(integer(off,-50400,50400) and off not in seen and number(t,0,900) and t<900);seen.add(off)
                cleanpos.append({'offsetSeconds':off,'elapsedSeconds':t})
            row['positions']=cleanpos
        clean.append(row)
    require(all(n<=counts.get(k,0) for k,n in Counter(('in.' if e['incoming'] else 'out.')+e['kind'] for e in clean).items()))
    return {'total':total,'counts':counts,'samples':clean,'omitted':omitted}


def correlate_marks(marks,media,wire,offset):
    """Near-time observation only, never mapping or de-duplication. Missing details stay unknown."""
    result=[]
    for i,m in enumerate(marks):
        t=m['elapsedSeconds']
        source=media or {}
        unique={e['sequence']:e for e in source.get('events',[])+source.get('recentEvents',[])+([source['last']] if 'last' in source else [])}
        live=[{'sequence':e['sequence'],'kind':e['kind'],'deltaSeconds':e['elapsedSeconds']-t,**({'seekPhase':e['seekPhase']} if 'seekPhase' in e else {}),**({'skipSeconds':e['skipSeconds']} if 'skipSeconds' in e else {})} for e in sorted(unique.values(),key=lambda e:e['sequence']) if e['kind'] in ('volume','play','pause','toggle','next','previous','stop','skipForward','skipBackward','seekForward','seekBackward','like','dislike','bookmark','changeRepeatMode','changeShuffleMode','changePlaybackRate','changePlaybackPosition','interruption','interruptionEnded','secondaryAudioSilenced','secondaryAudioResumed','route') and abs(e['elapsedSeconds']-t)<=2]
        offline=[{'recordIndex':s['recordIndex'],'kind':s['kind'],'incoming':s['incoming'],'deltaSeconds':p['elapsedSeconds']-t} for s in (wire or {}).get('samples',[]) for p in s.get('positions',[]) if p['offsetSeconds']==offset and abs(p['elapsedSeconds']-t)<=2]
        result.append({'markIndex':i,'expected':m['expected'],'nearbyLive':live,'nearbyWire':offline})
    source=media or {}
    unique={e['sequence'] for e in source.get('events',[])+source.get('recentEvents',[])+([source['last']] if 'last' in source else [])}
    total=source.get('total')
    return {'offsetSeconds':offset,'marks':result,'liveOmitted':max(0,total-len(unique)) if type(total) is int else source.get('omitted'),'wireOmitted':(wire or {}).get('omitted'),'associationOnly':True}
