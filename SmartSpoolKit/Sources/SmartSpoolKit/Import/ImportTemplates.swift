import Foundation

/// Example files for someone starting a spreadsheet, or wondering what SmartSpool can read.
public enum ImportTemplates {
    public static let headings = [
        "Brand", "Material", "Color", "Full Spool Weight (g)", "Amount Left (g)", "Empty Spool Weight (g)", "Price",
        "Purchase Date", "Location", "Quantity", "Notes",
    ]

    public static let sampleRows = [
        ["Prusament", "PETG", "Orange", "1000", "640", "201", "29.99", "2026-03-14", "Shelf 1", "1", ""],
        ["Overture", "PLA", "Black", "1000", "820", "", "17.99", "2026-05-02", "Dry box", "1", "Prints well at 210"],
        ["Polymaker", "ASA", "White", "1000", "350", "", "32.50", "", "Shelf 2", "1", ""],
        ["Hatchbox", "PLA", "Red", "1000", "1000", "", "22.00", "2026-10-30", "Closet", "2", "Two unopened spools"],
    ]

    public static func csv(sample: Bool) -> Data {
        let rows = [headings] + (sample ? sampleRows : [])
        let text = rows.map { $0.map(CSVExporter.field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        // Byte-order mark so Excel reads accented names correctly.
        return Data(("\u{FEFF}" + text).utf8)
    }

    public static func xlsx(sample: Bool) -> Data {
        workbook([headings] + (sample ? sampleRows : []))
    }

    private static func workbook(_ rows: [[String]]) -> Data {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let cells = rows.enumerated().map { index, row in
            let columns = row.enumerated().map { column, value -> String in
                let reference = "\(Character(UnicodeScalar(UInt8(65 + column))))\(index + 1)"
                if value.isEmpty { return "" }
                if Double(value) != nil { return "<c r=\"\(reference)\"><v>\(value)</v></c>" }
                return "<c r=\"\(reference)\" t=\"inlineStr\"><is><t>\(escape(value))</t></is></c>"
            }.joined()
            return "<row r=\"\(index + 1)\">\(columns)</row>"
        }.joined()
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        return storedZip([
            ("[Content_Types].xml", head
                + "<Types xmlns=\"\(package)/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
                + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"\(type).sheet.main+xml\"/>"
                + "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"\(type).worksheet+xml\"/></Types>"),
            ("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
            ("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\">"
                + "<sheets><sheet name=\"Filament\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"),
            ("xl/worksheets/sheet1.xml",
             head + "<worksheet xmlns=\"\(main)\"><sheetData>\(cells)</sheetData></worksheet>"),
        ])
    }

    /// An uncompressed zip, which is all a workbook this small needs.
    private static func storedZip(_ files: [(String, String)]) -> Data {
        func little(_ value: Int, _ bytes: Int) -> Data {
            Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        var body = Data()
        var directory = Data()
        for (path, text) in files {
            let name = Data(path.utf8)
            let contents = Data(text.utf8)
            let offset = body.count
            // Version, flags, method, time, date (1 January 1980), checksum, sizes, name and extra lengths.
            var shared = little(20, 2) + little(0, 2) + little(0, 2) + little(0, 2) + little(33, 2)
            shared += little(Int(crc32(contents)), 4) + little(contents.count, 4) + little(contents.count, 4)
            shared += little(name.count, 2) + little(0, 2)
            body += little(0x0403_4B50, 4) + shared + name + contents
            directory += little(0x0201_4B50, 4) + little(20, 2) + shared
            directory += little(0, 2) + little(0, 2) + little(0, 2) + little(0, 4) + little(offset, 4) + name
        }
        var end = little(0x0605_4B50, 4) + little(0, 4) + little(files.count, 2) + little(files.count, 2)
        end += little(directory.count, 4) + little(body.count, 4) + little(0, 2)
        return body + directory + end
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }
}
