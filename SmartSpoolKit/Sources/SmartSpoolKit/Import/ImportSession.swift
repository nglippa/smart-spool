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
    case unacknowledgedInvalidRows(Int)
}

public struct ImportTotals: Sendable, Equatable {
    public var spools = 0
    public var remaining = Grams.zero
    public var invalidRows = 0
    public var duplicateRows = 0
    public var skippedRows = 0
    /// Spools that will be imported as full because nothing says how much is left.
    public var assumedFull = 0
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
    public var includeDuplicates = false { didSet { forgetAcknowledgements() } }
    public var acknowledgedFullSpools = false
    public var acknowledgedInvalidRows = false

    /// Answers per table (worksheet and heading row), so going back and forth loses nothing.
    private var choicesByTable: [Table: [Int: SpreadsheetField?]] = [:]
    private var editsBySheet: [Int: [Cell: String]] = [:]
    private var includedBySheet: [Int: Set<Int>] = [:]
    private var confirmation: Confirmation?

    /// A unit the user picked holds only for the weight columns they were looking at.
    private struct Confirmation: Sendable {
        var unit: WeightUnit
        var table: Table
        var columns: [SpreadsheetField: Int]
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
        sheetIndex = TableStructure.bestSheet(sheets)
        if sheets.indices.contains(sheetIndex) { analyze(headerRow: TableStructure.headerRow(of: sheets[sheetIndex])) }
    }

    // MARK: - Table

    public var sheet: Sheet { sheets.indices.contains(sheetIndex) ? sheets[sheetIndex] : Sheet(name: "", rows: []) }

    public mutating func selectSheet(_ index: Int) {
        guard sheets.indices.contains(index), index != sheetIndex else { return }
        sheetIndex = index
        analyze(headerRow: TableStructure.headerRow(of: sheets[index]))
    }

    /// -1 means the sheet has no heading row.
    public mutating func selectHeaderRow(_ row: Int) {
        guard row >= -1, row < max(1, sheet.rows.count), row != headerRow else { return }
        analyze(headerRow: row)
    }

    private mutating func analyze(headerRow row: Int) {
        headerRow = row
        columns = SpreadsheetImporter.analyze(sheet, headerRow: row)
        dateOrder = SpreadsheetImporter.guess(sheet, currency: currency, headerRow: row).dateOrder
        forgetAcknowledgements()
    }

    /// Anything that changes what would be imported asks for the ticks again.
    private mutating func forgetAcknowledgements() {
        acknowledgedFullSpools = false
        acknowledgedInvalidRows = false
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
        mapping.weightUnit = pickedUnit(for: mapping) ?? SpreadsheetImporter.guessUnit(sheet, mapping: mapping).unit
        return mapping
    }

    // MARK: - Units

    public var weightUnit: WeightUnit { mapping.weightUnit }

    public var hasWeightColumn: Bool { mapping.columns.keys.contains(where: \.isWeight) }

    /// Whether the file itself says what its weights are measured in.
    public var unitIsStated: Bool { SpreadsheetImporter.guessUnit(sheet, mapping: mapping).isStated }

    public var unitNeedsConfirmation: Bool {
        hasWeightColumn && !unitIsStated && pickedUnit(for: mapping) == nil
    }

    public mutating func confirmUnit(_ unit: WeightUnit) {
        confirmation = Confirmation(unit: unit, table: table, columns: weightColumns(mapping))
        forgetAcknowledgements()
    }

    private func weightColumns(_ mapping: ColumnMapping) -> [SpreadsheetField: Int] {
        mapping.columns.filter { $0.key.isWeight }
    }

    private func pickedUnit(for mapping: ColumnMapping) -> WeightUnit? {
        guard let confirmation, confirmation.table == table, confirmation.columns == weightColumns(mapping) else {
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
        forgetAcknowledgements()
    }

    public mutating func include(row: Int, _ included: Bool) {
        if included {
            includedBySheet[sheetIndex, default: []].insert(row)
        } else {
            includedBySheet[sheetIndex]?.remove(row)
        }
        forgetAcknowledgements()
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
        SpreadsheetImporter.preview(
            correctedSheet, mapping: mapping, existing: existing, including: includedBySheet[sheetIndex] ?? [])
    }

    public func rowsToImport(_ rows: [ImportRow]) -> [ImportRow] {
        rows.filter { $0.errors.isEmpty && !$0.spools.isEmpty && (includeDuplicates || !$0.isDuplicate) }
    }

    public func totals(_ rows: [ImportRow]) -> ImportTotals {
        var totals = ImportTotals()
        for row in rowsToImport(rows) {
            totals.spools += row.spools.count
            totals.remaining = row.spools.reduce(totals.remaining) { $0 + $1.remaining }
            if row.assumedFull { totals.assumedFull += row.spools.count }
        }
        totals.invalidRows = rows.count { !$0.errors.isEmpty }
        totals.duplicateRows = rows.count { $0.isDuplicate }
        totals.skippedRows = rows.count { $0.skipped != nil }
        return totals
    }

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
        if totals.invalidRows > 0 && !acknowledgedInvalidRows {
            blockers.append(.unacknowledgedInvalidRows(totals.invalidRows))
        }
        return blockers
    }

    // MARK: - Saved profiles

    /// The headings as written. A profile applies only when these are identical.
    public var headings: [String] {
        guard headerRow >= 0, headerRow < sheet.rows.count else { return [] }
        var names = sheet.rows[headerRow].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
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
            defaultOriginalGrams: defaultOriginalWeight.value, defaultEmptyGrams: defaultEmptyWeight?.value)
    }

    public func matches(_ profile: ImportProfile) -> Bool {
        headings.count(where: { !$0.isEmpty }) >= 2 && profile.headings == headings
    }

    @discardableResult
    public mutating func apply(_ profile: ImportProfile) -> Bool {
        guard matches(profile) else { return false }
        var choices: [Int: SpreadsheetField?] = [:]
        for column in columns.indices {
            let raw = column < profile.columns.count ? profile.columns[column] : ""
            choices.updateValue(SpreadsheetField(rawValue: raw), forKey: column)
        }
        choicesByTable[table] = choices
        dateOrder = profile.dayFirst ? .dayFirst : .monthFirst
        currency = profile.currency
        defaultMaterial = profile.defaultMaterial
        defaultOriginalWeight = Grams(profile.defaultOriginalGrams)
        defaultEmptyWeight = profile.defaultEmptyGrams.map { Grams($0) }
        // A unit written in this file outranks the one remembered.
        confirmation = nil
        if !unitIsStated, let unit = WeightUnit(rawValue: profile.weightUnit) { confirmUnit(unit) }
        forgetAcknowledgements()
        return true
    }
}
