import Foundation

/// Where one of the user's columns stands.
public enum ColumnStatus: Sendable, Equatable {
    case reliable, suggested
    /// Needs an answer before anything can be imported.
    case unresolved
    /// The user (or their saved profile) decided.
    case chosen
    /// Not imported.
    case ignored
}

/// Something that must be answered before the import can go on.
public enum ImportBlocker: Sendable, Equatable {
    case unresolvedColumns([Int])
    case unconfirmedUnit
    case nothingToImport
    case unacknowledgedFullSpools(Int)
    /// Spools whose size nothing states.
    case unacknowledgedSpoolSize(Int)
    case unacknowledgedInvalidRows(Int)
    /// The sheet looks like a column per spool but can only be read as an ordinary table.
    case unacknowledgedOrdinaryTable
}

public struct ImportTotals: Sendable, Equatable {
    public var spools = 0
    public var remaining = Grams.zero
    public var invalidRows = 0
    public var duplicateRows = 0
    public var skippedRows = 0
    /// Spools that will be imported as full because nothing says how much is left.
    public var assumedFull = 0
    public var original = Grams.zero
    /// Spools recorded with the default size because nothing states theirs.
    public var assumedSize = 0
    /// Rows left out because information a spool needs is missing.
    public var missingRows = 0
    /// Rows that will be imported but carry a warning to read.
    public var warningRows = 0
}

/// Everything the import window knows: the file, the user's answers and corrections, and what still
/// blocks the import. Nothing here writes to the inventory.
public struct ImportSession: Sendable {
    public let fileName: String
    public let sheets: [Sheet]
    public private(set) var sheetIndex: Int
    public private(set) var headerRow = 0
    public private(set) var columns: [ColumnAnalysis] = []

    public var dateOrder = DateOrder.monthFirst { didSet { forgetAcknowledgements() } }
    public var currency: String
    public var defaultMaterial = "" { didSet { forgetAcknowledgements() } }
    public var defaultOriginalWeight = Grams(1000) { didSet { forgetAcknowledgements() } }
    public var defaultEmptyWeight: Grams? { didSet { forgetAcknowledgements() } }
    public var defaultManufacturer = "" { didSet { forgetAcknowledgements() } }
    public var defaultLocation = "" { didSet { forgetAcknowledgements() } }
    public var defaultDiameter: Double? { didSet { forgetAcknowledgements() } }
    public var includeDuplicates = false { didSet { forgetAcknowledgements() } }
    public var acknowledgedFullSpools = false
    public var acknowledgedSpoolSize = false
    public var acknowledgedInvalidRows = false
    public var acknowledgedOrdinaryTable = false

    /// Worksheets laid out with columns for each spool, and those the user asked to read as they are.
    private let conversions: [Int: SpoolColumns]
    private var readAsWritten: Set<Int> = []
    private let unreadableLayouts: Set<Int>
    /// Answers per table (worksheet and heading row), so going back and forth loses nothing.
    private var choicesByTable: [Table: [Int: SpreadsheetField?]] = [:]
    private var editsBySheet: [Int: [Cell: String]] = [:]
    private var typedBySheet: [Int: [Int: [SpreadsheetField: String]]] = [:]
    private var includedBySheet: [Int: Set<Int>] = [:]
    private var excludedBySheet: [Int: Set<Int>] = [:]
    private var dataRowsBySheet: [Int: DataRows] = [:]
    private var unitsByTable: [Table: [Int: WeightUnit]] = [:]
    private var confirmation: Confirmation?
    /// What the last saved profile could not restore.
    public private(set) var profileNotes: [String] = []

    /// Spreadsheet row numbers the user set; `nil` leaves that end open.
    private struct DataRows: Sendable {
        var first: Int?
        var last: Int?
    }

    /// A unit the user picked holds only for the weight columns they were looking at.
    private struct Confirmation: Sendable {
        var unit: WeightUnit
        var table: Table
        var columns: [SpreadsheetField: Int]
        /// What the numbers suggested at the time. If that changes, the question is asked again.
        var suggestion: WeightUnit
    }

    private struct Table: Hashable, Sendable {
        var sheet: Int
        var headerRow: Int
    }

    private struct Cell: Hashable, Sendable {
        var row: Int
        var column: Int
    }

