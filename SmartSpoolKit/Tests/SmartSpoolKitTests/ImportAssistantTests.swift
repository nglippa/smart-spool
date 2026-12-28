import Foundation
import Testing
@testable import SmartSpoolKit

private func session(_ text: String, _ name: String = "list.csv", currency: String = "USD") throws -> ImportSession {
    let sheets = try SpreadsheetReader.read(url: try writeFile(text, name))
    return ImportSession(fileName: name, sheets: sheets, currency: currency)
}

private func pasted(_ text: String) throws -> ImportSession {
    ImportSession(fileName: "Pasted cells", sheets: try SpreadsheetReader.read(pastedText: text), currency: "USD")
}

private func spools(_ session: ImportSession) -> [NewSpool] {
    session.rowsToImport(session.preview(existing: [])).flatMap(\.spools)
}

/// A workbook with one tab per entry, built by hand.
private func workbook(_ tabs: [(name: String, rows: [[String]])]) throws -> ImportSession {
    func sheet(_ rows: [[String]]) -> String {
        let body = rows.enumerated().map { index, row in
            let cells = row.enumerated().map { column, value in
                "<c r=\"\(["A", "B", "C", "D", "E"][column])\(index + 1)\" t=\"inlineStr\"><is><t>\(value)</t></is></c>"
            }.joined()
            return "<row r=\"\(index + 1)\">\(cells)</row>"
        }.joined()
        return "<worksheet><sheetData>\(body)</sheetData></worksheet>"
    }
    let names = tabs.enumerated().map { "<sheet name=\"\($1.name)\" r:id=\"r\($0)\"/>" }.joined()
    let links = tabs.indices.map { "<Relationship Id=\"r\($0)\" Target=\"worksheets/s\($0).xml\"/>" }.joined()
    var entries = [
        ("xl/workbook.xml", "<workbook xmlns:r=\"r\"><sheets>\(names)</sheets></workbook>"),
        ("xl/_rels/workbook.xml.rels", "<Relationships>\(links)</Relationships>"),
    ]
    entries += tabs.enumerated().map { ("xl/worksheets/s\($0).xml", sheet($1.rows)) }
    let url = try writeFile(makeZip(entries), "tabs.xlsx")
    return ImportSession(fileName: "tabs.xlsx", sheets: try SpreadsheetReader.read(url: url), currency: "USD")
}

@Suite struct PastedTextTests {
    @Test func copiedCellsImportLikeAFile() async throws {
        let text = "Brand\tMaterial\tColor\tAmount Left (g)\tNotes\r\nSunlu\tPLA\tRed\t640\t\"first line\nsecond \"\"line\"\"\"\r\neSun\tPETG\tBlue\t312\t12\" sample\r\n"
        let wizard = try pasted(text)
        #expect(wizard.headerRow == 0 && wizard.unresolvedColumns.isEmpty && !wizard.unitNeedsConfirmation)
        let new = spools(wizard)
        #expect(new.map(\.remaining) == [Grams(640), Grams(312)])
        #expect(new.map(\.spool.notes) == ["first line\nsecond \"line\"", "12\" sample"])
        let store = try makeStore()
        try await store.importSpools(new, fileName: wizard.fileName)
        #expect(try await store.snapshot().spools.count == 2)
    }

    @Test func pastedCommaSeparatedTextAlsoWorks() throws {
        #expect(spools(try pasted("Brand,Material,Amount Left (g)\nA,PLA,500\n")).map(\.remaining) == [Grams(500)])
    }

    @Test(arguments: ["", "   \n\t\n"])
    func anEmptyClipboardIsExplained(text: String) {
        #expect(throws: ImportError.self) { try SpreadsheetReader.read(pastedText: text) }
    }
}

@Suite struct DataRowTests {
    private let csv = """
        Brand,Material,Color,Amount Left (g)
        Old,PLA,Grey,10
        Sunlu,PLA,Red,640
        eSun,PETG,Blue,312
        Wishlist,ABS,Black,1000
        """

    @Test func theUserChoosesWhereTheDataStartsAndEnds() throws {
        var wizard = try session(csv)
        wizard.setDataRows(first: 3, last: 4)
        let rows = wizard.preview(existing: [])
        #expect(spools(wizard).map(\.remaining) == [Grams(640), Grams(312)])
        #expect(rows.compactMap(\.skipped) == [.outsideRange, .outsideRange])
        #expect(wizard.isOutsideDataRows(2) && !wizard.isOutsideDataRows(3))
        wizard.setDataRows(first: nil, last: nil)
        #expect(spools(wizard).count == 4)
    }

