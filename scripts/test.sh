#!/bin/bash
# Runs every automated test: package unit tests, app tests and UI tests (simulated printer).
# The UI tests take over the keyboard and pointer for a few minutes.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

command -v xcodegen >/dev/null && xcodegen generate --quiet
swift test --package-path SmartSpoolKit

port_file="$(mktemp)"
python3 scripts/mock-prusalink.py "$port_file" &
mock=$!
trap 'kill "$mock" 2>/dev/null || true; rm -f "$port_file"' EXIT
until [ -s "$port_file" ]; do sleep 0.2; kill -0 "$mock"; done

# xcodebuild passes TEST_RUNNER_* variables to the UI test runner without the prefix.
TEST_RUNNER_SMARTSPOOL_MOCK="127.0.0.1:$(cat "$port_file")" \
  xcodebuild -project SmartSpool.xcodeproj -scheme SmartSpool -derivedDataPath build/dd \
  -only-testing:SmartSpoolAppTests -only-testing:SmartSpoolUITests \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
  -maximum-test-execution-time-allowance 300 test
