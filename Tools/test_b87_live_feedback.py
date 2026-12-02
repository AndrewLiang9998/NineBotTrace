"""Production wiring regressions; not a claim of native iOS or vehicle testing."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
class B87LiveTests(unittest.TestCase):
    def setUp(self):
        self.model=(ROOT/'App/SpeedVehicleConnection.swift').read_text()
        self.view=(ROOT/'App/SpeedCaptureView.swift').read_text()
        self.sensors=(ROOT/'App/SpeedSensorCollector.swift').read_text()
        self.buttons=(ROOT/'App/UnifiedCaptureView.swift').read_text()
    def test_feedback_from_real_retained_sources(self):
        self.assertIn('let retained = append(sample)',self.model)
        self.assertIn('liveVehicle.record(sample: received',self.model)
        self.assertIn('liveGPS.record(sample: SpeedSensorReadiness.gpsSampleUptime(item)',self.sensors)
        self.assertIn('identity: item.sampleEpoch',self.sensors)
        buffer=(ROOT/'Core/SpeedSensorEvidenceV2.swift').read_text()
        self.assertIn('usable: SpeedSensorReadiness.imuFresh(value),retained: streamed',buffer)
    def test_ride_counter_reset_and_ticker_survive_reconnect(self):
        self.assertIn('beginLiveWindow(at: rideStart)',self.model)
        self.assertIn('self.runToken == token, !self.stopRequested, self.collecting || self.rideInProgress',self.model)
        self.assertIn('if model.rideInProgress { livePanel(riding: true) }',self.view)
        self.assertIn('sample.stage == "ride" && received <= rideStart + plannedRideSeconds',self.model)
    def test_haptics_not_in_ride(self):
        ride=self.model.split('private func startRideCapture()',1)[1].split('private func startTicker()',1)[0]
        self.assertNotIn('TraceUXFeedback.',ride)
        self.assertIn('TraceUXFeedback.step(); prepareSensors(forRide: true)',self.model)
        self.assertIn('if self.reportIncomplete { TraceUXFeedback.issue() } else { TraceUXFeedback.saved() }',self.model)
    def test_export_milestones_follow_real_work(self):
        part=self.model.split('func saveEvidence()',1)[1].split('private func saveProgress',1)[0]
        self.assertLess(part.index('storeDiagnostic'),part.index('value: 0.33'))
        self.assertLess(part.index('StudioExportArchive.prepare'),part.index('value: 0.67'))
        self.assertLess(part.index('TraceStoredZIP.verifyContents'),part.index('self.progress = 1'))
    def test_handlebar_feedback_window(self):
        self.assertIn('attempt.contains(signal.elapsedSeconds)',self.buttons)
        self.assertIn('TraceCandidateFeedback(count: hits)',self.buttons)
        feedback=(ROOT/'App/NineBotTraceApp.swift').read_text().split('struct TraceCandidateFeedback:',1)[1].split('struct TraceUXGuide:',1)[0]
        self.assertIn('本组尚未收到输入回调',feedback)
        self.assertIn('count > 0 ?',feedback)
        self.assertIn('操作提示进度，不代表收到数据',self.buttons)
    def test_no_old_speed_shown(self):
        self.assertIn('live.vehicle.state == .receiving',self.view)
        self.assertIn('尚未收到',self.view)
        self.assertIn('收到但质量不足',self.view)
    def test_connection_and_final_evidence_independent_of_elapsed(self):
        self.assertIn('linkStep = 1',self.model)
        self.assertIn('handshake = .subscribe; linkStep = 2',self.model)
        self.assertIn('if handshake == .subscribe { linkStep = 3',self.model)
        self.assertIn('handshake = .verified; transport.verified(); linkStep = 4',self.model)
        self.assertIn('if sample.stage == "validation" || sample.stage == "revalidation" {\n            linkStep = 5',self.model)
        self.assertIn('未采到有效数据',self.view)
        self.assertIn('model.reportIncomplete ? "exclamationmark.circle"',self.view)
        self.assertIn('model.benchmarkHint',self.view)
if __name__=='__main__': unittest.main()
