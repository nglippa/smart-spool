import Foundation
import Testing
@testable import SmartSpoolKit

private func sheet(_ csv: String, _ name: String = "list.csv") throws -> Sheet {
    try #require(try SpreadsheetReader.read(url: try writeFile(csv, name)).first)
}

private func preview(_ sheet: Sheet, currency: String = "USD", existing: [Spool] = []) -> [ImportRow] {
    SpreadsheetImporter.preview(
        sheet, mapping: SpreadsheetImporter.guess(sheet, currency: currency), existing: existing)
}

@Suite struct CSVReadingTests {
    @Test func quotesAndEmbeddedNewlines() throws {
        let result = try sheet("a,b\r\n\"x, \"\"y\"\"\",\"line1\r\nline2\"\r\n,\r\n")
        #expect(result.rows == [["a", "b"], ["x, \"y\"", "line1\r\nline2"]])
    }

    @Test func sniffsSemicolonsAndTabs() throws {
        #expect(try sheet("Brand;Weight;Price\nA;1,5;20,50\n").rows[1] == ["A", "1,5", "20,50"])
        #expect(try sheet("Brand\tName\nA\tB, C\n", "x.txt").rows[1] == ["A", "B, C"])
        #expect(try sheet("sep=;\nA;B\n").rows == [["A", "B"]])
    }

    @Test func encodings() throws {
        let text = "Brand,Color\nA,Gr\u{FC}n\n"
        for data in [
            Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8), text.data(using: .utf16)!,
            text.data(using: .utf16LittleEndian)!, text.data(using: .windowsCP1252)!,
        ] {
            let read = try SpreadsheetReader.read(url: try writeFile(data, "e.csv"))
            #expect(read[0].rows == [["Brand", "Color"], ["A", "Gr\u{FC}n"]])
        }
    }

    @Test func rejectsUnreadableFiles() throws {
        #expect(throws: ImportError.self) { try sheet("a,b\n\"never closed,1\n2,3\n") }
        #expect(throws: ImportError.self) {
            try SpreadsheetReader.read(url: try writeFile(Data([0xD0, 0xCF, 0x11, 0xE0, 0, 0]), "old.xls"))
        }
        #expect(throws: ImportError.self) {
            try SpreadsheetReader.read(url: try writeFile(Data("PK\u{3}\u{4}garbage".utf8), "bad.xlsx"))
        }
        #expect(throws: ImportError.self) { try sheet("", "empty.csv") }
    }
}

@Suite struct ImporterTests {
    @Test func oddHeadersUnderTitleRows() throws {
        let data = try sheet(
            """
            Dad's filament list,,,,,,,
            ,,,,,,,
            Vendor,Type,Colour,Weight (kg),Weight left (g),Cost,Date Bought,Qty
            Prusament,pla,Galaxy Black,1,412,$29.99,3/15/2025,1
            eSun,PETG,Fire Engine Red,1,,"$1,020.50",2025-04-01,2
            ,,,,,,,
            Overture,,Matte White,0.75kg,750 g,,,
            """)
        var mapping = SpreadsheetImporter.guess(data, currency: "USD")
        #expect(mapping.headerRow == 2)
        #expect(mapping.columns[.manufacturer] == 0)
        #expect(mapping.columns[.material] == 1)
        // A column headed only "Weight" is the user's to answer.
        #expect(mapping.columns[.originalWeight] == nil)
        #expect(SpreadsheetImporter.analyze(data, headerRow: 2)[3].candidates.first == .originalWeight)
        mapping.columns[.originalWeight] = 3
        #expect(mapping.columns[.remainingWeight] == 4)
        #expect(mapping.columns[.price] == 5)
        #expect(mapping.columns[.quantity] == 7)

        let rows = SpreadsheetImporter.preview(data, mapping: mapping, existing: [])
        #expect(rows.map(\.id) == [4, 5, 7])
        let first = try #require(rows[0].spools.first)
        #expect(first.spool.originalNetWeight == Grams(1000))
        #expect(first.remaining == Grams(412))
        #expect(first.spool.material == "PLA")
        #expect(first.spool.colorHex == "#1A1A1A")
        #expect(first.spool.purchasePrice == Decimal(string: "29.99"))
        #expect(first.spool.purchaseDate.map(ValueParsing.isoDay) == "2025-03-15")
        #expect(rows[1].spools.count == 2)
        #expect(rows[1].spools[0].spool.id != rows[1].spools[1].spool.id)
        #expect(rows[1].spools[0].spool.purchasePrice == Decimal(string: "1020.50"))
        #expect(rows[1].spools[0].remaining == Grams(1000))
        #expect(rows[1].warnings.contains { $0.contains("full") })
        // No material anywhere for the last row.
        #expect(rows[2].spools.isEmpty)
        #expect(!rows[2].errors.isEmpty)
    }

