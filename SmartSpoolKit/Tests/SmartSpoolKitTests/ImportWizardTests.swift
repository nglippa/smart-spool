import Foundation
import Testing
@testable import SmartSpoolKit

private func session(_ csv: String, _ name: String = "list.csv", currency: String = "USD") throws -> ImportSession {
    let sheets = try SpreadsheetReader.read(url: try writeFile(csv, name))
    return ImportSession(fileName: name, sheets: sheets, currency: currency)
}

private func fields(_ header: [String], _ rows: [[String]]) -> [SpreadsheetField: Int] {
    SpreadsheetImporter.guess(Sheet(name: "s", rows: [header] + rows), currency: "USD").columns
}

private func analysis(_ header: [String], _ rows: [[String]]) -> [ColumnAnalysis] {
    ColumnMatcher.analyze(header: header, rows: rows[...])
}

@Suite struct ColumnRecognitionTests {
    @Test(arguments: [
        ["Brand / Mfg", "Filament Kind", "Colour / Finish", "Amount Remaining"],
        ["Maker", "Plastic Type", "Shade", "Stock Left"],
        ["Mfr.", "Type of Plastic", "Filament Colour", "Grams Left (approx)"],
        ["Company", "Material", "Color", "Left (g)"],
        ["Manufacter", "Materail", "Colour", "Remaning"],
    ])
    func everydayHeadings(header: [String]) {
        let found = fields(header, [["Prusament", "PETG", "Orange", "640"], ["Sunlu", "PLA", "Black", "312"]])
        #expect(found[.manufacturer] == 0)
        #expect(found[.material] == 1)
        #expect(found[.colorName] == 2)
        #expect(found[.remainingWeight] == 3)
    }

    @Test func closeSpellingsAreOnlySuggestions() {
        let result = analysis(["Manufaturer", "Remaning"], [["Sunlu", "640"]])
        #expect(result.map(\.confidence) == [.suggested, .suggested])
        #expect(!ColumnMatcher.isNearSpelling("notes", "nodes2"))
        #expect(!ColumnMatcher.isNearSpelling("used", "uses"))
    }

    /// Numbers that could be several weights are never applied.
    @Test(arguments: ["Weight", "Filament Weight", "Current Weight", "Total Weight", "Grams", "Amount", "Current"])
    func vagueWeightHeadingsWaitForAnAnswer(header: String) {
        let rows = [["Sunlu", "640"], ["eSun", "312"]]
        let column = analysis(["Brand", header], rows)[1]
        #expect(column.confidence == .ambiguous)
        #expect(column.field == nil)
        #expect(fields(["Brand", header], rows).keys.allSatisfy { !$0.isWeight })
    }

    @Test func rollSizedWeightsAreTheFullSpoolOnlyWhenNothingElseFits() {
        // Full-looking values could still be what is left, so they are asked about.
        #expect(analysis(["Brand", "Weight"], [["A", "1000"], ["B", "750"]])[1].confidence == .ambiguous)
        // 500, 200 and 100 are roll sizes too, but could just as well be what is left.
        #expect(analysis(["Brand", "Weight"], [["A", "500"], ["B", "200"]])[1].confidence == .ambiguous)
        #expect(analysis(["Weight", "Weight Left"], [["1000", "200"], ["200", "100"]])[0].confidence == .ambiguous)
        let both = analysis(["Full Weight", "Weight Left"], [["1000", "200"], ["200", "100"]])
        #expect(both[0].field == .originalWeight && both[1].field == .remainingWeight)
    }

    @Test func fullSpoolHeadingsAreDistrustedWhenValuesAreNotRollSizes() {
        #expect(analysis(["Net Weight"], [["640"], ["312"]])[0].confidence == .ambiguous)
        #expect(analysis(["Original Weight"], [["640"], ["312"]])[0].field == .originalWeight)
    }

    @Test func countsLengthsFlagsAndUnitPricesAreNotWeights() {
        for header in ["In Stock", "Spools Left", "Stock Left"] {
            let column = analysis([header], [["1"], ["2"], ["3"]])[0]
            #expect(column.confidence == .ambiguous && column.candidates.contains(.quantity), "\(header)")
        }
        #expect(analysis(["Remaining (m)"], [["330"]])[0].field == nil)
        #expect(analysis(["Filament Left"], [["330 m"], ["120 m"]])[0].field == nil)
        #expect(analysis(["Used"], [["yes"], ["no"]])[0].field == nil)
        #expect(analysis(["Price per kg"], [["24.99"]])[0].field == nil)
    }

