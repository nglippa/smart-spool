# Architecture

```
SmartSpool.app (SwiftUI)          smartspool-hook (Contents/Helpers, run by PrusaSlicer)
      │  LibrarySnapshot ▲               │ JSON note
      ▼  async calls     │               ▼
  SmartSpoolKit: InventoryStore (actor) ◀── SlicerInbox
      │            Import · Printer · Core
      ▼
  SQLite   ~/Library/Application Support/SmartSpool/
```

| Part | Contents |
|---|---|
| `App/` | Views, `AppModel` (main actor, observable), printer polling, inbox watching |
| `SmartSpoolKit/…/Core` | Value types, weights, analytics over a snapshot |
| `SmartSpoolKit/…/Store` | SQLite wrapper, migrations, ledger, print lifecycle, backup |
| `SmartSpoolKit/…/Import` | G-code, bgcode, XLSX/CSV reading, column mapping, CSV export |
| `SmartSpoolKit/…/Printer` | PrusaLink client (GET only), state observer, Keychain |
| `SmartSpoolKit/Sources/SmartSpoolHook` | The post-processing helper |

The UI holds a `LibrarySnapshot` value, asks the actor to change something, then reloads the snapshot.
At household scale (hundreds of spools, thousands of entries) this is simpler than observing rows.

## Why SQLite and not SwiftData

The brief allowed either with a documented reason. SmartSpool needs guarantees from the database itself:

- an append-only ledger (triggers reject update and delete);
- a balance that can never go negative (trigger);
- idempotency keys that **fail** on reuse, where SwiftData's unique constraints upsert and would silently
  replace a deduction;
- a consistent single-file backup (`VACUUM INTO`);
- explicit, forward-only migrations (`PRAGMA user_version`, application id `SSPL`).

It uses the system `libsqlite3`; there is no third-party dependency.

## Inventory invariants

1. Weights are integer milligrams (`Grams`). No floating-point drift.
2. Remaining is the sum of a spool's ledger entries. It is never stored separately.
3. Entries are never edited or deleted. Undo appends a reversing entry. A later scale reading wins: reversing
   something older than a weighing keeps the measured balance.
4. Each deduction has a key (`execution:<id>:<revision>:<tool>`), so repeating a request changes nothing.
   Reopening a print bumps the revision.
5. Importing never deducts. Only an explicit completion, failure or cancellation does.
6. A print's deductions for all tools commit together or not at all. So does a print entered by hand
   (job, spool choice and deduction).
7. A print re-recorded on a spool that was weighed afterwards can record the use with no net change.
8. Removing a spool hides it from inventory; its consumption stays in history and analytics.
9. Money is kept per currency and never converted.

## Printer status

`PrintObserver` turns successive PrusaLink readings into events. Completion is reported only when the
printer says `FINISHED` for a job that was seen printing; an idle printer is never treated as success.
Events become suggestions that the user confirms. The client has no way to send commands.

## Security and privacy

- Not sandboxed: PrusaSlicer launches the helper, which must share the app's data folder. Hardened runtime,
  no entitlements, no administrator rights, no background daemon.
- Network use is limited to the printer addresses you add; plain HTTP is permitted for local networking only.
- Printer passwords and API keys are in Keychain (`dev.lippalabs.smartspool.printer`), never in the database
  or backups.
- The helper traps crashes and timeouts and exits 0, and keeps its log under about 64 KB.

## Upgrades

Migrations run at launch after copying the database to `SmartSpool-before-upgrade-vN.smartspool`. Add new
migrations to `Schema.swift`; never edit a shipped one.
