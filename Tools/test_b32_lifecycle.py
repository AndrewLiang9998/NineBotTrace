"""Static integration checks; Apple-only behavior still requires Xcode/device tests."""
from pathlib import Path
import unittest, plistlib
ROOT=Path(__file__).resolve().parents[1]
class B32IntegrationTests(unittest.TestCase):
    def test_disappearance_invalidates_handoff_and_temp_report(self):
        s=(ROOT/'App/UnifiedCaptureView.swift').read_text(encoding='utf-8')
        body=s.split('private func leaveView()',1)[1].split('private func sheetDismissed()',1)[0]
        for text in ['handoffTask?.cancel()', 'handoffGeneration = nil','presentation.finish(ticket)','followup = nil','removeTemporaryReport()','engine.leave()']:
            self.assertIn(text,body)
        self.assertIn('handoffGeneration == generation',s)
    def test_personal_build_skips_both_wifi_lookup_paths(self):
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()),{})
        for file in ['UnifiedCaptureEngine.swift','TraceController.swift']:
            s=(ROOT/'App'/file).read_text(encoding='utf-8')
            self.assertLess(s.index('guard WiFiIdentityCapability.enabled'),s.index('NEHotspotNetwork.fetchCurrent'))
    def test_import_cancels_worker_and_does_not_claim_completion(self):
        s=(ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8')
        for text in ['importTask?.cancel()','onCancel: { worker.cancel() }','let allSaved = !cancelled','if Task.isCancelled || self.draft.id != id']:
            self.assertIn(text,s)
        store=(ROOT/'Core/LocalCaptureStore.swift').read_text(encoding='utf-8')
        self.assertIn('defer { try? FileManager.default.removeItem(at:partial) }',store)
        self.assertGreaterEqual(store.count('try Task.checkCancellation()'),6)
    def test_archive_stream_preserves_old_resource_limits(self):
        archive=(ROOT/'Core/ArchiveImport.swift').read_text(encoding='utf-8')
        parser=(ROOT/'Core/PacketLogger.swift').read_text(encoding='utf-8')
        self.assertIn('nbt_stream_pklg_cancel',archive)
        self.assertIn('nbt_stream_zip_pklg_cancel',archive)
        self.assertIn('visitor(path,',archive)
        self.assertNotIn('nbt_visit_pklg(',archive)
        self.assertIn('c.memberCount <= 8',archive)
        self.assertIn('static let maxBytes = 32 * 1024 * 1024',parser)
        self.assertIn('static let maxPerLink = 2500',parser)
        self.assertIn('links[alias]!.omitted+=1',parser)
        self.assertNotIn('let b = Array(data)',parser)
    def test_monitor_fallback_does_not_checkpoint(self):
        s=(ROOT/'App/UnifiedCaptureEngine.swift').read_text(encoding='utf-8')
        cleanup=s.split('    deinit {',1)[1].split('    func stop(',1)[0]
        for text in ['timer?.invalidate()', 'path?.cancel()', 'radio?.stopScan()']:
            self.assertIn(text,cleanup)
        self.assertNotIn('checkpointIfNeeded(',cleanup)
        self.assertNotIn('pressedChangedHandler = nil',cleanup)
        self.assertNotIn('keyChangedHandler = nil',cleanup)
if __name__=='__main__':unittest.main()
