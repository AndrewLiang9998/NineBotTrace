"""B38 synthetic CI selection and integration regression; not Apple SDK or hardware tests."""
import plistlib, unittest
from pathlib import Path
from select_ios27_simulator import select
ROOT=Path(__file__).resolve().parents[1]
class B38Tests(unittest.TestCase):
    def test_select_numeric_runtime_and_iphone_only(self):
        def item(i, name='iPhone', available=True):
            return {'name':name,'isAvailable':available,'udid':f'00000000-0000-0000-0000-{i:012d}'}
        data={'devices':{f'com.apple.CoreSimulator.SimRuntime.iOS-{v}':items for v,items in [('26-9',[item(99)]),('27-2',[item(2)]),('27-10',[item(10),item(11,'iPad'),item(12,available=False)])]}}
        self.assertTrue(select(data).endswith('000000000010'))
    def test_selected_sdk_must_match_runtime_minor(self):
        def device(i): return {'name':'iPhone','isAvailable':True,'udid':f'00000000-0000-0000-0000-{i:012d}'}
        data={'devices':{'com.apple.CoreSimulator.SimRuntime.iOS-27-3':[device(3)], 'com.apple.CoreSimulator.SimRuntime.iOS-27-2':[device(2)]}}
        self.assertTrue(select(data,'27.2').endswith('000000000002'))
        self.assertIsNone(select(data,'27.1'))
        self.assertIsNone(select(data,'26.2'))
    def test_no_old_or_malformed_runtime_fallback(self):
        self.assertIsNone(select({'devices':{'com.apple.CoreSimulator.SimRuntime.iOS-26-4':[{'name':'iPhone','isAvailable':True,'udid':'00000000-0000-0000-0000-000000000001'}], 'com.apple.CoreSimulator.SimRuntime.iOS-27-2':[{'name':'iPhone','isAvailable':True,'udid':'invalid'}]}}))
    def test_manual_ci_uses_the_shared_apple_sdk_gate(self):
        y=(ROOT/'.github/workflows/build.yml').read_text()
        self.assertIn('runs-on: macos-latest',y)
        self.assertIn('bash Tools/verify_macos_release.sh',y)
        gate=(ROOT/'Tools/verify_macos_release.sh').read_text()
        self.assertIn('xcrun --sdk iphoneos --show-sdk-version',gate)
        self.assertIn('Tools/select_ios_simulator.py',gate)
        self.assertNotIn('simctl erase',gate+y)
        self.assertIn('workflow_dispatch:',y)
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()),{})
    def test_activity_deadline_is_cancellable_and_status_is_rendered(self):
        c=(ROOT/'App/CaptureLiveActivityCoordinator.swift').read_text()
        e=(ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        v=(ROOT/'App/UnifiedCaptureView.swift').read_text()
        self.assertIn('deadlineTask?.cancel()',c)
        self.assertIn('self.current?.id == activity.id',c)
        self.assertIn('endAll(reason: .expired)',c)
        self.assertIn('if !authorization.areActivitiesEnabled',c)
        self.assertIn('state == .active ? self.activeStatus : .waitingForActivity',c)
        self.assertIn('self.activityStatus = self.liveActivity.status',e)
        self.assertIn('engine.activityStatus.description',v)
if __name__=='__main__': unittest.main()
