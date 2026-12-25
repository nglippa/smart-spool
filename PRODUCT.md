# SmartSpool

*Every spool. Every print. Every gram.* Intelligent filament management for 3D printing, by Lippa Labs.

## Who it is for
First user: someone with a Prusa or Flashforge printer who tracks filament in an Excel workbook. Not a developer. Wants to know
what is on the shelf, what is running out, and whether there is enough for the next print.

## What it replaces
A spreadsheet where remaining weight is typed over by hand, with no history and no way to tell an
estimate from a measurement.

## Jobs to be done
1. Bring the existing spreadsheet in without restructuring it.
2. Add a spool when a box arrives.
3. Import a sliced file, say which spool it used, and confirm the print finished.
4. Weigh a spool when the numbers feel wrong.
5. Find a spool, and know if it is enough, before starting a print.

## Principles
- **Nothing is deducted until the user confirms it.** Slicing and importing are not printing.
- **Numbers are traceable.** Every gram has a ledger entry; corrections add, never erase.
- **Say what is unknown.** Missing metadata, unpriced spools and estimates are labelled.
- **Works alone.** No account, cloud, or printer connection is required.

## Not in this release
Remote printer control, NFC, mobile companion, cloud sync, electricity or labour costing.
