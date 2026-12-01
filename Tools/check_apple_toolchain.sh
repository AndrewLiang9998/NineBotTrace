#!/bin/bash
# Shared preflight: compiler feature support, not a change to minimum iOS.
set -euo pipefail
if [ "$(uname -s)" != Darwin ]; then
    echo 'Requires macOS and full Xcode. No Apple build was run.' >&2
    exit 2
fi
if ! command -v xcodebuild >/dev/null || ! command -v xcrun >/dev/null; then
    echo 'Full Xcode is required, not only Command Line Tools.' >&2; exit 2
fi
xcode_info=$(xcodebuild -version 2>&1) || { printf '%s\n' "$xcode_info" >&2; exit 2; }
printf '%s\n' "$xcode_info"
compiler_info=$(xcrun swiftc --version 2>&1) || { printf '%s\n' "$compiler_info" >&2; exit 2; }
printf '%s\n' "$compiler_info"
if [[ ! $compiler_info =~ Swift[[:space:]]version[[:space:]]([0-9]+) ]] || [ "${BASH_REMATCH[1]:-0}" -lt 6 ]; then
    echo 'Swift 6 or newer compiler (full Xcode 16+) is required by the source. Swift LANGUAGE mode remains 5; minimum iOS remains 17.' >&2
    exit 2
fi
if [[ ! $xcode_info =~ Xcode[[:space:]]([0-9]+) ]] || [ "${BASH_REMATCH[1]:-0}" -lt 16 ]; then
    echo 'Select full Xcode 16 or newer with xcode-select or DEVELOPER_DIR.' >&2; exit 2
fi
# Do not require a simulator runtime for device-only builds.
sdk_info=$(xcrun --sdk iphoneos --show-sdk-version 2>&1) || { printf '%s\n' "$sdk_info" >&2; exit 2; }
printf 'iPhoneOS SDK: %s\n' "$sdk_info"
if [[ ! $sdk_info =~ ^([0-9]+)(\.[0-9]+)*$ ]] || [ "${BASH_REMATCH[1]:-0}" -lt 18 ]; then
    echo 'Select an iPhoneOS SDK >= 18 (Xcode 16+). This does not change the deployment target of iOS 17.' >&2
    exit 2
fi