    @Test func aTotalsLineDoesNotSwayTheGuess() {
        let sheet = Sheet(name: "s", rows: [["Stock Left"], ["1"], ["2"], ["3"], ["Total: 40"]])
        #expect(SpreadsheetImporter.analyze(sheet, headerRow: 0)[0].confidence == .ambiguous)
    }

    @Test func equalClaimsOnOneWeightAreLeftToTheUser() {
        let result = analysis(["Remaining", "Left"], [["640", "600"]])
        #expect(result.map(\.confidence) == [.ambiguous, .ambiguous])
    }

    @Test func cellsSuggestDescriptionsButNeverNumbers() {
        let result = analysis(["Stuff", "Thing", "???"], [["PLA", "Sunlu", "640"], ["PETG", "eSun", "312"]])
        #expect(result[0].field == .material && result[0].confidence == .suggested)
        #expect(result[1].field == .manufacturer)
        #expect(result[2].field == nil)
    }
}

@Suite struct ImportSafetyTests {
    @Test func bareWeightBlocksUntilAnsweredThenImportsWhatIsLeft() throws {
        var wizard = try session("Brand,Material,Weight\nSunlu,PLA,640\neSun,PETG,312\n")
        #expect(wizard.columnBlockers() == [.unresolvedColumns([2])])
        wizard.choose(.remainingWeight, for: 2)
        #expect(wizard.columnBlockers().isEmpty)
        #expect(wizard.unitNeedsConfirmation)
        wizard.confirmUnit(.grams)
        let rows = wizard.preview(existing: [])
        #expect(rows.flatMap(\.spools).map(\.remaining) == [Grams(640), Grams(312)])
        // Nothing says how big these spools were, so the assumed size is confirmed.
        #expect(wizard.importBlockers(rows) == [.unacknowledgedSpoolSize(2)])
        wizard.acknowledgedSpoolSize = true
        #expect(wizard.importBlockers(rows).isEmpty)
    }

    /// Regression: a unit confirmed for one column must not follow to another.
    @Test func changingTheWeightColumnAsksForTheUnitAgain() throws {
        var wizard = try session("Brand,Material,Weight,Spare\nSunlu,PLA,640,0.5\neSun,PETG,312,0.25\n")
        wizard.choose(.remainingWeight, for: 2)
        wizard.confirmUnit(.grams)
        #expect(!wizard.unitNeedsConfirmation)
        wizard.choose(.remainingWeight, for: 3)
        #expect(wizard.unitNeedsConfirmation)
        #expect(wizard.weightUnit == .kilograms)
    }

    @Test func oneLabelledColumnDoesNotSpeakForAnother() throws {
        var wizard = try session("Brand,Material,Original Weight,Amount Left (kg)\nSunlu,PLA,1000,0.5\n")
        #expect(wizard.unitNeedsConfirmation)
        wizard.confirmUnit(.grams)
        let spool = try #require(wizard.preview(existing: []).first?.spools.first)
        #expect(spool.spool.originalNetWeight == Grams(1000))
        #expect(spool.remaining == Grams(500))
    }

    @Test func aWrittenUnitNeedsNoConfirmation() throws {
        #expect(!(try session("Brand,Material,Amount Left (g)\nA,PLA,640\n")).unitNeedsConfirmation)
        #expect(!(try session("Brand,Material,Amount Left\nA,PLA,640 g\nB,PLA,1 kg\n")).unitNeedsConfirmation)
    }

    @Test func barePercentagesUnderAPercentHeading() throws {
        var wizard = try session("Brand,Material,Percent Left\nA,PLA,45\n")
        #expect(wizard.field(of: 2) == .remainingWeight)
        wizard.confirmUnit(.grams)
        #expect(wizard.preview(existing: []).first?.spools.first?.remaining == Grams(450))
    }

    @Test func summaryRowsAndSectionHeadingsAreNotSpools() throws {
        var wizard = try session(
            """
            My filament,,,
            Brand,Material,Color,Amount Left (g)
            PLA spools,,,
            Sunlu,PLA,Red,640
            Brand,Material,Color,Amount Left (g)
            eSun,PETG,Blue,312
            ,,,952
            Total,,,952
            Average: ,,,476
            """)
        var rows = wizard.preview(existing: [])
        #expect(wizard.totals(rows).spools == 2)
        #expect(wizard.totals(rows).remaining == Grams(952))
        #expect(rows.compactMap(\.skipped) == [.sectionHeading, .repeatedHeading, .total, .total, .total])
        wizard.include(row: 7, true)
        rows = wizard.preview(existing: [])
        #expect(rows.first { $0.id == 7 }?.skipped == nil)
    }

