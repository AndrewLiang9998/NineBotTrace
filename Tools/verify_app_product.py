#!/usr/bin/env python3
"""Check built app metadata/resources against the authoritative source plist."""
import argparse
import pathlib
import plistlib
import re
import hashlib
import zipfile
from pathlib import PurePosixPath

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE_PLIST = ROOT / "App" / "Info.plist"
PROJECT = ROOT / "NineBotTrace.xcodeproj" / "project.pbxproj"


def source_identity(source_path=SOURCE_PLIST):
    source = plistlib.loads(pathlib.Path(source_path).read_bytes())
    version, build = source.get("CFBundleShortVersionString"), source.get("CFBundleVersion")
    if (not isinstance(version, str) or re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version) is None
            or not isinstance(build, str) or re.fullmatch(r"[1-9][0-9]*", build) is None):
        raise ValueError("Source Info.plist must contain concrete numeric version/build strings.")
    return version, build


def archive_name(source_path=SOURCE_PLIST):
    version, build = source_identity(source_path)
    return f"NineBotTrace-{version}-B{build}-unsigned.ipa"


def bundle_id_from_project(project=PROJECT):
    values = set(re.findall(r'\bNBT_BUNDLE_ID\s*=\s*"?([A-Za-z0-9.-]+)"?\s*;', pathlib.Path(project).read_text(encoding="utf-8")))
    if len(values) != 1:
        raise ValueError("Expected one consistent project bundle identifier.")
    return values.pop()


def nonempty(path):
    return path.is_file() and path.stat().st_size > 0


def check_product(app_path, source_path=SOURCE_PLIST, bundle_id=None, verify_resource_bytes=None):
    app = pathlib.Path(app_path)
    info = plistlib.loads((app / "Info.plist").read_bytes())
    version, build = source_identity(source_path)
    source = plistlib.loads(pathlib.Path(source_path).read_bytes())
    expected_bundle = bundle_id or bundle_id_from_project()
    if verify_resource_bytes is None:
        verify_resource_bytes = pathlib.Path(source_path).resolve() == SOURCE_PLIST.resolve()
    resources = ["DiagnosticTone0.wav", "DiagnosticTone1.wav", "ReturnKeyLab.html"]
    identical = (not verify_resource_bytes or all(nonempty(app / name) and hashlib.sha256((app / name).read_bytes()).digest() ==
        hashlib.sha256((ROOT / "App" / "Resources" / name).read_bytes()).digest() for name in resources))
    return {
        "executable": nonempty(app / "NineBotTrace") and info.get("CFBundleExecutable") == "NineBotTrace",
        "bundle_identifier": info.get("CFBundleIdentifier") == expected_bundle,
        "package_type": info.get("CFBundlePackageType") == "APPL",
        "minimum_ios": info.get("MinimumOSVersion") in ("17", "17.0", "17.0.0"),
        "iphone_family": info.get("UIDeviceFamily") == [1],
        "background_modes": info.get("UIBackgroundModes") == source.get("UIBackgroundModes", ["bluetooth-central"]),
        "bluetooth_usage": isinstance(info.get("NSBluetoothAlwaysUsageDescription"), str) and bool(info["NSBluetoothAlwaysUsageDescription"].strip()),
        "privacy_manifest": nonempty(app / "PrivacyInfo.xcprivacy"),
        "resource_bytes": identical,
        "iphoneos": info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"],
        "version": info.get("CFBundleShortVersionString") == version,
        "build": info.get("CFBundleVersion") == build,
        "source_attribution": all(info.get(key) == source.get(key) for key in
            ("NBTProjectMaintainer", "NBTSourceRepository", "NSHumanReadableCopyright")),
        "icon_name": info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon",
        "icon_asset": nonempty(app / "Assets.car") or any(nonempty(p) for p in app.glob("AppIcon*.png")),
        "single_app_slot": not any(app.rglob("*.appex")),
        "diagnostic_tones": all(nonempty(app / f"DiagnosticTone{i}.wav") for i in range(2)),
        "return_lab_html": nonempty(app / "ReturnKeyLab.html"),
    }


def check_ipa(ipa_path, app_path):
    app = pathlib.Path(app_path)
    prefix = "Payload/NineBotTrace.app/"
    expected = {prefix + p.relative_to(app).as_posix(): p for p in app.rglob("*") if p.is_file()}
    if not expected or any(p.is_symlink() for p in app.rglob("*")):
        raise ValueError("Invalid or symlinked app bundle for packaging.")
    with zipfile.ZipFile(ipa_path) as archive:
        entries = archive.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)) or len(names) != len(set(name.casefold() for name in names)):
            raise ValueError("Duplicate IPA entry.")
        for entry in entries:
            name = entry.filename
            parts = PurePosixPath(name).parts
            if (not parts or name.startswith('/') or '\\' in name or '..' in parts or
                    (name not in ("Payload/", prefix) and not name.startswith(prefix)) or
                    ((entry.external_attr >> 16) & 0o170000) == 0o120000):
                raise ValueError("Unexpected or unsafe IPA entry: " + name)
        actual = {entry.filename: entry for entry in entries if not entry.is_dir()}
        if actual.keys() != expected.keys():
            raise ValueError("IPA file list does not match the checked app bundle.")
        for name, path in expected.items():
            if actual[name].file_size != path.stat().st_size:
                raise ValueError("IPA file size mismatch: " + name)
            with archive.open(actual[name]) as zipped, path.open('rb') as original:
                while True:
                    a, b = zipped.read(65536), original.read(65536)
                    if a != b:
                        raise ValueError("IPA file bytes mismatch: " + name)
                    if not a:
                        break
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?")
    parser.add_argument("--archive-name", action="store_true")
    parser.add_argument("--bundle-id", help="Explicit alternate identifier used for personal development signing")
    parser.add_argument("--ipa", help="Also verify the packaged IPA matches the checked app")
    args = parser.parse_args()
    try:
        if args.archive_name:
            if args.app or args.bundle_id or args.ipa:
                parser.error("--archive-name does not take an app path or other checks")
            print(archive_name())
            return 0
        if not args.app:
            parser.error("built app path is required")
        checks = check_product(args.app, bundle_id=args.bundle_id)
        if args.ipa:
            checks["ipa_bundle_matches"] = check_ipa(args.ipa, args.app)
        for name, passed in checks.items():
            print(f"{name}: {passed}")
        if not all(checks.values()):
            raise ValueError("Built app failed one or more product checks.")
        return 0
    except (OSError, ValueError, plistlib.InvalidFileException, zipfile.BadZipFile, RuntimeError) as error:
        parser.exit(2, f"Product validation failed: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
