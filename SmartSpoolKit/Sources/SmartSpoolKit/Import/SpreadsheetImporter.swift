import Foundation

public enum SpreadsheetImporter {
    private static let maximumQuantity = 100
    private static let maximumGrams = 100_000.0

    // MARK: - Guessing

    /// Finds the header row (even below titles) and matches its columns to fields.
    public static func guess(_ sheet: Sheet, currency: String) -> ColumnMapping {
        var headerRow = 0
        var columns: [SpreadsheetField: Int] = [:]
        for (index, row) in sheet.rows.prefix(30).enumerated() {
            let matched = match(row)
            if matched.count > columns.count {
                headerRow = index
                columns = matched
            }
        }
        if columns.isEmpty {
            headerRow = sheet.rows.firstIndex { row in row.contains { !isBlank($0) } } ?? 0
        }

        // "Spool weight" means the full roll to some people and the bare reel to others.
        if headerRow < sheet.rows.count,
            let column = sheet.rows[headerRow].map(normalizedHeader).firstIndex(of: "spool weight"),
            !columns.values.contains(column)
        {
            let values = sheet.rows.dropFirst(headerRow + 1).prefix(500).compactMap {
                column < $0.count ? Double($0[column].replacingOccurrences(of: ",", with: "")) : nil
            }
            // Only values that can be nothing else are used; anything odd is left for the user to choose.
            let rolls: Set<Double> = [0.5, 0.75, 1, 2, 2.5, 3, 5, 500, 750, 800, 1000, 2000, 2500, 3000, 5000]
            if columns[.originalWeight] != nil {
                if columns[.emptyWeight] == nil && !values.isEmpty && values.allSatisfy({ $0 >= 50 && $0 < 400 }) {
                    columns[.emptyWeight] = column
                }
            } else if !values.isEmpty && values.allSatisfy(rolls.contains) {
                columns[.originalWeight] = column
            }
        }

        var mapping = ColumnMapping(
            headerRow: headerRow, columns: columns, weightUnit: .grams,
            dateOrder: currency == "USD" ? .monthFirst : .dayFirst, currency: currency, defaultMaterial: "")

        let header = headerRow < sheet.rows.count ? sheet.rows[headerRow] : []
        let data = sheet.rows.dropFirst(headerRow + 1).prefix(500)
        let units = columns.filter { $0.key.isWeight && $0.key != .emptyWeight }
            .sorted { $0.value < $1.value }
            .compactMap { $0.value < header.count ? headerUnit(header[$0.value]) : nil }
        if let unit = units.first {
            mapping.weightUnit = unit
        } else {
            // Bare values such as 1 or 0.75 are kilograms; nobody owns a 1 g spool.
            func numbers(_ fields: [SpreadsheetField]) -> [Double] {
                fields.compactMap { columns[$0] }.flatMap { column in
                    data.compactMap {
                        column < $0.count ? Double($0[column].replacingOccurrences(of: ",", with: ".")) : nil
                    }
                }
            }
            let originals = numbers([.originalWeight])
            let others = numbers([.remainingWeight, .usedWeight])
            if !originals.isEmpty {
                if originals.allSatisfy({ $0 > 0 && $0 <= 5.5 }) { mapping.weightUnit = .kilograms }
            } else if others.allSatisfy({ $0 >= 0 && $0 <= 5.5 }) && others.contains(where: { $0 != $0.rounded() }) {
                mapping.weightUnit = .kilograms
            }
        }

        for field in [SpreadsheetField.purchaseDate, .openedDate, .lastDriedDate] {
            guard let column = columns[field] else { continue }
            for row in data where column < row.count {
                let parts = row[column].split { "/.-".contains($0) }
                guard parts.count == 3, parts[0].count <= 2, let first = Int(parts[0]), let second = Int(parts[1])
                else { continue }
                if first > 12 { mapping.dateOrder = .dayFirst }
                if second > 12 { mapping.dateOrder = .monthFirst }
            }
        }
        return mapping
    }

    private static func match(_ row: [String]) -> [SpreadsheetField: Int] {
        let headers = row.map(normalizedHeader)
        var result: [SpreadsheetField: Int] = [:]
        var taken = Set<Int>()
        // Best synonym first across all fields, so "Filament Type" is material before "Filament" is a name.
        let candidates = SpreadsheetField.allCases.flatMap { field in
            field.synonyms.enumerated().map { (rank: $0.offset, field: field, synonym: $0.element) }
        }.sorted { $0.rank < $1.rank }
        for candidate in candidates where result[candidate.field] == nil {
            if let index = headers.indices.first(where: {
                !taken.contains($0) && headers[$0] == candidate.synonym && !(candidate.field.isWeight && isLength(row[$0]))
            }) {
                result[candidate.field] = index
                taken.insert(index)
            }
        }
        return result
    }

