import json,pathlib,sys,tempfile,unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'tools'))
import trace_fusion as f
from att_inventory import Session

def inventory(**overrides):
 d=dict(type='gatt_characteristic_inventory',elapsedSeconds=0.5,serviceUUID='1812',characteristicUUID='2A4B',serviceCallbackPosition=0,propertiesRaw=2,readable=True,notify=False,indicate=False,alreadyNotifying=False,valueRead=False);d.update(overrides);return d
class Tests(unittest.TestCase):
 def parse(self,events):
  with tempfile.TemporaryDirectory() as t:
   p=pathlib.Path(t);(p/'g.jsonl').write_text('\n'.join(json.dumps(e) for e in [dict(type='session_start',epochSeconds=100),*events,dict(type='session_end',elapsedSeconds=10,totalNotifications=0,complete=True,writeErrors=0)]))
   s=f.load_source(dict(id='g',endpoint='NoRoot',format='gatt_jsonl',path='g.jsonl',clock=dict(offsetSecondsAdded=0,verified=True,basis='test'),targetScope='operator_selected'),p);return s
 def test_non_notify_inventory_retained(self):
  s=self.parse([inventory()]);r=s.meta['gattDiscoveryInventory'];self.assertTrue(r['hidServiceObserved']);self.assertEqual(r['characteristicRecords'][0]['characteristicUUID'],'2A4B');self.assertFalse(r['characteristicRecords'][0]['notify']);self.assertFalse(any(e.kind=='notification' for e in s.events))
 def test_extended_uuid(self):
  s=self.parse([inventory(serviceUUID='00001812-0000-1000-8000-00805f9b34fb')]);self.assertTrue(s.meta['gattDiscoveryInventory']['hidServiceObserved'])
 def test_bad_uuid_rejected(self):
  with self.assertRaises(ValueError):self.parse([inventory(characteristicUUID='x')])
 def test_read_not_assumed(self):
  with self.assertRaises(ValueError):self.parse([inventory(valueRead=True)])
 def test_missing_time_rejected(self):
  d=inventory();del d['elapsedSeconds'];
  with self.assertRaises(ValueError):self.parse([d])
 def test_coverage_loss(self):
  s=self.parse([inventory(),dict(type='subscription_coverage_lost',elapsedSeconds=5)]);self.assertEqual(s.loss['subscriptionCoverageLost'],1);self.assertFalse(s.meta['integritySidecarVerified'])
 def test_stale_discovery_request(self):
  s=Session();s.ingest(1,2,bytes.fromhex('10 01 00 ff ff 00 28'));s.ingest(2,2,bytes.fromhex('0a 01 00'));s.ingest(3,3,bytes.fromhex('11 06 01 00 09 00 12 18'));self.assertFalse(s.summary()['hidServiceObserved'])
if __name__=='__main__':unittest.main()
