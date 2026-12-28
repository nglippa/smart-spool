# Release notes

## 1.2.0 beta (2026-12-28)

From the first beta user's feedback.

**Spools**
- Right-click a spool for every action, including **Record Manual Print** and **Import G-code** with that
  spool already chosen. The same actions are in a **Spool** menu with keyboard shortcuts.

**Prints**
- Finished prints can be edited or deleted, and deleted ones restored. You see what each spool will change to
  before agreeing. A weighing made since the print is respected, so filament is not returned twice.

**Spreadsheet import**
- A sheet with a column for each spool, and prints listed underneath, is read as one spool per column, with
  the amount used added up and the list of prints kept in the spool's notes.
- You see your own sheet and choose what each column is. Cells can be pasted straight from Google Sheets,
  Excel or Numbers. Choices can be saved and reused.
- It now stops and asks where it used to guess: a column headed just "Weight", a unit that does not fit the
  numbers, an amount left far above the spool's size, a count-of-spools column.

**Updating**
- From this version on, SmartSpool updates itself: it checks once a day and installs when you agree. Getting
  to this version is still one manual download.
- Your inventory stays. The first launch keeps a copy of the old data,
  `SmartSpool-before-upgrade-v3-<date>-<time>.smartspool`.
- Once 1.2.0 has opened the data, 1.1.0 and 1.0.0 will not open it, and they cannot restore 1.2.0 backups.
- macOS may ask you to **Open Anyway** again, and may ask before reading a saved printer password.

**Not yet tried:** a real printer, or the import on the beta user's own Mac. A copy of that user's
spreadsheet (saved as CSV) was checked: every spool's amount matched the sheet's totals.
