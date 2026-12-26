# Using SmartSpool

## Bring in your spreadsheet

Choose **File ▸ Import Spreadsheet…** (⇧⌘I), or drag the file onto the window. `.xlsx` and `.csv` work.
Your headings do not have to match anything, and the file is only read, never changed.

**Getting a file.** Google Sheets: **File ▸ Download ▸ Microsoft Excel (.xlsx)** or **Comma-separated
values (.csv)**. Excel: **File ▸ Save As**. Numbers: **File ▸ Export To**.

The import goes one step at a time. **Back** keeps what you chose, and nothing is added until the last step.

1. **Choose the file.** **Help with spreadsheet formatting** shows an example and saves a blank or filled-in
   template as CSV or Excel.
2. **Find the table.** Pick the worksheet and the row holding the headings, if the choice is wrong. Titles
   above the table are fine.
3. **Match your columns.** Each column says **Matched**, **Suggested, check this**, **Needs your answer** or
   **Not imported**. A heading such as just "Weight" could mean several things, so SmartSpool asks.
4. **Check a few details.** Say what the weights are measured in if the file does not. Set the currency,
   date order, full spool size and, if your weights include the reel, what an empty reel weighs.
5. **Preview.** A row with a problem says which cell, what it says and what to type instead. Fix it there, or
   leave it out. Totals and repeated headings are left out; tick **Import this row anyway** if one is a spool.
6. **Confirm.** Check the number of spools and the filament left, then tick what you accept: spools arriving
   full because nothing says otherwise, and rows being skipped. Then press **Import**. A backup is made first.

Only the material is required: a column for it, a product name containing it ("PLA Basic"), or one material
typed for all rows.

**Save These Choices…** on the confirm step keeps your column matches under a name, offered again when a file
has the same headings.

Replacing an existing spreadsheet? Follow [SPREADSHEET_MIGRATION.md](SPREADSHEET_MIGRATION.md).

To take an import back: **Settings ▸ Spreadsheets and export ▸ Undo**. Spools you have used since are kept.
Keep your spreadsheet until you trust the numbers here.

## Add a spool

Press ⌘N. Only the material is essential. Fill in **Remaining now** for a part-used spool, and **Empty
spool weight** if you want to check spools on a kitchen scale later. Bought three of the same filament?
Add one, then choose **Add Another Like This…** from the spool's menu, so each reel has its own record.

## Weigh a spool

Select it and press **Weigh…**. Type what the scale shows with the spool on it. SmartSpool subtracts the
empty spool and records the difference. This is the most reliable way to keep the numbers honest.

## Record a print

**From a sliced file:** drag the `.gcode`, `.bgcode` or `.gcode.3mf` file onto the window, or press ⌘O (see
[PRUSASLICER.md](PRUSASLICER.md) or [FLASHFORGE.md](FLASHFORGE.md) to have this happen automatically). The job appears under **Print Jobs**.
Importing a file deducts nothing. When the print is over, press **Completed…**, **Failed…** or
**Canceled…**, choose the spool for each tool, check the amounts and press **Record and Deduct**. For a
failed or cancelled print, enter what was actually used.

**By hand:** press ⇧⌘N.

**Printing the same file again:** open **Print History**, control-click the print, choose **Print Again**.

## Fix a mistake

Nothing is erased; corrections are added. In **Print History** you can undo a print and record it again.
In a spool's history you can reverse an adjustment or a weighing, as long as nothing recorded since depends
on it; otherwise weigh the spool or set the remaining weight again.

Weighing a spool, setting its remaining weight, or adding it part-used is a count of what is really there.
If a print you record might already be part of that count, SmartSpool asks **When did this print finish?**
and will not guess: **Before I weighed it** subtracts nothing,
**After I weighed it** subtracts the amount.

Limits of printer connections and of automatic tracking: [LIMITATIONS.md](LIMITATIONS.md).

## Labels

Choose **Label…** from a spool's menu for one QR label, or press **Print Labels** in the toolbar for every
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

## Archive or remove

**Archive** hides a finished spool and keeps it on record. **Remove from Inventory** is for a spool added by
mistake: it leaves inventory and totals, though prints made from it stay in your history.
