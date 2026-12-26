import Foundation

public enum SpreadsheetImporter {
    private static let maximumQuantity = 100
    private static let maximumGrams = 100_000.0

    // MARK: - Guessing

    /// Finds the header row (even below titles) and matches its columns to fields. Ambiguous columns
    /// are left out: nothing that could move stock is applied without the heading saying what it is.
    public static func guess(_ sheet: Sheet, currency: String, headerRow: Int? = nil) -> ColumnMapping {
        let headerRow = headerRow ?? TableStructure.headerRow(of: sheet)
        var columns: [SpreadsheetField: Int] = [:]
        for column in analyze(sheet, headerRow: headerRow) {
            if let field = column.field { columns[field] = column.id }
        }
        var mapping = ColumnMapping(
            headerRow: headerRow, columns: columns, weightUnit: .grams,
            dateOrder: currency == "USD" ? .monthFirst : .dayFirst, currency: currency, defaultMaterial: "")
        mapping.weightUnit = guessUnit(sheet, mapping: mapping).unit

        for field in [SpreadsheetField.purchaseDate, .openedDate, .lastDriedDate] {
            guard let column = columns[field] else { continue }
            for row in sheet.rows.dropFirst(headerRow + 1).prefix(500) where column < row.count {
                let parts = row[column].split { "/.-".contains($0) }
                guard parts.count == 3, parts[0].count <= 2, let first = Int(parts[0]), let second = Int(parts[1])
                else { continue }
                if first > 12 { mapping.dateOrder = .dayFirst }
                if second > 12 { mapping.dateOrder = .monthFirst }
            }
        }
        return mapping
    }

    public static func analyze(_ sheet: Sheet, headerRow: Int) -> [ColumnAnalysis] {
        let header = headerRow >= 0 && headerRow < sheet.rows.count ? sheet.rows[headerRow] : []
        // A totals line must not sway what a column looks like.
        let rows = sheet.rows.dropFirst(max(0, headerRow + 1)).filter { !TableStructure.isTotalLine($0) }
        return ColumnMatcher.analyze(header: header, rows: rows[...])
    }

    /// Mapped weight columns that hold bare numbers: neither the heading nor the cells say the unit.
    public static func unstatedWeightFields(_ sheet: Sheet, mapping: ColumnMapping) -> [SpreadsheetField] {
        let header =
            mapping.headerRow >= 0 && mapping.headerRow < sheet.rows.count ? sheet.rows[mapping.headerRow] : []
        let data = sheet.rows.dropFirst(max(0, mapping.headerRow + 1)).prefix(2000)
        return mapping.columns.filter { $0.key.isWeight }.sorted { $0.value < $1.value }.compactMap { field, column in
            if column < header.count && headerUnit(header[column]) != nil { return nil }
            let cells = data.compactMap { column < $0.count && !isBlank($0[column]) ? $0[column] : nil }
            // An empty reel column has nothing to convert.
            if cells.isEmpty && field == .emptyWeight { return nil }
            // "750 g" in every cell states it too.
            return !cells.isEmpty && cells.allSatisfy { headerUnit($0) != nil || $0.hasSuffix("%") } ? nil : field
        }
    }

    /// The unit for bare numbers, and whether the file itself says it. An unstated unit must be confirmed.
    public static func guessUnit(_ sheet: Sheet, mapping: ColumnMapping) -> (unit: WeightUnit, isStated: Bool) {
        let header =
            mapping.headerRow >= 0 && mapping.headerRow < sheet.rows.count ? sheet.rows[mapping.headerRow] : []
        let data = sheet.rows.dropFirst(max(0, mapping.headerRow + 1)).prefix(2000)
        // One labelled column says nothing about an unlabelled one beside it, a reel's included.
        let isStated = unstatedWeightFields(sheet, mapping: mapping).isEmpty
        // The reel's heading does not set the unit for the filament.
        let weights = mapping.columns.filter { $0.key.isWeight && $0.key != .emptyWeight }.sorted { $0.value < $1.value }
        if let unit = weights.lazy.compactMap({ $0.value < header.count ? headerUnit(header[$0.value]) : nil }).first {
            return (unit, isStated)
        }

        // Bare values such as 1 or 0.75 are kilograms; nobody owns a 1 g spool.
        func numbers(_ fields: [SpreadsheetField]) -> [Double] {
            fields.compactMap { mapping.columns[$0] }.flatMap { column in
                data.compactMap {
                    column < $0.count ? Double($0[column].replacingOccurrences(of: ",", with: ".")) : nil
                }
            }
        }
        let originals = numbers([.originalWeight])
        let others = numbers([.remainingWeight, .usedWeight])
        var unit = WeightUnit.grams
        if !originals.isEmpty {
            if originals.allSatisfy({ $0 > 0 && $0 <= 5.5 }) { unit = .kilograms }
        } else if others.allSatisfy({ $0 >= 0 && $0 <= 5.5 }) && others.contains(where: { $0 != $0.rounded() }) {
            unit = .kilograms
        }
        return (unit, isStated)
    }

