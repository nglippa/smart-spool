# SmartSpool differential review: 13584a9..950bb53

## 1. Executive summary

| Severity | Count |
|---|---|
| Critical | 0 |
| High | 1 |
| Medium | 4 |
| Low | 4 |

Overall risk: HIGH. Recommendation: CONDITIONAL. Fix R1 before the spreadsheet is retired; R2 to R5 before release.

The reverse/reopen corruption found earlier is closed. One double deduction remains in the new counting rule.

## 2. What changed
950bb53 (with 102ca73) on top of 13584a9: 67 files, +2473/-167. Risk HIGH: InventoryStore+Spools/+Prints/+Backup, Analytics, PrintSuggestions, importer. MEDIUM: app sheets, AppModel, InventoryStore. LOW: docs, screenshots, scripts.

## 3. Findings

Probes: `review3/SmartSpoolKit/Tests/SmartSpoolKitTests/ProbeTests.swift` (labels D1-D8), log `review3/test.log`, both under this scratchpad. Kit paths are under `SmartSpoolKit/Sources/SmartSpoolKit/`.

### R1 HIGH: any later entry switches the count question off (D1, D2 reproduced)
`Core/Analytics.swift:114-131` (`lastIsCount`).
- D1: two 100 g prints are done, then the spool is weighed (800 g left). Record print 1 by hand, answer "already included". Record print 2 by hand: no question, balance 700 instead of 800.
- D2: weigh, record a purge or waste, then import the G-code of an earlier print: no question, so it deducts again. "Add filament" resets the flag the same way (by code).
- SpoolPicker (`App/Views/JobsView.swift:224-231`) uses the same set, so a spool weighed to 0 g disappears after the first covered record (by code).
- Fix: only a real (not covered) print deduction should reset `lastIsCount`. Skip maintenance, waste, manual adjustment, and consumption paired with an unreversed covered correction. Add D1 and D2 as tests.

### R2 MEDIUM: a report for an already recorded linked job is offered against another print (D5 reproduced)
`Printer/PrintSuggestions.swift:50-60`.
- Job 7 is linked to print A, and A is recorded before the "finished" report arrives. `openPrint` then falls through to the name match and returns a second open "Benchy". `alreadyRecorded` also returns A, so the only protection is a warning above a live "Confirm Completed" button.
- Fix: return nil from `openPrint` when any execution, finished or not, is already linked to (printerID, jobID). Allow for a reopened one, which is open and linked and already matches first.

### R3 MEDIUM: the count answer carries over to a different spool (by code)
`App/Views/PrintSheets.swift`: `Line.covered` and `RecordPrintSheet.covered` are never cleared on a spool change.
- Answer "Yes, already included" for spool A, then change the picker to spool B, which also needs an answer. It arrives pre-answered and B is not deducted (or is deducted, after a carried-over "No").
- Fix: set the answer to nil in `onChange` of the spool id.

### R4 MEDIUM: recovery is offered for any open failure and will replace a newer database (D7 reproduced)
`App/Views/RootView.swift:14-18`, `App/AppModel.swift:135-148`, `Store/InventoryStore+Backup.swift:65-86`.
- A database from a newer app version shows "Restore from Backup". `recover` accepts it and replaces it with older data, with no confirmation. The newer file is kept as `.damaged-*`, but the inventory silently goes back in time.
- The same button appears for lock or permission errors.
- Fix: offer it only for unreadable or corrupt databases, confirm with the backup's date, and never for the "newer version" case.

### R5 MEDIUM: recovery swap is not crash or failure safe (by code, not injected)
`Store/InventoryStore+Backup.swift:79-85`.
- The originals are moved away first, then `copyItem` creates the new file. A failed copy (disk full) or a kill in between leaves no file at the live path. The next launch silently creates an empty inventory.
- Fix: copy to a sibling temporary file first, then move the originals and rename; move them back on error.

### R6 LOW: older builds cannot read databases or backups containing `stockCount` (by code)
`Core/Models.swift:92-96`; `Store/Schema.swift` is unchanged. An older build passes the version check, then fails with "A stored LedgerEntry record could not be read", and cannot restore such a backup. Fix: append a no-op migration so `user_version` becomes 3 and the "newer version" message applies.

### R7 LOW: a reopened print on a removed spool cannot be recorded again (D4 reproduced)
`Store/InventoryStore+Spools.swift:176-231`. Reopen now succeeds, but the recorded use drops to 0 and re-recording fails ("was removed from inventory"). This also hits a multi-spool print reopened to fix the other tool. The only workaround is entering 0 g for the removed spool (by code), which loses its history. Fix: block reopen with a clear message, or allow a net-zero use on a removed spool.

