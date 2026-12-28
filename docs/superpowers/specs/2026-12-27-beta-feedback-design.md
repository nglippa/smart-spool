# 1.2.0: context menus, correcting prints, upgrade safety, import

From the first beta user's feedback, 2026-12-27.

## Correcting and deleting finished prints

The ledger stays append-only. A correction reverses the affected entries and posts new ones in one
transaction.

**The rule:** a weighing (or a remaining amount set by hand, or adding a part-used spool) states what was
physically there. Changing the record of a print that had happened before it cannot change that amount.

For each tool in the print:

| Situation | Effect on the balance |
|---|---|
| Same spool, no count since the print | the difference is applied |
| Same spool, counted since the print | none; only the record changes (confirm) |
| Moved to a spool counted at or after the finish date | that spool: none |
| Moved to a spool counted before the finish date | ask whether the count includes this print |
| Finish date moved across a count | ask again |
| Balance changes and filament was added or removed by hand since | warn: it may count twice (confirm) |
| Not enough filament for the new amount | refuse, nothing changes |

"Counted" is remembered in the ledger as the existing pair of entries (deduction plus an equal "already
included" correction), so later edits, deletions and reopening keep the same answer.

**Preview** runs the real correction and rolls it back. **Apply** refuses if the result no longer matches
what was previewed. Repeating an edit, deletion or restore that already happened does nothing.

**Delete** is soft: the deduction is reversed as above, the print is hidden and can be restored. Restoring
deducts again unless the print's filament was already covered, or the spool was counted after the deletion.

Name and duration are stored on the print, so renaming one of several prints of a file renames only that one.

## Upgrade safety

Bundle identifier and data folder do not change. Schema version 4, so 1.1.0 refuses the data instead of
showing deleted prints as finished. The pre-upgrade copy is written completely before it is given its name,
and never skipped because an older one exists. A failed upgrade says so and leaves the data as it was.

## Menus

One spool menu for gallery, table, inspector and the menu bar. Several selected rows offer only actions that
make sense for several: labels and archive.

## Import

Extends the 1.1.0 import window; see the 2026-12-26 spec.
