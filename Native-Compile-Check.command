#!/bin/bash
# Compile only; no signing, IPA, simulator boot, external Python dependencies,
# source hash gate or project regeneration. Full logs for each attempted build.
set -uo pipefail
if [ "$(uname -s)" != Darwin ]; then
    echo 'Requires macOS and full Xcode. No Apple build was run.' >&2
    exit 2
fi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
cd "$ROOT" || exit 2
case "${1:-}" in
    ''|--all) configs=(Debug Release); sdks=(iphonesimulator iphoneos) ;;
    --simulator) configs=(Debug); sdks=(iphonesimulator) ;;
    --device) configs=(Debug); sdks=(iphoneos) ;;
    *) echo 'Usage: bash Native-Compile-Check.command [--all|--simulator|--device]' >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then exit 2; fi
if ! command -v xcodebuild >/dev/null || ! xcodebuild -version; then
    echo 'Full Xcode is required; no Apple build passed.' >&2; exit 2
fi
if [ ! -f NineBotTrace.xcodeproj/project.pbxproj ]; then echo 'Place this script in the NineBotTrace project root.' >&2; exit 2; fi
OUT="$ROOT/build/native-compile-$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$OUT" || exit 2
failed=0; count=0
for sdk in "${sdks[@]}"; do
    if [ "$sdk" = iphonesimulator ]; then dest='generic/platform=iOS Simulator'; arch=$(uname -m); else dest='generic/platform=iOS'; arch=arm64; fi
    for cfg in "${configs[@]}"; do
        name="$sdk-$cfg"; count=$((count+1))
        echo "=== $name ==="
        if xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace -configuration "$cfg" \
            -sdk "$sdk" -destination "$dest" -derivedDataPath "$OUT/$name" \
            CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS="$arch" ONLY_ACTIVE_ARCH=NO build \
            >"$OUT/$name.log" 2>&1; then
            echo "PASS $name" | tee -a "$OUT/summary.txt"
        else
            failed=$((failed+1))
            echo "FAIL $name" | tee -a "$OUT/summary.txt"
            grep -E 'error:|fatal error:|\*\* BUILD FAILED \*\*' "$OUT/$name.log" | head -80 || true
            echo "Full log: $OUT/$name.log"
        fi
    done
done
echo "Attempted $count builds; $failed failed. Logs: $OUT" | tee -a "$OUT/summary.txt"
if [ "$failed" -ne 0 ]; then exit 1; fi
exit 0
