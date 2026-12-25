# Flashforge Adventurer 5M and 5M Pro

**Not yet tried on a real printer.** The connection was built from the community
[ff-5mp API libraries](https://github.com/GhostTypes/ff-5mp-api-py) and tested against a stand-in program.
The slicer files were tested with real output from Orca-Flashforge 1.6.1.

Everything here is optional. SmartSpool tracks filament without any printer connection.

## Recording prints from Orca-Flashforge

| You do this in Orca-Flashforge | SmartSpool gets the job by itself? |
|---|---|
| File ▸ Export ▸ Export G-code (or **Export G-code file** beside Print) | Yes, after the one-time setup below |
| Export plate sliced file (`.gcode.3mf`) | No. Drag the file onto SmartSpool |
| Print or Send | No. Record it from the Printers screen, or by hand |

Orca-Flashforge does not run post-processing scripts when it sends to a Flashforge printer. This was read in
its source code, not observed on a printer.

### One-time setup for automatic jobs

1. Move SmartSpool to Applications and open **Settings** in SmartSpool.
2. Turn on **Receive jobs from my slicer** and press **Copy**.
3. In Orca-Flashforge turn on **Advanced**, open **Process ▸ Others ▸ Post-processing Scripts**, paste the line
   and save the profile. Do this for each process profile you use.

The setting's location was read in Orca-Flashforge's source; it has not been clicked through in the app. The
helper only reads the G-code and never changes it.

To remove it, delete the line and save the profile. Do that before deleting SmartSpool.

## Connecting the printer

1. On the printer, open **Network Mode** and turn on **LAN Only**. It shows a **Printer ID**. (Other tools
   call this the check code or access code.)
2. Find the serial number on the printer's information screen or the label on its back. It starts with `SN`.
3. In SmartSpool: **Printers ▸ Add Printer**, choose **Flashforge Adventurer 5M / 5M Pro**, enter a name, the
   printer's IP address, the serial number and the Printer ID, then press **Test Connection**.
4. If macOS asks to let SmartSpool find devices on your local network, allow it.

**LAN Only turns off Flashforge's cloud service and phone app.** If you rely on those, do not turn it on; use
SmartSpool without a printer connection instead.

SmartSpool only asks the printer for its status (one request, `POST /detail` on port 8898). It contains no
code to start, pause, stop, heat or move anything, or to send files. The Printer ID is kept in your Mac's
Keychain. The printer speaks plain HTTP, so the ID crosses your own network unencrypted.

## What happens when a print ends

SmartSpool shows what the printer reported. **Nothing is deducted until you confirm.**

- If the job is already under Print Jobs, confirm it there or on the note.
- If no job matches, press **Record It…**. The name is filled in, and the weight when the printer gives one.
  Choose the spool, check the grams, press **Record and Deduct**.
- For a stopped or failed print, press **Record What Was Used…** and enter what was really used (weighing the
  spool is the surest way).
- If a job with that file name is waiting but SmartSpool cannot tell it is the same print, finish it from
  Print Jobs.

The weight is the slicer's estimate as passed on by the printer. Some files may report none.

## Limits

- SmartSpool looks every 15 seconds, and only while it is open and the Mac is awake.
- A print it never saw running is not reported.
- These printers give prints no number. SmartSpool decides from the file name, elapsed time and layer whether
  it is still the same print. When it cannot tell how a print ended, it says so and asks you. It never assumes
  success.
- Other Flashforge models are not supported.

## First use on your printer: please check

1. Test Connection succeeds and the status matches the printer's screen.
2. Print something small with SmartSpool open. A "started" note appears, then "finished".
3. The reported weight is close to what the slicer showed.
4. Start a print and cancel it. SmartSpool should say stopped, or that the outcome is unknown, never finished.
