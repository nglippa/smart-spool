# PrusaSlicer setup

Optional. Without it, drag exported `.gcode` / `.bgcode` files onto SmartSpool.

> Built from PrusaSlicer's source and documentation, and tested by running the helper the way PrusaSlicer
> does. **It has not yet been run from a real PrusaSlicer installation.** After setting it up, export one
> file and check that it appears under Print Jobs.

## Set up

1. Install SmartSpool in **Applications** first; the line below contains its location.
2. In SmartSpool, open **Settings ▸ PrusaSlicer** and press **Copy**.
3. In PrusaSlicer, switch to **Expert** mode.
4. Open **Print Settings ▸ Output options ▸ Post-processing scripts** and paste the line:
   ```
   "/Applications/SmartSpool.app/Contents/Helpers/smartspool-hook"
   ```
5. Save the print profile. Repeat for each print profile you use.

From then on, exporting G-code (or sending it to the printer) adds the job to SmartSpool. If SmartSpool is
closed, the job waits and appears the next time you open it.

## What the helper does and does not do

- Reads the exported file and writes a small note into
  `~/Library/Application Support/SmartSpool/Inbox`.
- Never changes the G-code, never adds printer commands, never changes PrusaSlicer's settings.
- Always reports success, so a problem in SmartSpool cannot block your export. Problems are written to
  `~/Library/Application Support/SmartSpool/hook.log`.
- Records the slicer's estimates. It deducts nothing by itself.

## Turn off or remove

Switch off **Receive jobs from PrusaSlicer** in SmartSpool to pause it. To remove it, delete the line from
each print profile and save. **Do this before deleting SmartSpool**, or PrusaSlicer will fail to export
because the script is missing.

## Limits

- `.3mf` project files contain no filament estimate and are not imported. Export G-code instead.
- Binary G-code is read from its metadata blocks. Heatshrink-compressed metadata blocks are not decoded.
- OrcaSlicer and Bambu Studio files are parsed on a best-effort basis from their documented comment formats
  and have not been tested with real output from those programs.