    @Test func aSecondTableIsNotImported() throws {
        let wizard = try session(
            """
            Brand,Material,Color,Amount Left (g)
            Sunlu,PLA,Red,640
            ,,,
            Brand,Price,Supplier,Notes
            Sunlu,20,Amazon,ordered
            """)
        let rows = wizard.preview(existing: [])
        #expect(wizard.totals(rows).spools == 1)
        #expect(rows.dropFirst().allSatisfy { $0.skipped == .otherTable })
    }

    @Test func aScaleReadingWithoutAReelWeightIsNotCalledFull() throws {
        var wizard = try session("Brand,Material,Gross Weight (g)\nSunlu,PLA,840\n")
        var rows = wizard.preview(existing: [])
        #expect(wizard.needsEmptyWeight)
        #expect(rows[0].spools.isEmpty)
        #expect(rows[0].problems.first?.columnName == "Gross Weight (g)")
        #expect(rows[0].problems.first?.value == "840")
        wizard.defaultEmptyWeight = Grams(200)
        rows = wizard.preview(existing: [])
        #expect(rows[0].spools.first?.remaining == Grams(640))
    }

    @Test func fullAndInvalidRowsNeedTicksThatLapseOnChange() throws {
        var wizard = try session("Brand,Material,Amount Left (g)\nA,PLA,\nB,PLA,lots\nC,PLA,500\n")
        var rows = wizard.preview(existing: [])
        #expect(
            wizard.importBlockers(rows)
                == [.unacknowledgedFullSpools(1), .unacknowledgedSpoolSize(2), .unacknowledgedInvalidRows(1)])
        wizard.acknowledgedFullSpools = true
        wizard.acknowledgedSpoolSize = true
        wizard.acknowledgedInvalidRows = true
        #expect(wizard.importBlockers(rows).isEmpty)
        wizard.defaultOriginalWeight = Grams(750)
        #expect(!wizard.acknowledgedFullSpools && !wizard.acknowledgedInvalidRows)

