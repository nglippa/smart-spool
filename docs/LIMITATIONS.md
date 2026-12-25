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
- Restoring a backup loses everything recorded after that backup was made. Weigh the spools you have used
  since, to bring the numbers back in line.
- If the database is damaged, SmartSpool offers a restore and keeps the damaged files. The newest changes
  in a damaged file may be unrecoverable.
