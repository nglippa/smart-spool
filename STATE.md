# State

As of 2026-12-28. Version 1.2.0 (build 4), **built and committed locally; not pushed or published.** The
public download is still 1.1.0. It is not ready to be relied on: no real printer has been tried, nothing has
been delivered from GitHub, and the app is not signed by Apple.

## Where things are

| What | Where |
|---|---|
| Source | branch `spoollore-macos-filament-app`, ahead of GitHub's `main` |
| New disk image | `dist/SmartSpool-1.2.0-unsigned-dev.dmg`, about 8 MB, universal (arm64 and x86_64), ad-hoc signed, not notarized |
| SHA-256 | `b5f3811bfbeda9447aa4b69b53f57301a1cc5de995961a4023d6232654299c43` |
| Public download | [1.1.0 beta release](https://github.com/nglippa/smart-spool/releases/tag/v1.1.0-beta.1) |

The image includes [docs/INSTALL.md](docs/INSTALL.md) as "Read Me First". `scripts/release.sh` rebuilds it
into `dist/`, which is not in the repository. What changed: [docs/RELEASE_NOTES.md](docs/RELEASE_NOTES.md).

## In-app updates

1.2.0 (build 4) updates itself with Sparkle from `appcast.xml` on `main`. **That file does not exist yet**, so
until a release is published a manual check reports an error. There is one channel: GitHub's "pre-release" tick
changes nothing. The signed feed for this image is `dist/appcast-v1.2.0-beta.1.xml`. An encrypted copy of
the signing key was made on 2026-12-28; restoring from it has not been tried. The staged steps for publishing:
[docs/RELEASING.md](docs/RELEASING.md).

## New in 1.2.0

From the first beta user's feedback: spool context menus and a Spool menu; editing, deleting and restoring
finished prints with a preview of each spool's change; a visual column-mapping import with paste from a
spreadsheet; upgrade protection. Design:
[docs/superpowers/specs/2026-12-27-beta-feedback-design.md](docs/superpowers/specs/2026-12-27-beta-feedback-design.md).

**The beta user's spreadsheet** has a column group per spool with prints listed underneath, which the importer
now reads as one spool per group. A CSV copy of it gave every spool an amount matching the sheet's totals,
checked outside the repository; tests use made-up values in the same layout. Not yet done by the user, or from
an `.xlsx` of the real file. Spools without a size in their name are assumed to be 1 kg. Further printer
integrations are postponed until this feedback is settled.

## What it does
Spool inventory with an append-only ledger (no double deductions, nothing below zero), G-code, bgcode and
sliced `.3mf` import, a post-processing helper for PrusaSlicer and Orca-Flashforge, read-only status from
PrusaLink and Flashforge Adventurer 5M / 5M Pro printers, spreadsheet import, QR labels, backup and restore.
Data stays on the Mac.

Flashforge support was added after the feature freeze, at the owner's request. Development has stopped.
**Next is user acceptance testing.**

## Readiness

"Simulated" means a stand-in, not the real thing.

| Area | Status | Evidence or what is missing |
|---|---|---|
| Automated tests | **Pass**, with a gap | 346 package and 4 app tests. All 22 app screen tests (across two runs) and 5 update-window tests have passed |
| Inventory accounting | **Pass** (automated) | ledger, randomized model, simulated physical spools, concurrency |
| Crash, damaged data, restore | **Pass** (automated, restore also by hand) | power loss not tested |
| Independent review | **Gap** | corrections, upgrades and import reviewed for 1.2.0; the last fixes and all Flashforge code were not reviewed again |
| PrusaSlicer | **Pass** (real slicer 2.9.8, window and command line) | sending to a printer not tried |
| Orca-Flashforge files | **Pass** (real slicer 1.6.1, command line) | its window was not driven |
| Visual | **Reviewed** | earlier screens on screen; Flashforge screens from offscreen renders |
| Accessibility | **Unverified** | no VoiceOver, keyboard-only or large-text check by a person |
| Install from DMG | **Pass on this Mac** (earlier build) | not a browser download, a second Mac or Intel hardware |
| In-app updates | **Partial** | update, failure and window tests pass with test copies; GitHub delivery not tried |
| Update from 1.0.0 and 1.1.0 | **Pass on this Mac** (scripted) | records and balances identical; not dragged onto Applications, no second Mac |
| PrusaLink printer status | **Unverified** | simulated only; no real printer |
| Flashforge printer status | **Unverified** | simulated only; no real printer |
| Spreadsheet import | **Pass** for a copy of the beta user's sheet (scripted); **unverified** by a person | amounts match its totals; otherwise made-up files; screens from offscreen renders |
| Signing and notarization | **Fail** | no Developer ID |
| Name clearance | **Fail** | an App Store app is called "SmartSpool"; no trademark search |

Details of each check: [TESTING.md](TESTING.md).

## Acceptance testing

1. Optionally, one complete screen run on the final build: `scripts/test.sh --gui` (needs your password, an
   unlocked screen and no input).
2. Publish in the stages in [docs/RELEASING.md](docs/RELEASING.md).
3. Import the real spreadsheet on that Mac, and weigh a few spools against the result.
4. Connect the 5M Pro (LAN Only mode, serial number, Printer ID) and follow the checks at the end of
   [docs/FLASHFORGE.md](docs/FLASHFORGE.md).
5. Print something, record it, correct it, and check the number.

## Open items

Before calling it a release:
1. Acceptance testing above, on the real printer and spreadsheet.
2. A Developer ID certificate, then `DEVELOPER_ID=… NOTARY_PROFILE=… scripts/release.sh`.
3. A name that is clear to use.

Repository housekeeping:
- No license, so others may read the code but have no permission to reuse it.
- The Printers and Settings screenshots in `docs/screenshots` predate Flashforge support, and the Settings
  ones show a local build folder path.

## Known limitations
Full statement for users: [docs/LIMITATIONS.md](docs/LIMITATIONS.md).

- Printers: PrusaLink and Flashforge Adventurer 5M / 5M Pro only. Prusa Connect has no public API.
  MK2.5/MK3 need PrusaLink on a Raspberry Pi.
- Flashforge needs LAN Only mode, which turns off its cloud and app. Orca-Flashforge's Print and Send do not
  run the helper; only G-code export does (read from its source, not observed).
- The app must be open to notice a finished print. Printer model is often not reported.
- A `.3mf` is imported only when sliced and holding one plate. Heatshrink-compressed bgcode metadata is not
  decoded. Zip64 `.xlsx` is rejected.
- Once 1.2.0 has opened the data, older versions refuse it.
- A lone `1.234` in a price column is read as a decimal. A weight of `2.345` typed as text in a CSV is read
  as 2345 g, with a warning.
- A count (weighing or set remaining) cannot be undone once later records depend on it; count again.
- Remaining amounts set by hand in builds before 2026-12-24 are not treated as counts.
- No phone app, NFC or cloud sync.

## Decisions worth knowing
SQLite instead of SwiftData, and no sandbox: reasons in [ARCHITECTURE.md](ARCHITECTURE.md).

Finished prints are still confirmed by hand. Deducting automatically is not offered until completion
detection has been watched on a real printer.
