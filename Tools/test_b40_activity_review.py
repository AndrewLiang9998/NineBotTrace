"""B40 source integration gates, not a runtime ActivityKit or BLE test."""
from pathlib import Path
import unittest
import plistlib
ROOT = Path(__file__).resolve().parents[1]
class B40IntegrationTests(unittest.TestCase):
    def test_current_snapshot_and_bounded_window(self):
        src = (ROOT/'App/CaptureLiveActivityCoordinator.swift').read_text()
        self.assertIn('WizardLiveWindow.isCurrent(began: current.attributes.beganAt', src)
        self.assertIn('for await _ in activity.activityStateUpdates', src)
        self.assertIn('let state = activity.activityState', src)
        self.assertIn('self.reconcileOwnedActivity(activity)', src)
        self.assertIn('for await _ in authorization.activityEnablementUpdates', src)
        self.assertIn('guard current?.id == activity.id, !endingIDs.contains(activity.id)', src)
    def test_observation_scope_and_non_simulated_labels(self):
        e = (ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        v = (ROOT/'App/UnifiedCaptureView.swift').read_text()
        self.assertIn('Text(op.callbackSummary)',v)
        self.assertIn('后台计数子集',v)
        self.assertIn('WizardOperationBudget.permits',e)
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()),{})
        self.assertIn('bluetooth-central', (ROOT/'App/Info.plist').read_text())
    def test_simulator_fixture_never_claims_live_radio(self):
        ui = (ROOT/'UITests/GuidedFlowTests.swift').read_text()
        self.assertIn('observation.label.contains("非实机")',ui)
        self.assertIn('XCTAssertFalse(activity.label.contains("实时活动有效")',ui)
        self.assertIn('for iteration in 0..<3',ui)
if __name__ == '__main__': unittest.main()
