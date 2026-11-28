#!/bin/bash
# Local Apple release gate. Requires a full Xcode with both iOS 27 SDKs.
# Bash 3.2 compatible. Creates its own simulator; never erases existing devices.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: bash Tools/verify_macos_release.sh [new-output-directory]

Run from any directory. DEVELOPER_DIR may select a full Xcode installation.
Requires macOS, Python 3.12+, iPhoneOS/iOS Simulator 27 SDKs, and an available
iPhone simulator whose iOS 27 runtime minor version matches the simulator SDK.
No Apple account, provisioning profile, or signing certificate is required.
USAGE
}
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then usage; exit 0; fi
if [ "$#" -gt 1 ]; then usage >&2; exit 2; fi
if [ "$(uname -s)" != Darwin ]; then
    printf '%s\n' 'Apple verification requires macOS with full Xcode; no Apple build was run.' >&2
    exit 2
fi

NBT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
NBT_STAMP=$(date -u +%Y%m%dT%H%M%SZ)
NBT_OUTPUT=${1:-"$NBT_ROOT/build/macos-b65-$NBT_STAMP-$$"}
case "$NBT_OUTPUT" in /*) ;; *) NBT_OUTPUT="$PWD/$NBT_OUTPUT" ;; esac
if [ -e "$NBT_OUTPUT" ]; then
    printf 'Output already exists; choose a new directory: %s\n' "$NBT_OUTPUT" >&2
    exit 2
fi
mkdir -p "$(dirname "$NBT_OUTPUT")"
mkdir "$NBT_OUTPUT"
NBT_OUTPUT=$(cd "$NBT_OUTPUT" && pwd -P)
NBT_STAGE=preflight
NBT_COMPLETED=0
NBT_TEMP_SIM=''

finish() {
    local nbt_rc=$?
    trap - EXIT INT TERM
    set +e
    if [ -n "$NBT_TEMP_SIM" ]; then
        xcrun simctl shutdown "$NBT_TEMP_SIM" >>"$NBT_OUTPUT/simulator-cleanup.log" 2>&1
        if ! xcrun simctl delete "$NBT_TEMP_SIM" >>"$NBT_OUTPUT/simulator-cleanup.log" 2>&1; then
            printf 'Could not remove temporary simulator %s; see simulator-cleanup.log.\n' "$NBT_TEMP_SIM" >&2
            [ "$nbt_rc" -ne 0 ] || nbt_rc=1
        fi
    fi
    local nbt_passed=false
    if [ "$nbt_rc" -eq 0 ] && [ "$NBT_COMPLETED" -eq 1 ]; then nbt_passed=true; fi
    if [ "$nbt_passed" = false ] && [ "$nbt_rc" -eq 0 ]; then nbt_rc=1; fi
    if ! printf '{\n  "passed": %s,\n  "exitCode": %s,\n  "lastStage": "%s",\n  "scope": "Apple SDK builds, synthetic core roundtrip, simulator UI tests; not physical-device capture"\n}\n' \
        "$nbt_passed" "$nbt_rc" "$NBT_STAGE" >"$NBT_OUTPUT/verification.json"; then
        nbt_rc=1
    fi
    if [ "$nbt_rc" -eq 0 ]; then
        printf '\nAll Apple release gates passed. Evidence: %s\n' "$NBT_OUTPUT"
        printf '%s\n' 'The IPA is unsigned. Real Bluetooth delivery still requires the physical-device checks.'
    else
        printf '\nVerification did not pass (stage: %s, exit: %s). Evidence: %s\n' "$NBT_STAGE" "$nbt_rc" "$NBT_OUTPUT" >&2
    fi
    exit "$nbt_rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

run_logged() {
    NBT_STAGE=$1
    shift
    printf '\n[%s]\n' "$NBT_STAGE"
    "$@" 2>&1 | tee "$NBT_OUTPUT/$NBT_STAGE.log"
}

cd "$NBT_ROOT"
preflight() {
    command -v python3
    python3 -c 'import sys; print(sys.version); sys.exit(0 if sys.version_info >= (3, 12) else "Python 3.12 or newer is required.")'
    if [ -z "${DEVELOPER_DIR:-}" ]; then
        DEVELOPER_DIR=$(xcode-select -p)
        export DEVELOPER_DIR
    fi
    test -d "$DEVELOPER_DIR/Platforms/iPhoneOS.platform"
    xcodebuild -version
    xcodebuild -showsdks
    xcrun --sdk iphoneos --show-sdk-version | grep -E '^27\.[0-9]+(\.[0-9]+)?$'
    xcrun --sdk iphonesimulator --show-sdk-version | grep -E '^27\.[0-9]+(\.[0-9]+)?$'
    test -f Tools/verify_b49_roundtrip.py
    test -f NineBotTrace.xcodeproj/xcshareddata/xcschemes/NineBotTrace.xcscheme
}
run_logged 01-preflight preflight
NBT_SIM_SDK=$(xcrun --sdk iphonesimulator --show-sdk-version)

# Read only the type/runtime of an existing compatible device as a template.
# The selected device itself is never booted, reset, or used by the test run.
NBT_STAGE=02-simulator-selection
xcrun simctl list devices available -j | python3 -c '
import json, re, sys
sys.path.insert(0, "Tools")
from select_ios27_simulator import select
data = json.load(sys.stdin)
selected = select(data, sys.argv[1])
if selected is None:
    raise SystemExit("Install a matching iOS 27 runtime and create one iPhone simulator in Xcode first.")
for runtime, devices in data["devices"].items():
    for device in devices:
        if device.get("udid") == selected:
            kind = device.get("deviceTypeIdentifier", "")
            if not re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\.iPhone[-A-Za-z0-9]+", kind):
                raise SystemExit("simctl did not supply a usable iPhone deviceTypeIdentifier.")
            print(json.dumps({"sdkVersion": sys.argv[1], "deviceType": kind, "runtime": runtime}, indent=2))
            raise SystemExit(0)
raise SystemExit("Selected simulator disappeared from the device list.")
' "$NBT_SIM_SDK" >"$NBT_OUTPUT/simulator-selection.json" 2>"$NBT_OUTPUT/02-simulator-selection.log"

run_logged 03-project-membership python3 Tools/verify_xcode_project.py
run_logged 03-python-scope python3 Tools/verify_scope.py
run_logged 03b-python-compile python3 -m py_compile Tools/*.py
run_logged 04-python-tests python3 -m unittest discover -s Tools -p 'test_*.py'
run_logged 05-swift-core env NBT_FIXTURE_DIRECTORY="$NBT_OUTPUT/swift-report-fixture" \
    xcrun swift test --scratch-path "$NBT_OUTPUT/SwiftBuild"
run_logged 06-swift-python-roundtrip python3 Tools/verify_b49_roundtrip.py "$NBT_OUTPUT/swift-report-fixture"

run_logged 07-iphoneos-build xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$NBT_OUTPUT/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build
NBT_APP="$NBT_OUTPUT/DerivedData/Build/Products/Release-iphoneos/NineBotTrace.app"
check_product() {
    test -f "$NBT_APP/NineBotTrace"
    /usr/bin/lipo -archs "$NBT_APP/NineBotTrace" | grep -qw arm64
    python3 - "$NBT_APP" <<'PY'
import pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
with (app / "Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
checks = {
    "iphoneos": info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"],
    "version": info.get("CFBundleShortVersionString") == "0.9.37",
    "build": info.get("CFBundleVersion") == "63",
    "icon_name": info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon",
    "icon_asset": (app / "Assets.car").is_file() or any(app.glob("AppIcon*.png")),
    "single_app_slot": not any(app.rglob("*.appex")),
    "diagnostic_tones": all((app / f"DiagnosticTone{i}.wav").is_file() for i in range(2)),
}
for name, passed in checks.items():
    print(f"{name}: {passed}")
if not all(checks.values()):
    raise SystemExit("Built app failed one or more product checks.")
PY
}
run_logged 08-product-checks check_product
run_logged 09-simulator-build xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$NBT_OUTPUT/SimDerived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build

NBT_STAGE=10-create-temporary-simulator
NBT_SIM_TYPE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deviceType"])' "$NBT_OUTPUT/simulator-selection.json")
NBT_SIM_RUNTIME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$NBT_OUTPUT/simulator-selection.json")
NBT_TEMP_SIM=$(xcrun simctl create "NineBotTrace-B65-$NBT_STAMP-$$" "$NBT_SIM_TYPE" "$NBT_SIM_RUNTIME" 2>"$NBT_OUTPUT/10-create-temporary-simulator.log")
printf '%s\n' "$NBT_TEMP_SIM" >>"$NBT_OUTPUT/10-create-temporary-simulator.log"
run_logged 11-simulator-boot xcrun simctl bootstatus "$NBT_TEMP_SIM" -b
run_logged 12-guided-ui-tests xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Debug -destination "platform=iOS Simulator,id=$NBT_TEMP_SIM" \
    -derivedDataPath "$NBT_OUTPUT/SimDerived" -resultBundlePath "$NBT_OUTPUT/GuidedTests.xcresult" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test

package_unsigned() {
    mkdir "$NBT_OUTPUT/Payload"
    cp -R "$NBT_APP" "$NBT_OUTPUT/Payload/"
    (cd "$NBT_OUTPUT" && /usr/bin/zip -qry NineBotTrace-0.9.37-B65-unsigned.ipa Payload)
    /usr/bin/unzip -t "$NBT_OUTPUT/NineBotTrace-0.9.37-B65-unsigned.ipa"
    (cd "$NBT_OUTPUT" && /usr/bin/shasum -a 256 NineBotTrace-0.9.37-B65-unsigned.ipa) >"$NBT_OUTPUT/ipa-sha256.txt"
}
run_logged 13-unsigned-package package_unsigned
NBT_STAGE=completed
NBT_COMPLETED=1
