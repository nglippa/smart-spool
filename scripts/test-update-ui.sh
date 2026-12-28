#!/bin/bash
# Takes a throwaway copy of SmartSpool through an in-app update, clicking Sparkle's own windows.
#
#   scripts/test-update-ui.sh prepare   build the two copies and the local feed; nothing appears on screen
#   scripts/test-update-ui.sh run       run UITests/UpdateTests; takes over the keyboard and pointer
#
# The copies have their own bundle identifier, data folder and signing key, so the real app, its inventory
# and the release key are never involved. Run prepare again before every run.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
S="$ROOT/build/update-ui"
ID=dev.lippalabs.smartspool.updatetest
PORT=47613
plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }

keep_apart() { # image, folder: unpack, point at throwaway data, sign again
  mkdir -p "$S/mnt" "$2"
  hdiutil attach "$1" -nobrowse -readonly -mountpoint "$S/mnt" -quiet
  ditto "$S/mnt/SmartSpool.app" "$2/SmartSpool.app"
  hdiutil detach "$S/mnt" -quiet
  local p="$2/SmartSpool.app/Contents/Info.plist"
  plist "Add :LSEnvironment dict" "$p"
  plist "Add :LSEnvironment:SMARTSPOOL_DATA_DIR string $S/data" "$p"
  plist "Add :LSEnvironment:SMARTSPOOL_ALLOW_UPDATES string 1" "$p"
  plist "Add :NSAppTransportSecurity dict" "$p" 2>/dev/null || true
  plist "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$p" 2>/dev/null || true
  codesign --force --options runtime --sign - --entitlements "$ROOT/App/SmartSpool.entitlements" "$2/SmartSpool.app"
  codesign --verify --deep --strict "$2/SmartSpool.app"
}

case "${1:-}" in
prepare)
  rm -rf "$S"
  mkdir -p "$S/data" "$S/www" "$S/stage"
  printf '%s\n' 'import CryptoKit' 'import Foundation' 'let key = Curve25519.Signing.PrivateKey()' \
    'try! key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)' \
    'print(key.publicKey.rawRepresentation.base64EncodedString())' >"$S/key.swift"
  public="$(xcrun swift "$S/key.swift" "$S/throwaway-key")"
  for copy in "1.2.0 4 old" "1.2.1 5 new"; do
    read -r version build name <<<"$copy"
    SKIP_TESTS=1 BUNDLE_ID=$ID SPARKLE_PUBLIC_KEY="$public" SPARKLE_FEED_URL="http://127.0.0.1:$PORT/appcast.xml" \
      MARKETING_VERSION=$version CURRENT_PROJECT_VERSION=$build OUTPUT_DIR="$S/$name-dmg" \
      scripts/release.sh >"$S/$name.log" 2>&1 || { tail -20 "$S/$name.log"; exit 1; }
    keep_apart "$S/$name-dmg"/*.dmg "$S/$name-app"
  done
  ditto "$S/new-app/SmartSpool.app" "$S/stage/SmartSpool.app"
  ln -s /Applications "$S/stage/Applications"
  image="$S/www/SmartSpool-1.2.1-unsigned-dev.dmg"
  hdiutil create -volname SmartSpool -srcfolder "$S/stage" -format UDZO "$image" >/dev/null 2>&1
  RELEASE_TAG=test SPARKLE_KEY_FILE="$S/throwaway-key" APPCAST_OUTPUT="$S/www/appcast.xml" \
    DOWNLOAD_URL_PREFIX="http://127.0.0.1:$PORT" scripts/appcast.sh "$image"
  xcodegen generate --quiet
  xcodebuild -project SmartSpool.xcodeproj -scheme SmartSpool -derivedDataPath build/dd \
    -only-testing:SmartSpoolUITests -quiet build-for-testing
  echo "Ready: scripts/test-update-ui.sh run"
  ;;
run)
  [ -d "$S/old-app/SmartSpool.app" ] || { echo "Run prepare first." >&2; exit 1; }
  python3 -I -m http.server $PORT --bind 127.0.0.1 --directory "$S/www" >"$S/server.log" 2>&1 &
  server=$!
  trap 'kill $server 2>/dev/null || true; pkill -f "$S/old-app/SmartSpool.app/Contents/MacOS" 2>/dev/null || true' EXIT
  sleep 1
  kill -0 $server 2>/dev/null || { echo "Port $PORT is taken." >&2; exit 1; }
  result="build/test-results/$(date +%Y%m%d-%H%M%S)-update"
  mkdir -p build/test-results
  failed=0
  for name in test1TheScheduledCheckOffersTheUpdateAtLaunch test2TheMenuItemOpensSparklesWindow \
    test3TheSettingsSwitchTurnsAutomaticChecksOff test4WithAutomaticChecksOffOnlyTheMenuChecks \
    test5InstallingTheUpdateShowsTheNewVersion; do
    case $name in
    test2* | test3*) # No check is due, so no alert covers the window.
      defaults delete $ID >/dev/null 2>&1 || true
      defaults write $ID SULastCheckTime -date "$(date -u '+%Y-%m-%d %H:%M:%S +0000')" ;;
    test4*) defaults delete $ID SULastCheckTime >/dev/null 2>&1 || true ;; # Keeps test3's switch.
    *) defaults delete $ID >/dev/null 2>&1 || true ;;
    esac
    TEST_RUNNER_SMARTSPOOL_UPDATE_APP="$S/old-app/SmartSpool.app" xcodebuild -project SmartSpool.xcodeproj \
      -scheme SmartSpool -derivedDataPath build/dd -only-testing:SmartSpoolUITests/UpdateTests/$name \
      -test-timeouts-enabled YES -maximum-test-execution-time-allowance 400 \
      -resultBundlePath "$result-$name.xcresult" test-without-building >"$result-$name.log" 2>&1 || failed=1
    grep -E "^Test Case .*(passed|failed)|error:" "$result-$name.log" || failed=1
  done
  defaults delete $ID >/dev/null 2>&1 || true
  exit $failed
  ;;
*)
  echo "Usage: scripts/test-update-ui.sh prepare|run" >&2
  exit 2
  ;;
esac
