#!/bin/bash
# Build-only entry point; no simulator or external SwiftPM dependencies needed.
set -euo pipefail
if [ "${1:-}" = --help ] || [ "${1:-}" = -h ]; then
    echo 'Usage: bash Tools/build_iphoneos.sh [new-output-directory] (macOS, full Xcode 16+ / Swift 6 compiler, Python 3.9+)'; echo 'Outputs an UNSIGNED IPA. For installation use Xcode development signing and Run.'; exit 0
fi
if [ "$#" -gt 1 ]; then echo 'Expected zero or one output directory.' >&2; exit 2; fi
if [ "$(uname -s)" != Darwin ]; then echo 'Requires macOS with full Xcode. No iOS build performed.' >&2; exit 2; fi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
OUT=${1:-"$ROOT/build/iphoneos-$(date -u +%Y%m%dT%H%M%SZ)-$$"}
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
if [ -e "$OUT" ]; then echo "Choose a new output directory: $OUT" >&2; exit 2; fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd -P)
cd "$ROOT"
exec > >(tee "$OUT/build-session.log") 2>&1
stage=preflight
trap 'rc=$?; if [ "$rc" -ne 0 ]; then printf "Build failed at %s (exit %s). Read %s/build-session.log and any xcodebuild.log.\n" "$stage" "$rc" "$OUT" >&2; fi' EXIT
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else "Python 3.9 or newer is required.")'
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
/usr/bin/plutil -lint NineBotTrace.xcodeproj/project.pbxproj App/Info.plist
if [ -z "${DEVELOPER_DIR:-}" ]; then
    DEVELOPER_DIR=$(xcode-select -p)
    export DEVELOPER_DIR
fi
if [ ! -d "$DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]; then
    echo "Full Xcode is required (not just Command Line Tools). Open Xcode once, then select it with xcode-select or DEVELOPER_DIR." >&2; exit 2
fi
bash Tools/check_apple_toolchain.sh
NBT_DEVICE_SDK=$(xcrun --sdk iphoneos --show-sdk-version)
python3 - "$NBT_DEVICE_SDK" <<'PY'
import sys
sys.path.insert(0, 'Tools')
from select_ios_simulator import parse_version
version = parse_version(sys.argv[1])
if not version or version[0] < 18:
    raise SystemExit('An iPhoneOS SDK >= 18 is required.')
print('Selected iPhoneOS SDK:', sys.argv[1])
PY
IPA=$(python3 Tools/verify_app_product.py --archive-name)
stage=iphoneos
xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$OUT/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build 2>&1 | tee "$OUT/xcodebuild.log"
stage=product-check
APP="$OUT/DerivedData/Build/Products/Release-iphoneos/NineBotTrace.app"
test -f "$APP/NineBotTrace"
/usr/bin/lipo -archs "$APP/NineBotTrace" | grep -qw arm64
python3 Tools/verify_app_product.py "$APP"
stage=package
mkdir "$OUT/Payload"; cp -R "$APP" "$OUT/Payload/"
(cd "$OUT" && /usr/bin/zip -qry "$IPA" Payload && /usr/bin/unzip -t "$IPA" && /usr/bin/shasum -a 256 "$IPA" > ipa-sha256.txt)
python3 Tools/verify_app_product.py "$APP" --ipa "$OUT/$IPA"
printf 'Unsigned build and packaging passed. IPA: %s/%s\n' "$OUT" "$IPA"
