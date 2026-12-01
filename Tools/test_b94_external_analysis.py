import tempfile,unittest,json
from pathlib import Path
from correlate_b94_speed_hci import correlate
from analyze_b94_bms import analyze
class ExternalTests(unittest.TestCase):
    def test_hci_anchor_window(self):
        g=[dict(stage='ride',stageRunID='s',accepted=2,windowBoundsUptime=[10,12])]
        x=correlate(g,[(1000,'ACL_TX','ATT_WRITE_CMD'),(1001,'ACL_RX','ATT_NOTIFICATION'),(1003,'ACL_RX','ATT_NOTIFICATION')],1000,10,.1)
        self.assertEqual(x['windows'][0]['candidateATT'],{'ATT_WRITE_CMD':1,'ATT_NOTIFICATION':1});self.assertEqual(x['windows'][0]['innerATT'],{'ATT_NOTIFICATION':1})
    def test_hci_reject_bad_anchor_and_skip_legacy(self):
        self.assertEqual(correlate([{}],[],1000,10,0)['windows'],[])
        with self.assertRaises(ValueError):correlate([],[],1000,10,float('nan'))
    def test_bms_normalization_no_guessing(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'bms.jsonl';p.write_text('\n'.join(json.dumps(r) for r in [dict(source='private ID',timestampSec=1,voltageV=72,socPercent=80),dict(source='private ID',timestampSec=1,voltageV=73),dict(source='private ID',timestampSec=2,voltageV=999,socPercent=-1),dict(source='another',timestampSec=3,currentA=-12)])+'\n')
            a=analyze(p);self.assertEqual(a['counts']['duplicateOrNonMonotonic'],1);self.assertEqual(a['counts']['voltageVInvalid'],1);self.assertEqual(a['counts']['conflictingFields'],1);self.assertFalse(any('voltageV' in s['fields'] for s in a['sources']));self.assertNotIn('private ID',json.dumps(a))
if __name__=='__main__':unittest.main()
