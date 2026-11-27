#!/bin/sh
# Explicit official SDK build gate; no credentials, no device connection, no automatic dependency download.
set -eu
if [ "$(uname -s)" != Darwin ] || ! command -v xcodebuild >/dev/null 2>&1; then
  echo 'BLOCKED: requires macOS with Xcode. No SDK build performed.' >&2
  exit 2
fi
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd "$ROOT"
if [ ! -d SDKProbe.xcworkspace ] || [ ! -f Podfile.lock ] || [ ! -f Pods/Manifest.lock ]; then
  echo 'BLOCKED: official dependency not installed; follow the authorized SDK setup in README.md.' >&2
  exit 2
fi
if ! cmp -s Podfile.lock Pods/Manifest.lock || ! grep -Eq '^  - NBIoTBleKit \(1\.1\.2\)(:|$)' Podfile.lock; then
  echo 'BLOCKED: official SDK lock mismatch; resolve dependencies before acceptance.' >&2
  exit 2
fi
BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM
xcodebuild -workspace SDKProbe.xcworkspace -scheme SDKProbe -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 'OTHER_SWIFT_FLAGS=$(inherited) -DNBT_REQUIRE_VENDOR_SDK' build
APP="$BUILD/Build/Products/Release-iphoneos/SDKProbe.app"
test -f "$APP/SDKProbe"
/usr/bin/lipo -archs "$APP/SDKProbe" | grep -qw arm64
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" | grep -qx 1.4
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist" | grep -qx 5
if [ -n "${NBT_SDK_OUTPUT_DIR:-}" ]; then
  mkdir -p "$NBT_SDK_OUTPUT_DIR"
  OUT=$(CDPATH='' cd -- "$NBT_SDK_OUTPUT_DIR" && pwd)
  IPA="$OUT/NineBotTrace-Companion-1.4-B5-official-sdk-unsigned.ipa"
  test ! -e "$IPA"
  mkdir -p "$BUILD/export/Payload"
  cp -R "$APP" "$BUILD/export/Payload/"
  (cd "$BUILD/export" && /usr/bin/zip -qry official.ipa Payload)
  unzip -t "$BUILD/export/official.ipa"
  cp "$BUILD/export/official.ipa" "$IPA"
  shasum -a 256 "$IPA" > "$OUT/official-sdk-ipa-sha256.txt"
fi
echo 'PASS: vendor-required iPhoneOS build and binary present. Not authorization or device verification.'
