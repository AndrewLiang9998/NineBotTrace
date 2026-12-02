#!/usr/bin/env python3
"""Five additional deterministic stress cases; production analyzers, not real vehicle data."""
import argparse
import hashlib
import json
from pathlib import Path
import tempfile
import time
from analyze_b95_speed import AnalysisError, analyze
from test_b95_speed_analysis import observed, packets, marker, segmented


def window(start,end,hz=5):
    return [dict(marker('Begin', start),targetHz=hz),dict(marker('End',end),targetHz=hz)]


def speeds(n,start=100):
    for i in range(n):
        value=15+((i//5)%250)/10
        word=round(value*10)
        yield observed(i+1,start+(i+.25)/5,value=value,raw=[word%256,word//256],targetHz=5)


def gps(t,v,**kw):
    location=dict(sampleEpoch=1700000000+t,receivedEpoch=1700000000+t+.1,receivedUptime=t+.1,
        speedMPS=v/3.6,speedAccuracyMPS=.2,horizontalAccuracyM=3,courseDegrees=90,courseAccuracyDegrees=3,
        preciseAuthorization=True,simulatedBySoftware=False,producedByAccessory=False)
    location.update(kw)
    return dict(location=location,batchID='synthetic',batchIndex=0,batchCount=1,absoluteCoordinatesStored=False)


def sensor_rows(n,start=100):
    for i in range(n):
        t=start+i/100
        yield dict(sampleUptime=t,receivedUptime=t+.01,receivedEpoch=1700000000+t+.01,
                   sensor='accelerometer',vector=[0,0,1],unit='gIncludingGravity')


def fixture(root,n,extra=(),packet_rows=None):
    # 5Hz vehicle samples and one shared completed capture window.
    segmented(root, [('VehicleSpeed',speeds(n)),('VehicleBLEPackets',packet_rows if packet_rows is not None else (p for r in speeds(n) for p in packets(r))),('BluetoothTiming',window(100,100+n/5)),*extra],8192)


def secondary_integrity(root):
    fixture(root,2000,[('GPS',(gps(100+i,20) for i in range(400)))])
    p=root/'GPS.jsonl'; data=p.read_bytes(); p.write_bytes(data.replace(b'"batchIndex":0',b'"batchIndex":1',1))
    try: analyze(root)
    except AnalysisError as e:
        assert e.code=='stream_integrity', e
        return dict(speedRecords=2000,gpsRecords=400,rejected=e.code)
    return dict(speedRecords=2000,gpsRecords=400,defect='corrupt GPS accepted')


def missing_request_rows(root):
    n=10000
    # The write queue logs 10000 unique requests, but 2000 never appear as
    # completed observations (e.g. abrupt stop or inconsistent export).
    rows=list(speeds(n)); visible=rows[:8000]
    pp=(p for r in rows for p in (packets(r) if r['id']<=8000 else packets(r)[:1]))
    segmented(root,[('VehicleSpeed',visible),('VehicleBLEPackets',pp),('BluetoothTiming',window(100,2100))],8192)
    out=analyze(root);g=out['groups'][0]
    return dict(queuedRequests=n,completedRows=len(visible),eligible=g['accepted'],responseRatio=g['uniqueRequestResponseRatio'],accounting=out.get('requestAccounting'))


def incomplete_manifest(root):
    fixture(root,2000)
    p=root/'Manifest.json'; m=json.loads(p.read_text()); counts={}
    for e in m['entries']: counts[e['name']]=counts.get(e['name'],0)+e['records']
    total=sum(counts.values()); m.update(complete=False,metrics=dict(accepted=total,durable=total,dropped=0,pending=0,errors=5,written=total,counts=counts,durableCounts=counts,bytes=sum(e['bytes'] for e in m['entries'])))
    p.write_text(json.dumps(m)); out=analyze(root)
    return dict(records=total,writerErrors=5,durabilityRatio=out['durabilityRatio'],basis=out['durabilityBasis'],unknownLoss=out['unknownLoss'])


def conflicting_gps(root):
    n=10000
    def locs():
        for i in range(2000):
            row=gps(100+i,15+(i%250)/10)
            yield row; yield row
            if i%4==0: yield gps(100+i,55)
            if i%10==1: yield gps(100+i,15+(i%250)/10,preciseAuthorization=False)
    fixture(root,n,[('GPS',locs()),('RawAccelerometer',sensor_rows(200000))])
    out=analyze(root)
    return dict(speedRecords=n,expectedGPSUnique=2000,expectedGPSConflicts=700,imuRows=200000,sensorQuality=out.get('sensorQuality'),reference=out['groups'][0].get('gpsComparison'))


def clock_jump(root):
    def locs():
        for i in range(1000):
            t=100+i; jump=2 if i>=500 else 0
            yield gps(t,20,sampleEpoch=1700000000+t+jump,receivedEpoch=1700000000+t+.1+jump)
    fixture(root,5000,[('GPS',locs())])
    out=analyze(root)
    return dict(gpsRows=1000,wallJumpSeconds=2,clockStatus=out.get('clockQuality'),reference=out['groups'][0].get('gpsComparison'))

CASES={x.__name__:x for x in (secondary_integrity,missing_request_rows,incomplete_manifest,conflicting_gps,clock_jump)}
if __name__=='__main__':
    ap=argparse.ArgumentParser();ap.add_argument('case',choices=CASES);ap.add_argument('--expect-fixed',action='store_true');a=ap.parse_args()
    with tempfile.TemporaryDirectory() as d:
        t=time.monotonic();out=CASES[a.case](Path(d))
        if a.expect_fixed:
            if a.case=='secondary_integrity': assert out.get('rejected')=='stream_integrity',out
            elif a.case=='missing_request_rows':
                assert out['responseRatio'] is None and out['eligible']==8000 and not out['accounting']['complete'] and out['accounting']['queueEventsWithoutResultRow']==2000,out
            elif a.case=='incomplete_manifest': assert out['durabilityRatio'] is None and out['unknownLoss'] is True,out
            elif a.case=='conflicting_gps':
                g=out['sensorQuality']['GPS']; imu=out['sensorQuality']['RawAccelerometer'];r=out['reference']
                assert g['conflictingTimestamps']==700 and g['freshEligibleTimestamps']==1300 and imu['freshEligibleTimestamps']==200000,out
                assert r['pairs']==1300 and r['absoluteDifferenceKPH']['p95']<1e-8 and r['vehicleInternalLagSeconds'] is None and r['absoluteSpeedAccuracy'] is None,out
            elif a.case=='clock_jump': assert out['clockStatus']['status']=='discontinuity_or_uncertain' and out['reference']['pairs']==0,out
        print(json.dumps(dict(case=a.case,seconds=round(time.monotonic()-t,3),**out),allow_nan=False))
