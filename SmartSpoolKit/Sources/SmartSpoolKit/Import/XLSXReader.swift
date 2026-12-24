import Foundation

enum XLSXReader {
    static func read(_ data: Data, name: String) throws -> [Sheet] {
        var zip = try ZipArchive(data, name: name)
        let damaged = ImportError("“\(name)” is not a readable Excel workbook. Save it again as .xlsx or CSV.")

        func part(_ path: String, _ handler: (String, [String: String]) throws -> Void,
                  end: (String) -> Void = { _ in }, text: (String) -> Void = { _ in }) throws -> Bool {
            guard let contents = try zip.contents(path) else { return false }
            try XML.parse(contents, start: handler, end: end, text: text, failure: damaged)
            return true
        }

        var declared: [(name: String, relation: String)] = []
        var epoch1904 = false
        guard
            try part("xl/workbook.xml", { element, attributes in
                if element == "workbookPr" {
                    epoch1904 = ["1", "true"].contains(attributes["date1904"] ?? "")
                } else if element == "sheet" {
                    let relation = attributes.first { $0.key.hasSuffix(":id") }?.value ?? ""
                    declared.append((attributes["name"] ?? "Sheet \(declared.count + 1)", relation))
                }
            })
        else { throw damaged }

        var targets: [String: String] = [:]
        var sharedPath = "xl/sharedStrings.xml"
        var stylesPath = "xl/styles.xml"
        _ = try part("xl/_rels/workbook.xml.rels", { element, attributes in
            guard element == "Relationship", let id = attributes["Id"], let target = attributes["Target"] else { return }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            targets[id] = path
            if attributes["Type"]?.hasSuffix("/sharedStrings") == true { sharedPath = path }
            if attributes["Type"]?.hasSuffix("/styles") == true { stylesPath = path }
        })

        // Shared strings: every <t> inside <si>, except phonetic guides.
        var shared: [String] = []
        var current = ""
        var collecting = false
        var phonetic = 0
        _ = try part(sharedPath, { element, _ in
            if element == "si" { current = "" }
            if element == "rPh" { phonetic += 1 }
            if element == "t" { collecting = phonetic == 0 }
        }, end: { element in
            if element == "si" { shared.append(unescape(current)) }
            if element == "rPh" { phonetic -= 1 }
            if element == "t" { collecting = false }
        }, text: { if collecting { current += $0 } })

        var customFormats: [Int: String] = [:]
        var styleFormats: [Int] = []
        var inCellFormats = false
        _ = try part(stylesPath, { element, attributes in
            if element == "numFmt", let id = attributes["numFmtId"].flatMap(Int.init) {
                customFormats[id] = attributes["formatCode"] ?? ""
            }
            if element == "cellXfs" { inCellFormats = true }
            if element == "xf" && inCellFormats {
                styleFormats.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
            }
        }, end: { if $0 == "cellXfs" { inCellFormats = false } })

        let kinds = styleFormats.map { NumberKind(id: $0, code: customFormats[$0]) }

        var sheets: [Sheet] = []
        var cellCount = 0
        var rowCount = 0
        guard declared.count <= 50 else { throw ImportError("“\(name)” has too many sheets to import.") }
        for (index, sheet) in declared.enumerated() {
            let path = targets[sheet.relation] ?? "xl/worksheets/sheet\(index + 1).xml"
            var cells: [Int: [Int: String]] = [:]
            var row = -1
            var column = -1
            var type = ""
            var style = 0
            var value = ""
            var inline = ""
            var collectingValue = false
            var collectingInline = false
            var hasValue = false
            var hasFormula = false
            var failure: ImportError?

            let found = try part(path, { element, attributes in
                switch element {
                case "row":
                    let number = attributes["r"].flatMap(Int.init) ?? row + 2
                    row = min(max(number, 0), 10_000_000) - 1
                    column = -1
                case "c":
                    column = attributes["r"].flatMap(columnIndex) ?? column + 1
                    type = attributes["t"] ?? "n"
                    style = attributes["s"].flatMap(Int.init) ?? 0
                    value = ""
                    inline = ""
                    hasValue = false
                    hasFormula = false
                case "v":
                    collectingValue = true
                    hasValue = true
                case "f": hasFormula = true
                case "t": collectingInline = true
                default: break
                }
            }, end: { element in
                switch element {
                case "v": collectingValue = false
                case "t": collectingInline = false
                case "c":
                    var text: String
                    switch type {
                    case "s":
                        if let position = Int(value.trimmingCharacters(in: .whitespaces)),
                            shared.indices.contains(position)
                        {
                            text = shared[position]
                        } else {
                            text = ""
                            if hasValue { failure = damaged }
                        }
                    case "inlineStr": text = unescape(inline)
                    case "b": text = hasValue ? (value == "1" ? "TRUE" : "FALSE") : ""
                    case "str", "e": text = unescape(value)
                    case "d": text = String(value.prefix(10))
                    default:
                        let kind = kinds.indices.contains(style) ? kinds[style] : .plain
                        text = number(value, kind: kind, epoch1904: epoch1904)
                    }
                    // A formula nobody calculated must not look like an empty cell.
                    if hasFormula && !hasValue && text.isEmpty { text = uncalculated }
                    guard !text.isEmpty else { return }
                    cellCount += 1
                    if row < 0 || column < 0 || row >= SpreadsheetReader.maximumRows
                        || column >= SpreadsheetReader.maximumColumns || cellCount > 1_000_000
                    {
                        failure = ImportError("“\(name)” has too many rows or columns to import.")
                        return
                    }
                    cells[row, default: [:]][column] = text
                default: break
                }
            }, text: {
                if collectingValue { value += $0 }
                if collectingInline { inline += $0 }
            })
            if let failure { throw failure }
            guard found else { continue }

            var rows: [[String]] = []
            if let last = cells.keys.max() {
                rowCount += last + 1
                if rowCount > 200_000 { throw ImportError("“\(name)” has too many rows or columns to import.") }
                rows = (0...last).map { number in
                    guard let columns = cells[number], let width = columns.keys.max() else { return [] }
                    return (0...width).map { columns[$0] ?? "" }
                }
            }
            sheets.append(Sheet(name: sheet.name, rows: rows))
        }
        guard !sheets.isEmpty else { throw damaged }
        return sheets
    }