    public init(fileName: String, sheets: [Sheet], currency: String) {
        self.fileName = fileName
        self.sheets = sheets
        self.currency = currency
        dateOrder = currency == "USD" ? .monthFirst : .dayFirst
        conversions = Dictionary(uniqueKeysWithValues: sheets.indices.compactMap { index in
            SpoolColumns(sheets[index]).map { (index, $0) }
        })
        let converted = Set(conversions.keys)
        unreadableLayouts = Set(sheets.indices.filter { !converted.contains($0) && SpoolColumns.resembles(sheets[$0]) })
        sheetIndex = TableStructure.bestSheet(sheets)
        if sheets.indices.contains(sheetIndex) { analyze(headerRow: TableStructure.headerRow(of: sheet)) }
    }

    // MARK: - Table

    /// The table being imported: the worksheet itself, or one row per spool made from it.
    public var sheet: Sheet { sheets.indices.contains(sheetIndex) ? table(at: sheetIndex) : Sheet(name: "", rows: []) }

    private func table(at index: Int) -> Sheet {
        if let conversion = conversions[index], !readAsWritten.contains(index) { return conversion.sheet }
        return sheets[index]
    }

    /// The worksheet has columns for each spool, so it can be shown as one row per spool.
    public var canConvert: Bool { conversions[sheetIndex] != nil }

    public var isConverted: Bool { canConvert && !readAsWritten.contains(sheetIndex) }

    /// Totals that disagree and anything else the conversion could not take at face value.
    public var conversionWarnings: [String] { isConverted ? conversions[sheetIndex]?.warnings ?? [] : [] }

    /// The worksheet looks like it has a column for each spool, but not in a way that can be converted.
    public var isUnreadableSpoolLayout: Bool { unreadableLayouts.contains(sheetIndex) }

    /// Said when the sheet has been imported before, because it is easy to expect the amounts to catch up.
    public func reimportNotice(_ rows: [ImportRow]) -> String? {
        guard isConverted, rows.contains(where: \.isDuplicate) else { return nil }
        return "Spools already in SmartSpool are left unchanged: importing this sheet again does not update their amounts. Record new prints in SmartSpool."
    }

    /// Switches between one row per spool and the worksheet as written. The other table's columns,
    /// corrections and ticks mean nothing here, so everything about this worksheet starts over.
    public mutating func setConverted(_ converted: Bool) {
        guard canConvert, converted != isConverted else { return }
        if converted { readAsWritten.remove(sheetIndex) } else { readAsWritten.insert(sheetIndex) }
        choicesByTable = choicesByTable.filter { $0.key.sheet != sheetIndex }
        unitsByTable = unitsByTable.filter { $0.key.sheet != sheetIndex }
        if confirmation?.table.sheet == sheetIndex { confirmation = nil }
        editsBySheet[sheetIndex] = nil
        typedBySheet[sheetIndex] = nil
        includedBySheet[sheetIndex] = nil
        excludedBySheet[sheetIndex] = nil
        dataRowsBySheet[sheetIndex] = nil
        profileNotes = []
        analyze(headerRow: TableStructure.headerRow(of: sheet))
    }

    public mutating func selectSheet(_ index: Int) {
        guard sheets.indices.contains(index), index != sheetIndex else { return }
        sheetIndex = index
        analyze(headerRow: TableStructure.headerRow(of: sheet))
    }

    /// -1 means the sheet has no heading row.
    public mutating func selectHeaderRow(_ row: Int) {
        guard row >= -1, row < max(1, sheet.rows.count), row != headerRow else { return }
        analyze(headerRow: row)
    }

    private mutating func analyze(headerRow row: Int) {
        headerRow = row
        reanalyze()
        dateOrder = SpreadsheetImporter.guess(tableSheet, currency: currency, headerRow: row).dateOrder
    }

    private mutating func reanalyze() {
        columns = SpreadsheetImporter.analyze(tableSheet, headerRow: headerRow)
        // The converted table's headings are our own: nothing about them is a guess, even when most
        // of a column is waiting to be corrected.
        if isConverted && headerRow == 0 {
            for (index, column) in SpoolColumns.columns.enumerated() where columns.indices.contains(index) {
                columns[index].field = column.field
                columns[index].confidence = .reliable
                columns[index].candidates = []
                columns[index].reason = nil
            }
        }
        forgetAcknowledgements()
    }

    /// Anything that changes what would be imported asks for the ticks again.
    private mutating func forgetAcknowledgements() {
        acknowledgedFullSpools = false
        acknowledgedSpoolSize = false
        acknowledgedInvalidRows = false
        acknowledgedOrdinaryTable = false
    }

