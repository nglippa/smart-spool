# Testing

```
scripts/test.sh                  # package tests; nothing appears on screen
scripts/test.sh --gui --runs 3   # also app and screen-driven tests; takes over the Mac
```

For `--gui`, leave the Mac unlocked and untouched. The script refuses a locked screen, keeps the display
awake, stops a run that cannot bring the app forward or lasts over 15 minutes, and keeps logs and an
`.xcresult` (with a window screenshot and element tree for failures) in `build/test-results`.

## Measured (2026-12-24, macOS 27.2, Apple silicon, Xcode 27.2)

| Suite | Result |
|---|---|
| Package tests | all 131 pass |
| App tests (4) | passed before the hardening changes; **not rerun since** |
| Screen-driven tests (now 10) | compile; **not run since the hardening changes** |

The package tests include 40 random seeds of 250 operations checked against a separately written model of
the accounting rules; 60 concurrent completions of one print across two connections; processes killed while
writing and while restoring; and files from real PrusaSlicer builds. Planted bugs in a copy of the code were
caught by the tests in 6 of 8 cases; one miss was then covered, the other is a startup timing retry.

## Why the screen-driven suite used to hang

The display slept and the Mac locked shortly before a run started. Every test then failed to bring the app
forward and the runner stalled during teardown (why teardown stalled is unknown). The script now checks for
this. Earlier partial failures happened while the Mac was in use.

## Upgrade and install

- A database and backup made by the previous version (102ca73) open, reopen a print and restore correctly.
- The DMG mounts; the app copied to a path with spaces verifies its signature, is universal, links only
  system libraries and contains no developer or Homebrew paths. Its hook runs on arm64 and under Rosetta.
- First launch, relaunch and upgrade **of the app window** have not been checked for this build.

## Still to verify by hand

- [ ] Three clean `scripts/test.sh --gui` runs.
- [ ] Every screen and dialog of this build, light and dark (`docs/screenshots/` predate the new question
      and recovery button).
- [ ] The post-processing line from PrusaSlicer's window.
- [ ] A real Prusa printer over PrusaLink: print, finish, cancel, power-cycle, leave the network.
- [ ] The real spreadsheet ([docs/SPREADSHEET_MIGRATION.md](docs/SPREADSHEET_MIGRATION.md)).
- [ ] A spreadsheet saved by Microsoft Excel.
- [ ] Printed QR labels with a real scanner; print size.
- [ ] A second Mac from a downloaded DMG (Gatekeeper), and a real Intel Mac.
- [ ] VoiceOver and keyboard-only use by a person; larger text sizes.

## Test data

Fixtures were made for this project: hand-written samples, G-code sliced by PrusaSlicer from a generated
cube, and workbooks written by openpyxl and XlsxWriter. No real printer is contacted.
