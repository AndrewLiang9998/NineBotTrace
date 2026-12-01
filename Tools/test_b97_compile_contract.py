"""Source/build-entry checks; do not substitute for compiling against Apple SDK."""
import pathlib, plistlib, re, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
def read(p): return (ROOT/p).read_text(encoding='utf-8')
class B97CompileContract(unittest.TestCase):
    def test_separate_native_gate(self):
        workflow=read('.github/workflows/build.yml')
        native=workflow.split('  native-compile:\n',1)[1].split('  desktop-compatibility:\n',1)[0]
        self.assertIn('runs-on: macos-latest',native)
        self.assertIn('bash Native-Compile-Check.command --all',native)
        self.assertNotIn('needs:',native)
        self.assertIn('if: always()',native)
        self.assertIn('build/native-compile-*/*.log',native)
    def test_explicit_initializers_and_state(self):
        self.assertIn('init(connectionOnly: Bool)',read('App/SpeedCaptureView.swift'))
        self.assertIn('init(path: Binding<[StudioRoute]>, batch: StudioBatchModel, openRecords: @escaping () -> Void)',read('App/CaptureStudioView.swift'))
        self.assertIn('init(task: TraceTaskGuide)',read('App/NineBotTraceApp.swift'))
        wizard=read('App/UnifiedCaptureView.swift')
        self.assertIn('@State private var mediaFocused: Bool',wizard)
        self.assertIn('self.mediaFocused = launchMode == .buttons',wizard)
        self.assertNotIn('_mediaFocused = State(',wizard)
    def test_version_compatibility(self):
        app=plistlib.loads((ROOT/'App/Info.plist').read_bytes()); project=read('NineBotTrace.xcodeproj/project.pbxproj')
        self.assertEqual((app['CFBundleShortVersionString'],app['CFBundleVersion']),('0.9.69','97'))
        self.assertEqual(project.count('MARKETING_VERSION = 0.9.69; CURRENT_PROJECT_VERSION = 97;'),4)
        for f in ('Core/WizardEvidence.swift','Tools/desktop_diagnostics_companion.py'):
            self.assertIn('"0.9.67-B95","0.9.68-B96","0.9.69-B97"',read(f))
    def test_critical_speed_view_sections(self):
        t=read('App/SpeedCaptureView.swift')
        for part in ('capturePage','stepProgress','captureHeader','captureNotices','pairingContent','vehicleSelectionContent','readyContent','sensorPreparationContent','sensorReviewContent','rideReadyContent','finishedContent','failedContent','liveHeading','liveSignals','liveStorageHealth','liveNotices','liveDiagnostics'):
            self.assertRegex(t,r'private (?:var|func) '+part+r'\b')
        for action in ('model.beginBenchmark()','model.beginRide()','model.verifyBeforeExport','model.continueToSpeed()','endRideConfirm = true','model.retryPairing()'):
            self.assertIn(action,t)
        self.assertIn('.symbolEffect(.pulse',t)
        self.assertIn('!reduceMotion',t)
if __name__=='__main__': unittest.main()