    @Test func aRowCanBeLeftOutAndPutBack() throws {
        var wizard = try session(csv)
        wizard.setRow(3, imported: false)
        #expect(wizard.isLeftOut(row: 3) && !wizard.isRead(row: 3, skips: wizard.automaticSkips()))
        #expect(wizard.preview(existing: []).first { $0.id == 3 }?.skipped == .leftOut)
        #expect(spools(wizard).count == 3)
        wizard.setRow(3, imported: true)
        #expect(spools(wizard).count == 4)
        #expect(!wizard.isIncluded(row: 3), "An ordinary row needs no override")
    }

    @Test func leftOutRowsDoNotSwayTheColumnGuess() throws {
        var wizard = try session("Brand,Material,Full Weight,Weight Left\nA,PLA,1000,200\nnote,,see below,soon\nnote,,n/k,later\n")
        wizard.setDataRows(first: nil, last: 2)
        #expect(wizard.field(of: 2) == .originalWeight && wizard.field(of: 3) == .remainingWeight)
    }
}

@Suite struct ColumnUnitTests {
    private let csv = "Brand,Material,Original Weight,Amount Left\nA,PLA,1,640\n"

    @Test func eachColumnCanHaveItsOwnUnit() throws {
        var wizard = try session(csv)
        #expect(wizard.unitNeedsConfirmation)
        wizard.setUnit(.kilograms, for: 2)
        #expect(wizard.unitNeedsConfirmation, "The other column is still unanswered")
        wizard.setUnit(.grams, for: 3)
        #expect(!wizard.unitNeedsConfirmation)
        let spool = try #require(spools(wizard).first)
        #expect(spool.spool.originalNetWeight == Grams(1000) && spool.remaining == Grams(640))
    }

    @Test func anOverrideTouchesOnlyItsColumn() throws {
        var wizard = try session("Brand,Material,Original Weight (g),Amount Left (g),Empty Spool (g)\nA,PLA,1000,8,200\n")
        wizard.setUnit(.ounces, for: 3)
        let spool = try #require(spools(wizard).first)
        #expect(abs(spool.remaining.value - 226.796) < 0.01)
        #expect(spool.spool.originalNetWeight == Grams(1000) && spool.spool.emptySpoolWeight == Grams(200))
        wizard.setUnit(nil, for: 3)
        #expect(spools(wizard).first?.remaining == Grams(8))
    }

    @Test func aWrittenUnitStillBeatsTheColumnChoice() throws {
        var wizard = try session("Brand,Material,Amount Left\nA,PLA,640 g\nB,PLA,1\n")
        wizard.setUnit(.kilograms, for: 2)
        #expect(spools(wizard).map(\.remaining) == [Grams(640), Grams(1000)])
    }
}

@Suite struct MissingInformationTests {
    @Test func aMissingMaterialCanBeTypedForItsRow() throws {
        var wizard = try session("Brand,Color,Amount Left (g)\nPrusament,Black,500\n")
        var row = try #require(wizard.preview(existing: []).first)
        let problem = try #require(row.problems.first)
        #expect(problem.field == .material && problem.column == nil && problem.isMissing)
        #expect(wizard.totals(wizard.preview(existing: [])).missingRows == 1)
        wizard.correct(row: row.id, field: .material, to: "petg")
        row = try #require(wizard.preview(existing: []).first)
        #expect(row.errors.isEmpty && row.spools.first?.spool.material == "PETG")
    }

    @Test func aWeighedSpoolCanBeGivenItsAmountInstead() throws {
        var wizard = try session("Brand,Material,Gross Weight (g)\nSunlu,PLA,840\n")
        let problem = try #require(wizard.preview(existing: []).first?.problems.first)
        #expect(problem.alternative == .remainingWeight)
        wizard.correct(row: 2, field: .remainingWeight, to: "600")
        #expect(spools(wizard).map(\.remaining) == [Grams(600)])
    }