    /// "Remaining (m)" is filament length, which must never be read as grams.
    private static func isLength(_ header: String) -> Bool {
        let words = header.lowercased().split { !$0.isLetter }.map(String.init)
        return words.contains { ["m", "mm", "meter", "meters", "metre", "metres", "length", "ft", "feet"].contains($0) }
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

    private static func headerUnit(_ header: String) -> WeightUnit? {
        header.lowercased().split { !$0.isLetter }.reversed().lazy.compactMap { WeightUnit(word: String($0)) }.first
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    // MARK: - Preview

    public static func preview(_ sheet: Sheet, mapping: ColumnMapping, existing: [Spool]) -> [ImportRow] {
        let header =
            mapping.headerRow >= 0 && mapping.headerRow < sheet.rows.count ? sheet.rows[mapping.headerRow] : []
        // Honour per-column header units only when the columns disagree with each other.
        var columnUnits: [SpreadsheetField: WeightUnit] = [:]
        for (field, column) in mapping.columns where field.isWeight && column >= 0 && column < header.count {
            columnUnits[field] = headerUnit(header[column])
        }
        if Set(columnUnits.values).count < 2 { columnUnits = [:] }
        let percentFields = Set(
            mapping.columns.filter { $0.value >= 0 && $0.value < header.count && header[$0.value].contains("%") }.keys)

        let inventory = Set(existing.filter { !$0.isVoided }.map(Key.init))
        var seen: [Key: Int] = [:]
        var result: [ImportRow] = []
        var total = 0

        for index in sheet.rows.indices.dropFirst(max(0, mapping.headerRow + 1)) {
            let cells = sheet.rows[index]
            if cells.allSatisfy(isBlank) { continue }
            var reader = RowReader(
                cells: cells, mapping: mapping, columnUnits: columnUnits, percentFields: percentFields)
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
        var errors: [String] = []
        var warnings: [String] = []

        init(
            cells: [String], mapping: ColumnMapping, columnUnits: [SpreadsheetField: WeightUnit],
            percentFields: Set<SpreadsheetField>
        ) {
            self.percentFields = percentFields
            self.cells = cells
            self.mapping = mapping
            self.columnUnits = columnUnits
        }

        func raw(_ field: SpreadsheetField) -> String {
            guard let column = mapping.columns[field], column >= 0, column < cells.count else { return "" }
            return cells[column].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// The cell's text, with formula errors reported and the export's injection guard removed.
        mutating func text(_ field: SpreadsheetField) -> String {
            var value = raw(field)
            if value == XLSXReader.uncalculated {
                errors.append(
                    "\(field.title) is a formula with no saved result. Open the file in Excel, save it, and import again.")
                return ""
            }
            if ["#REF!", "#VALUE!", "#DIV/0!", "#NAME?", "#N/A", "#NUM!", "#NULL!"].contains(value) {
                errors.append("\(field.title) contains the spreadsheet error \(value).")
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
                errors.append("\(field.title) “\(value)” is not a weight.")
                return nil
            }
            var grams: Double
            switch parsed {
            case .fraction(let fraction):
                guard let original else {
                    errors.append("\(field.title) cannot be a percentage.")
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
                errors.append("\(field.title) cannot be negative.")
                return nil
            }
            if grams > SpreadsheetImporter.maximumGrams {
                errors.append("\(field.title) “\(value)” is implausibly heavy. Check the weight unit.")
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
                    errors.append("No material given. Fill it in or choose a default material.")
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
                    errors.append("Diameter “\(text(.diameter))” is not a filament diameter.")
                }
            }

            let errorsBeforeOriginal = errors.count
            if let original = weight(.originalWeight) {
                if original <= .zero {
                    errors.append("Original weight must be more than zero.")
                } else {
                    spool.originalNetWeight = original
                    if original < Grams(20) {
                        warnings.append(
                            "An original weight of \(original.formatted) is unusually small. Check the weight unit.")
                    }
                }
            } else if errors.count == errorsBeforeOriginal {
                warnings.append("No original weight given; assuming 1 kg.")
            }

            spool.emptySpoolWeight = weight(.emptyWeight)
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
                    errors.append("The weight with spool is less than the empty spool weight.")
                } else {
                    remaining = gross - empty
                }
            } else if let used {
                if gross != nil { warnings.append("Weight with spool ignored: the empty spool weight is missing.") }
                if used > original {
                    errors.append("Used weight is more than the original weight.")
                } else {
                    remaining = original - used
                }
            } else {
                if gross != nil { warnings.append("Weight with spool ignored: the empty spool weight is missing.") }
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
                    errors.append("Price “\(price)” is not a valid amount.")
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
                    errors.append(
                        "Quantity “\(count)” must be a whole number from 1 to \(SpreadsheetImporter.maximumQuantity).")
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
                id: number, spools: spools, errors: errors, warnings: warnings, isDuplicate: false, summary: summary)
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
