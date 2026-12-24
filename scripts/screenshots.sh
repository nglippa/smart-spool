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
# Dialogs, the inspector, the smallest window and the spreadsheet importer.
shot() {
  local name="$1"; shift
  if [ "$1" = -a ]; then open -n "$@"; else open -n "$APP" "$@"; fi
  sleep 3
  pid="$(pgrep -n -f "$APP/Contents/MacOS/SmartSpool")"
  id="$(window_id "$pid")"
  if [ -n "$id" ]; then screencapture -x -o -l"$id" "$OUT/$name.png"; else echo "no window for $name" >&2; fi
  kill "$pid"
  sleep 1
}
shot inspector-dark --args --demo --screen=library --show=inspector --appearance=dark
shot add-spool-light --args --demo --screen=library --show=add --appearance=light
shot finish-print-light --args --demo --screen=jobs --show=finish --appearance=light
shot labels-light --args --demo --screen=library --show=labels --appearance=light
shot minimum-library-light --args --demo --screen=library --show=inspector --window=860x560 --appearance=light
shot minimum-overview-dark --args --demo --screen=overview --window=860x560 --appearance=dark

sample="$(mktemp -d)/filament inventory.csv"
cat > "$sample" <<'CSV'
My filament,,,,,
Brand,Type,Colour,Weight left (g),Cost,Bought
Prusament,PETG,Orange,640,29.99,2026-03-02
Hatchbox,PLA,White,"1,000",22,2026-05-10
Overture,TPU,Blue,about half,24.99,
CSV
shot spreadsheet-import-light -a "$APP" "$sample" --args --demo --appearance=light
ls "$OUT"
