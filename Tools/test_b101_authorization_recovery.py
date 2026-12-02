"""Static UI/entry wiring, not native SwiftUI rendering."""
import unittest
from pathlib import Path
R=Path(__file__).resolve().parents[1]
class RecoveryContract(unittest.TestCase):
    def test_primary_and_secondary_actions(self):
        v=(R/'App/SpeedCaptureView.swift').read_text()
        self.assertEqual(v.count('next("继续未完成授权") { resumeDraftConfirm = true }'),2)
        self.assertIn('Button("仅重试已保存凭据（不写入新授权）") { model.retry() }',v)
        self.assertIn('Button("更换授权（停车后）") { repairConfirm = true }',v)
        self.assertEqual(v.count('model.retryPairing()'),1)
        self.assertEqual(v.count('model.retryPendingAuthorization()'),1)
        self.assertIn('Button("下一步") { model.retryPairing() }',v)
    def test_automatic_entry_not_identity_only(self):
        s=(R/'App/SpeedVehicleConnection.swift').read_text()
        self.assertIn('store.load(for: remembered.account).confirmedKey != nil',s)
        self.assertIn('switch SpeedVehicleConnection.automaticEntryStatus',(R/'App/CaptureStudioView.swift').read_text())
    def test_no_implicit_pairing_on_silence(self):
        s=(R/'App/SpeedVehicleConnection.swift').read_text()
        f=s.split('private func noteDraftRecoveryIfEligible()',1)[1].split('private func recoverAuth',1)[0]
        self.assertNotIn('store.',f);self.assertNotIn('authorize()',f);self.assertNotIn('forcePairPrompt = true',f)
        self.assertIn('recommendOwnerAuthorization = true',f)
if __name__=='__main__': unittest.main()