    @Test func remainingFallbacksAndRejections() throws {
        let data = try sheet(
            """
            Product,Original Weight,Gross Weight,Empty Spool,Used
            Galaxy PLA,1000,900,200,
            Galaxy PLA,1000,,,250
            Galaxy PLA,,,,
            Galaxy PLA,1000,100,200,
            Galaxy PLA,-5,,,
            Galaxy PLA,1000,,,lots
            Galaxy PLA,1000,,,1200
            """)
        let rows = preview(data)
        #expect(rows[0].spools.first?.remaining == Grams(700))
        #expect(rows[0].spools.first?.spool.material == "PLA")
        #expect(rows[1].spools.first?.remaining == Grams(750))
        #expect(rows[2].spools.first?.spool.originalNetWeight == Grams(1000))
        #expect(rows[2].warnings.contains { $0.contains("1 kg") })
        for row in rows[3...] {
            #expect(row.spools.isEmpty)
            #expect(!row.errors.isEmpty)
        }
    }

    @Test func europeanSheet() throws {
        let data = try sheet("Brand;Material;Weight (g);Remaining;Price;Purchase Date\nX;PLA;1.000;0,5 kg;19,99 €;25.12.2025\n")
        let spool = try #require(preview(data, currency: "EUR").first?.spools.first)
        #expect(spool.spool.originalNetWeight == Grams(1000))
        #expect(spool.remaining == Grams(500))
        #expect(spool.spool.purchasePrice == Decimal(string: "19.99"))
        #expect(spool.spool.currency == "EUR")
        #expect(spool.spool.purchaseDate.map(ValueParsing.isoDay) == "2025-12-25")
    }

    @Test func bareKilogramValuesAreRecognised() throws {
        let data = try sheet("Brand,Material,Net Weight\nX,PLA,1\nY,PLA,0.75\n")
        #expect(SpreadsheetImporter.guess(data, currency: "USD").weightUnit == .kilograms)
        #expect(preview(data)[1].spools.first?.spool.originalNetWeight == Grams(750))
    }

    @Test func duplicates() throws {
        let data = try sheet("Brand,Material,Color,Weight\nX,PLA,Red,1000\nX,PLA,Red,1000\nX,PLA,Blue,1000\n")
        let existing = [Spool(manufacturer: "x", material: "pla", colorName: "Blue")]
        let rows = preview(data, existing: existing)
        #expect(rows.map(\.isDuplicate) == [false, false, true])
        #expect(rows[1].warnings.contains { $0.contains("row 2") })
        #expect(rows.allSatisfy { $0.spools.count == 1 })
        var voided = existing
        voided[0].isVoided = true
        #expect(preview(data, existing: voided).allSatisfy { !$0.isDuplicate })
    }

    @Test func exportThenImportReproducesTheInventory() async throws {
        let source = try makeStore()
        var spool = pla("Galaxy Black, \"matte\"", net: 1000, empty: 201.5, price: Decimal(string: "29.99"))
        spool.colorHex = "#123ABC"
        spool.notes = "=HYPERLINK(\"evil\")\nsecond line; with semicolon"
        spool.location = "-shelf"
        spool.purchaseDate = ValueParsing.date("2025-02-03", order: .monthFirst)
        spool.nozzleTemperature = 215
        spool.lot = "007"
        try await source.addSpool(NewSpool(spool, remaining: Grams(412.125)))
        try await source.addSpool(
            NewSpool(Spool(material: "PETG", originalNetWeight: Grams(750)), remaining: .zero))
        let original = try await source.snapshot()
        let csv = CSVExporter.inventory(original)
        #expect(csv.contains("'=HYPERLINK"))

        let data = try sheet(csv, "export.csv")
        let rows = preview(data)
        #expect(rows.allSatisfy { $0.errors.isEmpty })
        let target = try makeStore()
        try await target.importSpools(rows.flatMap(\.spools), fileName: "export.csv")
        let copy = try await target.snapshot()
        #expect(copy.spools.count == 2)
        for (before, after) in zip(original.spools, copy.spools) {
            #expect(original.remaining(before.id) == copy.remaining(after.id))
            #expect(after.originalNetWeight == before.originalNetWeight)
            #expect(after.emptySpoolWeight == before.emptySpoolWeight)
            #expect(after.purchasePrice == before.purchasePrice)
            #expect(after.material == before.material)
            #expect(after.colorName == before.colorName)
            #expect(after.colorHex == before.colorHex)
            #expect(after.notes == before.notes)
            #expect(after.location == before.location)
            #expect(after.lot == before.lot)
            #expect(after.purchaseDate == before.purchaseDate)
            #expect(after.nozzleTemperature == before.nozzleTemperature)
        }
        // Importing the same file again is flagged.
        let again = preview(data, existing: copy.spools)
        #expect(again.allSatisfy { $0.isDuplicate })

        let ledger = CSVExporter.ledger(original)
        #expect(ledger.contains("412.125"))
        #expect(CSVExporter.field("-5.5") == "-5.5")
        #expect(CSVExporter.field("+cmd") == "'+cmd")
    }
}

