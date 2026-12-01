"""B53 prompted-key evidence validation and time-window association.
Never interprets prompt or user confirmation as an input report or key mapping.
"""
import math
from collections import Counter

KEYS={'up','down','left','right','enter','escape','space'}
ACTIVE={'preparing','pressing','gap','awaitingConfirmation'}
TIMED={'preparing','pressing','gap'}
TERMINAL={'confirmed','prompted','cancelled','interrupted'}
COUNTERS=('down','up','repeated','media','volume')

def num(v,lo,hi):return type(v) in (int,float) and lo<=v<=hi and math.isfinite(v)

def integer(v,lo,hi):return type(v) is int and lo<=v<=hi

def require(v):
    if not v:raise ValueError('guided_keys_invalid')

def sanitize_guided_keys(value,*,finished=False):
    require(isinstance(value,dict) and isinstance(value.get('groups'),list) and len(value['groups'])<=24)
    groups=[];previous=0
    for i,g in enumerate(value['groups']):
        require(isinstance(g,dict));phase=g.get('phase');expected=g.get('expected');start=g.get('startedSeconds');end=g.get('endedSeconds');due=g.get('deadline');attempts=g.get('attempts')
        require(type(phase) is str and phase in ACTIVE|TERMINAL and type(expected) is str and expected in KEYS and integer(g.get('id'),i+1,i+1) and num(start,previous,900) and start<900 and isinstance(attempts,list) and len(attempts)<=3)
        interruption=g.get('interruption');media=g.get('mediaTestAtStart')
        require(type(media) is bool and ((phase=='interrupted' and type(interruption) is str and interruption in {'timerDelayed','background','sessionEnded','checkpoint','timeLimit','storageError','mediaUnavailable'}) or (phase!='interrupted' and interruption is None)))
        if phase in ACTIVE:require(not finished and i==len(value['groups'])-1 and end is None)
        else:require(num(end,start,900))
        if phase in TIMED:require(num(due,start,900))
        else:require(due is None)
        rows=[];last=start
        for j,a in enumerate(attempts):
            require(isinstance(a,dict));x,y=a.get('startSeconds'),a.get('endSeconds')
            require(integer(a.get('number'),j+1,j+1) and num(x,last,900) and num(y,x,900) and y-x<=2.500001 and all(integer(a.get(k),0,1000000) for k in COUNTERS))
            rows.append({k:a[k] for k in ('number','startSeconds','endSeconds',*COUNTERS)});last=y
        if end is not None:require(end>=last)
        if phase=='preparing':require(not rows)
        if phase=='pressing':require(bool(rows) and due==last)
        if phase=='gap':require(1<=len(rows)<=2 and due>=last)
        if phase in ('confirmed','prompted','awaitingConfirmation'):require(len(rows)==3 and all(abs(a['endSeconds']-a['startSeconds']-2.5)<0.000001 for a in rows))
        row={'id':i+1,'expected':expected,'startedSeconds':start,'phase':phase,'attempts':rows,'mediaTestAtStart':media}
        if 'doublePress' in g:
            require(type(g['doublePress']) is bool and (not g['doublePress'] or expected=='enter'))
            row['doublePress']=g['doublePress']
        if interruption is not None:row['interruption']=interruption
        if due is not None:row['deadline']=due
        if end is not None:row['endedSeconds']=end
        groups.append(row);previous=end if end is not None else 901
    return {'groups':groups}

