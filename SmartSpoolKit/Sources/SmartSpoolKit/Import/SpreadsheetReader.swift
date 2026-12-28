import Foundation

public struct Sheet: Sendable, Hashable {
    public var name: String
    public var rows: [[String]]
    public init(name: String, rows: [[String]]) {
        self.name = name
        self.rows = rows
    }
}

/// Reads CSV, TSV and .xlsx files into plain rows of text.
public enum SpreadsheetReader {
    static let maximumFileSize = 30 << 20
    static let maximumRows = 100_000
    static let maximumColumns = 500

    public static func read(url: URL) throws -> [Sheet] {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let resolved = url.resolvingSymlinksInPath()
        // Older Numbers documents are folders, so this comes before the file checks.
        if ["numbers", "ods"].contains(ext) && resolved.hasDirectoryPath {
            throw ImportError("Export “\(name)” as an Excel (.xlsx) or CSV file, then import that.")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            throw ImportError("“\(name)” could not be opened.")
        }
        guard (attributes?[.size] as? Int ?? .max) <= maximumFileSize else {
            throw ImportError("“\(name)” is too large to import (over 30 MB).")
        }
        guard let data = try? Data(contentsOf: resolved) else {
            throw ImportError("“\(name)” could not be opened.")
        }
        guard !data.isEmpty else { throw ImportError("“\(name)” is empty.") }
        // Google Drive keeps a shortcut on disk, not the spreadsheet itself.
        if ext == "gsheet" {
            throw ImportError(
                "“\(name)” is only a shortcut to a Google Sheet. Open it in Google Sheets and choose "
                    + "File ▸ Download ▸ Microsoft Excel (.xlsx).")
        }
        if ["numbers", "ods"].contains(ext) && !data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            throw ImportError("Export “\(name)” as an Excel (.xlsx) or CSV file, then import that.")
        }

        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
            throw ImportError(
                "“\(name)” is an old-style .xls file or is password protected. Open it in Excel or Numbers and "
                    + "save it as .xlsx or CSV.")
        }
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            if ["numbers", "ods"].contains(ext) {
                throw ImportError("Export “\(name)” as an Excel (.xlsx) or CSV file, then import that.")
            }
            return try XLSXReader.read(data, name: name)
        }
        if ["xls", "xlsx", "xlsm", "xlsb", "numbers", "ods"].contains(ext) {
            throw ImportError("“\(name)” is not a readable workbook. Save it again as .xlsx or CSV.")
        }
        let text = try decodeText(data, name: name)
        return [Sheet(name: url.deletingPathExtension().lastPathComponent, rows: try parse(text, extension: ext, name: name))]
    }

    /// Cells copied from a spreadsheet, which arrive as tab-separated text. Text without a tab is read
    /// like a CSV file.
    public static func read(pastedText: String) throws -> [Sheet] {
        let name = "Pasted cells"
        guard pastedText.utf8.count <= maximumFileSize else {
            throw ImportError("The pasted text is too large to import (over 30 MB).")
        }
        let text = String(pastedText.drop { $0 == "\u{FEFF}" })
        let rows = try parse(text, extension: text.contains("\t") ? "tsv" : "", name: name)
        guard rows.contains(where: { $0.contains { !$0.allSatisfy(\.isWhitespace) } }) else {
            throw ImportError("There is nothing to paste. Copy the cells in your spreadsheet first, then paste.")
        }
        return [Sheet(name: name, rows: rows)]
    }

    static func decodeText(_ data: Data, name: String) throws -> String {
        let notText = ImportError("“\(name)” is not a spreadsheet SmartSpool can read. Use a .csv or .xlsx file.")
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { throw notText }
            return text
        }
        if data.prefix(4096).contains(0) {
            // UTF-16 without a byte order mark has a zero in every other byte.
            let sample = [UInt8](data.prefix(4096))
            let odd = stride(from: 1, to: sample.count, by: 2).filter { sample[$0] == 0 }.count
            let even = stride(from: 0, to: sample.count, by: 2).filter { sample[$0] == 0 }.count
            let encoding: String.Encoding? =
                odd > sample.count / 4 && even == 0
                ? .utf16LittleEndian : even > sample.count / 4 && odd == 0 ? .utf16BigEndian : nil
            guard let encoding, let text = String(data: data, encoding: encoding) else { throw notText }
            return text
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) {
            return text
        }
        throw notText
    }

    static func parse(_ text: String, extension ext: String, name: String) throws -> [[String]] {
        var scalars = Array(text.unicodeScalars)[...]
        var delimiter: Unicode.Scalar?
        // Excel's optional "sep=;" hint line.
        let opening = String(String.UnicodeScalarView(scalars.prefix(5))).lowercased()
        if opening.hasPrefix("sep="), scalars.count >= 5 {
            delimiter = scalars[scalars.startIndex + 4]
            scalars = scalars.dropFirst(5).drop { $0 == "\r" || $0 == "\n" }
        }
        if ext == "tsv" { delimiter = "\t" }

        let chosen = delimiter ?? sniff(scalars)
        guard var rows = records(scalars, delimiter: chosen, limit: maximumRows + 1) else {
            throw ImportError(
                "“\(name)” has a quotation mark that is never closed, so its rows cannot be told apart. "
                    + "Fix it or save the file again from your spreadsheet.")
        }
        while let last = rows.last, last.allSatisfy({ $0.isEmpty }) { rows.removeLast() }
        guard rows.count <= maximumRows, !rows.contains(where: { $0.count > maximumColumns }) else {
            throw ImportError("“\(name)” has too many rows or columns to import.")
        }
        return rows
    }

    /// The delimiter that splits the most lines into the same number of fields.
    private static func sniff(_ scalars: ArraySlice<Unicode.Scalar>) -> Unicode.Scalar {
        var best: (delimiter: Unicode.Scalar, lines: Int, fields: Int) = (",", 0, 0)
        for candidate: Unicode.Scalar in [",", ";", "\t"] {
            guard let rows = records(scalars.prefix(64 << 10), delimiter: candidate, limit: 50, lenient: true)
            else { continue }
            var histogram: [Int: Int] = [:]
            for row in rows where row.count > 1 { histogram[row.count, default: 0] += 1 }
            guard let mode = histogram.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
            if (mode.value, mode.key) > (best.lines, best.fields) { best = (candidate, mode.value, mode.key) }
        }
        return best.delimiter
    }

    /// Tab-separated text often holds a stray quote, such as an inch mark. A quote wraps a cell only when
    /// its partner ends that cell; otherwise it is part of the text.
    private static func closesCell(_ scalars: ArraySlice<Unicode.Scalar>, from opening: Int) -> Bool {
        var index = opening + 1
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = index + 1
            if scalar == "\"" {
                if next < scalars.endIndex && scalars[next] == "\"" {
                    index += 2
                    continue
                }
                return next == scalars.endIndex || scalars[next] == "\t" || scalars[next] == "\r" || scalars[next] == "\n"
            }
            if scalar == "\t" { return false }
            index = next
        }
        return false
    }

    /// RFC 4180. Returns `nil` for an unterminated quote unless `lenient`.
    private static func records(
        _ scalars: ArraySlice<Unicode.Scalar>, delimiter: Unicode.Scalar, limit: Int, lenient: Bool = false
    ) -> [[String]]? {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var index = scalars.startIndex

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
        }
        func endRow() {
            endField()
            rows.append(row)
            row = []
        }

        while index < scalars.endIndex, rows.count < limit {
            let scalar = scalars[index]
            let next = index + 1
            if quoted {
                if scalar == "\"" {
                    if next < scalars.endIndex && scalars[next] == "\"" {
                        field.append("\"")
                        index = next
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(scalar)
                }
            } else if scalar == "\"" && field.isEmpty && (delimiter != "\t" || closesCell(scalars, from: index)) {
                quoted = true
            } else if scalar == delimiter {
                endField()
            } else if scalar == "\n" || scalar == "\r" {
                if scalar == "\r" && next < scalars.endIndex && scalars[next] == "\n" { index = next }
                endRow()
            } else {
                field.append(scalar)
            }
            index += 1
        }
        if quoted && !lenient && rows.count < limit { return nil }
        if rows.count < limit && (!row.isEmpty || !field.isEmpty) { endRow() }
        return rows
    }
}
