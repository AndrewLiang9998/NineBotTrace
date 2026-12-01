#!/bin/bash
# Local/CI Apple release gate. Uses the selected full Xcode and iOS SDKs >= 18 / Swift 6 compiler.
# Bash 3.2 compatible. Creates its own simulator; never erases existing devices.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: bash Tools/verify_macos_release.sh [new-output-directory]

Run from any directory. DEVELOPER_DIR may select a full Xcode installation.
Requires macOS, Python 3.12+, Node.js 18+, iPhoneOS/iOS Simulator SDKs >= 18 (Xcode 16+, Swift 6+ compiler), and an available
iPhone simulator whose runtime major/minor version matches the simulator SDK.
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
NBT_OUTPUT=${1:-"$NBT_ROOT/build/macos-$NBT_STAMP-$$"}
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
    command -v node
    node -e 'console.log(process.version); if (Number(process.versions.node.split(".")[0]) < 18) { console.error("Node.js 18 or newer is required."); process.exit(2); }'
    if [ -z "${DEVELOPER_DIR:-}" ]; then
        DEVELOPER_DIR=$(xcode-select -p)
        export DEVELOPER_DIR
    fi
    if [ ! -d "$DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]; then
        echo "Select full Xcode, not Command Line Tools (xcode-select or DEVELOPER_DIR)." >&2; return 2
    fi
    bash Tools/check_apple_toolchain.sh
    xcodebuild -showsdks
    python3 Tools/select_ios_simulator.py --validate-sdk \
        "$(xcrun --sdk iphoneos --show-sdk-version)" "$(xcrun --sdk iphonesimulator --show-sdk-version)"
    test -f Tools/verify_b49_roundtrip.py
    test -f NineBotTrace.xcodeproj/xcshareddata/xcschemes/NineBotTrace.xcscheme
}
run_logged 01-preflight preflight
NBT_SIM_SDK=$(xcrun --sdk iphonesimulator --show-sdk-version)
NBT_IPA_NAME=$(python3 Tools/verify_app_product.py --archive-name)

# Read only the type/runtime of an existing compatible device as a template.
# The selected device itself is never booted, reset, or used by the test run.
NBT_STAGE=02-simulator-selection
xcrun simctl list devices available -j | python3 Tools/select_ios_simulator.py \
    --template "$NBT_SIM_SDK" >"$NBT_OUTPUT/simulator-selection.json" 2>"$NBT_OUTPUT/02-simulator-selection.log"

run_logged 03-project-membership python3 Tools/verify_xcode_project.py
run_logged 03-python-scope python3 Tools/verify_scope.py
run_logged 03b-python-compile python3 -m py_compile Tools/*.py
run_logged 04-python-tests python3 -m unittest discover -s Tools -p 'test_*.py'
run_logged 04b-web-script node Tools/test_return_web.js
run_logged 05-swift-core env NBT_FIXTURE_DIRECTORY="$NBT_OUTPUT/swift-report-fixture" \
    xcrun swift test --scratch-path "$NBT_OUTPUT/SwiftBuild"
run_logged 06-swift-python-roundtrip python3 Tools/verify_b49_roundtrip.py "$NBT_OUTPUT/swift-report-fixture"

run_logged 07-iphoneos-build xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$NBT_OUTPUT/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build
run_logged 07b-iphoneos-debug-build xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$NBT_OUTPUT/DeviceDebugDerived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build
NBT_APP="$NBT_OUTPUT/DerivedData/Build/Products/Release-iphoneos/NineBotTrace.app"
check_product() {
    test -f "$NBT_APP/NineBotTrace"
    /usr/bin/lipo -archs "$NBT_APP/NineBotTrace" | grep -qw arm64
    python3 Tools/verify_app_product.py "$NBT_APP"
}
run_logged 08-product-checks check_product
run_logged 09-simulator-build xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$NBT_OUTPUT/SimDerived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build

NBT_STAGE=10-create-temporary-simulator
NBT_SIM_TYPE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deviceType"])' "$NBT_OUTPUT/simulator-selection.json")
NBT_SIM_RUNTIME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$NBT_OUTPUT/simulator-selection.json")
NBT_TEMP_SIM=$(xcrun simctl create "NineBotTrace-$NBT_STAMP-$$" "$NBT_SIM_TYPE" "$NBT_SIM_RUNTIME" 2>"$NBT_OUTPUT/10-create-temporary-simulator.log")
printf '%s\n' "$NBT_TEMP_SIM" >>"$NBT_OUTPUT/10-create-temporary-simulator.log"
run_logged 11-simulator-boot xcrun simctl bootstatus "$NBT_TEMP_SIM" -b
run_logged 12-guided-ui-tests xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace \
    -configuration Debug -destination "platform=iOS Simulator,id=$NBT_TEMP_SIM" \
    -derivedDataPath "$NBT_OUTPUT/SimDerived" -resultBundlePath "$NBT_OUTPUT/GuidedTests.xcresult" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test

package_unsigned() {
    mkdir "$NBT_OUTPUT/Payload"
    cp -R "$NBT_APP" "$NBT_OUTPUT/Payload/"
    (cd "$NBT_OUTPUT" && /usr/bin/zip -qry "$NBT_IPA_NAME" Payload)
    /usr/bin/unzip -t "$NBT_OUTPUT/$NBT_IPA_NAME"
    python3 Tools/verify_app_product.py "$NBT_APP" --ipa "$NBT_OUTPUT/$NBT_IPA_NAME"
    (cd "$NBT_OUTPUT" && /usr/bin/shasum -a 256 "$NBT_IPA_NAME") >"$NBT_OUTPUT/ipa-sha256.txt"
}
run_logged 13-unsigned-package package_unsigned
NBT_STAGE=completed
NBT_COMPLETED=1
