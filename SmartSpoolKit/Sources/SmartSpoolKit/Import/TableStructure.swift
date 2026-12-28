import Foundation

/// Why a row below the headings is not treated as a spool.
public enum SkipReason: String, Sendable {
    case total, repeatedHeading, sectionHeading, otherTable, aboveHeading, outsideRange, leftOut

    public var explanation: String {
        switch self {
        case .total: "Looks like a total or summary line."
        case .repeatedHeading: "Repeats the column headings."
        case .sectionHeading: "Looks like a section heading."
        case .otherTable: "Looks like part of a second table."
        case .aboveHeading: "Is above the column headings."
        case .outsideRange: "Is outside the data rows you chose."
        case .leftOut: "You left this row out."
        }
    }
}

/// Where the table is inside a worksheet.
public enum TableStructure {
    /// How strongly a row reads as column headings.
    static func headingScore(_ row: [String]) -> Double {
        row.reduce(0) { total, cell in
            let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > 60 { return total }
            if let best = ColumnMatcher.headerGuess(trimmed).first { return total + best.score }
            return total + (ColumnMatcher.isVagueWeightHeading(trimmed) ? 0.75 : 0)
        }
    }

    /// The heading row (even below titles), or -1 when the sheet starts straight with spools.
    public static func headerRow(of sheet: Sheet) -> Int {
        var best = (index: -1, score: 0.0)
        for (index, row) in sheet.rows.prefix(30).enumerated() where !isSpool(index, in: sheet) && !(holdsValue(row) && !namesAColumn(row)) {
            let score = headingScore(row)
            // The first row that reads as headings starts the table. A better-headed table further down
            // must not push the rows above it out of sight.
            if score >= 1.5 { return index }
            if score > best.score { best = (index, score) }
        }
        guard let first = sheet.rows.firstIndex(where: { row in row.contains { !isBlank($0) } }) else { return 0 }
        // A first line with numbers or a material in it is a spool, not a heading.
        let looksLikeData = isSpool(first, in: sheet) || holdsValue(sheet.rows[first])
        return best.score > 0 ? best.index : looksLikeData ? -1 : first
    }

    /// A number, or a weight or price with its unit: something headings do not hold.
    private static func holdsValue(_ row: [String]) -> Bool {
        row.contains { !ColumnMatcher.Profile([clean($0)]).numbers.isEmpty }
    }

    /// "Brand" or "Material" itself, which no spool's cells say.
    private static func namesAColumn(_ row: [String]) -> Bool {
        row.contains { cell in
            guard let best = ColumnMatcher.headerGuess(cell).first else { return false }
            return best.score >= 0.9 && [.manufacturer, .material].contains(best.field)
        }
    }

    /// A material or a known maker: column headings never hold these.
    private static func namesFilament(_ row: [String]) -> Bool {
        row.contains { cell in
            let value = clean(cell)
            return ColumnMatcher.manufacturers.contains(value)
                || Material.presets.contains { $0.lowercased() == value }
        }
    }

    /// A spool rather than headings: it names filament, or shares some (not all) of its cells with a
    /// row below that does, the way "Dry Box" recurs down a location column.
    private static func isSpool(_ index: Int, in sheet: Sheet) -> Bool {
        let row = sheet.rows[index]
        if namesFilament(row) { return true }
        let cells = row.map(clean)
        let filled = cells.count { !$0.isEmpty }
        return sheet.rows.dropFirst(index + 1).prefix(5).contains { other in
            guard namesFilament(other) else { return false }
            let below = other.map(clean)
            let shared = cells.indices.count { !cells[$0].isEmpty && $0 < below.count && below[$0] == cells[$0] }
            return shared > 0 && shared < filled
        }
    }

    /// The worksheet most likely to be the inventory.
    public static func bestSheet(_ sheets: [Sheet]) -> Int {
        var best = (index: 0, score: -1.0)
        for (index, sheet) in sheets.enumerated() where !sheet.rows.isEmpty {
            // Numbers adds this tab in front of every Excel export.
            if sheet.name == "Export Summary" && sheets.count > 1 { continue }
            let row = headerRow(of: sheet)
            let headings = row >= 0 && row < sheet.rows.count ? headingScore(sheet.rows[row]) : 0
            // Headings matter most; among similar tabs, the fuller one.
            let score = headings * 1000 + Double(min(sheet.rows.count, 999))
            if score > best.score { best = (index, score) }
        }
        return best.index
    }