### R8 LOW: residual import cases (D8 reproduced)
- An XLSX numeric cell, or an app CSV re-saved by Excel (trailing zero dropped), with "2.345" in a grams column reads as 2345 g. It warns. The new fourth digit protects only the untouched CSV.
- A "%" column holding fractions (0.75 meaning 75%) imports 7.5 g with no unit warning.

### R9 LOW: databases created before this commit (by code)
Earlier "Set remaining" entries are stored as `manualAdjustment`, so they get neither the question nor count protection in reverse. Balances already damaged by the old reverse bug are not repaired. Weighing or setting each spool once fixes both. This matters only if real data was entered with a pre-950bb53 build.

## 4. Test coverage
The package suite passes in a scratch copy (127 tests including my probes, which print and do not assert). No existing test covers R1 to R5 or R7: all reproduce or follow from code with the suite green. App sheet state (R3), recover failure paths (R5) and the fatal screen have no test that I ran.

## 5. Blast radius
`spoolsNeedingCountAnswer` gates `finish`, `recordPrint`, both sheets and SpoolPicker, so R1 reaches every recording path. `PrintMatching` is used by every printer suggestion row.

## 6. Historical context
No validation was removed without replacement. `assign` now skips the live-spool check for unchanged assignments (intended, finding 8); `finish` still enforces it.

## 7. Status of the original 17

| # | Original | Status |
|---|---|---|
|1|Reverse weighing after reopen deducts twice|Verified fixed (D3: reversal refused)|
|2|Reverse weighing under covered print|Verified fixed (same guard)|
|3|Count without Weigh gives silent deduction|Partly: set-remaining and hand entry fixed; R1 remains|
|4|Toggle default|Fixed: explicit answer required; R3|
|5|Late report re-offers a recorded print|Partly: warning only; R2|
|6|resolve() deletes other reports|Verified fixed by code|
|7|Double submit|Fixed by code (fixed ids); UI timing not run|
|8|Percent/length columns|Fixed; fraction case in R8|
|9|CSV x1000|Fixed for untouched CSV; R8|
|10|kg without original column|Fixed by code|
|11|No recovery from unreadable database|Fixed; R4, R5|
|12|Removed spool blocks reopen|Partly: reopens, cannot re-record (R7)|
|13|Archived spool hidden in picker|Fixed for archived; a removed assigned spool still shows blank|
|14|Two instances|Fixed by code (retry, re-read under lock, plist prohibition)|
|15|Inbox seconds overflow|Verified fixed by code|
|16|XLSX memory|Verified fixed by code (50 sheets, 200,000 rows)|
|17|Backup only at launch|Verified fixed by code|

Checked and not a problem: `recover` while the old connection is still open (the case when `snapshot()` fails) lost no data after the old connection closed (D6). Reopen ordering keeps balances non-negative (by code).

## 8. Methodology and limits
Focused review (medium codebase): diff of Kit and App sources, scratch-copy probes, targeted reading. Not done: separate baseline checkout or audit-context skill, git blame, GUI, AppTests, UITests, crash injection into `recover`, real printer or slicer. Documentation, scripts, CrashHarness and the new tests were not reviewed line by line. Confidence: high for reproduced findings, medium for by-code items.

## 9. Commits
13584a9 (base), 102ca73, 950bb53 (head).

## 8. Resolution (added by the implementer after this report; not independently re-reviewed)

Changes in commit c3c8402. Probe and log paths above point at a temporary folder that may no longer exist.

| Finding | Resolution | Regression test |
|---|---|---|
|R1|Only a later print that took filament settles the question|`theQuestionSurvivesAnotherCoveredPrintAndByHandEntries`, randomized model|
|R2|No other print is offered for an already recorded job|`aReportAboutARecordedJobOffersNothingElse`|
|R3|Answer cleared when the spool changes|none (view state; UI run pending)|
|R4|Newer databases refused; confirmation required|`recoveryNeverReplacesANewerVersionsData` (refusal only)|
|R5|Copy first, then one atomic rename|success path only; failure not injected|
|R6|Schema version 3|existing newer-version test|
|R7|Re-recording keeps the use; the removed spool stays empty|`recordingAgainOnARemovedSpoolKeepsTheUse`|
|R8|Number cells no longer read as thousands; fractions in % columns warned|`spreadsheetNumberCellsAreNeverReadAsThousands`, `aBareFractionInAPercentColumnIsQueried`|
|R9|Accepted: no real data has been entered with earlier builds|none|
