"""Source wiring checks, not UIKit runtime or real BLE tests."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]

class B85SpeedWiringTests(unittest.TestCase):
    def setUp(self):
        self.model=(ROOT/'App/SpeedVehicleConnection.swift').read_text()
        self.view=(ROOT/'App/SpeedCaptureView.swift').read_text()
        self.sensors=(ROOT/'App/SpeedSensorCollector.swift').read_text()
    def test_verified_link_enters_same_run(self):
        path=self.model.split('func continueToSpeed()',1)[1].split('func beginBenchmark()',1)[0]
        self.assertIn('connectionOnly = false',path)
        self.assertIn('stage: "validation"',path)
        self.assertNotIn('releasePeer',path)
        self.assertNotIn('central.connect',path)
        self.assertIn('if continueAfterValidation { continueAfterValidation = false; beginBenchmark() }',self.model)
        self.assertIn('model.continueToSpeed()',self.view)
    def test_sensor_gate_and_next_step(self):
        self.assertIn('since: self.warmupStart',self.model)
        self.assertIn('SpeedRunPolicy.warmup(',self.model)
        self.assertIn('sensorRetries < 1',self.model)
        self.assertIn('prepareSensors(forRide: true)',self.model)
        self.assertIn('stage: "rideValidation"',self.model)
        self.assertIn('if sample.stage == "rideValidation"',self.model)
        self.assertIn('现在可以正常骑行',self.model)
        self.assertIn('下一步 · 骑行采集',self.view)
    def test_recovery_and_independent_ride_deadline(self):
        self.assertIn('recoverRideLink(item, reason: "disconnected")',self.model)
        self.assertIn('recoverRideLink(item, reason: "timeout")',self.model)
        self.assertIn('self.runToken == token, !self.stopRequested',self.model)
        self.assertIn('rideDeadline?.cancel(); rideDeadline = nil',self.model)
        self.assertIn('pending?.linkID = epoch',self.model)
    def test_export_raw_partial_and_verify(self):
        path=self.model.split('func saveEvidence()',1)[1].split('@Published private(set) var checkingExport',1)[0]
        self.assertLess(path.index('storeDiagnostic'),path.index('StudioExportArchive.prepare'))
        self.assertIn('EvidenceCatalog.isExportable(record)',path)
        self.assertIn('result.3 || !result.1',path)
        self.assertIn('beginBackgroundTask',path)
        self.assertIn('TraceStoredZIP.verifyContents',self.model)
        self.assertIn('verifyBeforeExport',self.view)
    def test_no_extra_radio_owner(self):
        transport=(ROOT/'App/SpeedBLETransport.swift').read_text()
        self.assertEqual(transport.count('.writeValue('),1)
        self.assertEqual(self.model.count('.writeValue('),0)
        self.assertIn('guard allowed else',self.model)
        self.assertIn('SpeedReplyPolicy.permitsRead(index)',self.model)
        self.assertIn('motion.deviceMotionUpdateInterval = 0.01',self.sensors)
        self.assertIn('sample.timestamp',self.sensors)

if __name__=='__main__': unittest.main()
