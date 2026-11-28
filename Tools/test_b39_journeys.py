"""Local synthetic diagnostic export checks; no vehicle, real logs or credentials."""
import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import verify_export_manifest as verify

ROOT = Path(__file__).resolve().parents[1]

class B39JourneyTests(unittest.TestCase):
    def make_export(self, root):
        entries = []
        for name in ('diagnostic-summary.json', 'original-00000000-0000-0000-0000-000000000001.pklg'):
            content = b'synthetic local fixture'
            (root / name).write_bytes(content)
            entries.append(dict(fileID=name, bytes=len(content), sha256=hashlib.sha256(content).hexdigest(), verification='verified_local'))
        path = root / 'integrity-manifest.json'
        path.write_text(json.dumps(dict(schemaVersion=1, scope='local_pre_export', files=entries)))
        return path
    def test_manifest_change_during_verification(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td); manifest = self.make_export(root)
            self.assertTrue(verify.verify(root)['verified'])
            real = verify.regular
            def mutate(path):
                result = real(path)
                if path.name == 'original-00000000-0000-0000-0000-000000000001.pklg':
                    data = manifest.read_text(); manifest.write_text(data + ' ')
                return result
            with patch.object(verify, 'regular', side_effect=mutate):
                outcome = verify.verify(root)
            self.assertFalse(outcome['verified']); self.assertFalse(outcome['manifestUnchanged'])
    def test_cancelled_or_incomplete_export_never_looks_complete(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td); self.make_export(root)
            (root / 'original-00000000-0000-0000-0000-000000000001.pklg').unlink()
            result = verify.verify(root)
            self.assertFalse(result['verified']); self.assertTrue(result['manifestUnchanged'])
    def test_production_store_and_readiness_wiring(self):
        engine = (ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        view = (ROOT/'App/UnifiedCaptureView.swift').read_text()
        core = (ROOT/'Core/WizardEvidence.swift').read_text()
        self.assertIn('WizardDraftStore.read(url, expectedID: expectedID)', engine)
        self.assertIn('draft.checkpointSnapshot(at:', engine)
        self.assertIn('WizardDraftStore.writeCheckpoint(snapshot, root: root)', engine)
        self.assertIn('operationMonitor.evidenceForCheckpoint()', engine)
        self.assertIn('guard step == .done, !saveError, !importing, !preparingTransfer, !cancelling else { return }', engine)
        self.assertIn('draft.logReadiness.description', engine)
        self.assertIn('wizard.logReadiness', view)
        self.assertIn('containersOnly', core)
        self.assertIn('value.isValid(step: phase)', core)
