#!/bin/bash
# Builds SmartSpool as a universal app and packages it in a DMG.
#
#   scripts/release.sh
#       Unsigned development build -> dist/SmartSpool-<version>-unsigned-dev.dmg
#
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=smartspool scripts/release.sh
#       Signed, notarized and stapled -> dist/SmartSpool.dmg
#       Create the profile once: xcrun notarytool store-credentials smartspool
#
# Set SKIP_TESTS=1 to skip the unit tests.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

DEVELOPER_ID="${DEVELOPER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
BUILD="$ROOT/build/release"
DIST="$ROOT/dist"

command -v xcodegen >/dev/null && xcodegen generate --quiet

if [ "${SKIP_TESTS:-0}" != 1 ]; then
  echo "==> Unit tests"
  swift test --package-path SmartSpoolKit 2>&1 | tail -1
fi

echo "==> Release build (arm64 + x86_64)"
xcodebuild -project SmartSpool.xcodeproj -scheme SmartSpool -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$BUILD" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build >"$ROOT/build/release.log" 2>&1 ||
  { grep -E 'error:' "$ROOT/build/release.log" | head -20; exit 1; }

APP="$BUILD/Build/Products/Release/SmartSpool.app"
HELPER="$APP/Contents/Helpers/smartspool-hook"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

echo "==> Signing"
# Inside out: the helper first, then the app that contains it. No entitlements are needed.
if [ -n "$DEVELOPER_ID" ]; then
  SIGN=(codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID")
else
  SIGN=(codesign --force --options runtime --sign -)
fi
"${SIGN[@]}" --identifier dev.lippalabs.smartspool.hook "$HELPER"
"${SIGN[@]}" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
for binary in "$APP/Contents/MacOS/SmartSpool" "$HELPER"; do
  archs=" $(xcrun lipo -archs "$binary") "
  echo "    $(basename "$binary"):$archs"
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || { echo "Not universal: $binary" >&2; exit 1; }
done

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$ROOT/build/notary.log"
  grep -q 'status: Accepted' "$ROOT/build/notary.log" || { echo "Notarization was not accepted." >&2; exit 1; }
}

mkdir -p "$DIST"
NOTARIZE=0
if [ -n "$DEVELOPER_ID" ] && [ -n "$NOTARY_PROFILE" ]; then
  NOTARIZE=1
  echo "==> Notarizing the app"
  ditto -c -k --keepParent "$APP" "$BUILD/SmartSpool.zip"
  notarize "$BUILD/SmartSpool.zip"
  xcrun stapler staple "$APP"
  DMG="$DIST/SmartSpool.dmg"
else
  DMG="$DIST/SmartSpool-$VERSION-unsigned-dev.dmg"
fi

echo "==> Disk image"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/smartspool-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/SmartSpool.app"
ln -s /Applications "$STAGE/Applications"
cp docs/INSTALL.md "$STAGE/Read Me First.txt"
hdiutil create -volname SmartSpool -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null
[ -n "$DEVELOPER_ID" ] && codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"

if [ "$NOTARIZE" = 1 ]; then
  echo "==> Notarizing the disk image"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
  spctl --assess --type execute --verbose "$APP"
fi

hdiutil verify "$DMG" >/dev/null
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
if [ "$NOTARIZE" = 1 ]; then
  echo "Signed and notarized: $DMG"
else
  echo "UNSIGNED DEVELOPMENT BUILD (not notarized): $DMG"
fi
