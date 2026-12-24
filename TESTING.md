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
| Package tests | all 152 pass |
| App tests (4) | 4 of 4 in each of three consecutive runs |
| Screen-driven tests (10) | 10 of 10 in each of three consecutive runs |

The package tests include seeded runs of random operations checked against a separately written model of the
accounting rules; histories of simulated physical spools (weighing, printing, undoing, mistakes, hand
planning, roll-size edits) where the record must match the shelf; 60 concurrent completions of one print
across two connections; processes killed while writing and while restoring; databases with every page zeroed
or overwritten, truncated, missing or empty, and damaged backups; and files from real PrusaSlicer builds.
The physical-spool search was also run once for 60,000 to 200,000 histories (`SMARTSPOOL_HISTORIES`). Nine
defects reintroduced in a copy of the code were all caught.

One attempt before the final runs failed three screen tests: the library had been left in table view, and the
tests click in the grid. That choice is a Mac preference, which the test data folder does not isolate; the
tests now ask for the grid themselves.

## Why the screen-driven suite used to hang

The display slept and the Mac locked shortly before a run started. Every test then failed to bring the app
forward and the runner stalled during teardown (why teardown stalled is unknown). The script now checks for
this. Earlier partial failures happened while the Mac was in use.

## Checked by hand, in the app installed from the DMG

With a throwaway data folder (`SMARTSPOOL_DATA_DIR`), on the Mac that built it:

- First launch, spreadsheet import, quit, relaunch: the spools were still there.
- Weighing, the adjust and record-print dialogs, the "When did this print finish?" question, adding a printer.
- A database with its second half overwritten: SmartSpool said so, restored a backup, and kept the damaged
  file byte for byte. A deleted database: offered a restore rather than starting empty.
- PrusaSlicer 2.9.8's window: line pasted, profile saved, G-code exported, job received (app open and closed).
- Screenshots of the main screens, light and dark, and the smallest window. Also the lower halves of
  Settings, Analytics and the spool form, the spool menu, and a printer with a status (stand-in program).
- Opening a sliced file while SmartSpool was closed: the window appeared with the job.

This found and led to fixes for: example text that read as filled-in fields, an off-centre welcome screen, an
unreadable name on the backup made before an import, and a job arriving from PrusaSlicer showing a row with
its status and grams cut off.

An older check still stands: a database made by commit 102ca73 opens, reopens a print and restores.

## Still to verify

- [ ] A real Prusa printer over PrusaLink: print, finish, cancel, power-cycle, leave the network.
- [ ] The real spreadsheet ([docs/SPREADSHEET_MIGRATION.md](docs/SPREADSHEET_MIGRATION.md)).
- [ ] A spreadsheet saved by Microsoft Excel.
- [ ] Printed QR labels with a real scanner; print size.
- [ ] A second Mac from a downloaded DMG (Gatekeeper), and a real Intel Mac.
- [ ] Updating an installed copy by dragging a newer version onto Applications.
- [ ] VoiceOver and keyboard-only use by a person; larger text sizes.

## Test data

Fixtures were made for this project: hand-written samples, G-code sliced by PrusaSlicer from a generated
cube, and workbooks written by openpyxl and XlsxWriter. No real printer is contacted.
