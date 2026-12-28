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
#
# Updates: the build needs the Sparkle public key, either SPARKLE_PUBLIC_KEY in project.yml or in the
# environment. ALLOW_PLACEHOLDER_KEY=1 builds without one (that app never checks for updates).
# Optional overrides: SPARKLE_FEED_URL, BUNDLE_ID, MARKETING_VERSION, CURRENT_PROJECT_VERSION, OUTPUT_DIR.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

DEVELOPER_ID="${DEVELOPER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
BUILD="$ROOT/build/release"
DIST="${OUTPUT_DIR:-$ROOT/dist}"
[[ "$DIST" == /* ]] || DIST="$ROOT/$DIST"

KEY="${SPARKLE_PUBLIC_KEY:-$(sed -n 's/^ *SPARKLE_PUBLIC_KEY: *//p' project.yml | tr -d "\"'")}"
if { [ -z "$KEY" ] || [ "$KEY" = REPLACE_ME ]; } && [ "${ALLOW_PLACEHOLDER_KEY:-0}" != 1 ]; then
  echo "SPARKLE_PUBLIC_KEY is not set, so this build could never update." >&2
  echo "Set it in project.yml, or set ALLOW_PLACEHOLDER_KEY=1 for a development build." >&2
  exit 1
fi

OVERRIDES=()
for name in SPARKLE_FEED_URL SPARKLE_PUBLIC_KEY MARKETING_VERSION CURRENT_PROJECT_VERSION; do
  if [ -n "${!name:-}" ]; then OVERRIDES+=("$name=${!name}"); fi
done
if [ -n "${BUNDLE_ID:-}" ]; then OVERRIDES+=("SMARTSPOOL_BUNDLE_ID=$BUNDLE_ID"); fi
mkdir -p "$ROOT/build"

command -v xcodegen >/dev/null && xcodegen generate --quiet

if [ "${SKIP_TESTS:-0}" != 1 ]; then
  echo "==> Unit tests"
  swift test --package-path SmartSpoolKit 2>&1 | tail -1
fi

echo "==> Release build (arm64 + x86_64)"
xcodebuild -project SmartSpool.xcodeproj -scheme SmartSpool -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$BUILD" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO ${OVERRIDES[@]+"${OVERRIDES[@]}"} build >"$ROOT/build/release.log" 2>&1 ||
  { grep -E 'error:' "$ROOT/build/release.log" | head -20; exit 1; }

APP="$BUILD/Build/Products/Release/SmartSpool.app"
HELPER="$APP/Contents/Helpers/smartspool-hook"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

echo "==> Signing"
# Inside out: Sparkle's helpers, then its framework, then our helper, then the app that contains them all.
# Never --deep: it would strip the downloader's own entitlements.
# The hardened runtime stays on. An ad-hoc signature has no team, so the app alone also needs
# disable-library-validation to load Sparkle; a Developer ID build needs no entitlements.
if [ -n "$DEVELOPER_ID" ]; then
  SIGN=(codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID")
  APP_SIGN=("${SIGN[@]}")
else
  SIGN=(codesign --force --options runtime --sign -)
  APP_SIGN=("${SIGN[@]}" --entitlements "$ROOT/App/SmartSpool.entitlements")
fi
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
"${SIGN[@]}" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
"${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
"${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate"
"${SIGN[@]}" "$SPARKLE/Versions/B/Updater.app"
"${SIGN[@]}" "$SPARKLE"
"${SIGN[@]}" --identifier dev.lippalabs.smartspool.hook "$HELPER"
"${APP_SIGN[@]}" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
for binary in "$APP/Contents/MacOS/SmartSpool" "$HELPER" "$SPARKLE/Versions/B/Sparkle" \
  "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app/Contents/MacOS/Updater" \
  "$SPARKLE/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer" \
  "$SPARKLE/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"; do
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
