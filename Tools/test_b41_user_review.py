"""Local synthetic evidence and export reliability; no device data."""
import json, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
import desktop_diagnostics_companion as comp
import verify_export_manifest as verify
import test_b39_journeys as b39
import test_b28_operation as b28
ROOT = Path(__file__).resolve().parents[1]
class B41UserReviewTests(unittest.TestCase):
    def window(self, status='simulated', callbacks=0):
        return {'bleWindow':dict(status=status, activeSeconds=0 if status=='simulated' else 8,
                 callbacks=callbacks, distinctObserved=0, likelyCandidates=0, distinctLimitReached=False)}
    def test_simulated_window_rejects_real_counts(self):
        obs, _, errors = comp.sanitize_wizard_quality({'before':self.window(callbacks=1)})
        self.assertEqual(obs,{}); self.assertEqual(errors,1)
    def test_mixed_simulation_never_merged_as_real(self):
        with tempfile.TemporaryDirectory() as td:
            file=Path(td)/'report.json'
            file.write_text(json.dumps({'before':self.window(), 'after':self.window('completed', 1), 'timeline':[]}))
            result=comp.merge_multi_source(file,None,None)
            self.assertIn('wizard_mixed_simulation', result['inputErrors'])
            self.assertEqual(result['wizardBLEObservations'], {})
            self.assertFalse(result['metadataCompleteWithinLimits'])
            file.write_text(json.dumps({'before':self.window(), 'operationEvidence':b28.OperationB28Tests().sample(), 'timeline':[]}))
            result=comp.merge_multi_source(file,None,None)
            self.assertIn('wizard_mixed_simulation', result['inputErrors'])
            self.assertIsNone(result['wizardOperationEvidence'])
    def test_verified_file_changes_during_later_file(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td); b39.B39JourneyTests().make_export(root)
            self.assertTrue(verify.verify(root)['verified'])
            summary=root/'diagnostic-summary.json'; real=verify.regular; changed=False
            def mutate(path):
                nonlocal changed
                result=real(path)
                if path.name.startswith('original-') and not changed:
                    changed=True; st=summary.stat(); summary.write_bytes(b'x'*st.st_size); import os; os.utime(summary, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
                return result
            with patch.object(verify,'regular',side_effect=mutate): result=verify.verify(root)
            self.assertFalse(result['verified'])
            self.assertEqual(result['files'][0]['status'],'changed_after_read')
    def test_result_and_picker_wiring(self):
        view=(ROOT/'App/UnifiedCaptureView.swift').read_text()
        picker=(ROOT/'App/CaptureGuide.swift').read_text()
        ui=(ROOT/'UITests/GuidedFlowTests.swift').read_text()
        self.assertIn('engine.draft.operationResultDescription',view)
        self.assertIn('WizardExportReturn.matches(expectedNames: expectedNames, returned: urls)',picker)
        self.assertIn('wizard.operationResult',ui)
