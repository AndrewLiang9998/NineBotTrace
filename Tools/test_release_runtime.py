"""Portable release-selection/resource checks using synthetic metadata only."""
import json
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest

from select_ios_simulator import parse_version, select, select_template, validate_sdk_pair
from verify_app_product import archive_name, check_product, check_ipa, bundle_id_from_project
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]


def device(number, **changes):
    value = {"name": "iPhone 16", "isAvailable": True,
             "udid": f"00000000-0000-0000-0000-{number:012d}",
             "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16"}
    value.update(changes)
    return value


def inventory(**versions):
    return {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace("_", "-"): values
                        for version, values in versions.items()}}


class RuntimeSelectionTests(unittest.TestCase):
    def test_sdk_major_and_minor_must_match_without_old_fallback(self):
        data = inventory(**{"17_5": [device(1)], "26_2": [device(2)], "27_2": [device(3)], "27_10": [device(4)]})
        self.assertEqual(select(data, "26.2"), device(2)["udid"])
        self.assertEqual(select(data, "27.10"), device(4)["udid"])
        self.assertIsNone(select(data, "27.1"))
        self.assertIsNone(select(data, "28.2"))
        self.assertIsNone(select(data, "16.5"))

    def test_runtime_patch_can_differ_and_new_sdk_is_supported(self):
        data = inventory(**{"28_1_1": [device(1)], "28_1_2": [device(2)]})
        self.assertEqual(select(data, "28.1.0"), device(2)["udid"])
        self.assertEqual(select_template(data, "28.1")["runtime"], "com.apple.CoreSimulator.SimRuntime.iOS-28-1-2")

    def test_renamed_iphone_uses_type_and_ipad_cannot_impersonate(self):
        data = inventory(**{"26_4": [device(1, name="My UI tests"), device(2, deviceTypeIdentifier="com.apple.CoreSimulator.SimDeviceType.iPad-Pro")]})
        self.assertEqual(select(data, "26.4"), device(1)["udid"])
        self.assertEqual(select_template(data, "26.4")["deviceType"], device(1)["deviceTypeIdentifier"])

    def test_template_requires_a_valid_type_but_legacy_selection_can_use_name(self):
        legacy = device(1)
        legacy.pop("deviceTypeIdentifier")
        self.assertEqual(select(inventory(**{"17": [legacy]}), "17.0"), legacy["udid"])
        self.assertIsNone(select_template(inventory(**{"17": [legacy]}), "17.0"))
        self.assertIsNotNone(select_template(inventory(**{"17": [legacy, device(2)]}), "17.0"))

    def test_unavailable_malformed_and_non_ios_inputs_are_rejected(self):
        values = [None, {}, [], {"devices": []}, {"devices": {"not-ios": [device(1)]}},
                  inventory(**{"26_4": [None, device(1, isAvailable=False), device(2, udid="bad")]}),
                  inventory(**{"26_4_extra": [device(1)]})]
        for value in values:
            with self.subTest(value=value):
                self.assertIsNone(select(value, "26.4"))
        for sdk in (None, True, "", "26.4-beta", "26.4\n", "26.4.1.2", "-26.4"):
            self.assertIsNone(select(inventory(**{"26_4": [device(1)]}), sdk))

    def test_sdk_validation_is_numeric_and_version_agnostic(self):
        self.assertEqual(parse_version("27.10.1"), (27, 10, 1))
        self.assertEqual(validate_sdk_pair("17.0", "17.0.1")[0], (17, 0, 0))
        self.assertEqual(validate_sdk_pair("28.2", "28.2")[0], (28, 2, 0))
        for pair in (("16.9", "16.9"), ("27.2", "26.2"), ("27.2", "27.3"), ("bad", "27.2")):
            with self.subTest(pair=pair), self.assertRaises(ValueError):
                validate_sdk_pair(*pair)

    def test_cli_template_and_invalid_json_exit(self):
        script = str(ROOT / "Tools" / "select_ios_simulator.py")
        result = subprocess.run([sys.executable, script, "--template", "26.4"],
                                input=json.dumps(inventory(**{"26_4": [device(1)]})),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["sdkVersion"], "26.4")
        bad = subprocess.run([sys.executable, script, "26.4"], input="{broken",
                             capture_output=True, text=True)
        self.assertEqual(bad.returncode, 2)
        self.assertNotIn("Traceback", bad.stderr)


class ProductValidationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.app = self.root / "Example.app"
        self.app.mkdir()
        self.source = self.root / "Info.plist"
        self.source.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "101"}))
        self.info = {"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "101",
                     "CFBundleSupportedPlatforms": ["iPhoneOS"], "CFBundleIdentifier": bundle_id_from_project(),
                     "CFBundleExecutable": "NineBotTrace", "CFBundlePackageType": "APPL",
                     "MinimumOSVersion": "17.0", "UIDeviceFamily": [1],
                     "UIBackgroundModes": ["bluetooth-central"], "NSBluetoothAlwaysUsageDescription": "test",
                     "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}}}
        for filename in ("NineBotTrace", "Assets.car", "DiagnosticTone0.wav", "DiagnosticTone1.wav", "ReturnKeyLab.html", "PrivacyInfo.xcprivacy"):
            (self.app / filename).write_bytes(b"fixture")
        self.write_info()

    def write_info(self):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))

    def test_valid_product_and_archive_follow_source_version(self):
        self.assertTrue(all(check_product(self.app, self.source).values()))
        self.assertEqual(archive_name(self.source), "NineBotTrace-1.2.3-B101-unsigned.ipa")

    def test_stale_build_and_simulator_binary_metadata_fail(self):
        self.info["CFBundleVersion"] = "63"
        self.info["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
        self.write_info()
        result = check_product(self.app, self.source)
        self.assertFalse(result["build"])
        self.assertFalse(result["iphoneos"])

    def test_web_lab_must_be_bundled_and_nonempty(self):
        (self.app / "ReturnKeyLab.html").unlink()
        self.assertFalse(check_product(self.app, self.source)["return_lab_html"])
        (self.app / "ReturnKeyLab.html").touch()
        self.assertFalse(check_product(self.app, self.source)["return_lab_html"])

    def test_single_slot_and_audio_resources_still_required(self):
        (self.app / "PlugIns" / "Old.appex").mkdir(parents=True)
        (self.app / "DiagnosticTone1.wav").unlink()
        result = check_product(self.app, self.source)
        self.assertFalse(result["single_app_slot"])
        self.assertFalse(result["diagnostic_tones"])

    def test_missing_or_misnamed_icon_fails_product_validation(self):
        (self.app / "Assets.car").unlink()
        self.info["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] = "WrongIcon"
        self.write_info()
        result = check_product(self.app, self.source)
        self.assertFalse(result["icon_asset"])
        self.assertFalse(result["icon_name"])

    def test_install_metadata_and_nonempty_resources(self):
        for field, invalid, check in (("CFBundleIdentifier", "wrong.bundle", "bundle_identifier"),
            ("CFBundleExecutable", "Wrong", "executable"), ("CFBundlePackageType", "XPC!", "package_type"),
            ("MinimumOSVersion", "99.0", "minimum_ios"), ("UIDeviceFamily", [2], "iphone_family"),
            ("NSBluetoothAlwaysUsageDescription", "", "bluetooth_usage"),
            ("UIBackgroundModes", [], "background_modes")):
            original = self.info[field]; self.info[field] = invalid; self.write_info()
            self.assertFalse(check_product(self.app, self.source)[check], field)
            self.info[field] = original; self.write_info()
        for filename, check in (("NineBotTrace", "executable"), ("PrivacyInfo.xcprivacy", "privacy_manifest"),
                                ("DiagnosticTone0.wav", "diagnostic_tones")):
            path = self.app / filename; data = path.read_bytes(); path.write_bytes(b"")
            self.assertFalse(check_product(self.app, self.source)[check]); path.write_bytes(data)

    def test_actual_production_resources_must_match(self):
        source = ROOT / 'App' / 'Info.plist'
        identity = plistlib.loads(source.read_bytes())
        self.info['CFBundleShortVersionString'] = identity['CFBundleShortVersionString']
        self.info['CFBundleVersion'] = identity['CFBundleVersion']
        for key in ('NBTProjectMaintainer', 'NBTSourceRepository', 'NSHumanReadableCopyright'):
            self.info[key] = identity[key]
        self.write_info()
        for name in ('DiagnosticTone0.wav', 'DiagnosticTone1.wav', 'ReturnKeyLab.html'):
            (self.app / name).write_bytes((ROOT / 'App' / 'Resources' / name).read_bytes())
        self.assertTrue(all(check_product(self.app, source).values()))
        original = self.info.pop('NBTSourceRepository')
        self.write_info()
        self.assertFalse(check_product(self.app, source)['source_attribution'])
        self.info['NBTSourceRepository'] = original
        self.write_info()
        html = self.app / 'ReturnKeyLab.html'
        data = html.read_bytes(); html.write_bytes(b'X' + data[1:])
        self.assertFalse(check_product(self.app, source)['resource_bytes'])

    def test_exact_ipa_contents_and_mismatches(self):
        def package(modifier=None):
            path = self.root / 'test.ipa'
            with zipfile.ZipFile(path, 'w') as z:
                for file in self.app.iterdir():
                    name = 'Payload/NineBotTrace.app/' + file.name
                    if modifier and file.name == 'NineBotTrace':
                        z.writestr(name, modifier)
                    else: z.write(file, name)
            return path
        self.assertTrue(check_ipa(package(), self.app))
        with self.assertRaises(ValueError): check_ipa(package(b'bad!'), self.app)
        path = package()
        with zipfile.ZipFile(path, 'a') as z: z.writestr('Payload/Other.app/Info.plist', b'other')
        with self.assertRaises(ValueError): check_ipa(path, self.app)
        path = package()
        with zipfile.ZipFile(path, 'a') as z: z.writestr('Payload/NineBotTrace.app/../bad', b'other')
        with self.assertRaises(ValueError): check_ipa(path, self.app)

    def test_archive_name_rejects_nonconcrete_or_unsafe_metadata(self):
        for version, build in (("$(MARKETING_VERSION)", "67"), ("0.9.39", "../../bad"), ("0.9.39", 67)):
            self.source.write_bytes(plistlib.dumps({"CFBundleShortVersionString": version, "CFBundleVersion": build}))
            with self.assertRaises(ValueError):
                archive_name(self.source)


if __name__ == "__main__":
    unittest.main()
