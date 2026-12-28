import Foundation

/// A usage tracker: a group of columns for each spool (its name, the weight each print used, often the
/// length), one print per row underneath, and totals far below. Read here as one row per spool, so the
/// ordinary importer can take it from there.
struct SpoolColumns: Sendable {
    var sheet: Sheet
    var warnings: [String] = []
    /// What the user is asked about a spool whose total is in doubt, by its row in `sheet` (from 1).
    var questions: [Int: String] = [:]

    /// Stands where the amount used would, until the user types it. No importer reads it as a weight.
    static let unsettled = "Needs your total"

    /// The converted table's columns, matched without asking anything.
    static let columns: [(heading: String, field: SpreadsheetField)] = [
        ("Brand", .manufacturer), ("Product Name", .productName), ("Color", .colorName), ("Material", .material),
        ("Original Weight (g)", .originalWeight), ("Used (g)", .usedWeight), ("Notes", .notes),
    ]

    private struct Group {
        var name: String
        var column: Int
        var unit = WeightUnit.grams
        var amount: Int { column + 1 }
    }

    private struct Layout {
        var heading: Int
        var groups: [Group]
        /// Columns that belong to no spool.
        var stray: [Int]
        var rows: [[String]]
    }

    // MARK: - Detection

    /// `nil` unless the sheet is clearly laid out this way.
    init?(_ source: Sheet) {
        guard let layout = Self.layout(source) else { return nil }
        sheet = Sheet(name: source.name, rows: [Self.columns.map(\.heading)])
        convert(layout)
    }

    private static func layout(_ sheet: Sheet) -> Layout? {
        for (index, row) in sheet.rows.prefix(10).enumerated() {
            if row.count(where: { !clean($0).isEmpty }) < 2 { continue }
            // Only a title may stand above the headings. A workbook's rows stop at their last filled cell.
            let width = sheet.rows.reduce(0) { max($0, $1.count) }
            func padded(_ row: [String]) -> [String] {
                row.map(clean) + Array(repeating: "", count: width - row.count)
            }
            guard let (groups, stray) = groups(padded(row)) else { return nil }
            let rows = sheet.rows.map(padded)
            // Numbers where the names of prints would be mean these are not print names at all. A totals row,
            // and whatever stands under it, is not counted: sums often leave a zero under a name.
            let names = rows.dropFirst(index + 1).prefix { !isTotalsRow($0, groups) }
                .flatMap { row in groups.map { row[$0.column] } }
                .filter { !$0.isEmpty && !isZero($0) }
            let numbers = names.count { ValueParsing.decimalText($0, groupsThousands: true) != nil }
            return numbers >= 2 && numbers * 2 > names.count
                ? nil : Layout(heading: index, groups: groups, stray: stray, rows: rows)
        }
        return nil
    }

    /// Headings that name filament with weights between them: meant as a column per spool, whether or
    /// not it can be read as one.
    static func resembles(_ sheet: Sheet) -> Bool {
        sheet.rows.prefix(10).contains { row in
            let headings = row.map(clean)
            let names = headings.indices.filter {
                !headings[$0].isEmpty && isSpoolName(headings[$0]) && readsAsFilament(headings[$0])
            }
            return zip(names, names.dropFirst()).contains { first, next in
                headings[(first + 1)..<next].contains { heading in
                    let name = SpreadsheetImporter.normalizedHeader(heading)
                    return name.split(separator: " ").contains { ["weight", "grams", "used", "remaining"].contains($0) }
                        || ["g", "kg", "oz", "lb", "lbs"].contains(name)
                }
            }
        }
    }