    private static let totalWords = ["total", "totals", "grand total", "subtotal", "sub total", "sum", "average", "count"]
    private static let identity: [SpreadsheetField] = [.manufacturer, .productName, .material, .colorName]

    static func isTotalLine(_ cells: [String]) -> Bool {
        let filled = cells.filter { !isBlank($0) }
        guard let cell = filled.first else { return false }
        let first = clean(cell).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        if totalWords.contains(first) { return true }
        // "Total spools: 12" sums up. "Total Filament" beside a material and a color is a maker.
        guard first.hasPrefix("total ") || first.hasPrefix("total:") else { return false }
        return filled.dropFirst().allSatisfy { !ColumnMatcher.Profile([$0]).numbers.isEmpty }
    }

    /// Rows that are not spools, by zero-based row index.
    public static func skippedRows(_ sheet: Sheet, mapping: ColumnMapping) -> [Int: SkipReason] {
        let header =
            mapping.headerRow >= 0 && mapping.headerRow < sheet.rows.count ? sheet.rows[mapping.headerRow] : []
        let headings = header.map(clean)
        let identityColumns = identity.compactMap { mapping.columns[$0] }
        var result: [Int: SkipReason] = [:]
        var inOtherTable = false

        // A title is one cell. Anything fuller, or naming a material, is worth showing.
        for index in sheet.rows.indices.prefix(max(0, mapping.headerRow)) {
            let filled = sheet.rows[index].filter { !isBlank($0) }
            if filled.count >= 2 || ColumnMatcher.Profile(filled).materials > 0 { result[index] = .aboveHeading }
        }

        for index in sheet.rows.indices.dropFirst(max(0, mapping.headerRow + 1)) {
            let cells = sheet.rows[index]
            let filled = cells.filter { !isBlank($0) }
            if filled.isEmpty { continue }
            let repeated = cells.indices.filter {
                $0 < headings.count && !headings[$0].isEmpty && clean(cells[$0]) == headings[$0]
            }
            // Only a true copy of the headings. A spool that shares a brand and a color with the row above
            // is still a spool.
            if repeated.count >= 2 && repeated.count == filled.count
                && repeated.count == headings.count(where: { !$0.isEmpty }) && !holdsValue(cells)
            {
                result[index] = .repeatedHeading
                continue
            }
            // Three or more clear headings lower down start a different table.
            if !namesFilament(cells)
                && filled.count(where: { (ColumnMatcher.headerGuess($0).first?.score ?? 0) >= 0.9 }) >= 3
            {
                inOtherTable = true
            }
            if inOtherTable {
                result[index] = .otherTable
                continue
            }
            if isTotalLine(cells) {
                result[index] = .total
                continue
            }
            let numbersOnly = filled.allSatisfy {
                let digits = $0.trimmingCharacters(in: CharacterSet(charactersIn: " $€£¥gkGK%"))
                return ValueParsing.decimalText(digits, groupsThousands: true) != nil
            }
            let namesNothing = !identityColumns.isEmpty
                && identityColumns.allSatisfy { $0 >= cells.count || isBlank(cells[$0]) }
            if namesNothing && numbersOnly {
                result[index] = .total
            } else if filled.count == 1 && mapping.columns.count >= 3 && !numbersOnly
                && !namesASpool(cells, mapping: mapping)
            {
                result[index] = .sectionHeading
            }
        }
        return result
    }

    /// A lone cell is still a spool when it is a product or material that says what it is made of.
    private static func namesASpool(_ cells: [String], mapping: ColumnMapping) -> Bool {
        [SpreadsheetField.productName, .material].contains { field in
            guard let column = mapping.columns[field], column < cells.count, !isBlank(cells[column]) else { return false }
            return ColumnMatcher.Profile([cells[column]]).materials > 0
        }
    }

    /// Two tables beside each other show up as headings that appear twice.
    public static func hasSideBySideTables(_ sheet: Sheet, headerRow: Int) -> Bool {
        guard headerRow >= 0, headerRow < sheet.rows.count else { return false }
        let headings = sheet.rows[headerRow].map(clean).filter { !$0.isEmpty }
        return headings.count - Set(headings).count >= 2
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }
}
