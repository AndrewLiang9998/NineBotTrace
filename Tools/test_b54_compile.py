import unittest,tempfile,shutil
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
        info=verify(ROOT);self.assertEqual(info['NineBotTrace']['sources'],23);self.assertEqual(info['NineBotTrace']['resources'],4)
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
            root=self.fixture(td);p=root/'App/Info.plist';p.write_text(p.read_text().replace('<string>65</string>','<string>64</string>'))
            with self.assertRaisesRegex(ValueError,'version differs'):verify(root)
    def test_old_capture_provenance_is_not_relabelled(self):
        for v in ('0.9.24-B52','0.9.25-B53','0.9.26-B54','0.9.27-B55','0.9.28-B56','0.9.29-B57','0.9.30-B58','0.9.31-B59','0.9.32-B60','0.9.33-B61','0.9.34-B62','0.9.35-B63','0.9.36-B64','0.9.37-B65'):
            result,errors=sanitize_extended_wizard_metadata({'captureBuild':v});self.assertEqual(errors,[]);self.assertEqual(result['wizardCaptureBuild'],v)
if __name__=='__main__':unittest.main()
