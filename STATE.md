# State

Version 1.0.0 (build 1), 2026-12-25. **Beta. Not ready for release.** Flashforge support was added after the
feature freeze, at the owner's request.

## Readiness

"Simulated" means a stand-in, not the real thing.

| Area | Status | Evidence or what is missing |
|---|---|---|
| Inventory accounting | **Pass** (automated) | ledger, randomized model, simulated physical spools, concurrency |
| Crash, damaged data, restore | **Pass** (automated, restore also by hand) | power loss not tested |
| Independent review | **Gap** | three rounds before Flashforge; the last round's fixes and all Flashforge code were not independently reviewed (self-review only) |
| PrusaSlicer | **Pass** (real slicer 2.9.8, window and command line) | sending to a printer not tried |
| Orca-Flashforge files | **Pass** (real slicer 1.6.1, command line) | its window was not driven |
| Screen-driven tests | **Not run since Flashforge** | 10 of 10 three times before it; the Mac was locked afterwards |
| Visual | **Reviewed** | earlier screens on screen; new ones from offscreen renders. Printer and Settings screenshots are from before |
| Accessibility | **Unverified** | no VoiceOver, keyboard-only or large-text check |
| Install from DMG | **Pass on this Mac** (earlier build) | not a downloaded copy, a second Mac, Intel hardware or an update |
| PrusaLink printer status | **Unverified** | simulated only; no real printer |
| Flashforge printer status | **Unverified** | simulated only; no real printer |
| Spreadsheet import | **Unverified** for real use | generated and third-party-library files only |
| Signing and notarization | **Fail** | no Developer ID; the DMG is ad-hoc signed |
| Name clearance | **Fail** | an App Store app is called "SmartSpool"; no trademark search |

Development has stopped. Next is user acceptance testing.

## Build for acceptance testing
`dist/SmartSpool-1.0.0-unsigned-dev.dmg`, universal (arm64 and x86_64), ad-hoc signed, not notarized.
SHA-256 `7dda3f65fc6906b199c5373220185cc677a587b61165183633a4eb088b3fece7`, built from the code committed
with this file. The DMG includes [docs/INSTALL.md](docs/INSTALL.md) as "Read Me First".

To try in acceptance testing:
1. Run `scripts/test.sh --gui --runs 3` with the Mac unlocked.
2. Install from the DMG and approve it in System Settings (not tested: that prompt on a downloaded copy).
3. Import the real spreadsheet and compare a few spools with a scale.
4. Connect the 5M Pro and follow the checks at the end of [docs/FLASHFORGE.md](docs/FLASHFORGE.md).
5. Print something, record it, and check the number.

## Blocking a public release
1. A Developer ID certificate, then `DEVELOPER_ID=… NOTARY_PROFILE=… scripts/release.sh`. Without it a new
   user must approve the app in System Settings.
2. The name.
3. The real spreadsheet, and a real Flashforge 5M Pro.

## Known limitations
Full statement for users: [docs/LIMITATIONS.md](docs/LIMITATIONS.md).

- Printers: PrusaLink and Flashforge Adventurer 5M / 5M Pro only. Prusa Connect has no public API.
  MK2.5/MK3 need PrusaLink on a Raspberry Pi.
- Flashforge needs LAN Only mode, which turns off its cloud and app. Orca-Flashforge's Print and Send do not
  run the helper; only G-code export does.
- The app must be open to notice a finished print. Printer model is often not reported.
- A `.3mf` is imported only when sliced and holding one plate. Heatshrink-compressed bgcode metadata is not
  decoded. Zip64 `.xlsx` is rejected.
- A lone `1.234` in a price column is read as a decimal. A weight of `2.345` typed as text in a CSV is read
  as 2345 g, with a warning.
- A count (weighing or set remaining) cannot be undone once later records depend on it; count again.
- Remaining amounts set by hand in builds before 2026-12-24 are not treated as counts.
- No phone app, NFC or cloud sync.

## Decisions worth knowing
SQLite instead of SwiftData, and no sandbox: reasons in ARCHITECTURE.md.

Finished prints are still confirmed by hand. Deducting automatically is not offered until completion
detection has been watched on a real printer.