        #expect(rows[1].problems.first?.value == "lots")
        wizard.correct(row: 3, column: 2, to: "250")
        rows = wizard.preview(existing: [])
        #expect(rows[1].errors.isEmpty)
        #expect(rows[1].spools.first?.remaining == Grams(250))
    }

    @Test func aReelWeightInTheWrongUnitIsNeverSubtracted() throws {
        let wizard = try session(
            "Material,Original Weight (g),Gross Weight (g),Empty reel weight\nPLA,1000,900,0.2\n")
        let row = try #require(wizard.preview(existing: []).first)
        #expect(row.spools.isEmpty)
        #expect(row.problems.first?.field == .emptyWeight)
    }

    @Test func anUnlabelledReelColumnAsksForItsUnit() throws {
        var wizard = try session(
            "Material,Original Weight (g),Gross Weight (g),Empty reel weight\nPLA,5000,3000,28\n")
        #expect(wizard.unitNeedsConfirmation)
        wizard.confirmUnit(.ounces)
        // The answer covers the reel only: columns that say grams stay grams.
        let spool = try #require(wizard.preview(existing: []).first?.spools.first?.spool)
        #expect(spool.originalNetWeight == Grams(5000))
        #expect(abs((spool.emptySpoolWeight?.value ?? 0) - 793.787) < 0.01)
    }

    @Test func rowsAboveLaterHeadingsAreListedEvenWithOneCell() throws {
        let wizard = try session("Material\nPLA\nPETG\nFilament Kind,Shade\nABS,Black\n")
        let skipped = wizard.preview(existing: []).filter { $0.skipped != nil }.map(\.id)
        #expect(skipped == [2, 3])
    }

    @Test func aZeroReelWeightIsNotTreatedAsAReel() throws {
        let wizard = try session(
            "Material,Original Weight (g),Gross Weight (g),Empty reel weight (g)\nPLA,1000,900,0\n")
        let row = try #require(wizard.preview(existing: []).first)
        #expect(row.spools.isEmpty)
        #expect(!row.errors.isEmpty)
    }

    @Test func aBetterHeadedTableBelowDoesNotHideTheFirst() throws {
        let wizard = try session(
            """
            Brand,Material,Original Weight (g),Amount Left (g),Price,
            Sunlu,PLA,1000,640,25,
            ,,,,,
            Brand Manufacturer,Filament Kind,Shade,Original Weight (g),Stock Left (g),Amount Paid
            eSun,PETG,Blue,1000,312,20
            """)
        #expect(wizard.headerRow == 0)
        let rows = wizard.preview(existing: [])
        #expect(wizard.totals(rows).remaining == Grams(640))
        #expect(rows.compactMap(\.skipped) == [.otherTable, .otherTable])
    }

    @Test func rowsAboveChosenHeadingsAreListed() throws {
        var wizard = try session("Sunlu,PLA,640\nBrand,Material,Amount Left (g)\neSun,PETG,312\n")
        wizard.selectHeaderRow(1)
        #expect(wizard.preview(existing: []).first?.skipped == .aboveHeading)
    }

    @Test(arguments: ["Purchase cost (USD / kg)", "Price per 100 g", "Cost $/KG", "Price per kilogram"])
    func aPricePerWeightIsNotASpoolPrice(header: String) {
        #expect(analysis([header], [["20"]])[0].field == nil)
    }

    @Test(arguments: ["Price", "Price (USD)", "Cost per spool", "Price paid / spool"])
    func aSpoolPriceStillMatches(header: String) {
        #expect(analysis([header], [["20"]])[0].field == .price)
    }

    @Test func missingOptionalInformationDoesNotRejectTheSheet() throws {
        let wizard = try session("Material\nPLA\nPETG\n")
        let rows = wizard.preview(existing: [])
        #expect(rows.flatMap(\.errors) == [])
        #expect(wizard.lacksAmountColumn)
        #expect(wizard.totals(rows).assumedFull == 2)
    }

    @Test func choicesSurviveGoingElsewhere() throws {
        var wizard = try session("Brand,Material,Weight\nA,PLA,640\n")
        wizard.choose(.remainingWeight, for: 2)
        wizard.selectHeaderRow(-1)
        wizard.selectHeaderRow(0)
        #expect(wizard.field(of: 2) == .remainingWeight)
        wizard.choose(.remainingWeight, for: 1)
        #expect(wizard.field(of: 2) == nil, "A field belongs to one column")
    }

    @Test func duplicatesAreLeftOutUnlessAsked() throws {
        var wizard = try session("Brand,Material,Color,Amount Left (g)\nA,PLA,Red,500\n")
        let existing = [Spool(manufacturer: "A", material: "PLA", colorName: "Red")]
        let rows = wizard.preview(existing: existing)
        #expect(wizard.totals(rows).spools == 0 && wizard.totals(rows).duplicateRows == 1)
        #expect(wizard.importBlockers(rows) == [.nothingToImport])
        wizard.includeDuplicates = true
        #expect(wizard.totals(rows).spools == 1)
    }

    @Test func anImportThatFailsPartWayAddsNothing() async throws {
        let store = try makeStore()
        let spool = pla("Red")
        await #expect(throws: (any Error).self) {
            // The same spool twice breaks the second insert.
            try await store.importSpools([NewSpool(spool), NewSpool(spool)], fileName: "x.csv")
        }
        let after = try await store.snapshot()
        #expect(after.spools.isEmpty && after.ledger.isEmpty)
    }
}

@Suite struct ImportProfileTests {
    private let csv = "Brand,Material,Weight\nA,PLA,640\n"

    @Test func savedAnswersApplyOnlyWhereTheirHeadingsAre() throws {
        var first = try session(csv)
        first.choose(.remainingWeight, for: 2)
        first.confirmUnit(.grams)
        let url = try writeFile("not json", "ImportProfiles.json")
        #expect(ImportProfiles.load(from: url).isEmpty)
        try ImportProfiles.save(first.profile(named: "Mine"), to: url)
        try ImportProfiles.save(first.profile(named: "Mine"), to: url)
        let saved = try #require(ImportProfiles.load(from: url).first)
        #expect(ImportProfiles.load(from: url).count == 1)

        var again = try session(csv)
        #expect(again.field(of: 2) == nil, "Never applied by itself")
        let applied = again.apply(saved)
        #expect(applied)
        #expect(again.field(of: 2) == .remainingWeight && !again.unitNeedsConfirmation)

        var changed = try session("Brand,Material,Price,Amount\nA,PLA,20,640\n")
        let wronglyApplied = changed.apply(saved)
        #expect(!changed.matches(saved) && !wronglyApplied)
    }

    @Test func anUnconfirmedUnitIsNotRemembered() throws {
        var first = try session(csv)
        first.choose(.remainingWeight, for: 2)
        var again = try session(csv)
        again.apply(first.profile(named: "Unsure"))
        #expect(again.unitNeedsConfirmation)
    }
}

