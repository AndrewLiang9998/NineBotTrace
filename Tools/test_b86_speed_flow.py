"""Source-wiring regression (not native UI or actual vehicle simulation)."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
class B87SpeedWiringTests(unittest.TestCase):
    def setUp(self):
        self.model=(ROOT/'App/SpeedVehicleConnection.swift').read_text()
        self.view=(ROOT/'App/SpeedCaptureView.swift').read_text()
        self.sensors=(ROOT/'App/SpeedSensorCollector.swift').read_text()
        self.core=(ROOT/'Core/SpeedBenchmarkEvidence.swift').read_text()
    def test_fixed_next_and_staged_permission(self):
        self.assertIn('.safeAreaInset(edge: .bottom)',self.view)
        for text in ('下一步 · 停车测试','下一步 · 骑行采集','下一步 · 存储到文件','保存本轮并打开设置'):
            self.assertIn(text,self.view)
        self.assertIn('model.stop(reason: "openSettings"',self.view)
    def test_capacity_for_ride(self):
        buffer=(ROOT/'Core/SpeedSensorEvidenceV2.swift').read_text()
        self.assertIn('limit = 40000',buffer)
        self.assertIn('buffer.enterRide()',self.sensors)
        self.assertIn('locationLimit = 2000',self.sensors)
        self.assertIn('sensors.enterRide()',self.model)
    def test_bounded_phone_only_and_deadline(self):
        self.assertIn('SpeedRunPolicy.canContinuePhoneOnly',self.model)
        self.assertIn('guard collecting, !phoneOnlyRide',self.model)
        self.assertIn('phoneOnlyCompleted',self.model)
        self.assertIn('无需操作，停车后查看结果',self.model)
        self.assertIn('targetRideEndUptime = rideStart + plannedRideSeconds',self.model)
    def test_recovery_before_new_run_and_after_verified_zip(self):
        self.assertIn('SpeedStreamArchive.recoveryCandidates(root:root)',self.model)
        self.assertIn('SpeedStreamArchive.recoverInactive(root:root',self.model)
        self.assertIn('checkpointIfDue()',self.model)
        path=self.model.split('func saveEvidence()',1)[1].split('@Published private(set) var checkingExport',1)[0]
        self.assertLess(path.index('await checkpoint?.value'),path.index('storeDiagnostic'))
        self.assertLess(path.index('TraceStoredZIP.verifyContents'),path.index('SpeedRecoveryJournal.removeCommitted'))
    def test_build_identity(self):
        import plistlib
        info=plistlib.loads((ROOT/'App/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleShortVersionString'],'0.9.80')
        self.assertEqual(info['CFBundleVersion'],'108')
        self.assertIn('0.9.80-B108',self.model)
if __name__=='__main__': unittest.main()
