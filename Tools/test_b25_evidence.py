"""Synthetic-only regression for evidence assessment and integrated export entry."""
from source_layout import app_source
import json
import tempfile
import unittest
from pathlib import Path
import desktop_diagnostics_companion as comp
ROOT = Path(__file__).resolve().parents[1]
class B25Evidence(unittest.TestCase):
    def test_derived_quality_does_not_trust_report_labels(self):
        def evidence(status, sec, callbacks=0):
            return dict(status=status, activeSeconds=sec, callbacks=callbacks, distinctObserved=min(1,callbacks), likelyCandidates=0, distinctLimitReached=False)
        self.assertEqual(comp.observation_quality(None), 'unknown')
        self.assertEqual(comp.observation_quality(evidence('completed',8)), 'noCallbacks')
        self.assertEqual(comp.observation_quality(evidence('completed',8,1)), 'callbacksObserved')
        self.assertEqual(comp.observation_quality(evidence('completed',1,1)), 'partial')
        self.assertEqual(comp.observation_quality(evidence('completed',80,1)), 'partial')
        self.assertEqual(comp.observation_quality(evidence('unauthorized',0)), 'unavailable')
        self.assertEqual(comp.observation_quality(evidence('simulated',0)), 'simulation')
        self.assertEqual(comp.observation_quality(evidence('interrupted',3)), 'partial')
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)/'synthetic.json'
            p.write_text(json.dumps({'timeline': [], 'clockValid':True,'before':{'bleWindow':evidence('completed',8)},'beforeQuality':'callbacksObserved'}))
            r = comp.merge_multi_source(p,None,None)
            self.assertEqual(r['wizardBLEQuality'], {'before':'noCallbacks','after':'unknown'})
    def test_impossible_candidate_count_rejected(self):
        e={'status':'completed','activeSeconds':8,'callbacks':8,'distinctObserved':1,'likelyCandidates':2,'distinctLimitReached':False}
        observed, _, rejected = comp.sanitize_wizard_quality({'before':{'bleWindow':e}})
        self.assertEqual(observed,{})
        self.assertEqual(rejected,1)
    def test_primary_export_gated_and_legacy_tools_remain(self):
        src=app_source()
        for snippet in ('导入日志并导出','仅导出观察报告','guard result.success, canContinue(request), phase == .active else','!importing, Self.validDraft(draft, step: .done)','Self.validDraft(saved, step: .done)','wizard.originalTransfer','home.pklgFilter','home.lanProbe'):
            self.assertIn(snippet,src)
if __name__ == '__main__': unittest.main()
