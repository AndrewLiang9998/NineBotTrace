#!/bin/bash
# Build-only entry point; no simulator or external SwiftPM dependencies needed.
set -euo pipefail
if [ "${1:-}" = --help ] || [ "${1:-}" = -h ]; then
    echo 'Usage: bash Tools/build_iphoneos.sh [new-output-directory] (macOS, full Xcode, Python 3)'; exit 0
fi
if [ "$#" -gt 1 ]; then echo 'Expected zero or one output directory.' >&2; exit 2; fi
if [ "$(uname -s)" != Darwin ]; then echo 'Requires macOS with full Xcode. No iOS build performed.' >&2; exit 2; fi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
OUT=${1:-"$ROOT/build/iphoneos-b65-$(date -u +%Y%m%dT%H%M%SZ)-$$"}
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
if [ -e "$OUT" ]; then echo "Choose a new output directory: $OUT" >&2; exit 2; fi
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd -P)
cd "$ROOT"
exec > >(tee "$OUT/build-session.log") 2>&1
stage=preflight
trap 'rc=$?; if [ "$rc" -ne 0 ]; then printf "Build failed at %s (exit %s). Read %s/build-session.log and any xcodebuild.log.\n" "$stage" "$rc" "$OUT" >&2; fi' EXIT
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
/usr/bin/plutil -lint NineBotTrace.xcodeproj/project.pbxproj App/Info.plist
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
stage=iphoneos
xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$OUT/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build 2>&1 | tee "$OUT/xcodebuild.log"
stage=product-check
APP="$OUT/DerivedData/Build/Products/Release-iphoneos/NineBotTrace.app"
test -f "$APP/NineBotTrace"
/usr/bin/lipo -archs "$APP/NineBotTrace" | grep -qw arm64
python3 - "$APP" <<'PY'
import pathlib,plistlib,sys
app=pathlib.Path(sys.argv[1]); info=plistlib.loads((app/'Info.plist').read_bytes()); source=plistlib.loads(pathlib.Path('App/Info.plist').read_bytes())
checks=[info.get('CFBundleSupportedPlatforms')==['iPhoneOS'],all(info.get(k)==source[k] for k in ('CFBundleShortVersionString','CFBundleVersion')),not any(app.rglob('*.appex')),all((app/f'DiagnosticTone{i}.wav').is_file() for i in (0,1)),(app/'Assets.car').is_file() or any(app.glob('AppIcon*.png'))]
if not all(checks):raise SystemExit('Built app product check failed: '+str(checks))
print('PASS: arm64 iPhoneOS, version, single slot and resources')
PY
stage=package
mkdir "$OUT/Payload"; cp -R "$APP" "$OUT/Payload/"
IPA=NineBotTrace-0.9.37-B65-unsigned.ipa
(cd "$OUT" && /usr/bin/zip -qry "$IPA" Payload && /usr/bin/unzip -t "$IPA" && /usr/bin/shasum -a 256 "$IPA" > ipa-sha256.txt)
printf 'Unsigned build and packaging passed. IPA: %s/%s\n' "$OUT" "$IPA"
