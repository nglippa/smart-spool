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

1. Bring in your spreadsheet: File > Import Spreadsheet. Check that each column
   was recognised, look at the preview, then press Import. Your spreadsheet is
   only read, never changed. Keep it until you trust SmartSpool.
   No spreadsheet? Press Command-N to add a spool.
2. Open Filament Library. Check a few spools against the real ones.
3. Put one spool on a kitchen scale, select it, press Weigh, and type the number.
   SmartSpool needs to know the weight of the empty reel to work out what is left.


EVERY TIME YOU PRINT

1. When the print is over, tell SmartSpool. Either:
   - drag the sliced file (.gcode or .bgcode) onto the window, then open
     Print Jobs and press Completed, Failed or Canceled, or
   - press Shift-Command-N and type it in.
2. Choose the spool you used, check the grams, press Record and Deduct.
   For a failed or canceled print, enter how much was really used.

Nothing is subtracted until you press that button.

Using PrusaSlicer? Open Settings in SmartSpool and follow the four steps under
PrusaSlicer, once. After that, every file you export shows up under Print Jobs
by itself.

If SmartSpool asks "When did this print finish?", it is because you weighed the
spool (or typed in how much was on it) and it cannot tell whether that was
before or after the print. If the print was already finished then, that filament
was already missing from the number, so choose "subtract nothing". Otherwise
choose "subtract the filament".


IF A NUMBER LOOKS WRONG

Weigh the spool. The scale decides.
To undo a print, open Print History, select it, and choose Undo and Reopen.


BACKUPS

SmartSpool makes a backup each day you open it. Now and then, open Settings,
press Back Up Now and copy that file to a USB stick or another computer.
If SmartSpool ever says your inventory could not be opened, press
Restore from Backup.


GOOD TO KNOW

- Weigh a spool before or after a print, not while it is printing.
- Record wasted filament when it happens: select the spool, Adjust, Waste.
- SmartSpool does not measure filament by itself and never controls your printer.
- It can read the status of some Prusa printers, but this has not yet been tried
  on a real printer. It cannot connect to Flashforge printers.


UPDATE

Quit SmartSpool, drag the new version onto Applications and choose Replace.
Your inventory is kept separately and is not touched.


REMOVE

1. If you set up the PrusaSlicer connection, first delete the SmartSpool line in
   PrusaSlicer under Print Settings > Output options > Post-processing scripts,
   and save the profile.
2. Drag SmartSpool from Applications to the Trash.

Your inventory stays in ~/Library/Application Support/SmartSpool (in Finder:
Go > Go to Folder). Delete that folder only if you want to erase it for good.
Printer passwords are in Keychain Access under "dev.lippalabs.smartspool.printer".
