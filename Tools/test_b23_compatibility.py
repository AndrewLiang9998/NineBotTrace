from source_layout import app_source
import json, subprocess, sys, tempfile, unittest, struct
from pathlib import Path
import desktop_diagnostics_companion as comp
ROOT = Path(__file__).resolve().parents[1]
class CompatibilityB23(unittest.TestCase):
    def cli(self,*args):
        return subprocess.run([sys.executable,str(ROOT/'Tools/desktop_diagnostics_companion.py'),*map(str,args)],capture_output=True,text=True,timeout=8)
    def test_cli_nonzero_for_corrupt_or_missing_input(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/'invalid.pklg'; f.write_bytes(b'bad')
            for target in [f,Path(d)/'missing.pklg']:
                r=self.cli('--pklg',target)
                self.assertEqual(r.returncode,2)
                self.assertNotEqual(json.loads(r.stdout)['pklgSummary']['integrityStatus'],'valid')
    def test_cli_zero_only_when_valid_metadata(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/'valid.pklg'; f.write_bytes(struct.pack('>IIIB',9,100,0,1))
            r=self.cli('--pklg',f)
            self.assertEqual(r.returncode,0); self.assertEqual(json.loads(r.stdout)['pklgSummary']['totalRecords'],1)
    def test_cli_invalid_merge_limit_is_reported(self):
        r=self.cli('--merge-wizard','missing.json','--max-events','0')
        self.assertEqual(r.returncode,2); self.assertFalse(json.loads(r.stdout)['multiSource']['metadataCompleteWithinLimits'])
    def test_merge_clock_invalid_not_complete(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/'wizard.json'; f.write_text(json.dumps({'clockValid':False,'timeline':[{'stage':'baselineStart','epochSeconds':10}]}))
            self.assertFalse(comp.merge_multi_source(f,None,None)['metadataCompleteWithinLimits'])
    def test_oversized_line_rejected_once_and_next_line_read(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/'live.jsonl'; f.write_text('x'*140000+'\n'+json.dumps({'source':'desktop-session','stage':'log_stall_detected','timeBasis':'host-receive-clock','category':'session_health','epoch':123})+'\n')
            result=comp.merge_multi_source(None,f,None)
            self.assertEqual(result['rejectedEventCount'],1);self.assertEqual(result['emittedTimelineCount'],1)
    def test_active_advanced_entries_remain_gated(self):
        s=app_source(); g=(ROOT/'App/CaptureGuide.swift').read_text()
        self.assertIn('home.pklgFilter',s);self.assertIn('home.lanProbe',s);self.assertIn('capture.rawUpload',g)
        self.assertIn('beforeResult == nil',s);self.assertIn('firstEndpoint = endpoint',s);self.assertIn('localNetworkDenied',s)
        self.assertIn('documentPickerWasCancelled',g);self.assertIn('rawTransferConsent=true',g)
    def test_ui_testing_namespaces_are_separate(self):
        for filename in ('CaptureController.swift','TraceController.swift'):
            src=(ROOT/'App'/filename).read_text();self.assertIn('--ui-testing',src);self.assertIn('-UITest',src)
if __name__=='__main__': unittest.main()