    // MARK: - Data rows

    public var firstDataRow: Int? { dataRowsBySheet[sheetIndex]?.first }
    public var lastDataRow: Int? { dataRowsBySheet[sheetIndex]?.last }

    public mutating func setDataRows(first: Int?, last: Int?) {
        dataRowsBySheet[sheetIndex] = DataRows(first: first, last: last)
        reanalyze()
    }

    /// Rows the user does not want, by zero-based index.
    private var leftOutRows: [Int: SkipReason] {
        var result: [Int: SkipReason] = [:]
        let below = max(0, headerRow + 1)
        let (first, last) = (firstDataRow, lastDataRow)
        if first != nil || last != nil {
            for index in sheet.rows.indices.dropFirst(below)
            where index + 1 < (first ?? 0) || index + 1 > (last ?? .max) {
                result[index] = .outsideRange
            }
        }
        for row in excludedBySheet[sheetIndex] ?? [] where row > below && result[row - 1] == nil {
            result[row - 1] = .leftOut
        }
        return result
    }

    /// The sheet without the rows the user left out.
    private var tableSheet: Sheet { SpreadsheetImporter.blanking(sheet, rows: leftOutRows.keys) }

    /// Rows that do not look like spools, by spreadsheet row number.
    public func automaticSkips() -> [Int: SkipReason] {
        let skips = TableStructure.skippedRows(tableSheet, mapping: mapping)
        return Dictionary(uniqueKeysWithValues: skips.map { ($0.key + 1, $0.value) })
    }

    public func isLeftOut(row: Int) -> Bool { excludedBySheet[sheetIndex]?.contains(row) == true }

    public func isOutsideDataRows(_ row: Int) -> Bool {
        row - 1 > headerRow && (row < (firstDataRow ?? 0) || row > (lastDataRow ?? .max))
    }

    /// Whether the row will be read as a spool. `skips` is `automaticSkips()`, computed once by the caller.
    public func isRead(row: Int, skips: [Int: SkipReason]) -> Bool {
        row - 1 > headerRow && !isOutsideDataRows(row) && !isLeftOut(row: row)
            && (skips[row] == nil || isIncluded(row: row))
    }

    public mutating func setRow(_ row: Int, imported: Bool) {
        if imported {
            excludedBySheet[sheetIndex]?.remove(row)
            reanalyze()
            if automaticSkips()[row] != nil { include(row: row, true) }
        } else {
            includedBySheet[sheetIndex]?.remove(row)
            excludedBySheet[sheetIndex, default: []].insert(row)
            reanalyze()
        }
    }

    public func title(of column: Int) -> String {
        guard columns.indices.contains(column), !columns[column].header.isEmpty else { return "Column \(column + 1)" }
        return columns[column].header
    }

    // MARK: - Columns

    private var table: Table { Table(sheet: sheetIndex, headerRow: headerRow) }

    public func field(of column: Int) -> SpreadsheetField? {
        if let choice = choicesByTable[table]?[column] { return choice }
        return columns.indices.contains(column) ? columns[column].field : nil
    }

    public func status(of column: Int) -> ColumnStatus {
        if let choice = choicesByTable[table]?[column] { return choice == nil ? .ignored : .chosen }
        guard columns.indices.contains(column) else { return .ignored }
        return switch columns[column].confidence {
        case .reliable: .reliable
        case .suggested: .suggested
        case .ambiguous: .unresolved
        case .unmapped: .ignored
        }
    }

    public func column(for field: SpreadsheetField) -> Int? {
        columns.indices.first { self.field(of: $0) == field }
    }

    /// `nil` ignores the column. A field belongs to one column: taking it frees the other.
    public mutating func choose(_ field: SpreadsheetField?, for column: Int) {
        guard columns.indices.contains(column) else { return }
        var choices = choicesByTable[table] ?? [:]
        if let field {
            for other in columns.indices where other != column && self.field(of: other) == field {
                choices.updateValue(nil, forKey: other)
            }
        }
        choices.updateValue(field, forKey: column)
        choicesByTable[table] = choices
        forgetAcknowledgements()
    }

    public var unresolvedColumns: [Int] { columns.indices.filter { status(of: $0) == .unresolved } }

