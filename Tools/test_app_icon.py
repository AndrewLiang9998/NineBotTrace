import json, re, struct, unittest, plistlib
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
class AppIconTests(unittest.TestCase):
    def test_icon_resource_and_target_membership(self):
        base=ROOT/"App/Assets.xcassets/AppIcon.appiconset"
        metadata=json.loads((base/"Contents.json").read_text(encoding="utf-8"))
        entry=metadata["images"][0]
        self.assertEqual((entry["idiom"],entry["platform"],entry["size"]),("universal","ios","1024x1024"))
        data=(base/entry["filename"]).read_bytes()
        self.assertEqual(data[:8],b"\x89PNG\r\n\x1a\n")
        self.assertEqual(data[12:16],b"IHDR")
        self.assertEqual(struct.unpack(">II",data[16:24]),(1024,1024))
        self.assertEqual((data[24],data[25]),(8,2))
        project=(ROOT/"NineBotTrace.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        ref=re.search(r'([0-9A-F]{24}) = \{ isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = "App/Assets.xcassets";',project)
        self.assertIsNotNone(ref)
        build=re.search(r"([0-9A-F]{24}) = \{ isa = PBXBuildFile; fileRef = "+ref.group(1)+r";",project)
        self.assertIsNotNone(build)
        self.assertRegex(project, r"isa = PBXResourcesBuildPhase;[^\n]*files = \([^)]*"+build.group(1)+r"(?:,|\))")
        self.assertEqual(project.count("ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;"),2)
        self.assertIn('"icon_name"', (ROOT/"Tools/verify_app_product.py").read_text())
        for gate in ("Tools/verify_macos_release.sh", "Tools/build_iphoneos.sh"):
            self.assertIn("Tools/verify_app_product.py", (ROOT/gate).read_text())
