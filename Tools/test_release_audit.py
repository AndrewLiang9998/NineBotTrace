"""Current release integration and safe local metadata export checks."""
import hashlib
import json
import tempfile
import unittest
from pathlib import Path
import verify_export_manifest as verifier

ROOT = Path(__file__).resolve().parents[1]

class ReleaseAuditTests(unittest.TestCase):
    def test_summary_only_manifest_and_tamper(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            content = b'{"synthetic":true}'
            path = root/'diagnostic-summary.json'
            path.write_bytes(content)
            manifest = {'schemaVersion':1, 'scope':'local_pre_export', 'files':[
                {'fileID':path.name, 'bytes':len(content), 'sha256':hashlib.sha256(content).hexdigest(), 'verification':'verified_local'}]}
            (root/'integrity-manifest.json').write_text(json.dumps(manifest))
            self.assertTrue(verifier.verify(root)['verified'])
            path.write_bytes(b'x'*len(content))
            self.assertFalse(verifier.verify(root)['verified'])
            path.unlink()
            self.assertFalse(verifier.verify(root)['verified'])
    def test_summary_only_route_is_same_export_preparation(self):
        view=(ROOT/'App/UnifiedCaptureView.swift').read_text()
        self.assertIn('store.writeTransferEvidence(report: text, receipts: [], for: UUID())',view)
        self.assertIn('present(.exportReport([summary, manifest]))',view)
        self.assertIn('CaptureFolderExport(files: urls',view)
    def test_removed_backend_and_project_references(self):
        project=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        for old in ['Core/RawUpload.swift','Core/RawCapture.swift','App/RawUploadView.swift','Tools/restore_raw_capture.py','Tools/analyze_raw_ble.py']:
            self.assertFalse((ROOT/old).exists(),old)
            self.assertNotIn(old,project)
        self.assertIn('App/UploadCredentialSetupView.swift',project)
        view=(ROOT/'App/NineBotTraceApp.swift').read_text()
        self.assertNotIn('struct PurposePage',view)
        self.assertIn('if WiFiIdentityCapability.enabled {',view)
        self.assertIn('home.pklgFilter',view)
        self.assertIn('home.lanProbe',view)
    def test_specialist_timeline_and_corrupt_history_routes(self):
        view=(ROOT/'App/CaptureGuide.swift').read_text()
        controller=(ROOT/'App/CaptureController.swift').read_text()
        self.assertEqual(view.count('rawTransferConsent=true'),1)
        self.assertIn('导出本次时间线',view)
        self.assertIn('unreadableHistoryCount',view)
        self.assertIn('store.sessionInventory()',controller)
        self.assertNotIn('history=try store.sessions()',controller)

    def test_specialist_export_uses_bound_selection_and_not_whole_directory(self):
        view=(ROOT/'App/CaptureGuide.swift').read_text()
        controller=(ROOT/'App/CaptureController.swift').read_text()
        store=(ROOT/'Core/LocalCaptureStore.swift').read_text()
        self.assertIn('capture.prepareExport(expected: expected)', view)
        self.assertIn('transferSelection = s; rawTransferConsent=true', view)
        self.assertNotIn('CaptureFolderExport(folder:', view)
        self.assertIn('try store.verifiedSessionFiles(session)', controller)
        self.assertIn('return [manifest(session.id)] + originals', store)
        self.assertIn('session == expected', controller)

    def test_summary_manifest_matches_app_size_limit(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            raw=b'x'*1_000_000
            (root/'diagnostic-summary.json').write_bytes(raw)
            manifest={'schemaVersion':1,'scope':'local_pre_export','files':[{'fileID':'diagnostic-summary.json','bytes':len(raw),'sha256':hashlib.sha256(raw).hexdigest(),'verification':'verified_local'}]}
            (root/'integrity-manifest.json').write_text(json.dumps(manifest))
            with self.assertRaises(ValueError): verifier.verify(root)
    def test_specialist_validates_history_and_bounds_before_export(self):
        core=(ROOT/'Core/CaptureSession.swift').read_text()
        store=(ROOT/'Core/LocalCaptureStore.swift').read_text()
        controller=(ROOT/'App/CaptureController.swift').read_text()
        view=(ROOT/'App/CaptureGuide.swift').read_text()
        self.assertIn('guard session.validLocalRecord',store)
        self.assertIn('value.validLocalRecord',store)
        self.assertIn('guard ended, validLocalRecord',core)
        self.assertIn('session.rawFiles.count < CaptureSession.maximumReceipts',controller)
        self.assertIn('WizardExportReturn.matches',view)
        self.assertNotIn('.navigationBarBackButtonHidden(capture.running || capture.copying || capture.failed)',view)
        self.assertNotIn('func importUnavailable()', (ROOT/'App/UnifiedCaptureEngine.swift').read_text())
