"""Synthetic metadata validation, no live device or original vehicle logs."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import desktop_diagnostics_companion as comp
import verify_export_manifest as verify
import test_b39_journeys as b39
import test_b28_operation as b28

class B42EvidenceTests(unittest.TestCase):
    def test_invalid_simulated_radio_and_controller(self):
        sample = b28.OperationB28Tests().sample()
        sample.update(simulated=True, foregroundCallbacks=0, backgroundCallbacks=0,
                      foregroundScanStarts=0, backgroundScanStarts=0, pathUpdates=0,
                      wifiPathUpdates=0, inputEvents=[], controllerAvailability='notChecked')
        sample['controllerInputs']={k:0 for k in sample['controllerInputs']}
        self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':sample})[1],0)
        for field, value in [('radioUnavailableEvents',1),('controllerAvailability','observing')]:
            self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence':{**sample,field:value}}),(None,1))

    def test_ambiguous_or_deep_json_is_not_a_valid_report(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'wizard.json'
            for value in ('{"timeline":[],"timeline":[]}', '{"timeline":[],"clockValid":NaN}', '['*1500+'0'+']'*1500):
                p.write_text(value)
                result=comp.merge_multi_source(p,None,None)
                self.assertIn('wizard_invalid',result['inputErrors'])
                self.assertFalse(result['metadataCompleteWithinLimits'])

    def test_invalid_desktop_line_does_not_hide_later_good_line(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'desktop.jsonl'
            good={'epoch':1000, 'timeBasis':'host-receive-clock', 'source':'desktop-pymobiledevice3', 'stage':'syslog_match', 'categories':['wifi']}
            # Use the exact allowlisted backend from the source constants.
            good['source']=next(s for s in comp.DESKTOP_SOURCES if s.startswith('desktop-') and s!='desktop-session')
            p.write_text('{"epoch":NaN}\n'+'['*1500+'0'+']'*1500+'\n'+json.dumps(good)+'\n')
            result=comp.merge_multi_source(None,p,None)
            self.assertEqual(result['rejectedEventCount'],2)
            self.assertEqual(result['mergedTimelineCount'],1)

    def test_managed_file_added_during_final_manifest_read(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td); b39.B39JourneyTests().make_export(root)
            real=verify.read_manifest_snapshot; calls=0
            def mutate(p):
                nonlocal calls
                result=real(p); calls+=1
                if calls==2: (root/'original-00000000-0000-0000-0000-000000000002.pklg').write_bytes(b'synthetic unrelated file')
                return result
            with patch.object(verify,'read_manifest_snapshot',side_effect=mutate): result=verify.verify(root)
            self.assertFalse(result['verified']); self.assertFalse(result['managedDirectoryUnchanged'])
            self.assertEqual(result['unlistedManagedFiles'],1)

    def test_manifest_depth_nonfinite_and_case_variant(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td); path=b39.B39JourneyTests().make_export(root)
            valid=path.read_text()
            for value in ('['*1500+'0'+']'*1500,valid[:-1]+',"extra":Infinity}'):
                path.write_text(value)
                with self.assertRaises(ValueError): verify.verify(root)
            path.write_text(valid)
            duplicate=root/'INTEGRITY-MANIFEST.JSON'
            # Some filesystems fold case; don't invent an extra file there.
            if not duplicate.exists():
                duplicate.write_text(valid)
                self.assertFalse(verify.verify(root)['verified'])
