import unittest,tempfile,json,hashlib
from pathlib import Path
from analyze_b93_speed import analyze
class B93SpeedAnalysis(unittest.TestCase):
    def fixture(self,root):
        rows=[dict(id=i+1,register=38,stage='ride',targetHz=50,linkID='linkA' if i<6 else 'linkB',queuedUptime=100+i*.02,firstSubmittedUptime=100+i*.02+.001,submittedUptime=100+i*.02+.001,receivedUptime=100+i*.02+.005,handledUptime=100+i*.02+.006,value=i//3,raw=[(i//3)*10,0],source=1,destination=62,command=4,result='accepted') for i in range(12)]
        data=b''.join(json.dumps(r).encode()+b'\n' for r in rows)
        (root/'VehicleSpeed.jsonl').write_bytes(data)
        (root/'Manifest.json').write_text(json.dumps(dict(schema='SpeedStreams-v2',sessionID='test',complete=True,entries=[dict(name='VehicleSpeed',file='VehicleSpeed.jsonl',bytes=len(data),sha256=hashlib.sha256(data).hexdigest(),records=len(rows),invalidLines=0,trailingBytes=0)])))
    def test_reply_rate_distinct_from_change_rate(self):
        with tempfile.TemporaryDirectory() as d:
            r=Path(d);self.fixture(r);out=analyze(r)
            self.assertEqual(len(out['groups']),2)
            for g in out['groups']:
                self.assertEqual(g['strictlyEligible'],0)
                g=g['semanticObservations']
                self.assertAlmostEqual(g['observedReplyHz'],50)
                self.assertAlmostEqual(g['observedValueChangeHz'],10)
                self.assertAlmostEqual(g['queueToFirstWriteMS']['p95'],1)
                self.assertAlmostEqual(g['lastWriteToReplyMS']['p95'],4)
                self.assertAlmostEqual(g['replyToHandledMS']['p95'],1)
                self.assertAlmostEqual(g['unchangedAdjacentRatio'],.8)
    def test_tampering_fails(self):
        with tempfile.TemporaryDirectory() as d:
            r=Path(d);self.fixture(r);p=r/'VehicleSpeed.jsonl';data=p.read_bytes();p.write_bytes(data.replace(b'accepted',b'rejected',1))
            with self.assertRaises(ValueError):analyze(r)
    def test_missing_data_not_invented(self):
        with tempfile.TemporaryDirectory() as d:
            r=Path(d);self.fixture(r);p=r/'VehicleSpeed.jsonl';m=r/'Manifest.json';data=b'';p.write_bytes(data)
            manifest=json.loads(m.read_text());manifest['entries'][0].update(bytes=0,records=0,sha256=hashlib.sha256(data).hexdigest());m.write_text(json.dumps(manifest));self.assertEqual(analyze(r)['groups'],[])