    public var mapping: ColumnMapping {
        var fields: [SpreadsheetField: Int] = [:]
        for column in columns.indices {
            if let field = field(of: column) { fields[field] = column }
        }
        var mapping = ColumnMapping(
            headerRow: headerRow, columns: fields, weightUnit: .grams, dateOrder: dateOrder, currency: currency,
            defaultMaterial: defaultMaterial.trimmingCharacters(in: .whitespacesAndNewlines))
        mapping.defaultOriginalWeight = defaultOriginalWeight
        mapping.defaultEmptyWeight = defaultEmptyWeight
        mapping.defaultManufacturer = defaultManufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
        mapping.defaultLocation = defaultLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        mapping.defaultDiameterMM = defaultDiameter
        for (field, column) in fields where field.isWeight {
            mapping.unitOverrides[field] = unitsByTable[table]?[column]
        }
        mapping.weightUnit = pickedUnit(for: mapping) ?? SpreadsheetImporter.guessUnit(tableSheet, mapping: mapping).unit
        return mapping
    }

    // MARK: - Units

    public var weightUnit: WeightUnit { mapping.weightUnit }

    public var hasWeightColumn: Bool { mapping.columns.keys.contains(where: \.isWeight) }

    /// Whether the file itself says what its weights are measured in.
    public var unitIsStated: Bool { SpreadsheetImporter.guessUnit(tableSheet, mapping: mapping).isStated }

    public func unitOverride(of column: Int) -> WeightUnit? { unitsByTable[table]?[column] }

    /// The unit of one column's bare numbers; `nil` leaves it to the file.
    public mutating func setUnit(_ unit: WeightUnit?, for column: Int) {
        guard columns.indices.contains(column) else { return }
        unitsByTable[table, default: [:]][column] = unit
        forgetAcknowledgements()
    }

    public var unitNeedsConfirmation: Bool {
        hasWeightColumn && !unitIsStated && pickedUnit(for: mapping) == nil
    }

    public mutating func confirmUnit(_ unit: WeightUnit) {
        let mapping = mapping
        confirmation = Confirmation(
            unit: unit, table: table, columns: weightColumns(mapping),
            suggestion: SpreadsheetImporter.guessUnit(tableSheet, mapping: mapping).unit)
        forgetAcknowledgements()
    }

    private func weightColumns(_ mapping: ColumnMapping) -> [SpreadsheetField: Int] {
        mapping.columns.filter { $0.key.isWeight }
    }

    private func pickedUnit(for mapping: ColumnMapping) -> WeightUnit? {
        guard let confirmation, confirmation.table == table, confirmation.columns == weightColumns(mapping),
            confirmation.suggestion == SpreadsheetImporter.guessUnit(tableSheet, mapping: mapping).unit
        else {
            return nil
        }
        return confirmation.unit
    }

    // MARK: - Questions about missing information

    /// No column says how much filament is left.
    public var lacksAmountColumn: Bool {
        let fields = mapping.columns
        return fields[.remainingWeight] == nil && fields[.usedWeight] == nil && fields[.grossWeight] == nil
    }

    public var needsEmptyWeight: Bool {
        mapping.columns[.grossWeight] != nil && mapping.columns[.emptyWeight] == nil
    }

    public var lacksMaterialColumn: Bool { mapping.columns[.material] == nil }

    public var hasSideBySideTables: Bool { TableStructure.hasSideBySideTables(sheet, headerRow: headerRow) }

    // MARK: - Corrections

    /// Replaces a cell's text for this import only. `row` is the spreadsheet's row number.
    public mutating func correct(row: Int, column: Int, to value: String) {
        editsBySheet[sheetIndex, default: [:]][Cell(row: row - 1, column: column)] = value
        // The latest answer wins over one typed earlier for the same thing.
        if let field = field(of: column) { typedBySheet[sheetIndex]?[row]?[field] = nil }
        forgetAcknowledgements()
    }

    /// A value the user gives one row, for a field that need not have a column.
    public mutating func correct(row: Int, field: SpreadsheetField, to value: String) {
        if let column = column(for: field) { return correct(row: row, column: column, to: value) }
        typedBySheet[sheetIndex, default: [:]][row, default: [:]][field] = value
        forgetAcknowledgements()
    }

    /// Reads a row although it does not look like a spool.
    public mutating func include(row: Int, _ included: Bool) {
        if included {
            excludedBySheet[sheetIndex]?.remove(row)
            includedBySheet[sheetIndex, default: []].insert(row)
        } else {
            includedBySheet[sheetIndex]?.remove(row)
        }
        reanalyze()
    }

