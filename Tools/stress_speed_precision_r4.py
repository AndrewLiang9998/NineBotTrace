#!/usr/bin/env python3
"""Ten independent R4 fault workloads. Synthetic inputs, not vehicle measurements."""
import argparse, hashlib, json, tempfile, time
from pathlib import Path
from analyze_b95_speed import analyze
from stress_speed_precision import fixture, gps, sensor_rows, speeds, window
from test_b95_speed_analysis import packets, segmented, observed


def rewrite(root, name, transform):
    p=root/'Manifest.json'; m=json.loads(p.read_text()); n=0
    for e in m['entries']:
        if e['name']!=name:continue
        f=root/e['file']; rows=[transform(json.loads(line),n+i) for i,line in enumerate(f.read_bytes().splitlines())]; n+=len(rows)
        data=b''.join(json.dumps(x,separators=(',',':')).encode()+b'\n' for x in rows)
        f.write_bytes(data);e.update(bytes=len(data),sha256=hashlib.sha256(data).hexdigest())
    p.write_text(json.dumps(m))


def metrics(root, complete=True, **overrides):
    p=root/'Manifest.json';m=json.loads(p.read_text());counts={}
    for e in m['entries']:counts[e['name']]=counts.get(e['name'],0)+e['records']
    n=sum(counts.values());m.update(complete=complete,metrics=dict(accepted=n,written=n,durable=n,dropped=0,pending=0,errors=0,counts=counts,durableCounts=counts,bytes=sum(e['bytes'] for e in m['entries'])))
    m['metrics'].update(overrides);p.write_text(json.dumps(m))


