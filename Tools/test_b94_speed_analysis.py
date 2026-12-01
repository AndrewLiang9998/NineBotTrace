import unittest,tempfile,json,hashlib
from pathlib import Path
from analyze_b94_speed import analyze

def fixture(root,rows,timing=(),packets=None):
    entries=[]
    for name,records in [('VehicleSpeed',rows),('BluetoothTiming',timing),('VehicleBLEPackets',packets)]:
        if records is None: continue
        data=b''.join(json.dumps(r).encode()+b'\n' for r in records);path=root/(name+'.jsonl');path.write_bytes(data)
        entries.append(dict(name=name,file=path.name,bytes=len(data),sha256=hashlib.sha256(data).hexdigest(),records=len(records),invalidLines=0,trailingBytes=0))
    (root/'Manifest.json').write_text(json.dumps(dict(schema='SpeedStreams-v2',sessionID='synthetic',complete=True,entries=entries)))

def sample(i,t,**changes):
    row=dict(id=i,register=38,stage='ride',targetHz=50,linkID='L',stageRunID='W',queuedUptime=t,submittedUptime=t+.001,receivedUptime=t+.005,value=20,raw=[200,0],source=1,destination=62,command=4,result='accepted')
    row.update(changes);return row

def marker(kind,t,w='W'):
    return dict(event='speedWindow'+kind,uptime=t,windowID=w,stage='ride',targetHz=50,linkID='L')

class B94AnalyzerTests(unittest.TestCase):
    def run_data(self,rows,timing=(),packets=None):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);fixture(root,rows,timing,packets);return analyze(root)
    def test_duplicate_id(self):
        g=self.run_data([sample(1,101),sample(1,101,receivedUptime=101.025) ])['groups'][0]
        self.assertEqual((g['requests'],g['accepted'],g['conflictRequestIDs']),(1,0,1));self.assertIsNone(g['observedReplyHz'])
    def test_invalid_speed_and_raw(self):
        g=self.run_data([sample(1,101,value=-999),sample(2,102,value=30),sample(3,103,raw=None),sample(4,104)])['groups'][0]
        self.assertEqual(g['semanticValid'],1);self.assertEqual(g['strictlyEligible'],0);self.assertEqual(g['outcomes']['invalidSpeed'],1);self.assertEqual(g['outcomes']['rawValueMismatch'],1);self.assertEqual(g['outcomes']['unverifiedRaw'],1)
    def test_extreme_clocks(self):
        g=self.run_data([sample(1,101,queuedUptime=-1e308,submittedUptime=-1e308,receivedUptime=1e308),sample(2,101,handledUptime=10**400)])['groups'][0]
        self.assertEqual(g['accepted'],0);self.assertIsNone(g['observedReplyHz']);self.assertEqual(g['outcomes']['invalidClock'],2)
    def test_full_window_and_repeated_stage(self):
        rows=[sample(1,102),sample(2,102.02),sample(3,108,stageRunID='W2')]
        out=self.run_data(rows,[marker('Begin',100),marker('End',106),marker('Begin',107,'W2'),marker('End',110,'W2')])
        a,b=out['groups'];self.assertEqual(len(out['groups']),2);self.assertEqual(a['strictlyEligible'],0);a,b=a['semanticObservations'],b['semanticObservations'];self.assertAlmostEqual(a['observedReplyHz'],50);self.assertAlmostEqual(a['fullWindowReplyHz'],2/6);self.assertAlmostEqual(a['longestNoReplySeconds'],3.975);self.assertAlmostEqual(b['fullWindowReplyHz'],1/3)
    def test_empty_window(self):
        g=self.run_data([],[marker('Begin',100),marker('End',105)])['groups'][0];self.assertEqual(g['fullWindowReplyHz'],0);self.assertEqual(g['longestNoReplySeconds'],5)
    def test_unverified_window_no_fabrication(self):
        g=self.run_data([sample(1,102)])['groups'][0];self.assertIsNone(g['fullWindowReplyHz']);self.assertIsNone(g['preciseVehicleRTT'])
    def test_ambiguous_counter(self):
        g=self.run_data([sample(1,101,wireCounter=5),sample(2,102,wireCounter=5),sample(3,103,associationConfidence='ambiguous')])['groups'][0];self.assertEqual(g['accepted'],0);self.assertEqual(g['outcomes']['duplicateWireCounter'],2)
    def test_packet_correlation(self):
        r=sample(1,101); p=dict(direction='rx',event='telemetryFrame',register=38,linkID='L',requestID=1,plaintext=[90,165,2,1,62,4,38,200,0],uptime=r['receivedUptime'])
        g=self.run_data([r],packets=[p])['groups'][0];self.assertEqual(g['rawPacketCorrelated'],1);self.assertIsNone(g['preciseVehicleRTT'])
    def test_tiny_interval(self):
        g=self.run_data([sample(1,0,submittedUptime=0,receivedUptime=0),sample(2,0,submittedUptime=0,receivedUptime=1e-320)])['groups'][0]
        self.assertIsNone(g['observedReplyHz'])
    def test_adversarial_stage_fields(self):
        out=self.run_data([sample(1,101,stageRunID=[]),sample(2,101,stage={}),sample(3,101,targetHz=10**500)]);self.assertEqual(out['rejectedRecords']['invalidIdentity'],3)
if __name__=='__main__':unittest.main()
