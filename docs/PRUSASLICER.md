# PrusaSlicer setup

Optional. Without it, drag exported `.gcode` / `.bgcode` files onto SmartSpool.

> Verified with the official PrusaSlicer 2.9.8. From its window: paste the line, save the profile, export
> G-code, and the job appears in SmartSpool, both while it is open and after it was closed. From the command
> line, with 2.9.8 and 2.9.7: text and binary G-code, one and two materials, files unchanged byte for byte.
> Not tried: sending to a printer from PrusaSlicer, or binary G-code from its window.

## Set up

1. Install SmartSpool in **Applications** first; the line below contains its location.
2. In SmartSpool, open **Settings ▸ PrusaSlicer** and press **Copy**.
3. In PrusaSlicer, switch to **Expert** mode (the menu at the top right of the window).
4. Open **Print Settings ▸ Output options ▸ Post-processing scripts**, click inside the box so the
   cursor blinks, and press Command-V:
   ```
   "/Applications/SmartSpool.app/Contents/Helpers/smartspool-hook"
   ```
5. Save the print profile with the small disk icon next to its name. PrusaSlicer's own profiles cannot be
   changed, so it asks for a new name; keep using that new profile. Repeat for each print profile you use.

PrusaSlicer may ask you to confirm before it runs a post-processing script. Its window did not ask in our
test; the command line did. If it asks, check that the path shown is SmartSpool's, then allow it.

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

- Grams need a filament density. A profile without one reports 0 g, and SmartSpool asks you for the amount.
- `.3mf` project files contain no filament estimate and are not imported. Export G-code instead.
- Binary G-code is read from its metadata blocks. Heatshrink-compressed metadata blocks are not decoded.
- OrcaSlicer and Bambu Studio files are parsed on a best-effort basis from their documented comment formats
  and have not been tested with real output from those programs.
