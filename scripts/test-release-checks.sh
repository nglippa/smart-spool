#!/bin/bash
# Tests verify-release.sh, appcast.sh and signing-key.sh with a throwaway key and a tiny stand-in app.
# The keychain is never used: appcast.sh is given a key file and signing-key.sh a stand-in generate_keys.
# SPARKLE_BIN may name the folder holding the real generate_appcast (default: a build folder).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
for build in dd release; do
  SPARKLE_BIN="${SPARKLE_BIN:-}"
  [ -x "$SPARKLE_BIN/generate_appcast" ] ||
    SPARKLE_BIN="$ROOT/build/$build/SourcePackages/artifacts/sparkle/Sparkle/bin"
done
[ -x "$SPARKLE_BIN/generate_appcast" ] || { echo "No generate_appcast; set SPARKLE_BIN." >&2; exit 1; }
unset RELEASE_TAG DOWNLOAD_URL_PREFIX APPCAST_OUTPUT SPARKLE_ACCOUNT SPARKLE_KEY_FILE
unset SMARTSPOOL_TEST_KEY_FILE SMARTSPOOL_TEST_PASSPHRASE_FILE

T="$(mktemp -d "${TMPDIR:-/tmp}/smartspool-checks.XXXXXX")"
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
FAILURES=0 COUNT=0
ok() { COUNT=$((COUNT + 1)); }
bad() { COUNT=$((COUNT + 1)); FAILURES=$((FAILURES + 1)); echo "not ok: $1"; [ -z "${2:-}" ] || echo "$2" | sed 's/^/    /'; }
# expect <status: 0 or fail> <text the output must have, or empty> <description> <command...>
expect() {
  local want="$1" text="$2" what="$3" out status=0
  shift 3
  out="$("$@" 2>&1)" || status=$?
  if { [ "$want" = 0 ] && [ "$status" != 0 ]; } || { [ "$want" = fail ] && [ "$status" = 0 ]; }; then
    bad "$what (status $status)" "$out"
  elif [ -n "$text" ] && [[ "$out" != *"$text"* ]]; then
    bad "$what (no '$text')" "$out"
  else
    ok
  fi
}

# A copy of the scripts beside a project.yml that names the throwaway key.
REPO="$T/repo"
mkdir -p "$REPO/scripts" "$T/dist" "$T/keys" "$T/tmp"
cp "$ROOT"/scripts/{verify-release.sh,appcast.sh,signing-key.sh,ed25519.swift} "$REPO/scripts/"
PUBLIC="$(xcrun swift "$REPO/scripts/ed25519.swift" generate "$T/keys/key")"
OTHER="$(xcrun swift "$REPO/scripts/ed25519.swift" generate "$T/keys/other")"
[ -n "$PUBLIC" ] && [ -n "$OTHER" ] || { echo "No throwaway keys." >&2; exit 1; }
project() { # <public key> [version] [build]
  printf '    MARKETING_VERSION: "%s"\n    CURRENT_PROJECT_VERSION: "%s"\n        SPARKLE_PUBLIC_KEY: %s\n' \
    "${2:-9.8.7}" "${3:-42}" "$1" >"$REPO/project.yml"
}
project "$PUBLIC"
FEED=https://raw.githubusercontent.com/nglippa/smart-spool/main/appcast.xml

