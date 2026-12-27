# Testing

```
scripts/test.sh                  # package tests; nothing appears on screen
scripts/test.sh --gui --runs 3   # also app and screen-driven tests; takes over the Mac
```

For `--gui`, leave the Mac unlocked and untouched. The script refuses a locked screen, keeps the display
awake, stops a run that cannot bring the app forward or lasts over 15 minutes, and keeps logs and an
`.xcresult` (with a window screenshot and element tree for failures) in `build/test-results`.

## Version 1.1.0 (2026-12-26)

| Suite | Result |
|---|---|
| Package tests | all 216 pass |
| App tests (4) | 4 of 4, once |
| Screen-driven tests (14) | each passed at least once on this app code, **never all in one run** |

The first screen run passed 8. Three new tests failed because they handed the app a CSV as Finder would,
which it does not accept; the error boxes left on screen, and other windows in front of the app, failed three
more. After the tests were changed to use the open panel, a second run passed those six. The screen was then
locked partway, and the tests left in that run had all passed in the first.

Spreadsheet import was checked with made-up sheets laid out like Google Sheets, Excel and Numbers exports,
and Google's public sample sheet downloaded as `.xlsx` and CSV (read correctly; it holds no filament data).
The window's steps were rendered to images from a temporary test, and one clean import was driven through to
its summary in demo mode. Nobody has clicked through it by hand.

Codex reviewed the importer for silently wrong balances, twice. All findings are fixed with tests: an
unlabelled empty-reel weight skipped the unit question (the first fix, a minimum reel weight, was not enough),
rows above a later heading row vanished (including one-cell rows), and a price per kilogram was read as a
spool price. The fixes from the second review have not been reviewed again.

## Version 1.0.0 (2026-12-25, macOS 27.2, Apple silicon, Xcode 27.2)

| Suite | Result |
|---|---|
| Package tests | all 178 pass |
| App tests (4) | 4 of 4, three times |
| Screen-driven tests (11) | 11 of 11, three times, against simulated printers |

The first screen run after Flashforge support failed one test: the new one expected "987.6 g" where the app
shows whole grams, "988 g". The expected text was corrected and all three runs then passed.

In these three runs Apple's Metal library logged `MDB_MAP_FULL` while the label tests drew their pages. The
full file is Metal's own shader-cache bookkeeping for this app (about 1 MB), not SmartSpool's data.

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

## Flashforge support

- The client, against a stand-in on 127.0.0.1: one `POST /detail`, odd and missing fields, refusals, a redirect
  that must not carry the check code, an offline printer.
- The print tracker, with 3,000 random days of printing for each of two naming patterns, polled at random
  moments with long gaps: it never reported more finishes of a file than happened.
- From printer status to deducted filament, including a repeated confirmation.
- Real output of Orca-Flashforge 1.6.1 (command-line slice of a 20 mm cube): `.gcode`, sliced `.3mf`, and the
  helper run on the G-code, which was left unchanged.
- New screens rendered to images from a temporary test and inspected, light and dark.

Nothing here touched a real printer, and the Orca-Flashforge window was not driven.

## Still to verify

- [ ] A real Flashforge 5M Pro ([docs/FLASHFORGE.md](docs/FLASHFORGE.md), last section).
- [ ] The post-processing line pasted into Orca-Flashforge's window, then Export G-code.
- [ ] A real Prusa printer over PrusaLink: print, finish, cancel, power-cycle, leave the network.
- [ ] The real spreadsheet ([docs/SPREADSHEET_MIGRATION.md](docs/SPREADSHEET_MIGRATION.md)).
- [ ] One uninterrupted run of all the screen-driven tests on 1.1.0.
- [ ] A click-through of the import window by hand, including drag and drop and saving a template.
- [ ] A spreadsheet exported by Numbers.
- [ ] A spreadsheet saved by Microsoft Excel.
- [ ] Printed QR labels with a real scanner; print size.
- [ ] A second Mac from a downloaded DMG (Gatekeeper), and a real Intel Mac.
- [ ] Updating an installed copy by dragging a newer version onto Applications.
- [ ] VoiceOver and keyboard-only use by a person; larger text sizes.

## Test data

Fixtures were made for this project: hand-written samples, G-code sliced by PrusaSlicer and Orca-Flashforge
from generated cubes, and workbooks written by openpyxl and XlsxWriter. No real printer is contacted.
