#!/bin/bash
# Keeps a passphrase-protected copy of the key that signs updates. Without that key, installed copies of
# SmartSpool can never be updated again.
#
#   scripts/signing-key.sh backup <file>    export from the keychain, encrypt, then verify the copy
#   scripts/signing-key.sh verify <file>    check a copy against SPARKLE_PUBLIC_KEY in project.yml
#   scripts/signing-key.sh restore <file>   put a checked copy back in the keychain
#
# The passphrase is only ever typed at the terminal. The copy is AES-256 encrypted and can also be opened
# without this script:
#   openssl enc -d -aes-256-cbc -pbkdf2 -iter 1000000 -md sha256 -in <file> -out <key file>
#
# Optional: SPARKLE_BIN (folder holding generate_keys). For testing only: SMARTSPOOL_TEST_KEY_FILE is backed
# up instead of the keychain's key, and SMARTSPOOL_TEST_PASSPHRASE_FILE supplies the passphrase.
set +x # Never trace: the passphrase passes through a variable.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SPARKLE_BIN="${SPARKLE_BIN:-$ROOT/build/release/SourcePackages/artifacts/sparkle/Sparkle/bin}"
ACCOUNT=smartspool
OPENSSL=/usr/bin/openssl # Part of macOS, so a copy opens on any Mac.
CIPHER=(-aes-256-cbc -pbkdf2 -iter 1000000 -md sha256)

die() { echo "$*" >&2; exit 1; }
usage() { echo "Usage: scripts/signing-key.sh backup|verify|restore <file>" >&2; exit 2; }
[ $# -eq 2 ] || usage
COMMAND="$1" FILE="$2"
case "$COMMAND" in backup | verify | restore) ;; *) usage ;; esac

WORK=""
cleanup() {
  [ -z "$WORK" ] || rm -rf "$WORK"
  { stty echo </dev/tty; } 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

EXPECTED="$(sed -n 's/^ *SPARKLE_PUBLIC_KEY: *//p' "$ROOT/project.yml" | tr -d "\"'")"
[ -n "$EXPECTED" ] && [ "$EXPECTED" != REPLACE_ME ] || die "project.yml has no SPARKLE_PUBLIC_KEY."

# Unset first: a variable inherited from the environment would stay exported.
unset PASSPHRASE AGAIN
PASSPHRASE="" AGAIN=""
ask() { # <variable> <prompt>
  stty -echo </dev/tty # Before the prompt, so that nothing typed at once is shown.
  printf '%s: ' "$2" >/dev/tty
  IFS= read -rs "$1" </dev/tty || die "No passphrase."
  stty echo </dev/tty
  printf '\n' >/dev/tty
}
read_passphrase() {
  if [ -n "${SMARTSPOOL_TEST_PASSPHRASE_FILE:-}" ]; then
    IFS= read -r PASSPHRASE <"$SMARTSPOOL_TEST_PASSPHRASE_FILE" || true
  else
    { : </dev/tty; } 2>/dev/null || die "Run this in a terminal: the passphrase is typed, never passed in."
    ask PASSPHRASE "Passphrase for the key copy"
  fi
  [ -n "$PASSPHRASE" ] || die "No passphrase."
}

# The passphrase goes down a pipe from a shell builtin, so it is never in an argument list.
openssl_enc() { printf '%s\n' "$PASSPHRASE" | "$OPENSSL" enc "${CIPHER[@]}" -pass stdin "$@"; }

decrypt() { # leaves the key in $WORK/plain
  rm -f "$WORK/plain"
  openssl_enc -d -in "$1" -out "$WORK/plain" 2>/dev/null
}

# Prints OK or FAIL, with the public key of what was in the copy when it could be read.
verify_copy() {
  local found="" status=FAIL
  if decrypt "$1"; then
    if found="$(xcrun swift "$ROOT/scripts/ed25519.swift" check "$WORK/plain" "$EXPECTED" 2>/dev/null)"; then
      status=OK
    fi
  fi
  rm -f "$WORK/plain"
  echo "$status${found:+ $found}"
  [ "$status" = OK ]
}

if [ "$COMMAND" = backup ]; then
  [ ! -e "$FILE" ] && [ ! -L "$FILE" ] || die "$FILE already exists; choose a new name."
  PARENT="$(cd "$(dirname "$FILE")" 2>/dev/null && pwd -P)" || die "No such folder: $(dirname "$FILE")"
  case "$PARENT/" in "$ROOT"/*) die "Keep the key outside the git repository." ;; esac
  if git -C "$PARENT" rev-parse --git-dir >/dev/null 2>&1; then die "Keep the key outside any git repository."; fi
  FILE="$PARENT/$(basename "$FILE")"
else
  [ -f "$FILE" ] || die "No file at $FILE"
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/smartspool-key.XXXXXX")"
read_passphrase

case "$COMMAND" in
  backup)
    [ "${#PASSPHRASE}" -ge 12 ] || die "Use a passphrase of at least 12 characters."
    if [ -z "${SMARTSPOOL_TEST_PASSPHRASE_FILE:-}" ]; then
      ask AGAIN "Same passphrase again"
      [ "$PASSPHRASE" = "$AGAIN" ] || die "The passphrases differ. Nothing was written."
    fi
    if [ -n "${SMARTSPOOL_TEST_KEY_FILE:-}" ]; then
      echo "TEST MODE: copying a key file, not the key in the keychain." >&2
      cp "$SMARTSPOOL_TEST_KEY_FILE" "$WORK/key"
    else
      "$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -x "$WORK/key" >&2 || die "The key could not be exported."
    fi
    [ -s "$WORK/key" ] || die "The key could not be exported."
    openssl_enc -salt -in "$WORK/key" -out "$WORK/encrypted" || die "The key could not be encrypted."
    rm -f "$WORK/key"
    mv -n "$WORK/encrypted" "$FILE"
    [ ! -e "$WORK/encrypted" ] || die "$FILE appeared meanwhile; nothing was replaced."
    if ! verify_copy "$FILE"; then
      rm -f "$FILE"
      die "The copy did not check out against project.yml, so it was removed."
    fi
    ;;
  verify)
    verify_copy "$FILE"
    ;;
  restore)
    decrypt "$FILE" || die "FAIL"
    # Checked first: never import a key the app would reject.
    xcrun swift "$ROOT/scripts/ed25519.swift" check "$WORK/plain" "$EXPECTED" >/dev/null 2>&1 || die "FAIL"
    # Its output is discarded: some of generate_keys' errors repeat what they were given.
    "$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -f "$WORK/plain" >/dev/null 2>&1 ||
      die "generate_keys could not import the key. Is one already in the keychain under '$ACCOUNT'?"
    echo "OK $EXPECTED"
    ;;
esac