    private static func groups(_ headings: [String]) -> (groups: [Group], stray: [Int])? {
        var groups: [Group] = []
        var stray: [Int] = []
        var weightHeadings = 0
        var position = 0
        while position < headings.count {
            let name = headings[position]
            // A weight or length with no spool's name over it belongs to no spool.
            if name.isEmpty || isLength(name) || amountUnit(name) != nil {
                stray.append(position)
                position += 1
                continue
            }
            guard isSpoolName(name) else { return nil }
            var group = Group(name: name, column: position)
            position += 1
            if position < headings.count {
                guard let unit = amountUnit(headings[position]) else { return nil }
                group.unit = unit
                if !headings[position].isEmpty { weightHeadings += 1 }
                position += 1
            }
            // The length of each print, which is not imported.
            if position < headings.count && (headings[position].isEmpty || isLength(headings[position])) {
                position += 1
            }
            groups.append(group)
        }
        guard weightHeadings >= 2, groups.count(where: { readsAsFilament($0.name) }) >= 2 else { return nil }
        return (groups, stray)
    }

    /// The unit of a heading over amounts; `nil` when it heads something else.
    private static func amountUnit(_ heading: String) -> WeightUnit? {
        if heading.isEmpty { return .grams }
        let amounts = [
            "", "weight", "grams", "g", "kg", "oz", "lb", "lbs", "used", "used weight", "weight used",
            "filament used", "grams used", "print weight", "print grams", "grams per print", "filament weight",
            "amount", "amount used",
        ]
        let unit = SpreadsheetImporter.headerUnit(heading)
        let name = SpreadsheetImporter.normalizedHeader(heading)
        guard amounts.contains(name), !name.isEmpty || unit != nil else { return nil }
        return unit ?? .grams
    }

    private static func isLength(_ heading: String) -> Bool {
        let name = SpreadsheetImporter.normalizedHeader(heading)
        return name.hasPrefix("length") || ["m", "meter", "meters", "metre", "metres"].contains(name)
    }

    /// A spool's name rather than an ordinary column heading such as "Brand" or "Weight".
    private static func isSpoolName(_ name: String) -> Bool {
        if ColumnMatcher.isVagueWeightHeading(name) || isLength(name) { return false }
        let score = ColumnMatcher.headerGuess(name).first?.score ?? 0
        return score < 0.75 || (score < 0.9 && readsAsFilament(name))
    }

    private static func readsAsFilament(_ name: String) -> Bool {
        size(name) != nil || !material(name).isEmpty || !brand(name).isEmpty || !color(name).isEmpty
    }

    // MARK: - What a spool's name says

    /// The full size written in brackets, such as "(1kg)" or "(750 g)".
    private static func size(_ name: String) -> (range: Range<String.Index>, text: String)? {
        for match in name.matches(of: #/[\(\[]\s*([0-9]+(?:[.,][0-9]+)*)\s*([A-Za-z]+)\s*[\)\]]/#) {
            if WeightUnit(word: match.2.lowercased()) != nil { return (match.range, "\(match.1) \(match.2)") }
        }
        return nil
    }

    private static func words(_ name: String) -> [(written: String, key: String)] {
        name.split { $0.isWhitespace || "/,;()[]_".contains($0) }.map {
            let written = $0.trimmingCharacters(in: CharacterSet(charactersIn: "-–—.:\"'“”"))
            return (written, written.lowercased())
        }.filter { !$0.0.isEmpty }
    }

    private static func brand(_ name: String) -> String {
        let words = words(name)
        let makers = ColumnMatcher.manufacturers.map { $0.split(separator: " ").map(String.init) }
            .sorted { ($0.count, $0.joined().count) > ($1.count, $1.joined().count) }
        for maker in makers {
            guard maker.count <= words.count else { continue }
            for start in 0...(words.count - maker.count)
            where words[start..<(start + maker.count)].map(\.key) == maker {
                return words[start..<(start + maker.count)].map(\.written).joined(separator: " ")
            }
        }
        return ""
    }

    /// The last color word with the words that qualify it: "Galaxy Black", "Light Brown".
    private static func color(_ name: String) -> String {
        let colors = ColumnMatcher.colorWords.union([
            "rainbow", "multicolor", "multicolour", "wood", "jet", "marble", "graphite",
        ])
        let qualifiers: Set<String> = [
            "light", "dark", "galaxy", "sky", "forest", "army", "royal", "neon", "pastel", "deep", "bright", "ocean",
            "space", "pearl", "metallic", "glow",
        ]
        let words = words(name)
        guard let last = words.lastIndex(where: { colors.contains($0.key) }) else { return "" }
        var first = last
        while first > 0 && (colors.contains(words[first - 1].key) || qualifiers.contains(words[first - 1].key)) {
            first -= 1
        }
        return words[first...last].map(\.written).joined(separator: " ")
    }