    public func isIncluded(row: Int) -> Bool { includedBySheet[sheetIndex]?.contains(row) == true }

    private var correctedSheet: Sheet {
        var sheet = sheet
        for (cell, value) in editsBySheet[sheetIndex] ?? [:] where sheet.rows.indices.contains(cell.row) {
            while sheet.rows[cell.row].count <= cell.column { sheet.rows[cell.row].append("") }
            sheet.rows[cell.row][cell.column] = value
        }
        return sheet
    }

    // MARK: - Result

    public func preview(existing: [Spool]) -> [ImportRow] {
        let rows = SpreadsheetImporter.preview(
            correctedSheet, mapping: mapping, existing: existing, including: includedBySheet[sheetIndex] ?? [],
            typed: typedBySheet[sheetIndex] ?? [:], leftOut: leftOutRows)
        guard isConverted, let questions = conversions[sheetIndex]?.questions, !questions.isEmpty else { return rows }
        // A total in doubt is asked about in words, not as a cell that is not a number.
        return rows.map { row in
            var row = row
            guard let question = questions[row.id],
                let index = row.problems.firstIndex(where: {
                    $0.field == .usedWeight && $0.value == SpoolColumns.unsettled
                })
            else { return row }
            row.errors = row.errors.map { $0 == row.problems[index].reason ? question : $0 }
            row.problems[index].reason = question
            row.problems[index].suggestion = "Type the total used, such as 250."
            return row
        }
    }

    public func rowsToImport(_ rows: [ImportRow]) -> [ImportRow] {
        rows.filter { $0.errors.isEmpty && !$0.spools.isEmpty && (includeDuplicates || !$0.isDuplicate) }
    }

    public func totals(_ rows: [ImportRow]) -> ImportTotals {
        var totals = ImportTotals()
        for row in rowsToImport(rows) {
            totals.spools += row.spools.count
            totals.remaining = row.spools.reduce(totals.remaining) { $0 + $1.remaining }
            totals.original = row.spools.reduce(totals.original) { $0 + $1.spool.originalNetWeight }
            if row.assumedFull { totals.assumedFull += row.spools.count }
            if row.assumedSize { totals.assumedSize += row.spools.count }
            if !row.warnings.isEmpty { totals.warningRows += 1 }
        }
        totals.missingRows = rows.count { $0.problems.contains(where: \.isMissing) }
        totals.invalidRows = rows.count { !$0.errors.isEmpty }
        totals.duplicateRows = rows.count { $0.isDuplicate }
        totals.skippedRows = rows.count { $0.skipped != nil }
        return totals
    }

    /// Columns matched by guesswork that the user has not confirmed.
    public var guessedColumns: [Int] { columns.indices.filter { status(of: $0) == .suggested } }

    public func columnBlockers() -> [ImportBlocker] {
        unresolvedColumns.isEmpty ? [] : [.unresolvedColumns(unresolvedColumns)]
    }

    public func checkBlockers() -> [ImportBlocker] {
        columnBlockers() + (unitNeedsConfirmation ? [.unconfirmedUnit] : [])
    }

    /// Everything that must be settled before the inventory is changed.
    public func importBlockers(_ rows: [ImportRow]) -> [ImportBlocker] {
        let totals = totals(rows)
        var blockers = checkBlockers()
        if totals.spools == 0 { blockers.append(.nothingToImport) }
        if totals.assumedFull > 0 && !acknowledgedFullSpools {
            blockers.append(.unacknowledgedFullSpools(totals.assumedFull))
        }
        if totals.assumedSize > 0 && !acknowledgedSpoolSize {
            blockers.append(.unacknowledgedSpoolSize(totals.assumedSize))
        }
        if totals.invalidRows > 0 && !acknowledgedInvalidRows {
            blockers.append(.unacknowledgedInvalidRows(totals.invalidRows))
        }
        if isUnreadableSpoolLayout && !acknowledgedOrdinaryTable { blockers.append(.unacknowledgedOrdinaryTable) }
        return blockers
    }

    // MARK: - Saved profiles

    /// The headings as written.
    public var headings: [String] { Self.headings(sheet, row: headerRow) }

    private static func headings(_ sheet: Sheet, row: Int) -> [String] {
        guard row >= 0, row < sheet.rows.count else { return [] }
        var names = sheet.rows[row].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        while names.last == "" { names.removeLast() }
        return names
    }

