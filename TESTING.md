# Testing

Run everything with `scripts/test.sh`. The UI tests take over the keyboard and pointer, so use the Mac for
nothing else until they finish (about eight minutes), and keep the screen unlocked.

## Results (2026-12-24, macOS 27.2, Apple silicon, Xcode 27.2)

| Suite | What it covers | Result |
|---|---|---|
| Package tests (`SmartSpoolKit`) | ledger, lifecycle, weighing, duplicates, parsers, spreadsheet, backup/restore, printer mock | 90 of 90 pass |
| App tests | QR label decodes to its spool, label pagination, scanned text, typed numbers | 4 of 4 pass |
| UI tests | nine end-to-end workflows in the real app | **no single clean run**, see below |

### UI tests: not yet green in one run

All nine have passed at least once since the last data-integrity fixes, but never all in the same run.

- Run 1: 6 passed, 3 failed; those 3 passed when rerun alone.
- Run 2 (current app code): 4 passed (add and weigh, sheet errors, G-code import, printer suggestions), 5
  failed with missed clicks and keystrokes. The Mac was in use at the time.
- Run 3 (started after the Mac went idle): hung for over five hours and was stopped. The app stayed in the
  background and could not be brought forward. The cause is not established.

A different set failing each time points at the test environment rather than one defect, but that is not
proven. **Get one `scripts/test.sh` run green on an unused, unlocked Mac before release.** Each test is now limited to five
minutes; that limit has not been exercised, and the script has no overall one, so stay nearby.

## Kinds of verification

**Automated:** the suites above.

**Simulated integration:**
- PrusaLink: a local stand-in server (`scripts/mock-prusalink.py` for the UI, an in-process one for the
  package tests). The UI test checks that the app only ever sends `GET`.
- PrusaSlicer: the installed helper was run through a shell the way PrusaSlicer runs post-processing
  scripts. The G-code was byte-identical afterwards, the job was imported, and exporting again did not
  duplicate it. The Intel build of the helper ran under Rosetta.
- Install: the DMG was mounted and the app copied to a folder whose path contains spaces.

**Visual:** every screen in light and dark, the main dialogs, and an 860×560 window, from demo data
(`docs/screenshots/`, `scripts/screenshots.sh`).

**Real hardware or third-party software: none.**

## Still to verify by hand

- [ ] A real PrusaSlicer export with the post-processing line (text and binary G-code, multi-material).
- [ ] A real Prusa printer over PrusaLink: connect, print, finish, cancel, power-cycle, leave the network.
- [ ] The real spreadsheet SmartSpool is meant to replace (keep a copy; compare totals).
- [ ] A spreadsheet saved by Microsoft Excel (tests use files we generated).
- [ ] Printed QR labels read by a real 2D scanner, and the print size on paper.
- [ ] Install on a second Mac from a downloaded DMG (Gatekeeper), and on a real Intel Mac.
- [ ] VoiceOver and keyboard-only use by a person. Text fields are labelled and ⌘1–⌘7 are tested; larger
      text sizes have not been checked.
- [ ] Orca Slicer and Bambu Studio output, if anyone needs them.

## Test data

Fixtures are written for this project (`SmartSpoolKit/Tests/SmartSpoolKitTests/Fixtures`, and generated in
the tests). No real printer is contacted and no printer command is sent.