    private static func material(_ name: String) -> String {
        SpreadsheetImporter.inferMaterial(name)
            ?? words(name).first { ColumnMatcher.materialWords.contains($0.key) }?.written.uppercased() ?? ""
    }

    // MARK: - Conversion

    private struct Amount {
        var grams: Decimal
        /// How far a total may be off through rounding.
        var slack: Decimal

        func matches(_ other: Decimal) -> Bool { abs(grams - other) <= slack }
    }

    private static func amount(_ text: String, unit: WeightUnit) -> Amount? {
        var value = text.lowercased()
        var unit = unit
        var suffix = String(value.reversed().prefix { $0.isLetter || $0 == "." }.reversed())
        if !suffix.isEmpty {
            value.removeLast(suffix.count)
            suffix.removeAll { $0 == "." }
            if !suffix.isEmpty {
                guard let named = WeightUnit(word: suffix) else { return nil }
                unit = named
            }
        }
        if unit == .grams && ValueParsing.isDotGrouped(value) { value.removeAll { $0 == "." || $0 == " " } }
        let locale = Locale(identifier: "en_US_POSIX")
        guard let plain = ValueParsing.decimalText(value, groupsThousands: unit == .grams),
            let number = Decimal(string: plain, locale: locale),
            let factor = Decimal(string: String(unit.gramsPerUnit), locale: locale)
        else { return nil }
        let places = plain.split(separator: ".").dropFirst().first?.count ?? 0
        // Half of the last digit written, within reason.
        let half = Decimal(sign: .plus, exponent: -places, significand: 5) / 10 * factor
        return Amount(grams: number * factor, slack: min(5, max(Decimal(1) / 100, half)))
    }

    private static func isZero(_ text: String) -> Bool { Double(text) == 0 }

    private static func isNothing(_ text: String) -> Bool { ["", "-", "–", "—"].contains(text) }

    /// "561 g". Three decimals get a fourth, or "1.235" would be read back as over a kilogram.
    private static func written(_ grams: Decimal) -> String {
        var text = grams.description
        if text.split(separator: ".").dropFirst().first?.count == 3 { text += "0" }
        return text + " g"
    }

    private static func isTotalLabel(_ text: String) -> Bool {
        ["total", "totals", "grand total", "grand totals", "total used", "totals used", "sum"]
            .contains(SpreadsheetImporter.normalizedHeader(text))
    }

    /// Labelled in the first column, or anywhere when no print is named beside the label.
    private static func isTotalsRow(_ row: [String], _ groups: [Group]) -> Bool {
        guard row.contains(where: isTotalLabel) else { return false }
        if isTotalLabel(row.first ?? "") { return true }
        return groups.allSatisfy { group in
            let name = row[group.column]
            return name.isEmpty || isTotalLabel(name) || ValueParsing.decimalText(name, groupsThousands: true) != nil
        }
    }

    private static func isNamed(_ name: String) -> Bool { !name.isEmpty && !isZero(name) }

    /// The last row, when its figures repeat the sums above them: nothing says whether it is a total
    /// without its label or one more print.
    private static func unlabelledSums(_ prints: [Int], _ layout: Layout) -> (row: Int, columns: Set<Int>)? {
        let rows = layout.rows
        guard
            let last = prints.last(where: { row in layout.groups.contains { !isNothing(rows[row][$0.amount]) } }),
            layout.groups.allSatisfy({ !isNamed(rows[last][$0.column]) })
        else { return nil }
        var columns: Set<Int> = []
        var severalPrints = false
        for group in layout.groups where !isNothing(rows[last][group.amount]) {
            guard let figure = amount(rows[last][group.amount], unit: group.unit) else { return nil }
            if figure.grams == 0 { continue }
            let above = prints.filter { $0 < last }
                .compactMap { amount(rows[$0][group.amount], unit: group.unit)?.grams }.filter { $0 > 0 }
            guard !above.isEmpty, figure.matches(above.reduce(0, +)) else { return nil }
            columns.insert(group.column)
            if above.count >= 2 { severalPrints = true }
        }
        return columns.count >= 2 || severalPrints ? (last, columns) : nil
    }

