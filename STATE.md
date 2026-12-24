# State

Version 1.0.0 (build 1), 2026-12-24. Feature work for the brief is in place. **Not ready for release**: see
"Blocking".

## Milestones
- [x] **M1 Core** — spools, database-enforced ledger, manual print records, persistence, CSV/XLSX import
  with preview and rollback, export.
- [x] **M2 Slicer** — text and binary G-code import, multi-tool assignment, post-processing helper, print
  lifecycle. Not yet run with a real PrusaSlicer.
- [x] **M3 Printer** — PrusaLink status, Keychain credentials, completion only suggested. Mock server only.
- [ ] **M4 Refinement** — analytics, labels, backup/restore, light/dark review done. Open: one clean UI test
  run; accessibility check by a person.
- [ ] **M5 Distribution** — universal build, unsigned DMG and release script done. Open: Developer ID
  signing and notarization.

## Blocking a release
1. A clean `scripts/test.sh` run (see TESTING.md).
2. A Developer ID certificate, then `DEVELOPER_ID=… NOTARY_PROFILE=… scripts/release.sh`. Without it a new
   user must approve the app in System Settings.
3. The name. An App Store app is already called "SmartSpool"; no trademark search has been done.
4. The manual checks in TESTING.md, above all the real spreadsheet, PrusaSlicer and printer.

## Known limitations
- PrusaLink only; Prusa Connect has no public API. MK2.5/MK3 need PrusaLink on a Raspberry Pi. Other
  brands' printers are not supported.
- The app must be open to notice a finished print. Printer model is often not reported.
- `.3mf` is not imported. Heatshrink-compressed bgcode metadata is not decoded. Zip64 `.xlsx` is rejected.
- A lone `1.234` in a price column is read as a decimal.
- No phone app, NFC or cloud sync.

## Decisions worth knowing
SQLite instead of SwiftData, and no sandbox: reasons in ARCHITECTURE.md.
