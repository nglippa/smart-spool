#!/bin/bash
# Runs the automated tests.
#   scripts/test.sh               package tests only; nothing appears on screen
#   scripts/test.sh --gui         also the app and screen-driven tests (simulated printer)
#   scripts/test.sh --gui --runs 3
# --gui takes over the keyboard and pointer for several minutes: leave the Mac unlocked and alone.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

gui=false
runs=1
limit=1800 # seconds for one complete screen-driven run
while [ $# -gt 0 ]; do
  case "$1" in
    --gui) gui=true ;;
    --runs) runs="$2"; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

command -v xcodegen >/dev/null && xcodegen generate --quiet
swift test --package-path SmartSpoolKit
$gui || { echo "Package tests passed. Screen-driven tests were NOT run (use --gui)."; exit 0; }

screen_is_locked() { ioreg -n Root -d1 -a | grep -q CGSSessionScreenIsLocked; }
# Against a locked screen every test fails to activate the app and the runner can hang for hours.
if screen_is_locked; then echo "The screen is locked. Unlock it and run again." >&2; exit 1; fi
# Keep the display from sleeping (and then locking) until this script ends.
caffeinate -d -i -u -w $$ &

xcode=(xcodebuild -project SmartSpool.xcodeproj -scheme SmartSpool -derivedDataPath build/dd
  -only-testing:SmartSpoolAppTests -only-testing:SmartSpoolUITests)
"${xcode[@]}" -quiet build-for-testing

port_file="$(mktemp)"
python3 scripts/mock-prusalink.py "$port_file" &
mock=$!
tests=""
# A stopped run leaves the app open, and the app allows only one copy: close the one built here.
trap 'kill $mock $tests 2>/dev/null || true; pkill -f "$PWD/build/dd/Build/Products/Debug/SmartSpool.app" || true; rm -f "$port_file"' EXIT
trap 'exit 130' INT TERM
for _ in $(seq 100); do [ -s "$port_file" ] && break; sleep 0.1; done
[ -s "$port_file" ] || { echo "The simulated printer did not start." >&2; exit 1; }

mkdir -p build/test-results
for run in $(seq "$runs"); do
  name="build/test-results/$(date +%Y%m%d-%H%M%S)-run$run"
  echo "Screen-driven run $run of $runs (log: $name.log)"
  # xcodebuild passes TEST_RUNNER_* variables to the UI test runner without the prefix.
  TEST_RUNNER_SMARTSPOOL_MOCK="127.0.0.1:$(cat "$port_file")" \
    "${xcode[@]}" -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
    -maximum-test-execution-time-allowance 300 -resultBundlePath "$name.xcresult" \
    test-without-building >"$name.log" 2>&1 &
  tests=$!
  started=$SECONDS
  reason=""
  while kill -0 "$tests" 2>/dev/null; do
    if screen_is_locked; then reason="the screen was locked"
    elif grep -q "Failed to activate application" "$name.log"; then reason="the app could not be brought to the front"
    elif [ $((SECONDS - started)) -gt "$limit" ]; then reason="it took more than $limit seconds"
    fi
    if [ -n "$reason" ]; then
      kill "$tests" 2>/dev/null || true
      break
    fi
    sleep 2
  done
  status=0
  wait "$tests" || status=$?
  tests=""
  grep -E "^Test Case .*(passed|failed)|Executed [0-9]+ tests?|error:" "$name.log" || true
  if [ -n "$reason" ]; then echo "Run $run stopped: $reason." >&2; exit 1; fi
  if [ "$status" -ne 0 ]; then echo "Run $run failed. Details: $name.xcresult" >&2; exit "$status"; fi
done
echo "All $runs screen-driven run(s) passed."