    private mutating func convert(_ layout: Layout) {
        // A workbook can leave the last spool without a column for its amounts.
        let width = layout.groups.map { $0.amount + 1 }.max() ?? 0
        var layout = layout
        layout.rows = layout.rows.map { $0 + Array(repeating: "", count: max(0, width - $0.count)) }
        let rows = layout.rows
        let below = Array(rows.indices.dropFirst(layout.heading + 1))
        let filled = below.filter { !rows[$0].allSatisfy(\.isEmpty) }
        let labelled = filled.filter { Self.isTotalsRow(rows[$0], layout.groups) }

        // Rows that may hold totals: those under a "Totals" row, or else a short block after a gap.
        var footer: [Int] = []
        if let first = labelled.first {
            footer = filled.filter { $0 > first && !labelled.contains($0) }
        } else if let last = filled.last,
            let gap = below.last(where: { $0 < last && rows[$0].allSatisfy(\.isEmpty) })
        {
            let block = filled.filter { $0 > gap }
            if block.count <= 2 { footer = block }
        }
        let prints = filled.filter { !labelled.contains($0) && !footer.contains($0) }

        // An unlabelled block in which any figure is a sum is a totals block, so the rest of it is suspect.
        let looksLikeTotals = labelled.isEmpty && layout.groups.contains { group in
            let sum = prints.compactMap { Self.amount(rows[$0][group.amount], unit: group.unit)?.grams }
                .filter { $0 > 0 }.reduce(0, +)
            return sum > 0 && footer.contains { row in
                !Self.isNamed(rows[row][group.column])
                    && Self.amount(rows[row][group.amount], unit: group.unit)?.matches(sum) == true
            }
        }
        let repeated = labelled.isEmpty && footer.isEmpty ? Self.unlabelledSums(prints, layout) : nil

        var readAsTotals: Set<Int> = []
        for group in layout.groups {
            var title = "“\(group.name)”"
            if layout.groups.count(where: { $0.name == group.name }) > 1 {
                title += " (column \(Self.letters(group.column)))"
            }
            var used = Decimal(0)
            var entries: [String] = []
            var unreadable: [String] = []
            /// Figures that are neither clearly a print nor clearly a total.
            var doubtful: [(figure: String, grams: Decimal?, row: Int)] = []
            var matchedFooter = false

            func cells(_ row: Int) -> (name: String, amount: String) {
                (rows[row][group.column], rows[row][group.amount])
            }
            func add(_ row: Int) {
                let (name, text) = cells(row)
                var entry = name
                if !Self.isNothing(text) {
                    var shown = text
                    if let value = Self.amount(text, unit: group.unit), value.grams >= 0 {
                        used += value.grams
                        shown = Self.written(value.grams)
                    } else {
                        unreadable.append(text)
                        // Where it is, for the person correcting it.
                        if text != XLSXReader.uncalculated { unreadable[unreadable.count - 1] += " (row \(row + 1))" }
                    }
                    entry = entry.isEmpty ? shown : "\(entry) \(shown)"
                }
                if !entry.isEmpty { entries.append(entry) }
            }
            /// Kept in the notes, left out of the sum, and asked about.
            func doubt(_ row: Int, _ why: String) {
                let (name, text) = cells(row)
                let grams = Self.amount(text, unit: group.unit)?.grams
                let figure = grams.map(Self.written) ?? "“\(text)”"
                doubtful.append((figure, grams, row + 1))
                entries.append("\(Self.isNamed(name) ? name + " " : "")\(figure) (row \(row + 1), \(why))")
            }

            for row in prints {
                if row == repeated?.row && repeated?.columns.contains(group.column) == true {
                    doubt(row, "may be a total")
                } else {
                    add(row)
                }
            }
            let totals = labelled.compactMap { Self.amount(cells($0).amount, unit: group.unit) }
            let totalled = totals.contains { $0.grams != 0 }
            for row in footer {
                let (name, text) = cells(row)
                let named = Self.isNamed(name)
                let value = Self.amount(text, unit: group.unit)
                if Self.isNothing(text) || value?.grams == 0 {
                    if named { add(row) }
                    continue
                }
                let isSum = !named && used > 0 && value?.matches(used) == true
                if !labelled.isEmpty {
                    // Only the row right under the label's holds the totals that row left out.
                    if isSum && !totalled && labelled.contains(row - 1) {
                        matchedFooter = true
                    } else {
                        doubt(row, "under the totals")
                    }
                } else if isSum {
                    matchedFooter = true
                    readAsTotals.insert(row)
                } else if looksLikeTotals && !named {
                    doubt(row, "beside the totals")
                } else {
                    if !named, let value {
                        warnings.append(
                            "\(title): \(Self.written(value.grams)) in row \(row + 1), below the prints, is not their total (\(Self.written(used))), so it was counted as another print."
                        )
                    }
                    add(row)
                }
            }

            let agreed = matchedFooter || totals.contains { $0.matches(used) }
            // A zero is how a sheet says the sum is somewhere else; it matters only if it is nowhere.
            for total in totals where doubtful.isEmpty && !total.matches(used) && (total.grams != 0 || !agreed) {
                warnings.append(
                    "\(title): the sheet’s total is \(Self.written(total.grams)), but its prints add up to \(Self.written(used)). The prints were used."
                )
            }
            var question: String?
            if let first = doubtful.first {
                let figures = doubtful.map { "\($0.figure) in spreadsheet row \($0.row)" }.joined(separator: ", ")
                var text = "Not counted: \(figures). The other prints add up to \(Self.written(used))"
                if let total = totals.first(where: { $0.grams != 0 }) {
                    text += ", and the totals row says \(Self.written(total.grams))"
                }
                if repeated != nil, let grams = first.grams {
                    text += ". If row \(first.row) is a total, this spool used \(Self.written(used)); if it is a print, \(Self.written(used + grams))."
                } else {
                    text += ". It could be another print or an old total."
                }
                if !unreadable.isEmpty { text += " Also not a weight: \(unreadable.joined(separator: ", "))." }
                question = text + " Type the total grams this spool has used."
            }

            let bracketed = Self.size(group.name)
            var product = group.name
            if let bracketed { product.removeSubrange(bracketed.range) }
            product = product.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let notes = entries.isEmpty ? "" : "Prints from the spreadsheet: " + entries.joined(separator: "; ")
            if notes.count > 10_000 {
                warnings.append("\(title) has more prints than fit in its notes, so the last ones are cut off.")
            }
            // Unreadable amounts go where the importer will refuse them and the user can put them right.
            var amount = Self.written(used)
            if let question {
                amount = Self.unsettled
                questions[sheet.rows.count + 1] = question
            } else if let first = unreadable.first {
                amount = unreadable.count == 1 && first == XLSXReader.uncalculated
                    ? first : unreadable.joined(separator: ", ") + "; the other prints add up to \(amount) (check)"
            }
            sheet.rows.append([
                Self.brand(product), product, Self.color(product), Self.material(product), bracketed?.text ?? "",
                amount, notes,
            ])
        }

        for row in readAsTotals.sorted() {
            warnings.append("Row \(row + 1) matches the sums above it, so it was read as totals, not prints.")
        }
        let headings = rows[layout.heading]
        for column in layout.stray
        where !Self.isLength(headings[column]) && prints.contains(where: { !rows[$0][column].isEmpty }) {
            let what = headings[column].isEmpty
                ? "has entries under no spool’s name" : "has a weight heading but no spool’s name over it"
            warnings.append("Column \(Self.letters(column)) \(what), so its entries were not imported.")
        }
    }

    /// A spreadsheet's name for a column: A, B … Z, AA.
    private static func letters(_ column: Int) -> String {
        let letter = String(UnicodeScalar(UInt8(65 + column % 26)))
        return column < 26 ? letter : letters(column / 26 - 1) + letter
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