def seq_gap(root,n):
    fixture(root,n,[('GPS',(gps(100+i,20) for i in range(n//5)))])
    for name in ('VehicleSpeed','VehicleBLEPackets','BluetoothTiming','GPS'):
        rewrite(root,name,lambda r,i:dict(r,_traceSequence=r['_traceSequence']+1))
    metrics(root);a=analyze(root)
    return dict(rows=n,gap=a.get('sequenceAccounting',{}).get('missingBeforeLast'),rate=a['groups'][0]['uniqueRequestResponseRatio'],durability=a['durabilityRatio']), lambda x:x['gap']==1 and x['rate'] is None and x['durability'] is None

def unsealed(root,n):
    fixture(root,n);metrics(root,False);a=analyze(root)
    return dict(rows=n,durability=a['durabilityRatio'],unknown=a['unknownLoss']),lambda x:x['durability'] is None and x['unknown'] is True

def invalid_identity(root,n):
    rows=list(speeds(n));bad=[dict(r,id=0) for r in rows[:n//5]]
    segmented(root,[('VehicleSpeed',rows+bad),('VehicleBLEPackets',(p for r in rows for p in packets(r))),('BluetoothTiming',window(100,100+n/5))],8192)
    a=analyze(root)
    return dict(rows=n,invalid=a['rejectedRecords'].get('invalidIdentity'),rate=a['groups'][0]['uniqueRequestResponseRatio']),lambda x:x['invalid']==n//5 and x['rate'] is None

def invalid_submitted(root,n):
    rows=list(speeds(n));bad=[dict(r,submittedUptime=None) if i%5==0 else r for i,r in enumerate(rows)]
    segmented(root,[('VehicleSpeed',bad),('VehicleBLEPackets',(p for r in rows for p in packets(r))),('BluetoothTiming',window(100,100+n/5))],8192)
    a=analyze(root)
    return dict(rows=n,strict=a['groups'][0]['accepted'],rate=a['groups'][0]['uniqueRequestResponseRatio'],invalid=a['requestAccounting'].get('invalidResultRows')),lambda x:x['strict']==n-n//5 and x['rate'] is None and x['invalid']==n//5

def terminal_contradiction(root,n):
    w=window(100,100+n/5);w[-1].update(event='speedWindowFailed',outcome='completed')
    segmented(root,[('VehicleSpeed',speeds(n)),('VehicleBLEPackets',(p for r in speeds(n) for p in packets(r))),('BluetoothTiming',w)],8192)
    a=analyze(root)['groups'][0]
    return dict(rows=n,accepted=a['accepted'],window=a['windowStatus']),lambda x:x['accepted']==0 and x['window']!='verified'

def source_unknown(root,n):
    count=n//5
    fixture(root,n,[('GPS',(gps(100+i,20,simulatedBySoftware=None,producedByAccessory=None) for i in range(count)))])
    a=analyze(root);g=a['sensorQuality']['GPS']
    return dict(rows=count,unknown=g.get('sourceUnknown'),qualified=g['freshEligibleTimestamps'],pairs=a['groups'][0]['gpsComparison']['pairs']),lambda x:x['unknown']==count and x['qualified']==0 and x['pairs']==0

def imu_clock_jump(root,n):
    def imu():
        for i,r in enumerate(sensor_rows(n*4)):
            if i>=n*2:r['receivedEpoch']+=1
            yield r
    fixture(root,n,[('GPS',(gps(100+i,20) for i in range(n//5))),('RawAccelerometer',imu())]);a=analyze(root)
    return dict(imuRows=n*4,status=a['clockQuality']['status'],pairs=a['groups'][0]['gpsComparison']['pairs']),lambda x:x['status']=='discontinuity_or_uncertain' and x['pairs']==0

def cross_link_reference(root,n):
    rows=list(speeds(n));other=[dict(r,id=r['id']+n,linkID='L2',stageRunID='W2') for r in rows]
    w=window(100,100+n/5);w+= [dict(r,linkID='L2',windowID='W2') for r in w]
    segmented(root,[('VehicleSpeed',rows+other),('VehicleBLEPackets',(p for r in rows+other for p in packets(r))),('BluetoothTiming',w),('GPS',(gps(100+i,20) for i in range(n//5)))],8192)
    a=analyze(root);g=a['groups']
    return dict(rows=2*n,accepted=sum(r['accepted'] for r in g),pairs=sum(r['gpsComparison']['pairs'] for r in g),status=[r['gpsComparison']['status'] for r in g]),lambda x:x['accepted']==2*n and x['pairs']==0 and x['status']==['overlapping_reference_windows']*2

def steady_subset(root,n):
    rows=[]
    for i in range(n):
        v=20 if i<n//2 else 20+(i%2)*10
        rows.append(observed(i+1,100+i/20,value=v,raw=[v*10%256,v*10//256],targetHz=20))
    w=window(100,100+n/20,20)
    gps_rows=[gps(100+i+.025,20) for i in range(n//20)]
    segmented(root,[('VehicleSpeed',rows),('VehicleBLEPackets',(p for r in rows for p in packets(r))),('BluetoothTiming',w),('GPS',gps_rows)],8192)
    a=analyze(root)['groups'][0]['gpsComparison'];steady=a.get('steadyReference',{})
    return dict(rows=n,pairs=a['pairs'],steady=steady.get('pairs'),transition=steady.get('transitionExcluded'),unbracketed=steady.get('unbracketed'),p95=steady.get('absoluteDifferenceKPH',{}).get('p95')),lambda x:x['pairs']==n//20 and 0<x['steady']<x['pairs'] and x['transition']>0 and x['p95'] is not None and x['p95']<1e-7

def no_extrapolation(root,n):
    fixture(root,n,[('GPS',(gps(100+i/5+.055,20) for i in range(n)))])
    a=analyze(root)['groups'][0]['gpsComparison'];steady=a.get('steadyReference',{})
    return dict(rows=n,pairs=a['pairs'],steady=steady.get('pairs'),unbracketed=steady.get('unbracketed')),lambda x:x['pairs']==n and x['steady']==0 and x['unbracketed']==n

CASES={f.__name__:f for f in (seq_gap,unsealed,invalid_identity,invalid_submitted,terminal_contradiction,source_unknown,imu_clock_jump,cross_link_reference,steady_subset,no_extrapolation)}
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('case',choices=CASES);p.add_argument('--count',type=int,default=10000);p.add_argument('--expect-fixed',action='store_true');a=p.parse_args()
    if a.count<100 or a.count%100: p.error('count must be a positive multiple of 100, >=100')
    with tempfile.TemporaryDirectory() as d:
        t=time.monotonic();data,check=CASES[a.case](Path(d),a.count)
        try:passed=bool(check(data))
        except (TypeError,KeyError):passed=False
        print(json.dumps(dict(case=a.case,passed=passed,seconds=round(time.monotonic()-t,3),**data),allow_nan=False))
        if a.expect_fixed and not passed:raise SystemExit(1)
