from pathlib import Path
import plistlib, re, unittest
ROOT = Path(__file__).resolve().parents[1]
class B31IntegrationTests(unittest.TestCase):
    def test_main_modal_route_is_single_and_gated(self):
        s=(ROOT/'App/UnifiedCaptureView.swift').read_text(encoding='utf-8')
        self.assertEqual(s.count('.sheet('),1)
        self.assertNotIn('.fileImporter(',s); self.assertNotIn('.fileExporter(',s)
        for snippet in ('onDismiss: sheetDismissed','presentation.advance(ticket, from: .presented, to: .settling)','250_000_000','presentation.matches(ticket, .settling)','pending.sessionID == engine.draft.id','documentPickerWasCancelled','guard !completed else','presentedSheetID == sheetID'):
            self.assertIn(snippet,s)
    def test_personal_signing_default_has_no_extra_entitlements(self):
        p=plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes())
        self.assertEqual(p,{})
        s=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        self.assertEqual(s.count('CODE_SIGN_ENTITLEMENTS = App/NineBotTrace.entitlements;'),2)
        self.assertNotIn('com.apple.developer.networking.wifi-info',s)
    def test_split_sources_have_unique_target_membership(self):
        project=(ROOT/'NineBotTrace.xcodeproj/project.pbxproj').read_text()
        phases=re.findall(r'isa = PBXSourcesBuildPhase;[^\n]*?files = \(([^)]*)\)', project)
        self.assertEqual(len(phases),3)
        for file in ['NineBotTraceApp.swift','UnifiedCaptureEngine.swift','UnifiedCaptureView.swift','AdvancedDiagnostics.swift']:
            self.assertTrue((ROOT/'App'/file).is_file())
            ref=re.findall(r'(\w+) = \{ isa = PBXFileReference;[^\n]*?path = "App/'+re.escape(file)+r'";',project)
            self.assertEqual(len(ref),1,file)
            build=re.findall(r'(\w+) = \{ isa = PBXBuildFile; fileRef = '+ref[0]+r';',project)
            self.assertEqual(len(build),1,file)
            self.assertEqual(sum(p.split(',').count(build[0]) for p in phases),1,file)
if __name__=='__main__': unittest.main()