    @Test func defaultsFillOnlyBlanks() throws {
        var wizard = try session("Brand,Material,Location,Diameter,Amount Left (g)\n,PLA,,,500\nSunlu,PLA,Shelf,2.85,500\n")
        wizard.defaultManufacturer = " eSun "
        wizard.defaultLocation = "Dry box"
        wizard.defaultDiameter = 2.85
        let new = spools(wizard).map(\.spool)
        #expect(new.map(\.manufacturer) == ["eSun", "Sunlu"])
        #expect(new.map(\.location) == ["Dry box", "Shelf"])
        #expect(new.map(\.diameterMM) == [2.85, 2.85])
        wizard.defaultDiameter = nil
        #expect(spools(wizard).map(\.spool.diameterMM) == [1.75, 2.85])
    }

    @Test func theSummaryCountsWhatMattersBeforeImport() throws {
        var wizard = try session(
            """
            Brand,Material,Original Weight (g),Amount Left (g),Colour code
            A,PLA,750,500,#112233
            B,PETG,,1200,nonsense
            C,,1000,100,
            D,ABS,1000,lots,
            A,PLA,750,500,#112233
            """)
        let rows = wizard.preview(existing: [Spool(manufacturer: "B", material: "PETG")])
        var totals = wizard.totals(rows)
        #expect(totals.spools == 2 && totals.duplicateRows == 1)
        #expect(totals.original == Grams(1500) && totals.remaining == Grams(1000))
        #expect(totals.invalidRows == 2 && totals.missingRows == 1 && totals.warningRows == 1)
        wizard.includeDuplicates = true
        totals = wizard.totals(rows)
        #expect(totals.spools == 3 && totals.assumedSize == 1 && totals.original == Grams(2500))
    }
}

@Suite struct SavedProfileTests {
    private func saved(_ wizard: ImportSession) throws -> ImportProfile {
        let url = try makeTempDirectory().appendingPathComponent("ImportProfiles.json")
        try ImportProfiles.save(wizard.profile(named: "Shelf list"), to: url)
        return try #require(ImportProfiles.load(from: url).first)
    }

    @Test func aProfileRestoresEveryChoiceOnASimilarSheet() throws {
        var first = try workbook([
            ("Notes", [["hello"]]),
            ("Spools", [["My filament"], ["Brand", "Material", "Qty left", "Grams"],
                        ["skip", "PLA", "0", "1"], ["A", "PLA", "1", "500"]]),
        ])
        first.choose(.remainingWeight, for: 3)
        first.choose(nil, for: 2)
        first.setUnit(.grams, for: 3)
        first.setDataRows(first: 4, last: nil)
        first.defaultLocation = "Rack"
        first.defaultManufacturer = "Sunlu"
        first.defaultDiameter = 2.85
        let profile = try saved(first)
        #expect(profile.sheetName == "Spools" && profile.headerRow == 1 && profile.firstDataRow == 4)

        // Columns moved, one added, and another tab in front.
        var later = try workbook([
            ("Spools", [["Brand", "Grams", "Price", "Material", "Qty left"],
                        ["skip", "1", "", "PLA", "0"], ["", "250", "20", "PETG", "1"], ["", "300", "", "PLA", "1"]]),
            ("Other", [["x"]]),
        ])
        #expect(later.resembles(profile) && !later.matches(profile))
        #expect(later.problem(applying: profile) == nil)
        let applied = later.apply(profile)
        #expect(applied)
        #expect(later.field(of: 1) == .remainingWeight && later.field(of: 4) == nil && later.field(of: 3) == .material)
        #expect(later.field(of: 2) == .price)
        #expect(later.unitOverride(of: 1) == .grams && later.firstDataRow == 3)
        #expect(later.defaultLocation == "Rack" && later.defaultDiameter == 2.85)
        #expect(spools(later).map(\.spool.manufacturer) == ["Sunlu", "Sunlu"])
    }

    @Test func aProfileThatNoLongerFitsSaysWhy() throws {
        var first = try session("Brand,Material,Shelf,Left (g)\nA,PLA,1,500\n")
        first.choose(.location, for: 2)
        let profile = try saved(first)

        var renamed = try session("Brand,Material,Shelf,Remaining\nA,PLA,1,500\n")
        #expect(renamed.resembles(profile))
        #expect(renamed.problem(applying: profile)?.contains("“left (g)”") == true)
        let applied = renamed.apply(profile)
        #expect(!applied)

        let words = try session("Brand,Material,Shelf,Left (g)\nA,PLA,1,yes\nB,PLA,2,no\n")
        #expect(words.problem(applying: profile)?.contains("does not hold numbers") == true)

        #expect(!(try session("Order,Total\n1,2\n")).resembles(profile))
    }

