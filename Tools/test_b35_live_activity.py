"""B35 source integration checks only; not a device or ActivityKit runtime test."""
import plistlib, re, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]

class B35LiveActivityTests(unittest.TestCase):
    def test_project_embeds_extension_and_shared_attributes(self):
        p = (ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        def obj(n):
            key = f'{n:024X}'
            m = re.search(r'^'+key+r' = (.*)$', p, flags=re.M)
            self.assertIsNotNone(m, key)
            return m.group(1)
        def ident(n): return f'{n:024X}'
        self.assertIn('LiveActivity/CaptureActivityAttributes.swift', obj(0x350))
        for n in (0x351,0x352): self.assertIn(ident(0x350),obj(n))
        self.assertIn(ident(0x351),obj(0x14))
        self.assertIn(ident(0x352),obj(0x35A))
        self.assertIn(ident(0x354),obj(0x35A))
        self.assertNotIn(ident(0x354),obj(0x14))
        self.assertIn(ident(0x356),obj(0x14))
        # SingleSlot mode: main target does NOT embed LiveActivity extension (saves 1 free sideload slot)
        self.assertNotIn(ident(0x359),obj(0x1E))
        self.assertNotIn(ident(0x362),obj(0x1E))
        self.assertIn('dstSubfolderSpec = 13',obj(0x359))
        self.assertIn(ident(0x35D),obj(0x362))
        for i in (0x35F,0x360):
            self.assertIn('APPLICATION_EXTENSION_API_ONLY = YES',obj(i))
            self.assertIn('$(NBT_BUNDLE_ID).liveactivity',obj(i))
            self.assertNotIn('CODE_SIGN_ENTITLEMENTS',obj(i))
    def test_version_and_manual_ci(self):
        p = plistlib.loads((ROOT/'App/Info.plist').read_bytes())
        ext = plistlib.loads((ROOT/'LiveActivity/Info.plist').read_bytes())
        self.assertIs(p['NSSupportsLiveActivities'], True)
        self.assertEqual(ext['NSExtension']['NSExtensionPointIdentifier'],'com.apple.widgetkit-extension')
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()),{})
        y = (ROOT/'.github/workflows/build.yml').read_text()
        self.assertIn('workflow_dispatch:',y)
        self.assertIn("branches: ['main', 'codex/noroot-*']",y)
        self.assertIn('pull_request:',y)
        self.assertNotRegex(y,r'(?m)^  schedule:')
        self.assertIn("branches: ['main']",y)
        self.assertIn('bash Tools/verify_macos_release.sh',y)
        checker = (ROOT/'Tools/verify_app_product.py').read_text()
        self.assertIn('"single_app_slot": not any(app.rglob("*.appex"))', checker)
        v = (ROOT/'App/UnifiedCaptureView.swift').read_text()
        self.assertIn('inAppLiveStatusBanner',v)
    def test_lifecycle_and_presentation_only(self):
        c = (ROOT/'App/CaptureLiveActivityCoordinator.swift').read_text()
        w = (ROOT/'LiveActivity/CaptureActivityWidget.swift').read_text()
        a = (ROOT/'LiveActivity/CaptureActivityAttributes.swift').read_text()
        e = (ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        for token in ('areActivitiesEnabled','attemptedSession != sessionID','pushType: nil','staleDate: deadline','dismissalPolicy: .immediate'):
            self.assertIn(token,c)
        self.assertIn('if monitor.isRunning, !saveError',e)
        self.assertIn('liveActivity.begin(sessionID:',e)
        self.assertIn('if !testMode { liveActivity.endAll() }',e)
        self.assertIn('evidence.limitReached || self.operationMonitor?.isRunning == false',e)
        self.assertIn('sessionOpen && !context.isStale',w)
        for forbidden in ('CoreBluetooth','NetworkExtension','URLSession','Security','Keychain','scanForPeripherals','readValue','writeValue'):
            self.assertNotIn(forbidden,c+w+a)
        self.assertIn('let services: [CBUUID]? = mode.requiresStandardServiceFilter ? ["180A", "180F", "1812"]',e)
        self.assertIn('CBCentralManagerScanOptionAllowDuplicatesKey: mode.allowsDuplicateCallbacks',e)
        self.assertIn('permitsPublicObservationEnhancement(sessionID: sessionID)',e)

if __name__=='__main__': unittest.main()
