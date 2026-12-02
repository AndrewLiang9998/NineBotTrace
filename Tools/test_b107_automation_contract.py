from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
def read(p):return (R/p).read_text()
class AutomationContract(unittest.TestCase):
    def test_speed_requires_explicit_intent(self):
        v=read('App/SpeedCaptureView.swift');h=read('App/CaptureStudioView.swift')
        self.assertIn('capturePath.append(.vehicleLink)',h)
        self.assertIn('autoPrepare: true',h)
        self.assertIn('autoPrepareRequested = false; model.continueToSpeed()',v)
        self.assertIn('model.claimed, !model.rideInProgress',v)
        self.assertIn('storage: model.captureReady',v)
        self.assertIn('autoPrepareRequested = false; model.beginBenchmark()',v)
    def test_keys_use_real_cues_and_save_boundary(self):
        v=read('App/UnifiedCaptureView.swift');e=read('App/UnifiedCaptureEngine.swift')
        self.assertIn('case .save: finishAutomaticRound()',v)
        self.assertIn('engine.draft.id == session, autoAction == .startCue',v)
        self.assertIn('if value != .active { autoRequested = false }',v)
        self.assertIn('group.phase == .pressing && !reduceMotion',v)
        self.assertIn('as:.prompted',e);self.assertIn('finishObservation(outcome:.notTested)',e)
    def test_observation_never_auto_selects_target(self):
        v=read('App/BluetoothSurveyView.swift');p=read('App/ProjectionSurveyView.swift')
        self.assertIn('selectedMatches: model.selected?.id == device.id',v)
        self.assertIn('if finishAfter { finish(); return }',p)
        self.assertIn('if appended {',p);self.assertIn('finishAfter: !continuousMarks',p)
        self.assertIn('未核实仪表画面',p)
    def test_ci_runs_both_suites(self):
        w=read('.github/workflows/build.yml')
        self.assertIn('Tools/verify_b107_automation.py',w);self.assertIn('Tools/verify_b107_ui.py',w)
if __name__=='__main__':unittest.main()