@Suite struct ImportFormatTests {
    @Test(arguments: [true, false])
    func templatesReadBack(excel: Bool) throws {
        let data = excel ? ImportTemplates.xlsx(sample: true) : ImportTemplates.csv(sample: true)
        let url = try writeFile(data, excel ? "sample.xlsx" : "sample.csv")
        let wizard = ImportSession(fileName: "sample", sheets: try SpreadsheetReader.read(url: url), currency: "USD")
        #expect(wizard.unresolvedColumns.isEmpty)
        #expect(!wizard.unitNeedsConfirmation)
        #expect(wizard.columns.allSatisfy { $0.confidence == .reliable })
        let rows = wizard.preview(existing: [])
        #expect(rows.flatMap(\.errors) == [])
        #expect(wizard.totals(rows).spools == 5)
        #expect(wizard.totals(rows).remaining == Grams(3810))
    }

    @Test func blankTemplatesHoldOnlyHeadings() throws {
        let url = try writeFile(ImportTemplates.xlsx(sample: false), "blank.xlsx")
        #expect(try SpreadsheetReader.read(url: url).first?.rows == [ImportTemplates.headings])
    }

    @Test(arguments: [";", "\t"])
    func otherDelimitersAndEuropeanNumbers(delimiter: String) throws {
        let lines = [["Marke", "Material", "Amount Left (kg)", "Price"], ["A", "PLA", "0,64", "19,99 €"]]
        let text = "\u{FEFF}" + lines.map { $0.joined(separator: delimiter) }.joined(separator: "\n")
        let wizard = try session(text, currency: "EUR")
        let spool = try #require(wizard.preview(existing: []).first?.spools.first)
        #expect(spool.remaining == Grams(640))
        #expect(spool.spool.purchasePrice == Decimal(string: "19.99"))
    }

    /// Apple Numbers puts an "Export Summary" tab before the data and the table's name above it.
    @Test func numbersStyleWorkbookOpensOnTheData() throws {
        func sheet(_ rows: [[String]]) -> String {
            let body = rows.enumerated().map { index, row in
                let cells = row.enumerated().map { column, value in
                    "<c r=\"\(["A", "B", "C"][column])\(index + 1)\" t=\"inlineStr\"><is><t>\(value)</t></is></c>"
                }.joined()
                return "<row r=\"\(index + 1)\">\(cells)</row>"
            }.joined()
            return "<worksheet><sheetData>\(body)</sheetData></worksheet>"
        }
        let summary = [
            ["This document was exported from Numbers."],
            ["Numbers Sheet Name", "Numbers Table Name", "Excel Worksheet Name"],
        ]
        let table = [["Table 1"], ["Brand", "Material", "Amount Left (g)"], ["A", "PLA", "640"]]
        let data = makeZip([
            ("xl/workbook.xml",
             "<workbook xmlns:r=\"r\"><sheets><sheet name=\"Export Summary\" r:id=\"a\"/>"
                + "<sheet name=\"Sheet 1\" r:id=\"b\"/></sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels",
             "<Relationships><Relationship Id=\"a\" Target=\"worksheets/a.xml\"/>"
                + "<Relationship Id=\"b\" Target=\"worksheets/b.xml\"/></Relationships>"),
            ("xl/worksheets/a.xml", sheet(summary)),
            ("xl/worksheets/b.xml", sheet(table)),
        ])
        let url = try writeFile(data, "numbers.xlsx")
        let wizard = ImportSession(fileName: "n", sheets: try SpreadsheetReader.read(url: url), currency: "USD")
        #expect(wizard.sheet.name == "Sheet 1")
        #expect(wizard.headerRow == 1)
        #expect(wizard.totals(wizard.preview(existing: [])).spools == 1)
    }

    @Test func shortcutsAndNumbersDocumentsExplainThemselves() throws {
        for name in ["list.gsheet", "list.numbers"] {
            let url = try writeFile("{}", name)
            #expect {
                try SpreadsheetReader.read(url: url)
            } throws: { error in
                (error as? ImportError)?.message.contains(".xlsx") == true
            }
        }
    }

    @Test func theAppsOwnExportNeedsNoAnswers() async throws {
        let store = try makeStore()
        try await store.addSpool(NewSpool(pla("Red"), remaining: Grams(412)))
        let wizard = try session(CSVExporter.inventory(try await store.snapshot()), "export.csv")
        #expect(wizard.unresolvedColumns.isEmpty && !wizard.unitNeedsConfirmation)
    }
}
