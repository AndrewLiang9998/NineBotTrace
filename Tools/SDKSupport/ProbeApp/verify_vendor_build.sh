#!/bin/sh
# Explicit official SDK build gate; no credentials, no device connection, no automatic dependency download.
set -eu
if [ "$(uname -s)" != Darwin ] || ! command -v xcodebuild >/dev/null 2>&1; then
  echo 'BLOCKED: requires macOS with Xcode. No SDK build performed.' >&2
  exit 2
fi
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd "$ROOT"
if [ "${NBT_USE_VENDORED_SDK:-0}" = 1 ]; then
  python3 ../verify_vendor.py
  VENDOR=$(CDPATH='' cd -- ../vendor && pwd)
elif [ ! -d SDKProbe.xcworkspace ] || [ ! -f Podfile.lock ] || [ ! -f Pods/Manifest.lock ]; then
  echo 'BLOCKED: official dependency not installed; follow the authorized SDK setup in README.md.' >&2
  exit 2
elif ! cmp -s Podfile.lock Pods/Manifest.lock || ! grep -Eq '^  - NBIoTBleKit \(1\.1\.2\)(:|$)' Podfile.lock; then
  echo 'BLOCKED: official SDK lock mismatch; resolve dependencies before acceptance.' >&2
  exit 2
fi
BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM
if [ "${NBT_USE_VENDORED_SDK:-0}" = 1 ]; then
  xcodebuild -project SDKProbe.xcodeproj -scheme SDKProbe -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 'OTHER_SWIFT_FLAGS=$(inherited) -DNBT_REQUIRE_VENDOR_SDK' "FRAMEWORK_SEARCH_PATHS=\$(inherited) \"$VENDOR\"" 'OTHER_LDFLAGS=$(inherited) -framework NBIoTBleKit' 'LD_RUNPATH_SEARCH_PATHS=$(inherited) @executable_path/Frameworks' build
else
  xcodebuild -workspace SDKProbe.xcworkspace -scheme SDKProbe -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 'OTHER_SWIFT_FLAGS=$(inherited) -DNBT_REQUIRE_VENDOR_SDK' build
fi
APP="$BUILD/Build/Products/Release-iphoneos/SDKProbe.app"
test -f "$APP/SDKProbe"
if [ "${NBT_USE_VENDORED_SDK:-0}" = 1 ]; then
  mkdir -p "$APP/Frameworks"
  FRAMEWORK="$APP/Frameworks/NBIoTBleKit.framework"
  test ! -e "$FRAMEWORK"
  cp -R "$VENDOR/NBIoTBleKit.framework" "$FRAMEWORK"
  /usr/bin/lipo "$FRAMEWORK/NBIoTBleKit" -thin arm64 -output "$BUILD/vendor-arm64"
  mv "$BUILD/vendor-arm64" "$FRAMEWORK/NBIoTBleKit"
  rm -rf "$FRAMEWORK/_CodeSignature"
  /usr/bin/codesign --remove-signature "$FRAMEWORK/NBIoTBleKit"
  cp "$VENDOR/LICENSE" "$APP/NBIoTBleKit-LICENSE.txt"
fi
/usr/bin/otool -L "$APP/SDKProbe" | grep -q '@rpath/NBIoTBleKit.framework/NBIoTBleKit'
test -f "$APP/Frameworks/NBIoTBleKit.framework/NBIoTBleKit"
/usr/bin/lipo -archs "$APP/Frameworks/NBIoTBleKit.framework/NBIoTBleKit" | grep -qx arm64
/usr/bin/lipo -archs "$APP/SDKProbe" | grep -qw arm64
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" | grep -qx 1.4.3
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist" | grep -qx 8
if [ -n "${NBT_SDK_OUTPUT_DIR:-}" ]; then
  mkdir -p "$NBT_SDK_OUTPUT_DIR"
  OUT=$(CDPATH='' cd -- "$NBT_SDK_OUTPUT_DIR" && pwd)
  IPA="$OUT/NineBotTrace-Companion-1.4.3-B8-official-sdk-unsigned.ipa"
  test ! -e "$IPA"
  mkdir -p "$BUILD/export/Payload"
  cp -R "$APP" "$BUILD/export/Payload/"
  (cd "$BUILD/export" && /usr/bin/zip -qry official.ipa Payload)
  unzip -t "$BUILD/export/official.ipa"
  cp "$BUILD/export/official.ipa" "$IPA"
  shasum -a 256 "$IPA" > "$OUT/official-sdk-ipa-sha256.txt"
fi
echo 'PASS: vendor-required iPhoneOS build and binary present. Not authorization or device verification.'
