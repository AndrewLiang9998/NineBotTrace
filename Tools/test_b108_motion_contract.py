"""Native source boundaries: these are not SwiftUI runtime tests."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
def read(p):return (R/p).read_text()
class MotionContract(unittest.TestCase):
    def test_presentation_does_not_dispatch_capture(self):
        motion=read('App/NineBotTraceApp.swift').split('struct TracePressStyle:',1)[1].split('struct TraceUXGuide:',1)[0]
        for token in ['model.','engine.','writeValue(','UIImpactFeedbackGenerator','onTapGesture','asyncAfter','Timer.scheduledTimer']:
            self.assertNotIn(token,motion)
        self.assertIn('configuration.isPressed && enabled && !reduceMotion',motion)
        self.assertIn('active && !reduceMotion && scenePhase == .active',motion)
        self.assertIn('minimumInterval: 1.0 / 30.0',motion)
        self.assertIn('now - lastPulse >= 0.75',motion)
        self.assertIn('total.isFinite && total > 0 && value.isFinite',motion)
    def test_real_state_wiring(self):
        k=read('App/UnifiedCaptureView.swift');v=read('App/SpeedCaptureView.swift');s=read('App/CaptureStudioView.swift')
        self.assertIn('active: group.phase == .pressing && !reduceMotion',k)
        self.assertIn('doublePress: group.doublePress == true',k)
        self.assertIn('TraceCandidateFeedback(count: hits)',k)
        self.assertIn('deadline - engine.guideElapsed',k)
        self.assertIn('label: "时间进度，不代表采集成功", animated: !riding',v)
        self.assertIn('model.preRideFailure || model.reportIncomplete ?',v)
        self.assertIn('if let url, failure == nil {',s)
        self.assertIn('TraceStoredZIP.verifyContents(archive, requireManifest: true)',s)
    def test_preserve_b107_reader(self):
        for p in ['Core/WizardEvidence.swift','Tools/desktop_diagnostics_companion.py']:
            self.assertIn('"0.9.79-B107","0.9.80-B108"',read(p))
    def test_ci_motion_suite(self): self.assertIn('Tools/verify_b108_motion.py',read('.github/workflows/build.yml'))
if __name__=='__main__':unittest.main()
