#!/bin/bash
# Checks that a disk image and its update feed are fit to publish under a release tag.
#
#   scripts/verify-release.sh dist/SmartSpool-<version>-unsigned-dev.dmg appcast.xml v<version>[-beta.N]
#
# Prints one PASS or FAIL line per check and exits non-zero if any fails. Reads no private key.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
FEED_URL="https://raw.githubusercontent.com/nglippa/smart-spool/main/appcast.xml"
DOWNLOADS="https://github.com/nglippa/smart-spool/releases/download"

[ $# -eq 3 ] || { echo "Usage: scripts/verify-release.sh <disk image> <appcast.xml> <tag>" >&2; exit 2; }
DMG="$1" APPCAST="$2" TAG="$3"
[ -f "$DMG" ] || { echo "No disk image at $DMG" >&2; exit 2; }
[ -f "$APPCAST" ] || { echo "No feed at $APPCAST" >&2; exit 2; }
NAME="$(basename "$DMG")"

FAILED=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILED=1; }
# equal <description> <found> <expected>
equal() {
  if [ -n "$2" ] && [ "$2" = "$3" ]; then pass "$1"; else fail "$1: found '$2', expected '$3'"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/smartspool-verify.XXXXXX")"
MOUNT="$WORK/mount"
trap '[ -d "$MOUNT/SmartSpool.app" ] && hdiutil detach "$MOUNT" -quiet; rm -rf "$WORK"' EXIT
trap 'exit 130' INT TERM

hdiutil attach "$DMG" -nobrowse -noautoopen -readonly -mountpoint "$MOUNT" -quiet </dev/null
PLIST="$MOUNT/SmartSpool.app/Contents/Info.plist"
[ -f "$PLIST" ] || { fail "the image holds SmartSpool.app"; exit 1; }
app() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }
project() { sed -n "s/^ *$1: *//p" "$ROOT/project.yml" | tr -d "\"'"; }
feed() { xmllint --nonet --xpath "string($1)" "$APPCAST" 2>/dev/null; }

VERSION="$(app CFBundleShortVersionString)"
BUILD="$(app CFBundleVersion)"
ITEM="//*[local-name()='item']"
ENCLOSURE="$ITEM/*[local-name()='enclosure']"
equal "the feed lists one release" "$(feed "concat(count($ITEM), ' ', count($ENCLOSURE))")" "1 1"
equal "version in the feed matches the app" "$(feed "$ITEM/*[local-name()='shortVersionString']")" "$VERSION"
equal "build number in the feed matches the app" "$(feed "$ITEM/*[local-name()='version']")" "$BUILD"
equal "version matches project.yml" "$VERSION" "$(project MARKETING_VERSION)"
equal "build number matches project.yml" "$BUILD" "$(project CURRENT_PROJECT_VERSION)"

PATTERN="${VERSION//./\\.}"
if [ -n "$VERSION" ] && [[ "$NAME" =~ (^|[^0-9.])$PATTERN($|[^0-9.]|\.[^0-9]) ]]; then
  pass "the image name has the version"
else
  fail "the image name has the version: '$NAME' does not name $VERSION"
fi
if [ -n "$VERSION" ] && [[ "$TAG" =~ ^v$PATTERN(-beta\.[0-9]+)?$ ]]; then
  pass "the tag is for this version"
else
  fail "the tag is for this version: '$TAG' is not v$VERSION or v$VERSION-beta.N"
fi

equal "download address" "$(feed "$ENCLOSURE/@url")" "$DOWNLOADS/$TAG/$NAME"
equal "download length is the file size" "$(feed "$ENCLOSURE/@length")" "$(stat -f %z "$DMG")"
PUBLIC_KEY="$(app SUPublicEDKey)"
SIGNATURE="$(feed "$ENCLOSURE/@*[local-name()='edSignature']")"
if [ -n "$PUBLIC_KEY" ] && [ -n "$SIGNATURE" ] &&
  xcrun swift "$ROOT/scripts/ed25519.swift" verify "$PUBLIC_KEY" "$SIGNATURE" "$DMG"; then
  pass "signature verifies with the app's key"
else
  fail "signature verifies with the app's key"
fi
equal "the app's key is project.yml's" "$PUBLIC_KEY" "$(project SPARKLE_PUBLIC_KEY)"
equal "minimum system in the feed" "$(feed "$ITEM/*[local-name()='minimumSystemVersion']")" "15.0"

CHECKSUM=""
[ -f "$DMG.sha256" ] && CHECKSUM="$(cat "$DMG.sha256")"
equal "the .sha256 file matches" "$CHECKSUM" "$(shasum -a 256 "$DMG" | cut -d' ' -f1)  $NAME"

# LSEnvironment is how test copies are redirected; a release must have none.
if app LSEnvironment >/dev/null; then fail "no LSEnvironment in the app"; else pass "no LSEnvironment in the app"; fi
equal "the app reads the production feed" "$(app SUFeedURL)" "$FEED_URL"

[ "$FAILED" = 0 ] && echo "All checks passed." || echo "Not fit to publish." >&2
exit "$FAILED"
