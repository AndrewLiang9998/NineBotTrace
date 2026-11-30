#!/bin/bash
# Local only; no upload, remote CI, or automatic network setup.
set -euo pipefail
usage() { printf '%s\n' 'First build: bash build_on_mac.sh /path/to/unmodified-R2-source /path/to/new-R9-source' 'Retry:       bash build_on_mac.sh --resume /path/to/generated-R9-source' >&2; exit 2; }
[[ $# == 2 ]] || usage
if [[ $(uname -s) != Darwin ]]; then printf '%s\n' 'Apple SDK build requires macOS + full Xcode.' >&2; exit 2; fi
command -v python3 >/dev/null || { echo 'Python 3 is required.' >&2; exit 2; }
xcodebuild -version || { echo 'Select full Xcode first.' >&2; exit 2; }
xcrun --sdk iphoneos --show-sdk-path || { echo 'iPhoneOS SDK missing.' >&2; exit 2; }
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
if [[ $1 == --resume ]]; then
    python3 "$HERE/apply_local_patch.py" --verify-generated "$2"
else
    python3 "$HERE/apply_local_patch.py" "$1" --out "$2"
fi
cd -- "$2"
# Keep logs outside the SHA-pinned source tree. A failed build can be retried
# without overwriting source or reapplying a cumulative patch.
LOG="$PWD/../NineBotTrace-build-$(date +%Y%m%d-%H%M%S)-$$.log"
echo "Local build log: $LOG"
{
    while IFS= read -r -d '' file; do
        xcrun swiftc -frontend -parse "$file" || exit $?
    done < <(find App Core UITests LiveActivity Tests -type f -name '*.swift' -print0)
    bash Tools/build_iphoneos.sh || exit $?
} 2>&1 | tee "$LOG"
echo "Build finished. Read the build product checks in $LOG. Signing/install and hardware acceptance remain separate."