    public func profile(named name: String) -> ImportProfile {
        ImportProfile(
            name: name, headings: headings,
            columns: columns.indices.map { field(of: $0)?.rawValue ?? "" },
            // A guess nobody confirmed must not come back later looking like an answer.
            weightUnit: unitNeedsConfirmation ? "" : weightUnit.rawValue,
            dayFirst: dateOrder == .dayFirst, currency: currency, defaultMaterial: defaultMaterial,
            defaultOriginalGrams: defaultOriginalWeight.value, defaultEmptyGrams: defaultEmptyWeight?.value,
            sheetName: sheet.name, headerRow: headerRow, firstDataRow: firstDataRow, lastDataRow: lastDataRow,
            rowCount: sheet.rows.count, defaultManufacturer: defaultManufacturer, defaultLocation: defaultLocation,
            defaultDiameter: defaultDiameter, columnUnits: columns.indices.map { unitOverride(of: $0)?.rawValue ?? "" })
    }

    /// The headings are exactly the ones the profile was saved from.
    public func matches(_ profile: ImportProfile) -> Bool {
        headings.count(where: { !$0.isEmpty }) >= 2 && profile.headings.map { $0.lowercased() } == headings
    }

    /// Alike enough to offer: at least half of the saved headings are here.
    public func resembles(_ profile: ImportProfile) -> Bool {
        let needed = profile.headings.count { !$0.isEmpty }
        guard needed >= 2 else { return false }
        return places(for: profile).contains { place in
            let matched = Self.align(profile, with: Self.headings(table(at: place.sheet), row: place.row)).matched
            return matched >= 2 && matched * 2 >= needed
        }
    }

    /// Why the profile cannot be used on this file, in a sentence; `nil` when it can.
    public func problem(applying profile: ImportProfile) -> String? {
        if case .unfit(let message) = fit(profile) { message } else { nil }
    }

    private struct Fit {
        var sheet: Int
        var headerRow: Int
        /// The profile's column for each of this table's columns.
        var source: [Int: Int]
    }

    private enum Fitting {
        case fits(Fit)
        case unfit(String)
    }

    /// Where the profile's table could be: its own worksheet first, then the current one.
    private func places(for profile: ImportProfile) -> [(sheet: Int, row: Int)] {
        var tabs = sheets.indices.filter { sheets[$0].name == profile.sheetName }
        if sheets.indices.contains(sheetIndex) && !tabs.contains(sheetIndex) { tabs.append(sheetIndex) }
        return tabs.flatMap { tab -> [(sheet: Int, row: Int)] in
            var rows = tab == sheetIndex ? [headerRow] : []
            rows.append(TableStructure.headerRow(of: table(at: tab)))
            if let saved = profile.headerRow { rows.append(saved) }
            var seen = Set<Int>()
            return rows.filter { $0 >= 0 && $0 < table(at: tab).rows.count && seen.insert($0).inserted }
                .map { (tab, $0) }
        }
    }

    /// Pairs columns by heading, preferring the same position. Columns without a heading keep theirs.
    private static func align(_ profile: ImportProfile, with names: [String])
        -> (source: [Int: Int], missing: [Int], matched: Int)
    {
        var source: [Int: Int] = [:]
        var missing: [Int] = []
        for (saved, written) in profile.headings.enumerated() where !written.isEmpty {
            let heading = written.lowercased()
            let same = saved < names.count && names[saved] == heading && source[saved] == nil
            if let column = same ? saved : names.indices.first(where: { names[$0] == heading && source[$0] == nil }) {
                source[column] = saved
            } else {
                missing.append(saved)
            }
        }
        let matched = source.count
        for saved in profile.columns.indices
        where (saved >= profile.headings.count || profile.headings[saved].isEmpty)
            && (saved >= names.count || names[saved].isEmpty) && source[saved] == nil
        {
            source[saved] = saved
        }
        return (source, missing, matched)
    }