    static let uncalculated = "#UNCALCULATED"

    enum NumberKind {
        case plain, date, percent

        init(id: Int, code: String?) {
            if let code {
                let lowered = code.lowercased()
                var stripped = ""
                var closer: Character?
                var skip = false
                for character in lowered {
                    if skip { skip = false } else if let wanted = closer {
                        if character == wanted { closer = nil }
                    } else if character == "\"" {
                        closer = "\""
                    } else if character == "[" {
                        closer = "]"
                    } else if character == "\\" || character == "_" || character == "*" {
                        skip = true
                    } else {
                        stripped.append(character)
                    }
                }
                let elapsed = ["[h", "[m", "[s"].contains { lowered.contains($0) }
                if stripped.contains("%") {
                    self = .percent
                } else if !elapsed && stripped != "general"
                    && (stripped.contains("y") || stripped.contains("d")
                        || (stripped.contains("m") && !stripped.contains("h") && !stripped.contains("s")))
                {
                    self = .date
                } else {
                    self = .plain
                }
            } else if (14...17).contains(id) || id == 22 || (27...36).contains(id) || (50...58).contains(id) {
                self = .date
            } else if id == 9 || id == 10 {
                self = .percent
            } else {
                self = .plain
            }
        }
    }

    static func number(_ raw: String, kind: NumberKind, epoch1904: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite else { return trimmed }
        switch kind {
        case .plain:
            let text = String(format: "%.15g", value)
            // A number cell is never "two thousand": keep 2.345 from reading as a grouped 2345.
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            return parts.count == 2 && parts[1].count == 3 ? text + "0" : text
        case .percent: return String(format: "%.15g", value * 100) + "%"
        case .date:
            guard value >= 1, value < 2_958_466 else { return String(format: "%.15g", value) }
            var serial = Int(value)
            // Days since 1970-01-01 of serial zero.
            var base = -25_569
            if epoch1904 {
                base = -24_107
            } else if serial < 60 {
                serial += 1  // Excel pretends 1900-02-29 existed.
            }
            return civilDate(daysSince1970: base + serial)
        }
    }

    /// Proleptic Gregorian date for a day count, without time zones.
    static func civilDate(daysSince1970 days: Int) -> String {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func columnIndex(_ reference: String) -> Int? {
        var index = 0
        for character in reference.uppercased().prefix(while: \.isLetter) {
            guard let value = character.asciiValue, (65...90).contains(value), index < 100_000 else { return nil }
            index = index * 26 + Int(value - 64)
        }
        return index > 0 ? index - 1 : nil
    }

    /// Excel writes control characters as _xHHHH_.
    private static func unescape(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        var result = ""
        var rest = text[...]
        while let range = rest.range(of: "_x") {
            result += rest[..<range.lowerBound]
            let tail = rest[range.upperBound...]
            let digits = tail.prefix(4)
            if digits.count == 4, tail.dropFirst(4).first == "_", let code = UInt32(digits, radix: 16),
                let scalar = Unicode.Scalar(code)
            {
                result.unicodeScalars.append(scalar)
                rest = tail.dropFirst(5)
            } else {
                result += "_x"
                rest = tail
            }
        }
        return result + rest
    }
}

/// Callback wrapper over XMLParser that ignores namespace prefixes on element names.
private final class XML: NSObject, XMLParserDelegate {
    private let start: (String, [String: String]) throws -> Void
    private let end: (String) -> Void
    private let text: (String) -> Void

    private init(
        start: @escaping (String, [String: String]) throws -> Void, end: @escaping (String) -> Void,
        text: @escaping (String) -> Void
    ) {
        self.start = start
        self.end = end
        self.text = text
    }

    static func parse(
        _ data: Data, start: (String, [String: String]) throws -> Void, end: (String) -> Void,
        text: (String) -> Void, failure: ImportError
    ) throws {
        // Workbooks never need a DTD; refusing one rules out entity-expansion attacks.
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil, data.range(of: Data("<!ENTITY".utf8)) == nil else {
            throw failure
        }
        try withoutActuallyEscaping(start) { start in
            try withoutActuallyEscaping(end) { end in
                try withoutActuallyEscaping(text) { text in
                    let delegate = XML(start: start, end: end, text: text)
                    let parser = XMLParser(data: data)
                    parser.delegate = delegate
                    parser.shouldResolveExternalEntities = false
                    guard parser.parse() else { throw failure }
                }
            }
        }
    }

    private func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        do { try start(local(elementName), attributes) } catch { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        end(local(elementName))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text(string) }
}