# image <file> [PlistBuddy command to spoil the app]
image() {
  local stage="$T/stage" plist="$T/stage/SmartSpool.app/Contents/Info.plist"
  rm -rf "$stage"
  mkdir -p "$stage/SmartSpool.app/Contents/MacOS"
  printf '#!/bin/sh\n' >"$stage/SmartSpool.app/Contents/MacOS/SmartSpool"
  chmod +x "$stage/SmartSpool.app/Contents/MacOS/SmartSpool"
  local entry
  for entry in CFBundleIdentifier:dev.lippalabs.releasecheck CFBundleName:SmartSpool CFBundleExecutable:SmartSpool \
    CFBundlePackageType:APPL CFBundleShortVersionString:9.8.7 CFBundleVersion:42 LSMinimumSystemVersion:15.0 \
    "SUPublicEDKey:$PUBLIC" "SUFeedURL:$FEED"; do
    /usr/libexec/PlistBuddy -c "Add :${entry%%:*} string ${entry#*:}" "$plist" >/dev/null
  done
  [ -z "${2:-}" ] || /usr/libexec/PlistBuddy -c "$2" "$plist" >/dev/null
  hdiutil create -volname SmartSpoolCheck -srcfolder "$stage" -format UDZO -ov "$1" -quiet
  (cd "$(dirname "$1")" && shasum -a 256 "$(basename "$1")" >"$(basename "$1").sha256")
}
appcast() { # <image> <output>
  RELEASE_TAG=v9.8.7-beta.1 APPCAST_OUTPUT="$2" SPARKLE_BIN="$SPARKLE_BIN" SPARKLE_KEY_FILE="$T/keys/key" \
    "$REPO/scripts/appcast.sh" "$1"
}
verify() { "$REPO/scripts/verify-release.sh" "$@"; }

DMG="$T/dist/SmartSpool-9.8.7-unsigned-dev.dmg"
GOOD="$T/appcast.xml"
image "$DMG"

echo "appcast.sh"
expect fail "Set RELEASE_TAG" "a missing RELEASE_TAG is refused" \
  env SPARKLE_BIN="$SPARKLE_BIN" SPARKLE_KEY_FILE="$T/keys/key" APPCAST_OUTPUT="$T/none.xml" "$REPO/scripts/appcast.sh" "$DMG"
[ ! -e "$T/none.xml" ] && ok || bad "no feed is written without a tag"
expect 0 "" "a feed is written for a tag" appcast "$DMG" "$GOOD"

echo "verify-release.sh"
TAG=v9.8.7-beta.1
expect 0 "All checks passed." "a sound release passes" verify "$DMG" "$GOOD" "$TAG"
expect fail "FAIL  the tag is for this version" "another version's tag" verify "$DMG" "$GOOD" v9.8.8
expect fail "FAIL  download address" "a tag the feed does not point to" verify "$DMG" "$GOOD" v9.8.7
# spoil <description> <failing line> <sed expression on the feed>
spoil() {
  sed -E "$3" "$GOOD" >"$T/bad.xml"
  if cmp -s "$GOOD" "$T/bad.xml"; then bad "$1: the feed was not changed"; return; fi
  expect fail "$2" "$1" verify "$DMG" "$T/bad.xml" "$TAG"
}
spoil "another version in the feed" "FAIL  version in the feed" 's#(shortVersionString>)9\.8\.7<#\19.8.6<#'
spoil "another build in the feed" "FAIL  build number in the feed" 's#(sparkle:version>)42<#\141<#'
spoil "another host" "FAIL  download address" 's#url="https://github.com/#url="https://example.com/#'
spoil "a wrong length" "FAIL  download length" 's#length="[0-9]+"#length="1"#'
spoil "a wrong signature" "FAIL  signature verifies" 's#edSignature="[^"]{8}#edSignature="AAAAAAAA#'
spoil "no signature" "FAIL  signature verifies" 's#sparkle:edSignature="[^"]*"##'
spoil "an older minimum system" "FAIL  minimum system" 's#(minimumSystemVersion>)15\.0<#\114.0<#'

project "$PUBLIC" 9.8.8
expect fail "FAIL  version matches project.yml" "project.yml at another version" verify "$DMG" "$GOOD" "$TAG"
project "$PUBLIC" 9.8.7 43
expect fail "FAIL  build number matches project.yml" "project.yml at another build" verify "$DMG" "$GOOD" "$TAG"
project "$OTHER"
expect fail "FAIL  the app's key is project.yml's" "project.yml with another key" verify "$DMG" "$GOOD" "$TAG"
project "$PUBLIC"

