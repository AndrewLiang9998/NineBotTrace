import pathlib,sys,unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'tools'))
from att_inventory import Session,parse_discovery

def b(s):return bytes.fromhex(s)
def setup():
 s=Session();s.ingest(1,2,b('10 01 00 ff ff 00 28'));s.ingest(2,3,b('11 06 01 00 09 00 12 18'));s.ingest(3,2,b('08 01 00 09 00 03 28'));s.ingest(4,3,b('09 07 02 00 10 03 00 4d 2a 05 00 02 06 00 4b 2a'));return s
class Inventory(unittest.TestCase):
 def test_hogp_mapping_requires_discovery(self):
  s=setup();s.ingest(5,3,b('1b 03 00 80'));r=s.summary();self.assertTrue(r['hidServiceObserved']);self.assertEqual(r['hidReportCharacteristicNotifications'],1);self.assertFalse(r['physicalBackConfirmed']);self.assertEqual(r['hidCharacteristics'][1]['uuid'],'2A4B')
 def test_no_mapping_from_payload(self):
  s=Session();s.ingest(1,3,b('1b 03 00 80'));r=s.summary();self.assertEqual(r['unmappedNotificationCount'],1);self.assertEqual(r['hidReportCharacteristicNotifications'],0)
 def test_wrong_direction(self):
  s=setup();s.ingest(5,2,b('1b 03 00 80'));self.assertEqual(s.summary()['incomingNotifications'],0)
 def test_unmatched_response(self):
  s=Session();s.ingest(2,3,b('11 06 01 00 09 00 12 18'));self.assertFalse(s.summary()['hidServiceObserved']);self.assertEqual(s.summary()['discoveryIssues']['unmatchedDiscoveryResponse'],1)
 def test_report_reference_descriptor(self):
  s=setup();s.ingest(5,2,b('04 04 00 04 00'));s.ingest(6,3,b('05 01 04 00 08 29'));self.assertEqual(s.summary()['reportReferenceDescriptorHandles'],[4])
 def test_multiple_notification_atomic_validation(self):
  s=setup();s.ingest(5,3,b('23 03 00 01 00 80 06 00 01 00 01'));self.assertEqual(s.summary()['incomingNotifications'],2);s.ingest(6,3,b('23 03 00 01 00 80 06 00 02 00 01'));self.assertEqual(s.summary()['incomingNotifications'],2)
 def test_arbitrary_read_by_type_not_discovery(self):
  self.assertEqual(parse_discovery(b('08 01 00 ff ff 4d 2a'),b('09 04 01 00 80 01')),[])
 def test_bad_ranges(self):
  with self.assertRaises(ValueError):parse_discovery(b('10 01 00 05 00 00 28'),b('11 06 01 00 09 00 12 18'))
 def test_conflicting_service_not_mapped(self):
  s=setup();s.ingest(5,2,b('10 01 00 ff ff 00 28'));s.ingest(6,3,b('11 06 01 00 09 00 0f 18'));s.ingest(7,3,b('1b 03 00 80'));self.assertFalse(s.summary()['hidServiceObserved']);self.assertEqual(s.summary()['unmappedNotificationCount'],1)
 def test_find_by_value(self):
  self.assertEqual(parse_discovery(b('06 01 00 ff ff 00 28 12 18'),b('07 01 00 09 00')),[('service',1,9,'1812')])
 def test_no_cross_session(self):
  a=setup();c=Session();c.ingest(1,3,b('1b 03 00 80'));self.assertEqual(c.summary()['hidReportCharacteristicNotifications'],0)
 def test_bad_characteristic_length(self):
  with self.assertRaises(ValueError):parse_discovery(b('08 01 00 ff ff 03 28'),b('09 07 02 00 10 03 00 4d'))
if __name__=='__main__':unittest.main()