    @Test func aSavedLastRowIsNotAppliedToALongerSheet() throws {
        var first = try session("Brand,Material,Left (g)\nA,PLA,500\nnote,note,note\n")
        first.setDataRows(first: nil, last: 2)
        let profile = try saved(first)
        var longer = try session("Brand,Material,Left (g)\nA,PLA,500\nB,PLA,400\nC,PLA,300\n")
        let applied = longer.apply(profile)
        #expect(applied && longer.lastDataRow == nil)
        #expect(longer.profileNotes.count == 1)
        #expect(spools(longer).count == 3)
    }

    @Test func profilesCanBeDeleted() throws {
        let url = try makeTempDirectory().appendingPathComponent("ImportProfiles.json")
        let wizard = try session("Brand,Material\nA,PLA\n")
        try ImportProfiles.save(wizard.profile(named: "One"), to: url)
        try ImportProfiles.save(wizard.profile(named: "Two"), to: url)
        try ImportProfiles.delete(named: "One", from: url)
        #expect(ImportProfiles.load(from: url).map(\.name) == ["Two"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 1)
    }

    @Test func aVersion110ProfileStillApplies() throws {
        let profile = try #require(ImportProfiles.load(from: fixture("upgrade-1.1.0/ImportProfiles.json")).first)
        var wizard = try session("Brand,Plastic,Colour,Amount Left\nSunlu,PLA,Red,640\n")
        let applied = wizard.apply(profile)
        #expect(applied, "\(wizard.problem(applying: profile) ?? "")")
        #expect(!wizard.unitNeedsConfirmation, "\(wizard.weightUnit) \(wizard.mapping.columns)")
        #expect(spools(wizard).map(\.remaining) == [Grams(640)])
    }
}

/// Sheets the way people actually keep them.
@Suite struct RealisticSheetTests {
    @Test func aHomeMadeTrackerWithTitlesAndTotals() throws {
        let wizard = try session(
            """
            Filament tracker 2026,,,,
            ,,,,
            Brand Name,Type,Colour,How much left,Where
            PLA,,,,
            Total Filament,PLA,Black,640 g,Dry Box
            Sunlu,PLA,Red,0.25 kg,Shelf
            PETG,,,,
            eSun,PETG,Blue,45%,Shelf
            Total spools: 3,,,,
            """)
        #expect(wizard.headerRow == 2)
        #expect(spools(wizard).map(\.remaining) == [Grams(640), Grams(250), Grams(450)])
    }

    @Test func aEuropeanSheetWithSemicolons() throws {
        var wizard = try session(
            "Manufacturer;Material;Colour;Weight;Weight left;Price\nPrusament;PETG;Orange;1,0;0,35;29,99 €\n",
            currency: "EUR")
        wizard.confirmUnit(.kilograms)
        let spool = try #require(spools(wizard).first)
        #expect(spool.spool.originalNetWeight == Grams(1000) && spool.remaining == Grams(350))
    }

    @Test(arguments: ["Amount", "Current", "Stock", "Spool Weight", "Total"])
    func ambiguousNumberColumnsAreAskedAbout(heading: String) throws {
        let wizard = try session("Brand,Material,\(heading)\nA,PLA,750\nB,PLA,500\n")
        #expect(wizard.field(of: 2) == nil && !wizard.unresolvedColumns.isEmpty)
    }

    @Test func theSpoolTabIsChosenAmongSeveral() throws {
        var wizard = try workbook([
            ("Shopping", [["To buy"], ["more black"]]),
            ("Filament", [["Brand", "Material", "Amount Left (g)"], ["A", "PLA", "500"], ["B", "ABS", "900"]]),
            ("Printers", [["Name", "Nozzle"], ["Mini", "0.4"]]),
        ])
        #expect(wizard.sheet.name == "Filament")
        #expect(spools(wizard).count == 2)
        wizard.selectSheet(0)
        #expect(spools(wizard).isEmpty)
        wizard.selectSheet(1)
        #expect(spools(wizard).count == 2)
    }

    @Test func aHeadingRowWithAStrayNumberIsStillHeadings() throws {
        let wizard = try session("Brand,Material,Amount Left (g),,952\nA,PLA,952,,\n")
        #expect(wizard.headerRow == 0)
    }

    @Test func aHeadingRowFollowedByLocationWordsIsStillHeadings() throws {
        let wizard = try session("Brand,Material,Shelf,Box\nA,PLA,Top,Shelf\nB,PLA,Box,Low\n")
        #expect(wizard.headerRow == 0)
    }
}
