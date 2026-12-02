"""Targeted regression gates for the extended whole-session evidence audit."""
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from analyze_b95_speed import AnalysisError, analyze
from speed_reference_audit import ReferenceAudit
from stress_speed_precision import fixture,gps,speeds,window
from test_b95_speed_analysis import packets,segmented

class SpeedPrecisionAuditTests(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory();self.addCleanup(tmp.cleanup);self.root=Path(tmp.name)
    def test_secondary_stream_corruption(self):
        fixture(self.root,10,[('GPS',[gps(100.5,20)])])
        path=self.root/'GPS.jsonl';path.write_bytes(path.read_bytes().replace(b'"batchIndex":0',b'"batchIndex":1'))
        with self.assertRaisesRegex(AnalysisError,'stream_integrity'):analyze(self.root)
    def test_queue_without_result(self):
        rows=list(speeds(20));pp=[p for r in rows for p in (packets(r) if r['id']<=16 else packets(r)[:1])]
        segmented(self.root,[('VehicleSpeed',rows[:16]),('VehicleBLEPackets',pp),('BluetoothTiming',window(100,104))],8192)
        result=analyze(self.root);self.assertEqual(result['requestAccounting']['queueEventsWithoutResultRow'],4);self.assertIsNone(result['groups'][0]['uniqueRequestResponseRatio'])
    def test_malformed_queue_without_result(self):
        rows=list(speeds(10));pp=[p for r in rows for p in packets(r)]
        extra=packets(observed:=list(speeds(11))[-1])[0];extra['plaintext']=[];pp.append(extra)
        segmented(self.root,[('VehicleSpeed',rows),('VehicleBLEPackets',pp),('BluetoothTiming',window(100,103))],8192)
        result=analyze(self.root);self.assertEqual(result['requestAccounting']['queueEventsWithoutResultRow'],1);self.assertIsNone(result['groups'][0]['uniqueRequestResponseRatio'])
    def test_write_errors_never_certify_full_capture(self):
        fixture(self.root,10);p=self.root/'Manifest.json';m=json.loads(p.read_text());counts={e['name']:e['records'] for e in m['entries']};n=sum(counts.values())
        m.update(complete=False,metrics=dict(accepted=n,durable=n,dropped=0,pending=0,errors=1,written=n,counts=counts,durableCounts=counts,bytes=sum(e['bytes'] for e in m['entries'])))
        p.write_text(json.dumps(m));result=analyze(self.root);self.assertIsNone(result['durabilityRatio']);self.assertTrue(result['unknownLoss']);self.assertFalse(result['fullCaptureDurabilityVerified'])
    def test_gps_conflict_and_clock_discontinuity(self):
        g=[gps(101,20),gps(101,21),gps(102,20),gps(103,20,sampleEpoch=1700000000+105,receivedEpoch=1700000000+105.1)]
        fixture(self.root,20,[('GPS',g)])
        result=analyze(self.root);self.assertEqual(result['sensorQuality']['GPS']['conflictingTimestamps'],1);self.assertEqual(result['clockQuality']['status'],'discontinuity_or_uncertain');self.assertEqual(result['groups'][0]['gpsComparison']['pairs'],0)
    def test_late_duplicate_cannot_backdate_qualification(self):
        db=sqlite3.connect(':memory:');self.addCleanup(db.close);audit=ReferenceAudit(db);audit.present.add('GPS')
        first=gps(100,20,receivedUptime=99.9,receivedEpoch=1700000099.9)
        late=gps(100,20,receivedUptime=101,receivedEpoch=1700000101)
        audit.observe('GPS',first);audit.observe('GPS',late)
        self.assertEqual(audit.stream_report('GPS',(99,100.5))['freshEligibleTimestamps'],0)
