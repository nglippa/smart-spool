# Moving from the spreadsheet, and checking it worked

Do this once, with the spreadsheet you actually use. The spreadsheet is only read, never changed.

## Before

1. Save a copy of the spreadsheet somewhere safe, dated.
2. Note four numbers: how many spools you own, the total grams remaining, the total original grams, and the
   total spent. A `=SUM()` at the bottom of each column will do; a row labelled "Total" is left out of the
   import.
3. Weigh two or three spools and write the results down. These are your spot checks.

## Import

1. **File ▸ Import Spreadsheet…** and choose the file, or copy the cells and press **Paste From
   Spreadsheet**.
   If your sheet has a column for each spool, SmartSpool shows one row per spool. Check each spool's "Used"
   figure against your totals row.
2. Check the worksheet, the heading row and the choice above every column. A column headed only "Spool
   Weight" can mean the full roll or the empty reel, so SmartSpool asks.
3. Answer the weight unit and check the date order.
4. In the preview, read each note. "Assuming 1 kg" means a spool's original weight was not found.
5. Fix or leave out every row with a problem, and check that the rows left out as totals or headings are not
   spools.
6. On the last step, compare the spool count and filament left with your four numbers, then press **Import**.

## Reconcile

1. **File ▸ Export Inventory…** and open the export next to your copy.
2. Compare the four numbers. They should match exactly; weights are kept to the milligram.
3. Compare ten rows picked from across the sheet, including the first, the last, any part-used spool and
   any with a quantity above one.
4. If anything differs, use **Settings ▸ Spreadsheets and export ▸ Undo**, correct the column match or
   the copy, and import again. Undo keeps any spool you have used since, so reconcile before recording
   prints.

## The first week

Keep updating the spreadsheet as before. At the end of the week:

1. Compare total remaining grams in both.
2. For each difference, open the spool's history in SmartSpool. Every change is listed with its reason.
3. Weigh the spools that disagree. The scale decides.
4. Stop using the spreadsheet only when a week passes with no difference you cannot explain.

## If SmartSpool asks "When did this print finish?"

That means the spool was weighed, set by hand, or added part-used, and SmartSpool cannot tell whether the
print happened before or after. The question shows that date and the amount. If the print was already
finished by then, choose the **Before…: subtract nothing** answer.
Otherwise choose the **After…: subtract** one.

Right after importing, every part-used spool counts as "added part-used", so expect the question for
prints you made before the move.
