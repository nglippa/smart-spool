# State

As of 2026-12-25. Version 1.0.0 (build 1). **A beta test build is publicly downloadable. It is not ready to be
relied on:** no real printer and no real spreadsheet has been tried, and it is not signed by Apple.

## Where things are

| What | Where |
|---|---|
| Source | <https://github.com/nglippa/smart-spool> (public, branch `main`) |
| Download | [1.0.0 beta release](https://github.com/nglippa/smart-spool/releases/tag/v1.0.0-beta.1), tag `v1.0.0-beta.1` |
| Disk image | `SmartSpool-1.0.0-unsigned-dev.dmg`, about 5 MB, universal (arm64 and x86_64), ad-hoc signed, not notarized |
| SHA-256 | `7dda3f65fc6906b199c5373220185cc677a587b61165183633a4eb088b3fece7` |
| Built from | the app code in commit e4096a3; only tests and documents have changed since |

The public download was fetched without signing in and matched the checksum. The image includes
[docs/INSTALL.md](docs/INSTALL.md) as "Read Me First". `scripts/release.sh` rebuilds it into `dist/`, which
is not in the repository.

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
| Automated tests | **Pass** | 178 package tests; 4 app and 11 screen-driven tests, three times each |
| Inventory accounting | **Pass** (automated) | ledger, randomized model, simulated physical spools, concurrency |
| Crash, damaged data, restore | **Pass** (automated, restore also by hand) | power loss not tested |
| Independent review | **Gap** | three rounds before Flashforge; the last round's fixes and all Flashforge code were self-reviewed only |
| PrusaSlicer | **Pass** (real slicer 2.9.8, window and command line) | sending to a printer not tried |
| Orca-Flashforge files | **Pass** (real slicer 1.6.1, command line) | its window was not driven |
| Visual | **Reviewed** | earlier screens on screen; Flashforge screens from offscreen renders |
| Accessibility | **Unverified** | no VoiceOver, keyboard-only or large-text check by a person |
| Install from DMG | **Pass on this Mac** (earlier build) | not a browser download, a second Mac, Intel hardware or an update |
| PrusaLink printer status | **Unverified** | simulated only; no real printer |
| Flashforge printer status | **Unverified** | simulated only; no real printer |
| Spreadsheet import | **Unverified** for real use | generated and third-party-library files only |
| Signing and notarization | **Fail** | no Developer ID |
| Name clearance | **Fail** | an App Store app is called "SmartSpool"; no trademark search |

Details of each check: [TESTING.md](TESTING.md).

## Acceptance testing

1. Download the image in a browser, install it, and approve it under System Settings → Privacy & Security.
   That prompt has not been tried on a downloaded copy.
2. Import the real spreadsheet and compare a few spools with a scale.
3. Connect the 5M Pro (LAN Only mode, serial number, Printer ID) and follow the checks at the end of
   [docs/FLASHFORGE.md](docs/FLASHFORGE.md).
4. Print something, record it, and check the number.
5. In Orca-Flashforge, paste the post-processing line from SmartSpool's Settings, then use Export G-code.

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
- A lone `1.234` in a price column is read as a decimal. A weight of `2.345` typed as text in a CSV is read
  as 2345 g, with a warning.
- A count (weighing or set remaining) cannot be undone once later records depend on it; count again.
- Remaining amounts set by hand in builds before 2026-12-24 are not treated as counts.
- No phone app, NFC or cloud sync.

## Decisions worth knowing
SQLite instead of SwiftData, and no sandbox: reasons in [ARCHITECTURE.md](ARCHITECTURE.md).

Finished prints are still confirmed by hand. Deducting automatically is not offered until completion
detection has been watched on a real printer.
