# Using SmartSpool

## Bring in your spreadsheet

Choose **File ▸ Import Spreadsheet…** (⇧⌘I), or drag the file onto the window. `.xlsx` and `.csv` work.
Your headings do not have to match anything, and the file is only read, never changed.

**Getting a file.** Google Sheets: **File ▸ Download ▸ Microsoft Excel (.xlsx)** or **Comma-separated
values (.csv)**. Excel: **File ▸ Save As**. Numbers: **File ▸ Export To**.

**Or skip the file.** Select the cells in your spreadsheet, headings included, copy them, then press
**Paste From Spreadsheet** (⌘V) on the first step. Everything after that is the same.

**A sheet with a column for each spool** also works: the spool's name as a heading, **Weight** beside it
(and **Length** if you like), one print per line underneath, and totals at the bottom. SmartSpool shows it as
one row per spool, with the amount used added up from your entries. A size written in the name, such as
"(1kg)", is the full size; without one, you are asked to accept the assumed size. Your list of prints is kept
in each spool's notes, not in Print History, because it has no dates. Label the bottom row **Totals**. If a
figure under the totals does not fit, SmartSpool asks you how much that spool has used instead of guessing.
Untick **Show one row per spool** to see the sheet as it is. Import the sheet once: afterwards, record new
prints in SmartSpool.

The import goes one step at a time. **Back** keeps what you chose, and nothing is added until the last step.

1. **Choose the file**, or paste. **Help with spreadsheet formatting** shows an example and saves a blank or
   filled-in template as CSV or Excel.
2. **Check the table and columns.** You see your own sheet, row numbers and all. Above each column, say what
   it is or **Don't import**. If SmartSpool picked the wrong worksheet or heading row, change it here; you
   can also set the first and last data row and untick rows. A weight column can have its own unit. A
   heading such as just "Weight" could mean several things, so SmartSpool asks.
3. **Check a few details.** Say what the weights are measured in if the file does not. Set the currency and
   date order, the full spool size, what an empty reel weighs if your weights include it, and anything to
   use for rows that have no maker, location or diameter.
4. **Preview.** A row with a problem says which cell, what it says and what to type instead. Fix it there, or
   leave it out. Totals and repeated headings are left out; tick **Import this row anyway** if one is a spool.
5. **Confirm.** Check the number of spools, the original weight and the filament left, then tick what you
   accept: a full-spool size SmartSpool had to assume, spools arriving full because nothing says otherwise,
   and rows being skipped. Then press **Import**. A backup is made first.

Only the material is required: a column for it, a product name containing it ("PLA Basic"), or one material
typed for all rows.

**Save These Choices…** on the confirm step keeps your choices under a name. For a similar sheet, pick them
from the saved choices on the second step; SmartSpool says so if they no longer fit.

Replacing an existing spreadsheet? Follow [SPREADSHEET_MIGRATION.md](SPREADSHEET_MIGRATION.md).

To take an import back: **Settings ▸ Spreadsheets and export ▸ Undo**. Spools you have used since are kept.
Keep your spreadsheet until you trust the numbers here.

## Actions for a spool

Control-click (right-click) a spool, in the gallery or the table: **Record Manual Print…**, **Import
G-code…**, **Weigh Spool…**, **Adjust…**, **Edit Spool…**, **View Print History**, **Duplicate Spool…**,
**Print Label…** and **Archive Spool**. The same actions are in the **Spool** menu at the top of the screen,
with keyboard shortcuts, for the selected spool. Select several rows in the table to print labels for, or
archive, all of them.

Recording a print or importing G-code from a spool chooses that spool for you. A file that uses several
tools still asks which spool feeds each.

## Add a spool

Press ⌘N. Only the material is essential. Fill in **Remaining now** for a part-used spool, and **Empty
spool weight** if you want to check spools on a kitchen scale later. Bought three of the same filament?
Add one, then choose **Duplicate Spool…** from the spool's menu, so each reel has its own record.

## Weigh a spool