cp "$DMG.sha256" "$T/sha"
echo "0000  $(basename "$DMG")" >"$DMG.sha256"
expect fail "FAIL  the .sha256 file matches" "a wrong checksum file" verify "$DMG" "$GOOD" "$TAG"
rm "$DMG.sha256"
expect fail "FAIL  the .sha256 file matches" "no checksum file" verify "$DMG" "$GOOD" "$TAG"
cp "$T/sha" "$DMG.sha256"

cp "$DMG" "$T/dist/SmartSpool.dmg"
expect fail "FAIL  the image name has the version" "a name without the version" verify "$T/dist/SmartSpool.dmg" "$GOOD" "$TAG"
cp "$DMG" "$T/dist/SmartSpool-19.8.7.dmg"
expect fail "FAIL  the image name has the version" "a longer version in the name" \
  verify "$T/dist/SmartSpool-19.8.7.dmg" "$GOOD" "$TAG"

mkdir "$T/env" "$T/url"
image "$T/env/$(basename "$DMG")" "Add :LSEnvironment dict"
appcast "$T/env/$(basename "$DMG")" "$T/env/appcast.xml" >/dev/null 2>&1
expect fail "FAIL  no LSEnvironment" "a redirected test copy" verify "$T/env/$(basename "$DMG")" "$T/env/appcast.xml" "$TAG"
image "$T/url/$(basename "$DMG")" "Set :SUFeedURL http://127.0.0.1:8000/appcast.xml"
appcast "$T/url/$(basename "$DMG")" "$T/url/appcast.xml" >/dev/null 2>&1
expect fail "FAIL  the app reads the production feed" "a test feed" verify "$T/url/$(basename "$DMG")" "$T/url/appcast.xml" "$TAG"

echo "signing-key.sh"
# Stands in for generate_keys, so the keychain is never touched.
mkdir "$T/bin"
cat >"$T/bin/generate_keys" <<STUB
#!/bin/bash
echo "\$1 \$2 \$3" >>"$T/generate_keys.log"
case "\$3" in
  -x) cp "$T/keys/key" "\$4" ;;
  -f) cp "\$4" "$T/imported" ;;
esac
STUB
chmod +x "$T/bin/generate_keys"
echo "correct horse battery staple" >"$T/pass"
echo "not the passphrase at all" >"$T/wrong-pass"
echo "short" >"$T/short-pass"
key() { TMPDIR="$T/tmp" SPARKLE_BIN="$T/bin" SMARTSPOOL_TEST_PASSPHRASE_FILE="$1" "$REPO/scripts/signing-key.sh" "$2" "$3"; }
no_plaintext() { # Swift leaves empty folders of its own there.
  if [ -z "$(find "$T/tmp" -name 'smartspool-key.*')" ] && ! grep -rqaF "$SEED" "$T/tmp"; then ok; else
    bad "$1: the key or its working folder was left behind"
  fi
}
BACKUP="$T/keys/backup.enc"
SEED="$(cat "$T/keys/key")"

expect 0 "OK $PUBLIC" "the keychain's key is backed up and verified" key "$T/pass" backup "$BACKUP"
no_plaintext backup
grep -qx -- "--account smartspool -x" "$T/generate_keys.log" && ok || bad "exported from the smartspool account"
[ "$(stat -f %Lp "$BACKUP")" = 600 ] && ok || bad "the copy is private to its owner"
grep -qaF "$SEED" "$BACKUP" && bad "the key is readable in the copy" || ok
out="$(key "$T/pass" verify "$BACKUP" 2>&1)"
[ "$out" = "OK $PUBLIC" ] && ok || bad "verify prints only OK and the public key" "$out"
no_plaintext verify
printf '%s\n' "$(cat "$T/pass")" | /usr/bin/openssl enc -d -aes-256-cbc -pbkdf2 -iter 1000000 -md sha256 \
  -pass stdin -in "$BACKUP" | cmp -s - "$T/keys/key" && ok || bad "the documented openssl command opens the copy"

