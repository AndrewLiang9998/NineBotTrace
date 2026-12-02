"""Bounded, disk-backed audit of phone sensor samples in Trace's sealed streams.
No coordinates, credentials or per-device identities appear in the report.
Reference differences are comparisons, not absolute speed error or ECU latency.
"""
from collections import Counter, defaultdict
import json
import math

SOURCES = ('GPS','RawAccelerometer','RawGyroscope','DeviceMotion','Barometer')
MAX_CLOCK = 1e10


def numeric(v):
    try:
        return type(v) in (float,int) and math.isfinite(v)
    except OverflowError:
        return False


def clock(v):
    return numeric(v) and 0 <= v <= MAX_CLOCK


def vec(v,n):
    return isinstance(v,list) and len(v)==n and all(numeric(x) and abs(x)<=1e6 for x in v)


def quantiles(values):
    values=sorted(values)
    return {f'p{p}':values[math.ceil(len(values)*p/100)-1] if values else None for p in (50,95,99)}


def safe_rate(n,d):
    if d<=0: return None
    v=n/d
    return v if math.isfinite(v) else None


class ReferenceAudit:
    def __init__(self,db):
        self.db=db
        self.counts=defaultdict(Counter)
        self.present=set()
        self.anchor_errors=0
        self.anchor_count=0
        self.offset_count=0
        self.offset_min=None
        self.offset_max=None
        self.db.executescript('''
            CREATE TABLE sensor_samples(stream TEXT, stamp REAL, t0 REAL, t1 REAL, receipt REAL,
                signature TEXT, value REAL, accuracy REAL, candidate INTEGER, qualifiedReceipt REAL, copies INTEGER DEFAULT 1,
                conflict INTEGER DEFAULT 0, PRIMARY KEY(stream,stamp)) WITHOUT ROWID;
            CREATE INDEX sensor_time ON sensor_samples(stream,t0);
        ''')

    def offset(self,receipt,epoch):
        # Only extrema/count are needed. This bounds memory and disk even for
        # millions of IMU callbacks while retaining any observed clock jump.
        value=epoch-receipt
        self.offset_count+=1
        self.offset_min=value if self.offset_min is None else min(self.offset_min,value)
        self.offset_max=value if self.offset_max is None else max(self.offset_max,value)

    def observe(self,name,row):
        if name=='ClockSynchronization':
            t,e,o=(row.get(k) for k in ('receivedUptime','receivedEpoch','wallMinusUptime'))
            if all(map(clock,(t,e))) and numeric(o) and abs(o-(e-t))<=.001:
                self.anchor_count+=1
                self.offset(t,e)
                if row.get('wallClockDiscontinuity') is True: self.anchor_errors+=1
            else: self.anchor_errors+=1
            return
        if name not in SOURCES: return
        c=self.counts[name]; c['inputRows']+=1
        if name=='GPS':
            loc=row.get('location')
            if not isinstance(loc,dict): c['invalid']+=1;return
            stamp,receipt,epoch=(loc.get(k) for k in ('sampleEpoch','receivedUptime','receivedEpoch'))
            value,accuracy,hacc=(loc.get(k) for k in ('speedMPS','speedAccuracyMPS','horizontalAccuracyM'))
            if not all(map(clock,(stamp,receipt,epoch))): c['invalid']+=1;return
            self.offset(receipt,epoch)
            # Subtract before adding to preserve monotonic-clock precision.
            t=receipt-(epoch-stamp)
            if not clock(t) or not all(map(numeric,(value,accuracy,hacc))) or not (0<=value<=300/3.6 and 0<=accuracy<=1e4 and 0<=hacc<=1e6):
                c['invalid']+=1;return
            flags=tuple(loc.get(k) for k in ('preciseAuthorization','simulatedBySoftware','producedByAccessory'))
            if any(x is not None and type(x) is not bool for x in flags): c['invalid']+=1;return
            precise,simulated,accessory=flags
            fresh=0<=epoch-stamp<=2
            if not fresh: c['staleOrFuture']+=1
            if simulated is True: c['simulated']+=1
            if accessory is True: c['accessory']+=1
            if simulated is None or accessory is None: c['sourceUnknown']+=1
            if precise is not True: c['precisionUnknownOrReduced']+=1
            if accuracy>2 or hacc>30: c['poorAccuracy']+=1
            candidate=fresh and precise is True and simulated is False and accessory is False and accuracy<=2 and hacc<=30
            signature=json.dumps([value,accuracy,hacc,*flags],separators=(',',':'))
            value*=3.6;accuracy*=3.6
        else:
            stamp,receipt,epoch=(row.get(k) for k in ('sampleUptime','receivedUptime','receivedEpoch'))
            if not all(map(clock,(stamp,receipt,epoch))): c['invalid']+=1;return
            t=stamp;value=None;accuracy=None
            if name=='DeviceMotion':
                vectors=[row.get(k) for k in ('accelerationG','gravityG','rotationRadPerSecond','attitudeQuaternion')]
                valid=all(vec(v,n) for v,n in zip(vectors,(3,3,3,4)))
                signature=json.dumps(vectors,separators=(',',':')) if valid else None
            elif name=='Barometer':
                a,p=row.get('relativeAltitudeM'),row.get('pressureKPa')
                valid=numeric(a) and numeric(p) and abs(a)<=1e6 and 0<p<=1e4
                signature=json.dumps([a,p]) if valid else None
            else:
                expected=('accelerometer','gIncludingGravity') if name=='RawAccelerometer' else ('gyroscope','radPerSecondUncorrected')
                v=row.get('vector');valid=(row.get('sensor'),row.get('unit'))==expected and vec(v,3)
                signature=json.dumps(v,separators=(',',':')) if valid else None
            if not valid: c['invalid']+=1;return
            # Core Motion sample times are seconds since boot, not wall time.
            candidate=0<=receipt-stamp<=.25
            if not candidate: c['staleOrFuture']+=1
            # Audit wall/uptime pairs in every sensor stream, not only GPS and
            # occasional explicit anchors. A jump can occur between anchors.
            self.offset(receipt,epoch)
        c['structurallyValid']+=1
        # Deterministic: never prefer first/last file order for a conflicting sample.
        # A repeat with the same measured contents may be delivered again; retain
        # the earliest valid mapping, and flag mapping spread >50 ms as uncertain.
        self.db.execute('''INSERT INTO sensor_samples(stream,stamp,t0,t1,receipt,signature,value,accuracy,candidate,qualifiedReceipt)
            VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(stream,stamp) DO UPDATE SET
            copies=copies+1, conflict=conflict OR signature!=excluded.signature,
            t0=min(t0,excluded.t0),t1=max(t1,excluded.t1),receipt=min(receipt,excluded.receipt),
            candidate=max(candidate,excluded.candidate),
            qualifiedReceipt=CASE WHEN qualifiedReceipt IS NULL THEN excluded.qualifiedReceipt
                WHEN excluded.qualifiedReceipt IS NULL THEN qualifiedReceipt
                ELSE min(qualifiedReceipt,excluded.qualifiedReceipt) END''',
            (name,stamp,t,t,receipt,signature,value,accuracy,int(candidate),receipt if candidate else None))

    def clock_report(self):
        count,lo,hi=self.offset_count,self.offset_min,self.offset_max
        spread=hi-lo if count else None
        return dict(observedPairs=count,explicitAnchors=self.anchor_count,anchorErrors=self.anchor_errors,
            offsetSpreadMS=spread*1000 if spread is not None else None,
            status='discontinuity_or_uncertain' if self.anchor_errors or (spread is not None and spread>.25) else 'observed_continuity' if count>=2 else 'insufficient_anchors',
            policy='phone callback wall/uptime continuity only; not synchronized to vehicle')

    def stream_report(self,name,bounds=None):
        where='stream=?';args=[name]
        if bounds:
            where+=' AND t0>=? AND t1<=? AND receipt<=?';args.extend((bounds[0],bounds[1],bounds[1]))
        n,duplicates,conflicts,uncertain=self.db.execute(f'''SELECT count(*),coalesce(sum(copies-1),0),
            coalesce(sum(conflict),0),coalesce(sum(t1-t0>.05),0) FROM sensor_samples WHERE {where}''',args).fetchone()
        selected=where+' AND candidate=1 AND conflict=0 AND t1-t0<=.05'
        if bounds: selected+=' AND qualifiedReceipt>=? AND qualifiedReceipt<=?';args.extend(bounds)
        first=last=gap=None; valid=0
        for (t,) in self.db.execute(f'SELECT t0 FROM sensor_samples WHERE {selected} ORDER BY t0',args):
            if t==last:continue
            if first is None:first=t
            if last is not None:gap=max(gap or 0,t-last)
            last=t;valid+=1
        duration=bounds[1]-bounds[0] if bounds else None
        longest=None
        if bounds:longest=max(first-bounds[0],bounds[1]-last,gap or 0) if valid else duration
        return dict(uniqueTimestamps=n,duplicateRows=duplicates,extraRowsAtSameTimestamp=duplicates,conflictingTimestamps=conflicts,uncertainMappings=uncertain,
            freshEligibleTimestamps=valid,firstSampleUptime=first,lastSampleUptime=last,
            activeSampleHz=safe_rate(valid-1,last-first) if valid>1 else None,
            fullWindowSampleHz=safe_rate(valid,duration) if duration else None,
            longestNoSampleSeconds=longest,maxActiveGapSeconds=gap,
            basis='phone sample timestamps, not callback frequency or physical ground truth')

    def summary(self):
        out={}
        for name in SOURCES:
            if name in self.present:
                out[name]=dict(self.counts[name],**self.stream_report(name))
            else: out[name]=None
        return out

    def compare_gps(self,gid,bounds,clock_quality,ambiguous_window=False):
        basis='strict host-associated vehicle receipt vs phone GPS; not absolute error or internal latency'
        if ambiguous_window:return dict(status='overlapping_reference_windows',basis=basis,pairs=0)
        if not bounds:return dict(status='window_unverified',basis=basis,pairs=0)
        if clock_quality['status']!='observed_continuity':return dict(status='clock_unverified',basis=basis,pairs=0)
        if 'GPS' not in self.present:return dict(status='gps_missing',basis=basis,pairs=0)
        start,end=bounds
        # Strict selection mirrors the production speed analyzer. Nearest lookup
        # is bounded to 250 ms and never crosses a ride window/link boundary.
        q='''SELECT r.t,r.v FROM replies r WHERE gid=? AND eligible=1
             AND NOT EXISTS (SELECT 1 FROM repeats x WHERE x.link=r.link AND x.generation=r.generation AND x.wire=r.wire)
             AND NOT EXISTS (SELECT 1 FROM association_flags f WHERE f.rid=r.rid)'''
        self.db.execute('DROP TABLE IF EXISTS temp.gps_vehicle_points')
        self.db.execute('CREATE TEMP TABLE gps_vehicle_points(t REAL PRIMARY KEY,v REAL,ambiguous INTEGER) WITHOUT ROWID')
        self.db.execute('INSERT INTO gps_vehicle_points SELECT t,min(v),min(v)!=max(v) FROM ('+q+') GROUP BY t',(gid,))
        eligible_sql="""FROM sensor_samples WHERE stream='GPS' AND candidate=1 AND conflict=0 AND t1-t0<=.05
                AND t0>=? AND t1<=? AND qualifiedReceipt>=? AND qualifiedReceipt<=?"""
        args=(start,end,start,end)
        if self.db.execute('SELECT count(*) '+eligible_sql,args).fetchone()[0]>100000:
            self.db.execute('DROP TABLE temp.gps_vehicle_points')
            return dict(status='reference_pair_budget_exceeded',basis=basis,pairs=0)
        diffs=[];skews=[];signed_skews=[];accuracies=[];unpaired=0
        steady_diffs=[];steady_skews=[];steady_unbracketed=0;steady_transition=0
        for t,v,a in self.db.execute('SELECT t0,value,accuracy '+eligible_sql+' ORDER BY t0',args):
            before=self.db.execute('SELECT t,v,ambiguous FROM gps_vehicle_points WHERE t<=? ORDER BY t DESC LIMIT 1',(t,)).fetchone()
            after=self.db.execute('SELECT t,v,ambiguous FROM gps_vehicle_points WHERE t>=? ORDER BY t LIMIT 1',(t,)).fetchone()
            choices=[p for p in (before,after) if p is not None and abs(p[0]-t)<=.250001]
            if not choices: unpaired+=1;continue
            nearest=min(choices,key=lambda p:abs(p[0]-t))
            tied=[p for p in choices if abs(abs(p[0]-t)-abs(nearest[0]-t))<=1e-9]
            if any(p[2] or p[1]!=nearest[1] for p in tied):unpaired+=1;continue
            diffs.append(nearest[1]-v);skews.append(abs(nearest[0]-t)*1000);signed_skews.append((nearest[0]-t)*1000);accuracies.append(a)
            # A second, more conservative subset. Two distinct nearby vehicle
            # receipt timestamps must bracket the GPS measurement. No extrapolation
            # or synthesized vehicle value. This is local steadiness, not proof of
            # physical steady motion or absolute measurement error.
            left=self.db.execute('SELECT t,v,ambiguous FROM gps_vehicle_points WHERE t<? ORDER BY t DESC LIMIT 1',(t,)).fetchone()
            right=self.db.execute('SELECT t,v,ambiguous FROM gps_vehicle_points WHERE t>? ORDER BY t LIMIT 1',(t,)).fetchone()
            if not left or not right or left[2] or right[2] or t-left[0]>.100001 or right[0]-t>.100001 or right[0]-left[0]<.001:
                steady_unbracketed+=1
            elif abs(right[1]-left[1])/(right[0]-left[0])>1.5 or max(abs(nearest[1]-left[1]),abs(nearest[1]-right[1]))>.15:
                steady_transition+=1
            else:
                steady_diffs.append(nearest[1]-v);steady_skews.append(abs(nearest[0]-t)*1000)
        self.db.execute('DROP TABLE temp.gps_vehicle_points')
        n=len(diffs);total=n+unpaired
        return dict(status='comparison_available' if n else 'no_eligible_pairs',basis=basis,pairs=n,unpairedGPS=unpaired,
            matchFraction=n/total if total else None,medianSignedDifferenceKPH=quantiles(diffs)['p50'],
            absoluteDifferenceKPH=quantiles([abs(d) for d in diffs]),alignmentDistanceMS=quantiles(skews),
            signedAlignmentDistanceMS=quantiles(signed_skews), reportedGPSAccuracyKPH=quantiles(accuracies),
            steadyReference=dict(pairs=len(steady_diffs),unbracketed=steady_unbracketed,transitionExcluded=steady_transition,
                medianSignedDifferenceKPH=quantiles(steady_diffs)['p50'],absoluteDifferenceKPH=quantiles([abs(d) for d in steady_diffs]),
                alignmentDistanceMS=quantiles(steady_skews),basis='local host-receipt bracket <=100 ms each side; slope <=1.5 km/h/s; no interpolation'),
            absoluteSpeedAccuracy=None,vehicleInternalLagSeconds=None)
