#!/bin/bash
# Writes the Sparkle update feed for one disk image built by scripts/release.sh.
#
#   RELEASE_TAG=v<version>-beta.N scripts/appcast.sh dist/SmartSpool-<version>-unsigned-dev.dmg
#
# The image is signed with the private key in the keychain account "smartspool"; the key is never printed.
# Publish the feed only after the same image is attached to the GitHub release it points to.
# Check it first: scripts/verify-release.sh <disk image> appcast.xml <tag>
#
# Required: RELEASE_TAG, the tag of the GitHub release that will hold the image.
# Optional: SPARKLE_ACCOUNT, DOWNLOAD_URL_PREFIX (replaces the whole
# GitHub release address), APPCAST_OUTPUT (default appcast.xml in the repository root), SPARKLE_BIN
# (folder holding generate_appcast), SPARKLE_KEY_FILE (a private key file instead of the keychain).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DMG="${1:-}"
[ -f "$DMG" ] || { echo "Usage: RELEASE_TAG=<tag> scripts/appcast.sh <disk image>" >&2; exit 2; }
[ -n "${RELEASE_TAG:-}" ] || { echo "Set RELEASE_TAG to the tag of the GitHub release, such as v1.2.0-beta.1." >&2; exit 2; }
NAME="$(basename "$DMG")"
SPARKLE_BIN="${SPARKLE_BIN:-$ROOT/build/release/SourcePackages/artifacts/sparkle/Sparkle/bin}"
OUTPUT="${APPCAST_OUTPUT:-$ROOT/appcast.xml}"
[ -x "$SPARKLE_BIN/generate_appcast" ] ||
  { echo "No generate_appcast in $SPARKLE_BIN. Run scripts/release.sh first, or set SPARKLE_BIN." >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/smartspool-appcast.XXXXXX")"
MOUNT="$WORK/mount"
trap '[ -d "$MOUNT/SmartSpool.app" ] && hdiutil detach "$MOUNT" -quiet; rm -rf "$WORK"' EXIT

# The version and public key come from the app inside the image, not from the checkout.
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT" -quiet
PLIST="$MOUNT/SmartSpool.app/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")"
PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$PLIST")"
hdiutil detach "$MOUNT" -quiet
[ "$PUBLIC_KEY" != REPLACE_ME ] || { echo "This image was built without a Sparkle public key." >&2; exit 1; }

PREFIX="${DOWNLOAD_URL_PREFIX:-https://github.com/nglippa/smart-spool/releases/download/$RELEASE_TAG}"
if [ -n "${SPARKLE_KEY_FILE:-}" ]; then
  KEY=(--ed-key-file "$SPARKLE_KEY_FILE")
else
  KEY=(--account "${SPARKLE_ACCOUNT:-smartspool}")
fi

# A folder holding only this image gives a feed with only this release.
mkdir "$WORK/archives"
cp "$DMG" "$WORK/archives/$NAME"
"$SPARKLE_BIN/generate_appcast" "${KEY[@]}" --download-url-prefix "${PREFIX%/}/" \
  -o "$WORK/appcast.xml" "$WORK/archives"

# generate_appcast can succeed without signing, for example when the key does not match the app.
for expected in 'sparkle:edSignature=' "url=\"${PREFIX%/}/$NAME\"" \
  '<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>'; do
  grep -qF "$expected" "$WORK/appcast.xml" || { echo "The feed is missing $expected" >&2; exit 1; }
done
cp "$WORK/appcast.xml" "$OUTPUT"
echo "Wrote $OUTPUT for $VERSION: ${PREFIX%/}/$NAME"
