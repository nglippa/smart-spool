SmartSpool: getting started
===========================

SmartSpool keeps track of your filament spools and how much is left on each one.
It runs on a Mac with macOS 15 or newer. Your information stays on this Mac.


INSTALL (once)

1. Open the SmartSpool disk image (the file ending in .dmg).
2. Drag SmartSpool onto the Applications folder.
3. Open Applications and double-click SmartSpool.

The first time, macOS may say it cannot check the app. That is expected for this
test version. Click Done. Open System Settings > Privacy & Security, scroll down,
click "Open Anyway" next to SmartSpool, and confirm. Only do this for a copy you
got from the person who made it for you.


YOUR FIRST TEN MINUTES

1. Bring in your spreadsheet: File > Import Spreadsheet, and follow the steps.
   You see your own sheet and say what each column is. It asks when it is not
   sure. On the last step, compare the number of spools and the filament left
   with your sheet, then press Import.
   Easiest from Google Sheets: select your cells including the headings, copy
   them, and press "Paste From Spreadsheet" on the first step. A downloaded
   .xlsx file works too.
   Your spreadsheet is only read, never changed. Keep it until you trust
   SmartSpool. No spreadsheet? Press Command-N to add a spool.
2. Open Filament Library. Check a few spools against the real ones.
3. Put one spool on a kitchen scale, select it, press Weigh, and type the number.
   SmartSpool needs to know the weight of the empty reel to work out what is left.


EVERY TIME YOU PRINT

1. When the print is over, tell SmartSpool. Either:
   - drag the sliced file (.gcode, .bgcode or .gcode.3mf) onto the window, then
     open Print Jobs and press Completed, Failed or Canceled, or
   - right-click the spool and choose Record Manual Print, or
   - press Shift-Command-N and type it in.
2. Choose the spool you used, check the grams, press Record and Deduct.
   For a failed or canceled print, enter how much was really used.

Nothing is subtracted until you press that button.

Using PrusaSlicer or Orca-Flashforge? Open Settings in SmartSpool and follow the
steps under Slicer, once. After that, each G-code file you export shows up under
Print Jobs by itself. In Orca-Flashforge the Print and Send buttons do NOT do
this: record those prints as above.

If SmartSpool asks "When did this print finish?", it is because you weighed the
spool (or typed in how much was on it) and it cannot tell whether that was
before or after the print. If the print was already finished then, that filament
was already missing from the number, so choose "subtract nothing". Otherwise
choose "subtract the filament".


IF A NUMBER LOOKS WRONG

Weigh the spool. The scale decides.
To fix a print, open Print History and double-click it. To remove it, select it
and press Delete. You see what each spool will change to before you agree.
A deleted print can be brought back from the Deleted list.


BACKUPS

SmartSpool makes a backup each day you open it. Now and then, open Settings,
press Back Up Now and copy that file to a USB stick or another computer.
If SmartSpool ever says your inventory could not be opened, press
Restore from Backup.


GOOD TO KNOW

- Weigh a spool before or after a print, not while it is printing.
- Record wasted filament when it happens: select the spool, Adjust, Waste.
- SmartSpool does not measure filament by itself and never controls your printer.


YOUR PRINTER (optional)

SmartSpool can show when a Prusa (PrusaLink) or Flashforge Adventurer 5M or
5M Pro finishes a print. Neither has been tried on a real printer yet.

For a Flashforge:
1. On the printer, open Network Mode and turn on LAN Only. Note the Printer ID
   it shows. Note: this switches OFF Flashforge's phone app and cloud.
2. Note the serial number (label on the back; it starts with SN).
3. In SmartSpool open Printers, press Add Printer, choose Flashforge, type the
   printer's IP address, serial number and Printer ID, and press Test Connection.

When a print finishes, a note waits on the Printers screen. Press Record It,
choose the spool, check the grams, press Record and Deduct. SmartSpool must be
open while the printer is printing to notice.


UPDATE

SmartSpool looks for a new version once a day. When there is one, it tells you:
press Install Update. To look now, choose SmartSpool > Check for Updates.
Your inventory is kept separately and stays. If you connected a printer, macOS
may ask to let SmartSpool use the saved password: choose Always Allow.

Coming from an older copy without this (1.1.0 or earlier)? Once only: quit
SmartSpool, drag the new version onto Applications and choose Replace. macOS may
ask you to "Open Anyway" again.


REMOVE

1. If you set up a slicer connection, first delete the SmartSpool line in the
   slicer and save the profile. PrusaSlicer: Print Settings > Output options >
   Post-processing scripts. Orca-Flashforge: Process > Others > Post-processing
   Scripts.
2. Drag SmartSpool from Applications to the Trash.

Your inventory stays in ~/Library/Application Support/SmartSpool (in Finder:
Go > Go to Folder). Delete that folder only if you want to erase it for good.
Printer passwords and IDs are in Keychain Access under "dev.lippalabs.smartspool.printer".
