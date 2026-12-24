# State

## Milestones and acceptance criteria
- [ ] **M1 Core** — add/edit/archive spools; ledger invariants enforced by the database; manual print
  recording; data survives relaunch; CSV import (preview, mapping, rollback) and export.
- [ ] **M2 Slicer** — text and binary G-code import; multi-tool assignment; post-processing helper that
  never modifies the file and never fails a slice; full print lifecycle.
- [ ] **M3 Printer** — PrusaLink status with Keychain credentials; completion is only suggested, never
  auto-deducted; verified against a mock server.
- [ ] **M4 Refinement** — analytics, QR labels, backup/restore, accessibility, visual review in light and dark.
- [ ] **M5 Distribution** — universal release build, DMG, install check, release script.

## Progress
- Core domain, SQLite store and 31 ledger/lifecycle/persistence tests: done.
