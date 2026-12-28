# Testing

```
scripts/test.sh                  # package tests; nothing appears on screen
scripts/test.sh --gui --runs 3   # also app and screen-driven tests; takes over the Mac
```

For `--gui`, leave the Mac unlocked and untouched. The script refuses a locked screen, keeps the display
awake, stops a run that cannot bring the app forward or lasts over 30 minutes, and keeps logs and an
`.xcresult` (with a window screenshot and element tree for failures) in `build/test-results`.

## Version 1.2.0 (2026-12-28, Apple silicon)

| Suite | Result |
|---|---|
| Package tests | all 346 pass |
| Release script checks (`scripts/test-release-checks.sh`) | 58 of 58 |
| App tests (4) | 4 of 4, once, against a temporary folder |
| Screen-driven tests (22) | all 22 have passed, across two runs; see below |
| Update-window tests (5) | 5 of 5 in one run |

**Screen runs.** The first stopped at the old 15-minute limit with 16 passed and 3 failed. Two failures were
one real defect: the preview of a print correction gave a screen reader the spool's name without the amounts
(the visible text was right). The third had another window in front of the app. After the fix, those 3 and the
3 not reached passed. The other 16 passed on the build before the fix, which changed only that preview's
screen-reader label and added an identifier to one switch.

The update windows were driven on throwaway copies: the scheduled alert, **Check for Updates…**, the Settings
switch, a manual check with automatic checks off, and **Install Update** through relaunch as the newer build.

**The beta user's spreadsheet.** A CSV copy was run through the import code (not the window): 15 spools,
each remaining amount equal to 1 kg less the sheet's own total, saved to a temporary inventory with those
balances. Pasting the same cells gave the same result, and importing it again added nothing. The file is not
in the repository.

**In-app updates.** With throwaway copies (their own bundle ID, data folder and a feed served from this Mac,
signed with a throwaway key), set to install without a click. Build 4 updated to build 5 on quit, including
when the copy was in `/Applications` (it then launched, with no quarantine mark and no App Management
refusal) and when its feed was changed with the `SUFeedURL` preference. Each failure below left build 4
intact with identical records:

| Failure | Retried afterwards |
|---|---|
| No server, feed 404, server error, image 404 | |
| Download cut off; truncated image | updated |
| Installer process killed | updated |
| App quit while downloading | |
| Damaged image; a valid image that was not the signed one (refused) | |
| Disk too small to install; app run from a read-only image | |

With automatic checks off, a launch made no request. Gatekeeper's assessment rejects the app, as for any
unsigned build; the updater's copy carries no quarantine mark, so no prompt is expected, but that has not been
seen on a Mac that first installed by browser download. Sparkle's windows are covered by the screen runs above
(`scripts/test-update-ui.sh`).

**Signing.** The release image was signed with the real key. `scripts/verify-release.sh` passed all 15 checks
(versions, build, tag name, address, length, signature), and the signature fails with one bit changed.
An encrypted key backup was made and checked against the app's key; restoring it has not been tried.

**Delivery from GitHub.** After publishing, a throwaway copy labelled 1.1.9 read the live feed, downloaded
1.2.0 from the release, verified it and installed it on quit. The installed program is byte-identical to the
published one, and it upgraded a populated, made-up 1.1.0 inventory with identical records. The copy was set to
install without a click; the clicks are covered by the update-window tests. Not tried: a first install by
browser download, with its **Open Anyway** prompt.

**Failed upgrade.** On a volume too full for the safety copy, the released 1.2.0 left the 1.1.0 inventory
exactly as it was; with room freed it upgraded, and 1.1.0 opened the safety copy with identical records,
balances and print history.

**Updating an installation.** The released 1.0.0 and 1.1.0 apps were each copied from their disk images,
launched on a populated, made-up inventory, then replaced by 1.2.0 from its disk image and launched again.
All 40 records and every balance were identical, the database passed SQLite's integrity check, saved import
choices were untouched and the pre-upgrade copy was there. This was a scripted copy and launch in a temporary
folder, not a drag onto Applications, and not a second Mac. The package tests also cover a migration that
fails, one cut off half way, restoring older backups, and fixtures written by each released version's code.

**Review.** Codex reviewed the print corrections and upgrade safety; its eight findings are fixed with tests.
It then hit its usage limit, so a second Claude model reviewed the importer and the corrections. It found no
double deduction or refund in 8,000 generated sequences, and eight defects (wrong or lost import amounts, a
scale tick that would not clear), all fixed with tests. The reader for the column-per-spool layout was then
reviewed the same way; its six findings (wrong amounts once the sheet grows) are fixed with tests. **Neither
set of fixes has been reviewed again.**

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
- [ ] One uninterrupted run of all the screen-driven tests on 1.2.0.
- [ ] Right-click menus, editing and deleting a print, and pasting cells, by hand.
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
