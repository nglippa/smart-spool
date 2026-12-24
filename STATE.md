# State

Version 1.0.0 (build 1), 2026-12-24. **Beta. Not ready for release.** Features are frozen.

## Readiness

"Simulated" means a stand-in, not the real thing.

| Area | Status | Evidence or what is missing |
|---|---|---|
| Inventory accounting | **Pass** (automated) | ledger, randomized model, concurrency |
| Crash and interrupted writes | **Pass** (automated) | processes killed mid-write and mid-restore; power loss not tested |
| Independent review | **Pass, with a gap** | two rounds; the fixes for the second were not re-reviewed |
| PrusaSlicer files and hook | **Pass** (real slicer, command line) | not from its window |
| PrusaLink printer status | **Unverified** | simulated only |
| Spreadsheet import | **Unverified** for real use | generated and third-party-library files only |
| Screen-driven tests | **Unverified** | not run since the hardening changes |
| Visual and accessibility | **Unverified** | not reviewed for this build |
| Install and upgrade | **Partial** | files and data checked; app window not launched |
| Signing and notarization | **Fail** | no Developer ID; the DMG is ad-hoc signed |
| Name clearance | **Fail** | an App Store app is called "SmartSpool"; no trademark search |

## Blocking a release
1. Three clean `scripts/test.sh --gui --runs 3` runs, then a visual check.
2. A Developer ID certificate, then `DEVELOPER_ID=… NOTARY_PROFILE=… scripts/release.sh`. Without it a new
   user must approve the app in System Settings.
3. The name.
4. The real spreadsheet and the exact printer model.

## Known limitations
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