Select it and press **Weigh…**. Type what the scale shows with the spool on it. SmartSpool subtracts the
empty spool and records the difference. This is the most reliable way to keep the numbers honest.

## Record a print

**From a sliced file:** drag the `.gcode`, `.bgcode` or `.gcode.3mf` file onto the window, or press ⌘O (see
[PRUSASLICER.md](PRUSASLICER.md) or [FLASHFORGE.md](FLASHFORGE.md) to have this happen automatically). The job appears under **Print Jobs**.
Importing a file deducts nothing. When the print is over, press **Completed…**, **Failed…** or
**Canceled…**, choose the spool for each tool, check the amounts and press **Record and Deduct**. For a
failed or cancelled print, enter what was actually used.

**By hand:** press ⇧⌘N, or control-click the spool and choose **Record Manual Print…**.

**Printing the same file again:** open **Print History**, control-click the print, choose **Print Again**.

## Fix a mistake

**A finished print.** In **Print History**, double-click it (or press **Edit**) to change its name, outcome,
finish date, print time, note, spool or the grams used. **Delete** removes it and returns the filament.
Before anything happens you see each spool's amount before and after. Deleted prints are listed under
**Deleted**, where **Restore…** brings one back.

A weighing made after a print outranks it: the scale already saw what that print used, so correcting or
deleting the print changes its record and leaves the amount alone. SmartSpool says so and asks you to
confirm. It also warns you if you had already adjusted the spool by hand, so you do not correct twice.

Nothing is erased underneath: every correction is added to the spool's history. **Undo and Reopen…** still
takes a print back to Print Jobs.

**A weighing or adjustment.** In a spool's history you can reverse it, as long as nothing recorded since
depends on it; otherwise weigh the spool or set the remaining weight again.

Weighing a spool, setting its remaining weight, or adding it part-used is a count of what is really there.
If a print you record might already be part of that count, SmartSpool asks **When did this print finish?**
and will not guess: **Before I weighed it** subtracts nothing,
**After I weighed it** subtracts the amount.

Limits of printer connections and of automatic tracking: [LIMITATIONS.md](LIMITATIONS.md).

## Labels

Choose **Print Label…** from a spool's menu for one QR label, or press **Print Labels** in the toolbar for every
spool currently shown (filter first to narrow it). Save as PDF, print, or save a single label as PNG. A 2D barcode scanner that types like a keyboard can scan a label into the library's search field.
Scanning a label with a phone does not open anything, because there is no phone app.

## Printers (optional)

**Printers ▸ Add Printer** connects to a Prusa printer (PrusaLink address and password or API key) or a
Flashforge Adventurer 5M / 5M Pro (address, serial number and Printer ID; see [FLASHFORGE.md](FLASHFORGE.md)).
SmartSpool only reads status; it never controls the printer. When a print finishes it shows a suggestion, and
nothing is deducted until you confirm. If no print job matches, **Record It…** creates one from the report.
The app has to be open to notice.

## Keeping your data safe

- SmartSpool makes one backup a day when you open it and keeps 30 (**Settings ▸ Backup**).
- **Back Up Now…** writes a single file. Put a copy somewhere other than this Mac now and then.
- **Restore…** replaces everything with a backup, after saving the current data.
- If the inventory is damaged or has gone missing, SmartSpool says so when it opens and offers
  **Restore from Backup…**. The damaged files are kept beside the new one. For a missing inventory you can
  also choose **Start an Empty Inventory**.
- Your data is in `~/Library/Application Support/SmartSpool`. Removing or updating the app leaves it alone.
- **Updating:** SmartSpool checks once a day and offers new versions; **SmartSpool ▸ Check for Updates…**
  looks now, and **Settings ▸ Updates** turns the daily check off. The first launch of a
  version that changes how data is stored keeps a copy, `SmartSpool-before-upgrade-v…-<date>-<time>.smartspool`, in that
  folder. Going back to an older version is not supported once that has happened.

## Archive or remove

**Archive** hides a finished spool and keeps it on record. **Remove from Inventory** is for a spool added by
mistake: it leaves inventory and totals, though prints made from it stay in your history.
