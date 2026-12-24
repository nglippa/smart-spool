SmartSpool: install and remove
==============================

Requires macOS 15 or newer (Apple silicon or Intel).

INSTALL
1. Open the SmartSpool disk image.
2. Drag SmartSpool onto the Applications folder.
3. Open SmartSpool from Applications.

If macOS says the app cannot be checked for malicious software (development builds that are not
notarized): click Done, open System Settings > Privacy & Security, scroll down, click "Open Anyway"
next to SmartSpool, and confirm. Only do this for a copy you got directly from the person who built it.
Notarized releases do not show this message.

UPDATE
Quit SmartSpool, drag the new version onto Applications and choose Replace. Your inventory is stored
separately and is not touched.

REMOVE
1. If you set up the PrusaSlicer integration, delete the SmartSpool line from
   Print Settings > Output options > Post-processing scripts and save the profile.
2. Drag SmartSpool from Applications to the Trash.
Your inventory stays in ~/Library/Application Support/SmartSpool. Delete that folder only if you want
to erase your data permanently. In Finder: Go > Go to Folder, then paste the path.
Printer passwords are stored in Keychain Access under "dev.lippalabs.smartspool.printer".
