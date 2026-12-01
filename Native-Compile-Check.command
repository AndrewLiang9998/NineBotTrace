#!/bin/bash
# Independent unsigned native compiler check; no simulator boot or third-party tests.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
cd "$ROOT" || exit 2
case "${1:-}" in
    ''|--all) configs=(Debug Release); sdks=(iphonesimulator iphoneos) ;;
    --simulator) configs=(Debug Release); sdks=(iphonesimulator) ;;
    --device) configs=(Debug Release); sdks=(iphoneos) ;;
    --release) configs=(Release); sdks=(iphoneos) ;;
    *) echo 'Usage: bash Native-Compile-Check.command [--all|--simulator|--device|--release]' >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then exit 2; fi
OUT="$ROOT/build/native-compile-$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$OUT" || exit 2
printf 'NineBotTrace B97-R2 | requested: %s\n' "${1:---all}" >"$OUT/summary.txt"
: >"$OUT/first-errors.log"
# Zip just plain-text build diagnostics, not data/credentials or DerivedData.
finish() {
    if command -v zip >/dev/null; then
        (cd "$OUT" && zip -q CompileDiagnostics.zip ./*.log ./summary.txt) || echo 'Could not zip logs; plain text logs retained.' >&2
    fi
    printf 'Diagnostics directory: %s\n' "$OUT"
    if [ -f "$OUT/CompileDiagnostics.zip" ]; then printf 'Diagnostics ZIP: %s/CompileDiagnostics.zip\n' "$OUT"; fi
}
if ! bash Tools/check_apple_toolchain.sh >"$OUT/toolchain.log" 2>&1; then
    cat "$OUT/toolchain.log"
    echo 'FAIL preflight; no native build was attempted.' | tee -a "$OUT/summary.txt"
    cp "$OUT/toolchain.log" "$OUT/first-errors.log"
    finish; exit 2
fi
{ xcodebuild -showsdks; sw_vers; uname -m; } >>"$OUT/toolchain.log" 2>&1
if [ ! -f NineBotTrace.xcodeproj/project.pbxproj ]; then
    echo 'FAIL project: NineBotTrace.xcodeproj/project.pbxproj missing.' | tee -a "$OUT/summary.txt" "$OUT/first-errors.log"
    finish; exit 2
fi
failed=0; count=0
for sdk in "${sdks[@]}"; do
    if [ "$sdk" = iphonesimulator ]; then dest='generic/platform=iOS Simulator'; arch=$(uname -m); else dest='generic/platform=iOS'; arch=arm64; fi
    for cfg in "${configs[@]}"; do
        name="$sdk-$cfg"; count=$((count+1))
        echo "=== $name ==="
        # Unique derived data/result bundle prevents stale build contamination.
        xcodebuild -project NineBotTrace.xcodeproj -scheme NineBotTrace -configuration "$cfg" \
            -sdk "$sdk" -destination "$dest" -derivedDataPath "$OUT/$name" \
            -resultBundlePath "$OUT/$name.xcresult" \
            CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS="$arch" ONLY_ACTIVE_ARCH=NO build \
            2>&1 | tee "$OUT/$name.log"
        statuses=("${PIPESTATUS[@]}"); rc=${statuses[0]}; logrc=${statuses[1]}
        if [ "$rc" -eq 0 ] && [ "$logrc" -eq 0 ]; then
            echo "PASS $name" | tee -a "$OUT/summary.txt"
        else
            failed=$((failed+1))
            echo "FAIL $name (xcodebuild=$rc log=$logrc)" | tee -a "$OUT/summary.txt"
            {
                printf '\n=== %s ===\n' "$name"
                grep -m 1 -E '(^|[[:space:]])(fatal )?error:|^xcodebuild: error:|^ld: |^clang: error:' "$OUT/$name.log" || tail -40 "$OUT/$name.log"
            } >>"$OUT/first-errors.log"
        fi
    done
done
echo "Attempted $count builds; $failed failed." | tee -a "$OUT/summary.txt"
finish
if [ "$failed" -ne 0 ]; then exit 1; fi
exit 0