    private func fit(_ profile: ImportProfile) -> Fitting {
        let title = "“\(profile.name)”"
        guard profile.headings.count(where: { !$0.isEmpty }) >= 2 else {
            return .unfit("\(title) was saved without column headings, so it cannot be reused.")
        }
        var message = "\(title) does not fit this sheet: its column headings are not here."
        var fewestMissing = Int.max
        for place in places(for: profile) {
            let sheet = table(at: place.sheet)
            let names = Self.headings(sheet, row: place.row)
            let aligned = Self.align(profile, with: names)
            let missing = aligned.missing.filter { $0 < profile.columns.count && !profile.columns[$0].isEmpty }
            if aligned.matched < 2 { continue }
            if !missing.isEmpty {
                if missing.count < fewestMissing {
                    fewestMissing = missing.count
                    let list = missing.map { "“\(profile.headings[$0])”" }.formatted(.list(type: .and))
                    message = "\(title) no longer fits this sheet: there is no column headed \(list)."
                }
                continue
            }
            // The same heading over different contents, such as words where weights were.
            let rows = sheet.rows.dropFirst(place.row + 1).filter { !TableStructure.isTotalLine($0) }
            let wrong = aligned.source.sorted { $0.key < $1.key }.first { column, saved in
                guard saved < profile.columns.count, let field = SpreadsheetField(rawValue: profile.columns[saved]),
                    field.isWeight || field == .price || field == .quantity
                else { return false }
                let values = rows.prefix(500).compactMap { row -> String? in
                    guard column < row.count else { return nil }
                    let value = row[column].trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty || ["-", "–", "—", "n/a", "na", "?"].contains(value.lowercased())
                        ? nil : value
                }
                return !values.isEmpty && !ColumnMatcher.Profile(values).isNumeric
            }
            if let wrong {
                message = "\(title) no longer fits this sheet: “\(names[wrong.key])” does not hold numbers."
                continue
            }
            return .fits(Fit(sheet: place.sheet, headerRow: place.row, source: aligned.source))
        }
        return .unfit(message)
    }

    /// Applies the saved answers if they fit this file; `problem(applying:)` says why not.
    @discardableResult
    public mutating func apply(_ profile: ImportProfile) -> Bool {
        guard case .fits(let fit) = fit(profile) else { return false }
        var notes: [String] = []
        sheetIndex = fit.sheet
        let shift = fit.headerRow - (profile.headerRow ?? fit.headerRow)
        var dataRows = DataRows()
        if profile.firstDataRow != nil || profile.lastDataRow != nil {
            // Row numbers mean nothing on a sheet of another length.
            if profile.rowCount == sheet.rows.count {
                dataRows = DataRows(
                    first: profile.firstDataRow.map { $0 + shift }, last: profile.lastDataRow.map { $0 + shift })
            } else {
                notes.append(
                    "The saved first and last data rows were not used, because this sheet has a different number of rows.")
            }
        }
        dataRowsBySheet[sheetIndex] = dataRows
        analyze(headerRow: fit.headerRow)

        func saved<Value>(_ values: [String], _ column: Int, _ make: (String) -> Value?) -> Value? {
            fit.source[column].flatMap { $0 < values.count ? make(values[$0]) : nil }
        }
        let taken = Set(columns.indices.compactMap { saved(profile.columns, $0, SpreadsheetField.init(rawValue:)) })
        var choices: [Int: SpreadsheetField?] = [:]
        var units: [Int: WeightUnit] = [:]
        for column in columns.indices {
            if fit.source[column] != nil {
                choices.updateValue(saved(profile.columns, column, SpreadsheetField.init(rawValue:)), forKey: column)
                units[column] = saved(profile.columnUnits ?? [], column, WeightUnit.init(rawValue:))
            } else if let guess = columns[column].field, taken.contains(guess) {
                choices.updateValue(nil, forKey: column)
            }
        }
        choicesByTable[table] = choices
        unitsByTable[table] = units
        dateOrder = profile.dayFirst ? .dayFirst : .monthFirst
        currency = profile.currency
        defaultMaterial = profile.defaultMaterial
        defaultOriginalWeight = Grams(profile.defaultOriginalGrams)
        defaultEmptyWeight = profile.defaultEmptyGrams.map { Grams($0) }
        defaultManufacturer = profile.defaultManufacturer ?? ""
        defaultLocation = profile.defaultLocation ?? ""
        defaultDiameter = profile.defaultDiameter
        // A unit written in this file outranks the one remembered.
        confirmation = nil
        if !unitIsStated, let unit = WeightUnit(rawValue: profile.weightUnit) {
            if SpreadsheetImporter.suits(unit, tableSheet, mapping: mapping) {
                confirmUnit(unit)
            } else {
                notes.append(
                    "The saved unit (\(unit.rawValue)) was not used, because these numbers look different. Say what they are in.")
            }
        }
        forgetAcknowledgements()
        profileNotes = notes
        return true
    }
}
