import unittest
from audit_multichannel import avrcp_kind,coverage,extents,describe,lab_ranges
class TestMulti(unittest.TestCase):
 def test_pass(self): self.assertEqual(avrcp_kind(bytes.fromhex('00110e00487c4400')),('pass_through_command',(0x44,False)))
 def test_release(self): self.assertEqual(avrcp_kind(bytes.fromhex('02110e09487cc400')),('pass_through_response',(0x44,True)))
 def test_vendor_not_pass(self): self.assertEqual(avrcp_kind(bytes.fromhex('00110e0048008000'))[0],'other_avc')
 def test_bad_length(self): self.assertEqual(avrcp_kind(bytes.fromhex('00110e00487c4402'))[0],'invalid_pass_through')
 def test_frag(self): self.assertEqual(avrcp_kind(bytes.fromhex('04110e00487c4400'))[0],'fragment_or_invalid_avctp')
 def test_gap(self): self.assertEqual(coverage([(0,10),(20,30)],12,18)['acl_extent_status'],'outside_observed_extent')
 def test_partial(self): self.assertEqual(coverage([(0,10),(20,30)],5,25)['acl_extent_overlap_seconds'],10)
 def test_overlap(self): self.assertEqual(extents([{'acl_first':0,'acl_last':10},{'acl_first':8,'acl_last':15}]),[(0,15)])
 def test_channel(self):
  out=describe([(1,3,1,('classic','x'),0x40,0x17,bytes.fromhex('a10180')),(2,3,1,('classic','x'),0x41,0x13,bytes.fromhex('a10180'))]);self.assertEqual(out['classic_hid_reports'],{'a10180':1});self.assertFalse(out['physical_back_confirmed'])
 def test_marker(self):
  d={'schema':'ReturnKeyLab-v2','coverage':[{'startEpoch':1,'endEpoch':5}], 'events':[{'source':'manual','phase':'marker','details':{'scope':'freeCapture'},'code':'physicalBack','epochSeconds':2,'id':1},{'source':'manual','phase':'marker','details':{'scope':'freeCapture'},'code':'observationChange','epochSeconds':3,'id':2}]};self.assertEqual(lab_ranges(d),[('physicalBack',2,3,'operator_marker_only')])
if __name__=='__main__':unittest.main()
