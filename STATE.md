# State

Version 1.0.0 (build 1), 2026-12-24. **Beta. Not ready for release.** Features are frozen.

## Readiness

"Simulated" means a stand-in, not the real thing.

| Area | Status | Evidence or what is missing |
|---|---|---|
| Inventory accounting | **Pass** (automated) | ledger, randomized model, simulated physical spools, concurrency |
| Crash, damaged data, restore | **Pass** (automated, restore also by hand) | power loss not tested |
| Independent review | **Pass, with a gap** | three rounds; the fixes for the last one were not re-reviewed |
| PrusaSlicer | **Pass** (real slicer 2.9.8, window and command line) | sending to a printer not tried |
| Screen-driven tests | **Pass** | 10 of 10 in three consecutive runs (`scripts/test.sh --gui --runs 3`) |
| Visual | **Reviewed** | main screens and dialogs, light and dark, smallest window |
| Accessibility | **Unverified** | no VoiceOver, keyboard-only or large-text check |
| Install from DMG | **Pass on this Mac** | not a downloaded copy, a second Mac, Intel hardware or an update |
| PrusaLink printer status | **Unverified** | simulated only; no real printer |
| Spreadsheet import | **Unverified** for real use | generated and third-party-library files only |
| Signing and notarization | **Fail** | no Developer ID; the DMG is ad-hoc signed |
| Name clearance | **Fail** | an App Store app is called "SmartSpool"; no trademark search |

Development has stopped. Next is user acceptance testing.

## Build for acceptance testing
`dist/SmartSpool-1.0.0-unsigned-dev.dmg`, universal (arm64 and x86_64), ad-hoc signed, not notarized.
SHA-256 `8de5649b9cef83a67668fe28fb989428c6ffb6c1ada542c62a00ece458cdb0ce`, built from the code committed
with this file. The DMG includes [docs/INSTALL.md](docs/INSTALL.md) as "Read Me First".

To try in acceptance testing:
1. Install from the DMG and approve it in System Settings (not tested: that prompt on a downloaded copy).
2. Import the real spreadsheet and compare a few spools with a scale.
3. Print something, record it, and check the number.
4. Say which printer it is.

## Blocking a public release
1. A Developer ID certificate, then `DEVELOPER_ID=… NOTARY_PROFILE=… scripts/release.sh`. Without it a new
   user must approve the app in System Settings.
2. The name.
3. The real spreadsheet and the exact printer model. Flashforge printers cannot be connected.

## Known limitations
Full statement for users: [docs/LIMITATIONS.md](docs/LIMITATIONS.md).

- PrusaLink only; Prusa Connect has no public API. MK2.5/MK3 need PrusaLink on a Raspberry Pi. Other
  brands' printers are not supported.
- The app must be open to notice a finished print. Printer model is often not reported.
- `.3mf` is not imported. Heatshrink-compressed bgcode metadata is not decoded. Zip64 `.xlsx` is rejected.
- A lone `1.234` in a price column is read as a decimal. A weight of `2.345` typed as text in a CSV is read
  as 2345 g, with a warning.
- A count (weighing or set remaining) cannot be undone once later records depend on it; count again.
- Remaining amounts set by hand in builds before 2026-12-24 are not treated as counts.
- No phone app, NFC or cloud sync.

## Decisions worth knowing
SQLite instead of SwiftData, and no sandbox: reasons in ARCHITECTURE.md.
