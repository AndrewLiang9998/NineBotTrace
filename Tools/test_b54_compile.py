import unittest,tempfile,shutil,plistlib,re
from pathlib import Path
from verify_xcode_project import verify
from desktop_diagnostics_companion import sanitize_extended_wizard_metadata
ROOT=Path(__file__).resolve().parents[1]
class CompileB54Tests(unittest.TestCase):
    def fixture(self,td):
        root=Path(td)
        for folder in ('App','Core','ArchiveReader','LiveActivity','UITests','NineBotTrace.xcodeproj'):
            shutil.copytree(ROOT/folder,root/folder)
        return root
    def test_actual_project(self):
        info=verify(ROOT)
        app_core=sum(1 for folder in ('App','Core') for _ in (ROOT/folder).rglob('*.swift'))
        self.assertEqual(info['NineBotTrace']['sources'],app_core+2) # C archive reader and shared activity attributes.
        self.assertEqual(info['NineBotTrace']['resources'],5)
    def test_original_duplicate_filename_is_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td)
            (root/'App/MediaInputProbe.swift').rename(root/'App/MediaDiagnostics.swift')
            p=root/'NineBotTrace.xcodeproj/project.pbxproj';p.write_text(p.read_text().replace('App/MediaInputProbe.swift','App/MediaDiagnostics.swift'))
            with self.assertRaisesRegex(ValueError,'duplicate source basename: mediadiagnostics.swift'):verify(root)
    def test_missing_source_and_resource_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);(root/'Core/GuidedKeys.swift').unlink()
            with self.assertRaisesRegex(ValueError,'missing or unsafe file Core/GuidedKeys.swift'):verify(root)
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);(root/'App/Resources/DiagnosticTone1.wav').unlink()
            with self.assertRaisesRegex(ValueError,'missing or unsafe file App/Resources/DiagnosticTone1.wav'):verify(root)
    def test_version_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);p=root/'App/Info.plist'
            info=plistlib.loads(p.read_bytes());info['CFBundleVersion']=str(int(info['CFBundleVersion'])+1)
            p.write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(ValueError,'version differs'):verify(root)
    def test_live_activity_version_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);p=root/'LiveActivity/Info.plist'
            info=plistlib.loads(p.read_bytes());info['CFBundleVersion']='1'
            p.write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(ValueError,'Live Activity plist version differs'):verify(root)
    def test_test_host_minimum_os_must_match_app(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);p=root/'NineBotTrace.xcodeproj/project.pbxproj'
            original=p.read_text()
            changed=re.sub(r'(?m)^([^\n]*PRODUCT_BUNDLE_IDENTIFIER = "\$\(NBT_BUNDLE_ID\)\.uitests";[^\n]*)$',
                           lambda m:m.group(1).replace('IPHONEOS_DEPLOYMENT_TARGET = 17.0','IPHONEOS_DEPLOYMENT_TARGET = 18.0'),original)
            self.assertNotEqual(changed,original);p.write_text(changed)
            with self.assertRaisesRegex(ValueError,'minimum OS'):verify(root)
    def test_return_web_page_must_exist_and_belong_to_app_resources(self):
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);(root/'App/Resources/ReturnKeyLab.html').unlink()
            with self.assertRaisesRegex(ValueError,'missing or unsafe file App/Resources/ReturnKeyLab.html'):verify(root)
        with tempfile.TemporaryDirectory() as td:
            root=self.fixture(td);p=root/'NineBotTrace.xcodeproj/project.pbxproj';text=p.read_text()
            ref=re.search(r'([A-F0-9]{24}) = \{ isa = PBXFileReference;[^\n]*path = "?App/Resources/ReturnKeyLab.html"?;',text).group(1)
            build=re.search(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+ref+r';',text).group(1)
            edited=re.sub(r'(isa = PBXResourcesBuildPhase;[^\n]*files = \()([^)]*)(\))',
                          lambda m:m.group(1)+','.join(v for v in m.group(2).split(',') if v.strip()!=build)+m.group(3),text)
            self.assertNotEqual(edited,text)
            p.write_text(edited)
            with self.assertRaisesRegex(ValueError,'missing resource membership.*ReturnKeyLab.html'):verify(root)
    def test_old_capture_provenance_is_not_relabelled(self):
        for v in ('0.9.24-B52','0.9.25-B53','0.9.26-B54','0.9.27-B55','0.9.28-B56','0.9.29-B57','0.9.30-B58','0.9.31-B59','0.9.32-B60','0.9.33-B61','0.9.34-B62','0.9.35-B63','0.9.36-B64','0.9.37-B65','0.9.38-B66'):
            result,errors=sanitize_extended_wizard_metadata({'captureBuild':v});self.assertEqual(errors,[]);self.assertEqual(result['wizardCaptureBuild'],v)
if __name__=='__main__':unittest.main()