@Suite struct XLSXTests {
    private let workbook = makeZip([
        (
            "xl/workbook.xml",
            """
            <?xml version="1.0"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\
            <sheet name="Spools" sheetId="1" r:id="rId1"/><sheet name="Other" sheetId="2" r:id="rId2"/></sheets></workbook>
            """
        ),
        (
            "xl/_rels/workbook.xml.rels",
            """
            <Relationships><Relationship Id="rId1" Target="worksheets/a.xml"/>\
            <Relationship Id="rId2" Target="/xl/worksheets/b.xml"/></Relationships>
            """
        ),
        (
            "xl/sharedStrings.xml",
            """
            <sst><si><t>Brand</t></si><si><t>Material</t></si><si><r><t>Prusa</t></r><r><t>ment</t></r>\
            <rPh><t>x</t></rPh></si><si><t>Price &amp; tax</t></si></sst>
            """
        ),
        (
            "xl/styles.xml",
            """
            <styleSheet><numFmts><numFmt numFmtId="164" formatCode="dd/mm/yyyy;@"/>\
            <numFmt numFmtId="165" formatCode="#,##0.00 &quot;dm&quot;"/></numFmts>\
            <cellStyleXfs><xf numFmtId="14"/></cellStyleXfs><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/>\
            <xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="9"/></cellXfs></styleSheet>
            """
        ),
        (
            "xl/worksheets/a.xml",
            """
            <worksheet><sheetData>\
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="inlineStr"><is><t>Weight (g)</t></is></c>\
            <c r="D1" t="inlineStr"><is><t>Purchase Date</t></is></c><c r="F1" t="s"><v>3</v></c></row>\
            <row r="3"><c r="A3" t="s"><v>2</v></c><c r="B3" t="str"><f>"PL"&amp;"A"</f><v>PLA</v></c><c r="C3"><v>1000</v></c>\
            <c r="D3" s="1"><v>45292</v></c><c r="E3" s="2"><v>45658.5</v></c><c r="F3" s="3"><v>24.989999999999998</v></c>\
            <c r="G3" t="b"><v>1</v></c><c r="H3" s="4"><v>0.5</v></c><c r="I3"><f>A1</f></c><c r="J3" s="1"/></row>\
            </sheetData></worksheet>
            """
        ),
        ("xl/worksheets/b.xml", "<worksheet><sheetData/></worksheet>"),
    ])

    @Test func readsSheetsStringsDatesAndSparseCells() throws {
        let sheets = try SpreadsheetReader.read(url: try writeFile(workbook, "stock.xlsx"))
        #expect(sheets.map(\.name) == ["Spools", "Other"])
        #expect(sheets[0].rows[0] == ["Brand", "Material", "Weight (g)", "Purchase Date", "", "Price & tax"])
        #expect(sheets[0].rows[1] == [])
        #expect(
            sheets[0].rows[2] == [
                "Prusament", "PLA", "1000", "2024-01-01", "2025-01-01", "24.99", "TRUE", "50%", "#UNCALCULATED",
            ])
        let rows = preview(sheets[0])
        #expect(rows.map(\.id) == [3])
        #expect(rows[0].spools.first?.spool.manufacturer == "Prusament")
    }

    @Test func damagedWorkbooksThrowWithoutCrashing() throws {
        for length in [10, workbook.count / 3, workbook.count - 30] {
            #expect(throws: ImportError.self) {
                try SpreadsheetReader.read(url: try writeFile(Data(workbook.prefix(length)), "cut.xlsx"))
            }
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var data = workbook
            for _ in 0..<5 {
                data[Int.random(in: 4..<data.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            _ = try? SpreadsheetReader.read(url: try writeFile(data, "fuzz.xlsx"))
        }
    }

    @Test func entityDeclarationsAreRefused() throws {
        let bomb = makeZip([("xl/workbook.xml", "<!DOCTYPE a [<!ENTITY b \"c\">]><workbook>&b;</workbook>")])
        #expect(throws: ImportError.self) { try SpreadsheetReader.read(url: try writeFile(bomb, "b.xlsx")) }
    }

    @Test func excelDateEpochs() {
        #expect(XLSXReader.civilDate(daysSince1970: 0) == "1970-01-01")
        #expect(XLSXReader.civilDate(daysSince1970: -25_569 + 61) == "1900-03-01")
    }
}