def correlate_guided(report,meta,spec,offset,valid):
    """Per-window full HID metadata counts and retained anonymous patterns.
    Windows are non-overlapping. Missing log records/clock calibration remain unknown.
    Wire association uses retained sample details, not full wire counts.
    """
    op=report.get('operationEvidence')
    if not isinstance(op,dict) or 'guidedKeys' not in op:return None
    try:guide=sanitize_guided_keys(op['guidedKeys'],finished=True)
    except ValueError:return {'status':'invalidGuidedMetadata','groups':[]}
    if not valid or not spec or op.get('simulated') is True or not num(offset,-50400,50400) or int(offset)!=offset or meta.get('truncated') is True:
        return {'status':'alignmentUnavailable','groups':guide['groups']}
    origin=spec['origin']+offset
    # Pre-sort once; bisect full records and HID details so work stays bounded.
    from bisect import bisect_left
    record_times=sorted(t for t,_,_ in meta['records'])
    hid=sorted((t,k,s) for t,k,s in meta.get('hid_details',[]) if num(t,0,1e12));times=[x[0] for x in hid]
    protocol=meta.get('protocol_evidence') or {};wire=protocol.get('mediaWire') or {}
    hs=list(zip(protocol.get('hidSamples',[]),meta.get('hid_sample_epochs',[])))
    ws=list(zip(wire.get('samples',[]),meta.get('media_sample_epochs',[])))
    # Reuse the established typed validators; keep real input detail separate from
    # prompt windows and expose omissions rather than treating missing detail as zero.
    try:
        from desktop_diagnostics_companion import sanitize_input_capture
        from b50_media import sanitize_media_capture
        cap=sanitize_input_capture(op['inputCapture']) if 'inputCapture' in op else None
        live_media=sanitize_media_capture(op['mediaCapture']) if 'mediaCapture' in op else None
    except ValueError:
        return {'status':'invalidLiveMetadata','groups':guide['groups']}
    inp=cap or {};med=live_media or {}
    ie={e['sequence']:e for e in inp.get('events',[])+([inp['lastEvent']] if inp.get('lastEvent') else [])}
    me={e['sequence']:e for e in med.get('events',[])+med.get('recentEvents',[])+([med['last']] if med.get('last') else [])}
    live_kinds={'volume','play','pause','toggle','next','previous','stop','skipForward','skipBackward','seekForward','seekBackward'}
    groups=[]
    for g in guide['groups']:
        out={**g,'attempts':[]}
        for a in g['attempts']:
            lo,hi=origin+a['startSeconds'],origin+a['endSeconds']
            row=dict(a)
            live_i=[e for e in ie.values() if a['startSeconds']<=e['elapsedSeconds']<a['endSeconds']]
            live_m=[e for e in me.values() if e['kind'] in live_kinds and a['startSeconds']<=e['elapsedSeconds']<a['endSeconds']]
            row['liveInputSamples']=sorted(live_i,key=lambda e:e['sequence'])[:64]
            row['liveInputSamplesOmittedInWindow']=max(0,len(live_i)-64)
            row['liveMediaSamples']=sorted(live_m,key=lambda e:e['sequence'])[:32]
            row['liveMediaSamplesOmittedInWindow']=max(0,len(live_m)-32)
            inside=lo>=spec['start']+offset and hi<=spec['end']+offset and hi>lo
            if not inside:
                row['offline']={'status':'outsideSessionOrEmpty'};out['attempts'].append(row);continue
            count=bisect_left(record_times,hi)-bisect_left(record_times,lo)
            matches=hid[bisect_left(times,lo):bisect_left(times,hi)]
            hc=Counter(k for _,k,_ in matches)
            patterns=[{'recordIndex':s['recordIndex'],'sourceAlias':s['sourceAlias'],'patternAlias':s['patternAlias'],'confirmed':s['confirmed']} for s,t in hs if t is not None and lo<=t<hi]
            media=[{'recordIndex':s['recordIndex'],'kind':s['kind'],'incoming':s['incoming']} for s,t in ws if t is not None and lo<=t<hi]
            row['offline']={'status':'recordsObserved' if count else 'noRecordsObserved','records':count,'confirmedHID':hc.get('confirmed',0),'candidateHID':hc.get('candidate',0),'retainedHIDPatterns':patterns[:64],'retainedHIDPatternsOmitted':max(0,len(patterns)-64),'retainedMediaSamples':media,'mediaSampleDetailsOmittedInFile':wire.get('omitted',0),'continuousCoverageProven':False}
            out['attempts'].append(row)
        groups.append(out)
    return {'status':'clockOffsetHypothesis','offsetSeconds':offset,'associationOnly':True,'inputDetailMissingInSession':None if cap is None else max(0,inp['totalEvents']-len(ie)),'mediaDetailMissingInSession':None if live_media is None else max(0,med['total']-len(me)),'inputQueueDrops':None if cap is None else inp.get('queueDroppedEvents',0),'groups':groups}