expect fail "FAIL" "a wrong passphrase" key "$T/wrong-pass" verify "$BACKUP"
no_plaintext "wrong passphrase"
project "$OTHER"
expect fail "FAIL $PUBLIC" "a copy of the wrong key" key "$T/pass" verify "$BACKUP"
no_plaintext "wrong key"
expect fail "did not check out" "backing up the wrong key" key "$T/pass" backup "$T/keys/wrong.enc"
[ ! -e "$T/keys/wrong.enc" ] && ok || bad "a copy of the wrong key was left behind"
rm -f "$T/imported"
expect fail "FAIL" "restoring the wrong key" key "$T/pass" restore "$BACKUP"
[ ! -e "$T/imported" ] && ok || bad "the wrong key was imported"
project "$PUBLIC"

expect fail "already exists" "an existing copy is not replaced" key "$T/pass" backup "$BACKUP"
expect fail "at least 12" "a short passphrase" key "$T/short-pass" backup "$T/keys/short.enc"
[ ! -e "$T/keys/short.enc" ] && ok || bad "a copy was written with a short passphrase"
expect fail "git repository" "inside this repository" key "$T/pass" backup "$REPO/key.enc"
git init -q "$T/other-repo"
expect fail "git repository" "inside another repository" key "$T/pass" backup "$T/other-repo/key.enc"
[ ! -e "$REPO/key.enc" ] && [ ! -e "$T/other-repo/key.enc" ] && ok || bad "a key was written into a repository"
no_plaintext refusals

expect 0 "OK $PUBLIC" "a checked copy is restored" key "$T/pass" restore "$BACKUP"
cmp -s "$T/imported" "$T/keys/key" && ok || bad "generate_keys -f did not get the key"
no_plaintext restore
rm "$T/imported"
expect fail "FAIL" "restore with a wrong passphrase" key "$T/wrong-pass" restore "$BACKUP"
[ ! -e "$T/imported" ] && ok || bad "something was imported with a wrong passphrase"

# The testing override replaces the keychain export.
: >"$T/generate_keys.log"
expect 0 "OK $PUBLIC" "a substituted key file is backed up" \
  env SMARTSPOOL_TEST_KEY_FILE="$T/keys/key" SMARTSPOOL_TEST_PASSPHRASE_FILE="$T/pass" TMPDIR="$T/tmp" \
  SPARKLE_BIN="$T/bin" "$REPO/scripts/signing-key.sh" backup "$T/keys/substituted.enc"
[ ! -s "$T/generate_keys.log" ] && ok || bad "generate_keys ran despite the substitute"
expect fail "" "a damaged copy" bash -c "head -c 40 '$BACKUP' >'$T/keys/cut.enc'; \
  TMPDIR='$T/tmp' SMARTSPOOL_TEST_PASSPHRASE_FILE='$T/pass' '$REPO/scripts/signing-key.sh' verify '$T/keys/cut.enc'"

# The passphrase typed at a real terminal. No environment variable or argument can supply it.
typed() { # <file> <first> <second>
  TMPDIR="$T/tmp" SPARKLE_BIN="$T/bin" /usr/bin/expect -c "
    set timeout 60
    spawn -noecho $REPO/scripts/signing-key.sh backup $1
    expect \"Passphrase for the key copy: \"
    send \"$2\r\"
    expect \"Same passphrase again: \"
    send \"$3\r\"
    expect eof
    exit [lindex [wait] 3]
  "
}
out="$(typed "$T/keys/typed.enc" "typed passphrase 1" "typed passphrase 1" 2>&1)"
status=$?
[ "$status" = 0 ] && [[ "$out" == *"OK $PUBLIC"* ]] && ok || bad "a typed passphrase (status $status)" "$out"
[[ "$out" != *"typed passphrase"* && "$out" != *"$SEED"* ]] && ok || bad "a secret was shown on screen" "$out"
expect fail "passphrases differ" "two different passphrases" typed "$T/keys/differ.enc" "typed passphrase 1" "typed passphrase 2"
[ ! -e "$T/keys/differ.enc" ] && ok || bad "a copy was written although the passphrases differ"
no_plaintext typed

if [ "$FAILURES" = 0 ]; then echo "All $COUNT release checks passed."; else echo "$FAILURES of $COUNT failed." >&2; exit 1; fi