    /// Lowercased, without units, currency signs or punctuation.
    static func normalizedHeader(_ text: String) -> String {
        var stripped = ""
        var depth = 0
        for character in text.lowercased().prefix(80) {
            if character == "(" || character == "[" {
                depth += 1
            } else if character == ")" || character == "]" {
                depth = max(0, depth - 1)
            } else if depth == 0 {
                stripped.append(character.isLetter || character.isNumber || character == "#" ? character : " ")
            }
        }
        var words = stripped.split(separator: " ").map(String.init)
        while words.count > 1, let last = words.last,
            WeightUnit(word: last) != nil || ["mm", "c", "usd", "eur", "gbp", "cad", "in"].contains(last)
        {
            words.removeLast()
        }
        if words.count > 1, let first = words.first, ["grams", "kg"].contains(first), words[1] != "left",
            words[1] != "used", words[1] != "remaining"
        {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    static func headerUnit(_ header: String) -> WeightUnit? {
        header.lowercased().split { !$0.isLetter }.reversed().lazy.compactMap { WeightUnit(word: String($0)) }.first
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    // MARK: - Preview

    /// `including` names rows (as numbered in the spreadsheet) to read although they do not look like spools.
    public static func preview(
        _ sheet: Sheet, mapping: ColumnMapping, existing: [Spool], including: Set<Int> = []
    ) -> [ImportRow] {
        let header =
            mapping.headerRow >= 0 && mapping.headerRow < sheet.rows.count ? sheet.rows[mapping.headerRow] : []
        // A heading's own unit always beats the sheet-wide one, unless every weight column states the same
        // unit: then the user may overrule them all at once.
        var columnUnits: [SpreadsheetField: WeightUnit] = [:]
        for (field, column) in mapping.columns where field.isWeight && column >= 0 && column < header.count {
            columnUnits[field] = headerUnit(header[column])
        }
        let everyColumnStates = mapping.columns.keys
            .allSatisfy { !$0.isWeight || columnUnits[$0] != nil }
        if Set(columnUnits.values).count < 2 && everyColumnStates { columnUnits = [:] }
        let percentFields = Set(
            mapping.columns.filter { entry in
                guard entry.value >= 0 && entry.value < header.count else { return false }
                let name = header[entry.value].lowercased()
                return ["%", "percent", "pct"].contains(where: name.contains)
            }.keys)
        let skipped = TableStructure.skippedRows(sheet, mapping: mapping)

        let inventory = Set(existing.filter { !$0.isVoided }.map(Key.init))
        var seen: [Key: Int] = [:]
        var result: [ImportRow] = []
        var total = 0

        for index in sheet.rows.indices {
            let cells = sheet.rows[index]
            if cells.allSatisfy(isBlank) { continue }
            // At and above the headings, only rows worth mentioning.
            if index <= mapping.headerRow && skipped[index] == nil { continue }
            if let reason = skipped[index], !including.contains(index + 1) {
                let text = cells.filter { !isBlank($0) }.joined(separator: " · ")
                result.append(ImportRow(
                    id: index + 1, spools: [], errors: [], warnings: [], isDuplicate: false,
                    summary: String(text.prefix(200)), skipped: reason))
                continue
            }
            var reader = RowReader(
                cells: cells, header: header, mapping: mapping, columnUnits: columnUnits, percentFields: percentFields)
            var row = reader.row(index + 1)
            if let new = row.spools.first {
                let key = Key(new.spool)
                if inventory.contains(key) {
                    row.isDuplicate = true
                    row.warnings.append("This looks like a spool that is already in your inventory.")
                }
                if let earlier = seen[key] {
                    row.warnings.append(
                        "Same details as row \(earlier). That is fine if you own more than one of these spools.")
                } else {
                    seen[key] = index + 1
                }
                total += row.spools.count
                if total > 20_000 {
                    row.spools = []
                    row.errors.append("Too many spools for one import. Split the spreadsheet into smaller files.")
                }
            }
            result.append(row)
        }
        return result
    }

    private struct Key: Hashable {
        let parts: [String]
        let original: Grams

        init(_ spool: Spool) {
            parts =
                [spool.manufacturer, spool.productName, spool.material, spool.colorName, spool.lot].map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                } + [spool.purchaseDate.map(ValueParsing.isoDay) ?? ""]
            original = spool.originalNetWeight
        }
    }

    private struct RowReader {
        let cells: [String]
        let mapping: ColumnMapping
        let columnUnits: [SpreadsheetField: WeightUnit]
        let percentFields: Set<SpreadsheetField>
        let header: [String]
        var problems: [RowProblem] = []
        var errors: [String] { problems.map(\.reason) }
        var warnings: [String] = []
        var assumedFull = false

        init(
            cells: [String], header: [String], mapping: ColumnMapping, columnUnits: [SpreadsheetField: WeightUnit],
            percentFields: Set<SpreadsheetField>
        ) {
            self.header = header
            self.percentFields = percentFields
            self.cells = cells
            self.mapping = mapping
            self.columnUnits = columnUnits
        }

        func raw(_ field: SpreadsheetField) -> String {
            guard let column = mapping.columns[field], column >= 0, column < cells.count else { return "" }
            return cells[column].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Records why a row cannot be imported, naming the cell at fault and what to do about it.
        mutating func fail(_ field: SpreadsheetField, _ reason: String, fix: String) {
            let column = mapping.columns[field]
            let name = column.map { $0 >= 0 && $0 < header.count && !header[$0].isEmpty ? header[$0] : "Column \($0 + 1)" }
            problems.append(RowProblem(
                field: field, column: column, columnName: name ?? field.title,
                value: String(raw(field).prefix(200)), reason: reason, suggestion: fix))
        }

        /// The cell's text, with formula errors reported and the export's injection guard removed.
        mutating func text(_ field: SpreadsheetField) -> String {
            var value = raw(field)
            if value == XLSXReader.uncalculated {
                fail(field, "\(field.title) is a formula with no saved result.",
                     fix: "Type the number here, or open the file in your spreadsheet app and save it again.")
                return ""
            }
            if ["#REF!", "#VALUE!", "#DIV/0!", "#NAME?", "#N/A", "#NUM!", "#NULL!"].contains(value) {
                fail(field, "\(field.title) contains the spreadsheet error \(value).", fix: "Type the right value here.")
                return ""
            }
            if value.hasPrefix("'"), let second = value.dropFirst().first, "=+-@".contains(second) {
                value.removeFirst()
            }
            return String(value.prefix(10_000))
        }

        /// Grams, or `nil` when blank or unreadable (the latter also records an error).
        mutating func weight(_ field: SpreadsheetField, of original: Grams? = nil) -> Grams? {
            let value = text(field)
            if value.isEmpty || ["-", "–", "—", "n/a", "na", "?"].contains(value.lowercased()) { return nil }
            // Words people write instead of a number, only where their meaning is certain.
            if field == .remainingWeight, let original {
                if ["full", "new", "sealed", "unopened"].contains(value.lowercased()) { return original }
                if value.lowercased() == "empty" { return .zero }
            }
            let unit = columnUnits[field] ?? mapping.weightUnit
            // A "Remaining (%)" column holds bare numbers that are still percentages.
            var written = value
            if percentFields.contains(field) && !written.hasSuffix("%") {
                written += "%"
            }
            if percentFields.contains(field), let number = Double(value), number > 0, number <= 1 {
                warnings.append("\(field.title) “\(value)” is read as \(value)%, not a fraction. Check it.")
            }
            guard let parsed = ValueParsing.weight(written, unit: unit) else {
                fail(field, "\(field.title) “\(value)” is not a weight.", fix: "Type a number, such as 750 or 0.75 kg.")
                return nil
            }
            var grams: Double
            switch parsed {
            case .fraction(let fraction):
                guard let original else {
                    fail(field, "\(field.title) cannot be a percentage.", fix: "Type the weight as a number.")
                    return nil
                }
                grams = original.value * fraction
            case .grams(let amount, let used):
                grams = amount
                if field == .remainingWeight && used == .grams && amount > 0 && amount < 6 {
                    warnings.append("\(field.title) “\(value)” is only a few grams. Check the weight unit.")
                }
                if used == .grams && ValueParsing.isDotGrouped(value) {
                    warnings.append("\(field.title) “\(value)” was read as \(Grams(amount).formatted).")
                }
                // Empty spools are often written in grams even in a kilogram sheet.
                if field == .emptyWeight && used != .grams && amount >= 20_000 {
                    grams = amount / used.gramsPerUnit
                    warnings.append("Empty spool weight “\(value)” was read as grams.")
                }
            }
            if grams < 0 {
                fail(field, "\(field.title) cannot be negative.", fix: "Type 0 if the spool is used up.")
                return nil
            }
            if grams > SpreadsheetImporter.maximumGrams {
                fail(field, "\(field.title) “\(value)” is implausibly heavy.", fix: "Check the weight unit, or correct the number.")
                return nil
            }
            return Grams(grams)
        }

        mutating func temperature(_ field: SpreadsheetField) -> Int? {
            var value = text(field)
            if value.isEmpty { return nil }
            value = value.replacingOccurrences(of: "°", with: "")
            if value.uppercased().hasSuffix("C") { value.removeLast() }
            guard let number = Double(value.trimmingCharacters(in: .whitespaces)), number >= 0, number <= 600 else {
                warnings.append("\(field.title) “\(text(field))” was not understood and was left blank.")
                return nil
            }
            return Int(number.rounded())
        }

        mutating func date(_ field: SpreadsheetField) -> Date? {
            let value = text(field)
            if value.isEmpty { return nil }
            guard let date = ValueParsing.date(value, order: mapping.dateOrder) else {
                warnings.append("\(field.title) “\(value)” was not understood and was left blank.")
                return nil
            }
            return date
        }

        mutating func row(_ number: Int) -> ImportRow {
            var spool = Spool()
            spool.manufacturer = text(.manufacturer)
            spool.productName = text(.productName)
            spool.colorName = text(.colorName)

            var material = text(.material)
            if material.isEmpty {
                if !mapping.defaultMaterial.isEmpty {
                    material = mapping.defaultMaterial
                    warnings.append("No material given; using \(material).")
                } else if let inferred = Self.inferMaterial(spool.productName) {
                    material = inferred
                    warnings.append("No material given; taken from the product name as \(material).")
                } else {
                    fail(.material, "No material given.", fix: "Type it here, such as PLA, or set a material for blank rows.")
                }
            }
            spool.material =
                Material.presets.first { $0.caseInsensitiveCompare(material) == .orderedSame } ?? material

            let hex = text(.colorHex)
            var swatch = ValueParsing.normalizedHex(hex)
            if swatch == nil && !hex.isEmpty { warnings.append("Color code “\(hex)” was not understood.") }
            if swatch == nil, spool.colorName.hasPrefix("#"), let own = ValueParsing.normalizedHex(spool.colorName) {
                swatch = own
                spool.colorName = ""
            }
            spool.colorHex = swatch ?? ValueParsing.colorHex(named: spool.colorName)

            var diameter = text(.diameter).lowercased()
            if !diameter.isEmpty {
                if diameter.hasSuffix("mm") { diameter.removeLast(2) }
                if let value = ValueParsing.decimalText(diameter, groupsThousands: false).flatMap(Double.init),
                    value > 0, value < 10
                {
                    spool.diameterMM = value
                } else {
                    fail(.diameter, "Diameter “\(text(.diameter))” is not a filament diameter.", fix: "Type 1.75 or 2.85.")
                }
            }

            let errorsBeforeOriginal = errors.count
            if let original = weight(.originalWeight) {
                if original <= .zero {
                    fail(.originalWeight, "Original weight must be more than zero.", fix: "Type the full spool size, such as 1000.")
                } else {
                    spool.originalNetWeight = original
                    if original < Grams(20) {
                        warnings.append(
                            "An original weight of \(original.formatted) is unusually small. Check the weight unit.")
                    }
                }
            } else if errors.count == errorsBeforeOriginal {
                spool.originalNetWeight = mapping.defaultOriginalWeight
                let size = mapping.defaultOriginalWeight == Grams(1000) ? "1 kg" : mapping.defaultOriginalWeight.formatted
                warnings.append("No original weight given; assuming \(size).")
            }

            var reel = weight(.emptyWeight)
            if let written = reel, written < Grams(20) {
                // Zero means not known. Anything else this light is a kilogram figure in a gram sheet,
                // and subtracting it would count the reel as filament.
                if written > .zero {
                    fail(.emptyWeight, "Empty spool weight “\(text(.emptyWeight))” is too light to be a reel.",
                         fix: "Write it with its unit, such as 200 g or 0.2 kg.")
                }
                reel = nil
            }
            spool.emptySpoolWeight = reel ?? mapping.defaultEmptyWeight
            let original = spool.originalNetWeight

            var remaining = original
            let errorsBeforeRemaining = errors.count
            let left = weight(.remainingWeight, of: original)
            let gross = weight(.grossWeight)
            let used = weight(.usedWeight, of: original)
            if errors.count > errorsBeforeRemaining {
                // Already reported; do not guess a replacement.
            } else if let left {
                remaining = left
                if left > original {
                    warnings.append("Remaining weight is more than the original weight.")
                }
            } else if let gross, let empty = spool.emptySpoolWeight {
                if gross < empty {
                    fail(.grossWeight, "The weight with spool is less than the empty spool weight.", fix: "Correct one of the two weights.")
                } else {
                    remaining = gross - empty
                }
            } else if let used {
                if gross != nil { warnings.append("Weight with spool ignored: the empty spool weight is missing.") }
                if used > original {
                    fail(.usedWeight, "Used weight is more than the original weight.", fix: "Correct the amount used or the full spool size.")
                } else {
                    remaining = original - used
                }
            } else if gross != nil {
                // Calling a weighed spool full would be wrong; the reel weight is what is missing.
                fail(.grossWeight, "This spool was weighed with its reel, but the empty reel weight is unknown.",
                     fix: "Set a weight for empty reels, or type the amount left.")
            } else {
                assumedFull = true
                warnings.append("No remaining weight given; assuming the spool is full.")
            }

            spool.currency = mapping.currency
            let price = text(.price)
            if !price.isEmpty && !["-", "–", "—", "n/a", "na", "?"].contains(price.lowercased()) {
                if let parsed = ValueParsing.price(price, dollar: mapping.currency), parsed.amount >= 0,
                    parsed.amount <= 10_000_000
                {
                    spool.purchasePrice = parsed.amount
                    spool.currency = parsed.currency ?? mapping.currency
                } else {
                    fail(.price, "Price “\(price)” is not a valid amount.", fix: "Type a number such as 24.99, or clear the cell.")
                }
            }
            let currency = text(.currency)
            if !currency.isEmpty {
                if let code = ValueParsing.currency(currency, dollar: mapping.currency) {
                    spool.currency = code
                } else {
                    warnings.append("Currency “\(currency)” was not understood; using \(spool.currency).")
                }
            }

            spool.purchaseDate = date(.purchaseDate)
            spool.openedDate = date(.openedDate)
            spool.lastDriedDate = date(.lastDriedDate)
            spool.isArchived = ["yes", "true", "1", "archived"].contains(text(.archived).lowercased())
            spool.location = text(.location)
            spool.supplier = text(.supplier)
            spool.productURL = text(.productURL)
            spool.lot = text(.lot)
            spool.notes = text(.notes)
            spool.nozzleTemperature = temperature(.nozzleTemperature)
            spool.bedTemperature = temperature(.bedTemperature)

            var quantity = 1
            let count = text(.quantity)
            if !count.isEmpty {
                if let value = Double(count), value == value.rounded(), value >= 1,
                    value <= Double(SpreadsheetImporter.maximumQuantity)
                {
                    quantity = Int(value)
                } else {
                    fail(.quantity, "Quantity “\(count)” must be a whole number from 1 to \(SpreadsheetImporter.maximumQuantity).",
                         fix: "Type how many of this spool you have.")
                }
            }

            let spools: [NewSpool] =
                errors.isEmpty
                ? (0..<quantity).map { _ in
                    var copy = spool
                    copy.id = UUID()
                    return NewSpool(copy, remaining: remaining)
                } : []

            var summary = [spool.manufacturer, spool.productName, spool.material, spool.colorName]
                .filter { !$0.isEmpty }.joined(separator: " ")
            if errors.isEmpty { summary += " – \(remaining.formatted) of \(original.formatted)" }
            if quantity > 1 { summary += " ×\(quantity)" }

            return ImportRow(
                id: number, spools: spools, errors: errors, warnings: warnings, isDuplicate: false, summary: summary,
                problems: problems, assumedFull: assumedFull)
        }

        static func inferMaterial(_ product: String) -> String? {
            let words = product.uppercased().replacingOccurrences(of: "PET-G", with: "PETG")
                .split { !$0.isLetter && !$0.isNumber && $0 != "+" }.map(String.init)
            for word in words {
                if let preset = Material.presets.first(where: { $0.uppercased() == word }) { return preset }
                if ["PA", "PA6", "PA12"].contains(word) { return "Nylon" }
            }
            return nil
        }
    }
}
