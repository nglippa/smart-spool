# SmartSpool

**Every spool. Every print. Every gram.**
Intelligent filament management for 3D printing. A native macOS app by Lippa Labs that replaces a
filament spreadsheet: what you have, how much is left, what each print used and what it cost.

Local only: no account, subscription, analytics or cloud. macOS 15 or newer, Apple silicon and Intel.

## Download

**[Download SmartSpool 1.2.0 beta (.dmg)](https://github.com/nglippa/smart-spool/releases/download/v1.2.0-beta.1/SmartSpool-1.2.0-unsigned-dev.dmg)**
· [release notes](https://github.com/nglippa/smart-spool/releases/tag/v1.2.0-beta.1)

From 1.2.0 on, the app updates itself. Coming from an older version, download this once, quit SmartSpool,
drag the new one onto Applications and choose **Replace**.

This test build is not signed with an Apple developer certificate or notarized. After dragging it to
Applications, open it once, click **Done** on the warning, then go to **System Settings → Privacy & Security**
and click **Open Anyway**. Printer status has not been tried on a real printer.

> **Name not cleared:** an unrelated App Store app is already called "SmartSpool" (The SPLX
> Company LLC, oilfield software), and there are similarly named filament managers. No trademark register
> has been searched. See [docs/RESEARCH.md](docs/RESEARCH.md).

## Documents

| For | Read |
|---|---|
| Installing and removing | [docs/INSTALL.md](docs/INSTALL.md) |
| Using the app | [docs/USER_GUIDE.md](docs/USER_GUIDE.md) |
| Publishing an update | [docs/RELEASING.md](docs/RELEASING.md) |
| Connecting PrusaSlicer | [docs/PRUSASLICER.md](docs/PRUSASLICER.md) |
| Flashforge Adventurer 5M / 5M Pro | [docs/FLASHFORGE.md](docs/FLASHFORGE.md) |
| How it is built | [ARCHITECTURE.md](ARCHITECTURE.md) |
| What has and has not been verified | [TESTING.md](TESTING.md) |
| Current state and open items | [STATE.md](STATE.md) |
| Research and prior art | [docs/RESEARCH.md](docs/RESEARCH.md) |

## Build

Needs Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen). `project.yml` is the source
of truth; run `xcodegen generate` after changing it.

```sh
xcodegen generate && open SmartSpool.xcodeproj
scripts/test.sh        # package tests; add --gui for the screen-driven tests, which take over the Mac
scripts/release.sh     # universal DMG in dist/
scripts/screenshots.sh path/to/SmartSpool.app
```

Launch flags for development: `--demo` (sample data in memory, nothing saved), `--screen=library`,
`--appearance=dark`, `--window=860x560`, `--show=add|inspector|finish|labels` (demo only). Use the `=` form.
`SMARTSPOOL_DATA_DIR` points the app and the slicer helper at another data folder.

## Third-party software

[Sparkle](https://sparkle-project.org) (MIT license, in `App/Resources/Sparkle-LICENSE.txt`) provides in-app
updates. Otherwise SmartSpool uses Apple's system frameworks and the SQLite library that ships with macOS
(public domain).
