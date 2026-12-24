#!/bin/bash
# Captures every main screen in light and dark from the demo data into docs/screenshots.
# Needs Screen Recording permission for the terminal. Usage: scripts/screenshots.sh path/to/SmartSpool.app
set -euo pipefail
APP="$(cd "${1:?path to SmartSpool.app}" && pwd)"
OUT="$(cd "$(dirname "$0")/.." && pwd)/docs/screenshots"
mkdir -p "$OUT"

window_id() {
  swift - "$1" <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
    let bounds = window[kCGWindowBounds as String] as! [String: CGFloat]
    if bounds["Height"]! > 200 { print(window[kCGWindowNumber as String] as! Int); break }
}
SWIFT
}

for appearance in light dark; do
  for screen in overview library jobs history printers analytics settings; do
    open -n "$APP" --args --demo --screen="$screen" --appearance="$appearance"
    sleep 3
    pid="$(pgrep -n -f "$APP/Contents/MacOS/SmartSpool --demo")"
    id="$(window_id "$pid")"
    if [ -n "$id" ]; then screencapture -x -o -l"$id" "$OUT/$screen-$appearance.png"; else echo "no window for $screen" >&2; fi
    kill "$pid"
    sleep 1
  done
done
ls "$OUT"
