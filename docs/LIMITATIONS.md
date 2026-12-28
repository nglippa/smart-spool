# What SmartSpool can and cannot do on its own

## The short version

SmartSpool keeps a record. It has no sensor on any spool and does not measure filament. A number goes down
only when **you** confirm a print, or weigh, adjust or correct a spool. A kitchen scale is the authority.

## Printer connection

**No printer connection has been tested with a real printer.** Both have only been run against stand-in
programs that imitate one.

- **Prusa** over PrusaLink, and **Flashforge Adventurer 5M / 5M Pro** ([FLASHFORGE.md](FLASHFORGE.md)).
  Other brands and models cannot be connected.
- Prusa Connect (the web service) is not supported. MK2.5 and MK3 printers need PrusaLink on a Raspberry Pi.
- A Flashforge printer must be in LAN Only mode, which turns off Flashforge's cloud and phone app.
- SmartSpool only reads. It cannot start, pause, stop or change anything on a printer.
- It looks every 15 seconds, and only while the app is open. A print that starts and ends while SmartSpool
  is closed, or while the Mac is asleep, is not noticed.
- A report from the printer is a **suggestion**. Nothing is deducted until you confirm it.
- If SmartSpool saw a print running and did not see how it ended, it says so. It never assumes success.
- A report is matched to a waiting print only when exactly one has the same file name. Otherwise you choose.
- Flashforge printers give prints no number, so SmartSpool works out whether it is still the same print. If
  a Prusa printer reuses a job number, later reports for that number may not match by themselves.
- The connection is plain HTTP (a PrusaLink address may start with `https://`; a Flashforge may not). Use it
  on your home network.

## Filament tracking

| Where the amount comes from | How far to trust it |
|---|---|
| The slicer's estimate in the file | An estimate. It assumes the profile's density and diameter. |
| What you type | As good as what you typed. |
| Weighing a spool | The best. It depends on the empty-spool weight being right. |

Not counted unless you record it:

- prints you never record, including ones started from a USB stick
- filament used loading, unloading, purging by hand or cleaning a nozzle (**Adjust… ▸ Waste**)
- how much a failed or cancelled print really used: you enter it
- a slicer profile with no filament density gives 0 g, and SmartSpool asks you for the amount

## Weighing and recording in the right order

When you record a print on a spool that was weighed (or set, or added part-used) and the print might be from
before that, SmartSpool asks when the print finished. Answer honestly and the total stays right.

- **Don't weigh a spool while it is printing.** Neither answer would be true. Weigh before or after.
- Record waste **when it happens**. If you weigh a spool and then enter waste from before the weighing, it
  is subtracted twice. The app reminds you on that screen.
- To decide whether to ask, SmartSpool uses the date the slicer wrote in the file. It relies on this Mac's
  clock being right.
- Record a print from the file you actually printed. If you slice or export it **again** after printing and
  weighing, the new file looks newer than the weighing, SmartSpool does not ask, and the print is
  subtracted twice.

## Files

- `.gcode`, `.bgcode` and sliced `.3mf` files holding one plate are read. An unsliced project `.3mf`, or one
  with several plates, is refused with a message. Compressed metadata blocks in `.bgcode` are not decoded.
- Tested with real files from PrusaSlicer 2.9.8 and 2.9.7 and Orca-Flashforge 1.6.1. OrcaSlicer, Bambu Studio
  and other slicers' files are read on a best-effort basis and were never tested with their real output.
- Orca-Flashforge's **Print** and **Send** do not hand the job to SmartSpool; only exporting G-code does.

## Your data

- It is only on this Mac: no phone app, no cloud, no sync between computers.
- Updates work only when SmartSpool is in Applications (or another folder you can write to). Run from the
  disk image or straight from Downloads, it does not say so on its own; **Check for Updates…** does.
- Once a day it downloads the list of versions from GitHub, and the new version when you accept one. Nothing
  about you or your spools is sent. **Settings ▸ Updates** turns this off.
- Once 1.2.0 has opened your inventory, 1.1.0 and 1.0.0 refuse to open it. Going back means restoring the
  `SmartSpool-before-upgrade-v3-<date>` copy, which loses everything recorded since the update.
- Updating keeps the inventory. Because this build is not signed by Apple, macOS may ask again to open it,
  and may ask before it reads a saved printer password. Neither was tried on a second Mac.
- A corrected or deleted print keeps its earlier entries in the spool's history. After a print is corrected,
  a weighing made before that correction can no longer be reversed; weigh again instead.
- Restoring a backup loses everything recorded after that backup was made. Weigh the spools you have used
  since, to bring the numbers back in line.
- If the database is damaged, SmartSpool offers a restore and keeps the damaged files. The newest changes
  in a damaged file may be unrecoverable.
- An older inventory that is damaged may not open in 1.2.0, even with **Open Anyway**: 1.2.0 does not upgrade
  data it cannot first copy and check. The file is left as it was; export from the version you had, or restore
  a backup.

## Spreadsheet import

- Reads `.xlsx`, `.csv` and tab-separated files. Numbers, OpenDocument, old `.xls` and Google Sheets link
  files must be exported first. Zip64 `.xlsx` is rejected.
- Column headings are recognised in English. Any column can still be matched by hand.
- Matching uses fixed rules, so it can be wrong. Check the column and preview steps.
- A sheet with a column group per spool is read as spools, but its prints become text in each spool's notes:
  they are not in Print History and cannot be edited or counted in statistics. The length column is ignored.
  Importing such a sheet again later does not update the amounts of spools already in SmartSpool.
- One table is imported at a time, from one worksheet. A second table beside or below the first, merged
  cells, headings spread over two rows and formulas pulling from other sheets are not supported.
- Pasting brings values only, one range at a time. A quoted cell containing a tab is split. macOS may ask
  before SmartSpool reads the clipboard.
- A first row with no numbers, an unfamiliar material and no amounts can still be mistaken for headings.
  Check "Column headings are on".
- A column headed only "Weight", "Grams" or "Amount" is always asked about. "Full Weight", "Total Weight"
  and "Spool Weight" can be suggested as the full spool size. Check them.
- A row that leaves more than a fifth (and 50 g) over the full size, a spool over 25 kg, or a figure under
  10 with a fraction and no unit in a column of grams, is stopped until you correct it.
- Only cell values are read. Colour, strikethrough and other formatting mean nothing, and hidden rows are
  imported like any other.
- A formula is read as the result the spreadsheet last saved.
- A lone `1.234` in a price column is read as a decimal. A weight of `2.345` typed as text in a CSV is read
  as 2345 g, with a warning. A weight of `1,000` is read as a thousand unless the sheet writes decimals
  with commas.
- Saved choices need column headings and do not remember rows you left out one by one.
