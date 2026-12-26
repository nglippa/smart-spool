# Spreadsheet import: design

Approved 2026-12-26 (option 3 plus the owner's nine-point scope). The first real user could not import a
Google Sheets inventory. Goal: a non-technical person imports an ordinary filament list without
restructuring it and without learning SmartSpool's data model.

Not goals: Google account access, sync, any AI service or network use, changes to other screens or to the
inventory schema.

## Approaches considered
1. Show the required format only. Cheap; pushes the work onto the user. Rejected.
2. Longer synonym list. Helps one sheet at a time; still guesses silently. Rejected.
3. **Chosen:** deterministic confidence-scored matching, a step-by-step window, and templates as a fallback.

## Safety rules (these beat convenience)
- A numeric column is assigned to a weight field only when its heading says which weight it is. "Weight",
  "Amount", "Current weight", "Total weight", "In stock" and the like are *ambiguous* unless the values can
  only mean one thing, and even then they are *suggested*, never silent.
- Values veto headings: a "full spool" column whose values are not roll sizes is ambiguous; lengths are never
  weights; yes/no or text columns are never weights.
- Content alone never assigns a weight, price or quantity column.
- An ambiguous column blocks the import until the user says what it is or ignores it.
- The weight unit must be written in the file or confirmed by the user.
- No column for "amount left" means every spool arrives full: the user must acknowledge that.
- Totals, repeated headings, section headings and second tables are not imported as spools; they are listed
  with the reason.
- Invalid rows are skipped only after an explicit tick. Preview never writes. The import stays one
  transaction with a backup first and duplicate detection unchanged.

## Parts
| Part | Where | Job |
|---|---|---|
| `ColumnMatcher` | Kit/Import | score headings and contents, give each column: reliable, suggested, ambiguous or unmapped |
| `TableStructure` | Kit/Import | pick worksheet and heading row, classify non-spool rows |
| `SpreadsheetImporter` | Kit/Import | rows to spools, with structured problems (row, column, value, reason, fix) |
| `ImportSession` | Kit/Import | wizard state: choices, cell corrections, what blocks each step, totals |
| `ImportTemplates` | Kit/Import | CSV and XLSX templates and a filled sample |
| `ImportProfiles` | Kit/Import | named column choices in a JSON file, offered only when headings are identical |
| Import wizard | App/Views | file, sheet, columns, check, preview, confirm, summary |

Columns are presented column-first ("your column *Brand / Mfg* holds..."), so a field cannot be assigned
twice and irrelevant columns are simply ignored.

## Version
1.1.0 (build 2). Committed locally; not pushed or published.
