import Foundation
import Testing
@testable import SmartSpoolKit

/// A usage tracker: a title, a column group per spool, each spool's prints underneath, totals far below.
/// Every name and number here is made up.
private enum Tracker {
    static let headings = [
        "Acme Galaxy Black PLA (1kg)", "Weight (g)", "Length (m)",
        "Sunlu Light Brown PETG (750 g)", "Weight", "Length",
        "Ocean Teal PLA (0.5 kg)", "", "",
        "Rainbow PLA", "",
        "Grey PETG XT", "Weight (g)", "Length (m)",
        "Grey PETG XT", "Weight (g)", "Length (m)",
    ]
    static let prints = [
        ["Benchy", "99", "33", "", "120.5", "40", "Vase", "10", "3", "", "50", "Clip", "12", "4"],
        ["", "34.62", "11", "Bracket", "", "", "", "20", "6", "Dragon", "50"],
        ["Hook", "427.38", "140"],
    ]
    static let totals = [
        ["Totals", "561", "184", "", "120.5", "40", "", "0", "", "", "", "", ""],
        ["", "", "", "", "", "", "", "30", "9", "", "100", "", "12"],
    ]

    static func rows(
        headings: [String] = headings, prints: [[String]] = prints, totals: [[String]] = totals, gap: Int = 12
    ) -> [[String]] {
        let rows = [["Filament Log"], headings] + prints + Array(repeating: [], count: gap) + totals
        return rows.map { $0 + Array(repeating: "", count: max(0, headings.count - $0.count)) }
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { $0.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ",") }
            .joined(separator: "\n")
    }
}

private func session(_ rows: [[String]]) throws -> ImportSession {
    let sheets = try SpreadsheetReader.read(url: try writeFile(Tracker.csv(rows), "usage.csv"))
    return ImportSession(fileName: "usage.csv", sheets: sheets, currency: "USD")
}

private func column(_ wizard: ImportSession, _ heading: String) -> [String] {
    guard let index = wizard.sheet.rows.first?.firstIndex(of: heading) else { return [] }
    return wizard.sheet.rows.dropFirst().map { index < $0.count ? $0[index] : "" }
}

private func used(_ wizard: ImportSession) -> [String] { column(wizard, "Used (g)") }

/// Two one-kilogram spools, for the cases about single figures.
private func pair(_ prints: [[String]], totals: [[String]] = [], gap: Int = 12, unit: String = "(g)") throws
    -> ImportSession
{
    try session(Tracker.rows(
        headings: ["Red PLA (1kg)", "Weight \(unit)", "Length (m)", "Blue PLA (1kg)", "Weight \(unit)", "Length (m)"],
        prints: prints, totals: totals, gap: gap))
}

@Suite struct SpoolColumnsLayoutTests {
    /// A sum over an empty name column leaves a zero in it.
    @Test func aZeroUnderANameInTheTotalsRowsDoesNotHideTheLayout() throws {
        var totals = Tracker.totals
        totals[0][9] = "0"
        totals[1][3] = "0"
        let wizard = try session(Tracker.rows(totals: totals))
        #expect(wizard.isConverted && wizard.conversionWarnings.isEmpty)
        #expect(used(wizard) == ["561 g", "120.5 g", "30 g", "100 g", "12 g", "0 g"])
        #expect(!column(wizard, "Notes").contains { $0.contains("; 0") })
    }

    private func check(_ wizard: ImportSession) {
        #expect(wizard.canConvert && wizard.isConverted && wizard.conversionWarnings.isEmpty)
        #expect(wizard.sheet.rows.first == [
            "Brand", "Product Name", "Color", "Material", "Original Weight (g)", "Used (g)", "Notes",
        ])
        #expect(column(wizard, "Product Name") == [
            "Acme Galaxy Black PLA", "Sunlu Light Brown PETG", "Ocean Teal PLA", "Rainbow PLA", "Grey PETG XT",
            "Grey PETG XT",
        ])
        #expect(column(wizard, "Brand") == ["", "Sunlu", "", "", "", ""])
        #expect(column(wizard, "Color") == ["Galaxy Black", "Light Brown", "Ocean Teal", "Rainbow", "Grey", "Grey"])
        #expect(column(wizard, "Material") == ["PLA", "PETG", "PLA", "PLA", "PETG", "PETG"])
        #expect(column(wizard, "Original Weight (g)") == ["1 kg", "750 g", "0.5 kg", "", "", ""])
        #expect(used(wizard) == ["561 g", "120.5 g", "30 g", "100 g", "12 g", "0 g"])
        #expect(column(wizard, "Notes") == [
            "Prints from the spreadsheet: Benchy 99 g; 34.62 g; Hook 427.38 g",
            "Prints from the spreadsheet: 120.5 g; Bracket",
            "Prints from the spreadsheet: Vase 10 g; 20 g",
            "Prints from the spreadsheet: 50 g; Dragon 50 g",
            "Prints from the spreadsheet: Clip 12 g",
            "",
        ])

        #expect(wizard.columns.indices.map { wizard.field(of: $0) } == [
            .manufacturer, .productName, .colorName, .material, .originalWeight, .usedWeight, .notes,
        ])
        #expect(wizard.unresolvedColumns.isEmpty && wizard.guessedColumns.isEmpty && !wizard.unitNeedsConfirmation)
        #expect(wizard.automaticSkips().isEmpty && !wizard.hasSideBySideTables)
        let rows = wizard.preview(existing: [])
        #expect(rows.count == 6 && rows.allSatisfy { $0.errors.isEmpty })
        #expect(rows.flatMap(\.spools).map(\.remaining) == [
            Grams(439), Grams(629.5), Grams(470), Grams(900), Grams(988), Grams(1000),
        ])
        let totals = wizard.totals(rows)
        #expect(totals.assumedSize == 3 && totals.assumedFull == 0)
        #expect(wizard.importBlockers(rows) == [.unacknowledgedSpoolSize(3)])
    }

    @Test func aCSVFileBecomesOneRowPerSpool() throws {
        check(try session(Tracker.rows()))
    }

    @Test func aWorkbookBecomesOneRowPerSpool() throws {
        // Empty cells are simply absent from a workbook.
        let body = Tracker.rows().enumerated().map { index, row in
            let cells = row.enumerated().filter { !$1.isEmpty }.map { column, value in
                let letter = String(UnicodeScalar(UInt8(65 + column)))
                return "<c r=\"\(letter)\(index + 1)\" t=\"inlineStr\"><is><t>\(value)</t></is></c>"
            }.joined()
            return "<row r=\"\(index + 1)\">\(cells)</row>"
        }.joined()
        let url = try writeFile(
            makeZip([
                ("xl/workbook.xml", "<workbook xmlns:r=\"r\"><sheets><sheet name=\"Usage\" r:id=\"r0\"/></sheets></workbook>"),
                ("xl/_rels/workbook.xml.rels", "<Relationships><Relationship Id=\"r0\" Target=\"worksheets/s0.xml\"/></Relationships>"),
                ("xl/worksheets/s0.xml", "<worksheet><sheetData>\(body)</sheetData></worksheet>"),
            ]), "usage.xlsx")
        check(ImportSession(fileName: "usage.xlsx", sheets: try SpreadsheetReader.read(url: url), currency: "USD"))
    }

    @Test func pastedCellsBecomeOneRowPerSpool() throws {
        let text = Tracker.rows().map { $0.joined(separator: "\t") }.joined(separator: "\n")
        check(ImportSession(
            fileName: "Pasted cells", sheets: try SpreadsheetReader.read(pastedText: text), currency: "USD"))
    }

    /// A workbook's heading row stops at its last filled cell.
    @Test func theLastSpoolMayHaveNoHeadingOverItsAmounts() {
        let sheet = Sheet(name: "Usage", rows: [
            ["Red PLA (1kg)", "Weight (g)", "", "Green PLA", "Weight (g)", "", "Blue PLA (1kg)"],
            ["", "10", "3", "", "20", "4", "", "30", "5"],
        ])
        let wizard = ImportSession(fileName: "usage.xlsx", sheets: [sheet], currency: "USD")
        #expect(used(wizard) == ["10 g", "20 g", "30 g"] && wizard.conversionWarnings.isEmpty)
    }

    @Test func entriesUnderNoSpoolAreMentioned() {
        let sheet = Sheet(name: "Usage", rows: [
            ["Red PLA (1kg)", "Weight (g)", "", "", "Blue PLA (1kg)", "Weight (g)"],
            ["", "10", "3", "reorder soon", "", "30"],
        ])
        let wizard = ImportSession(fileName: "usage.csv", sheets: [sheet], currency: "USD")
        #expect(wizard.conversionWarnings.count == 1 && wizard.conversionWarnings[0].contains("Column D"))
    }

    @Test(arguments: [
        // One row per spool.
        "Brand,Material,Color,Original Weight (g),Remaining Weight (g),Empty Spool Weight (g)\nA,PLA,Red,1000,640,200\nB,PLA,Blue,1000,300,200",
        // The same weight heading twice beside ordinary columns.
        "Brand,Weight,Material,Weight\nAcme,1000,PLA,640\nAcme,1000,PETG,300",
        "Name,Weight (g),Color,Weight (g)\nRed PLA,1000,Red,640",
        // Two tables beside each other.
        "Brand,Material,Weight (g),,Brand,Material,Weight (g)\nA,PLA,500,,B,PETG,300",
        "Filament,Weight (g),,Filament,Weight (g)\nRed PLA,500,,Blue PLA,300",
        // Unknown headings that say nothing about filament.
        "Front,Weight (g),Back,Weight (g)\nleft,5,right,6",
        // Numbers where print names would be.
        "Red PLA,Weight (g),Blue PLA,Weight (g)\n1,500,2,300",
        // Only one spool.
        "Red PLA (1kg),Weight (g),Length (m)\nBenchy,20,7",
        // A heading without an amount column after it.
        "Red PLA,Weight (g),Blue PLA,Green PLA,Weight (g),Black PLA,Weight (g)\nBenchy,20,,x,5,y,6",
    ])
    func anOrdinaryTableIsLeftAlone(text: String) throws {
        let wizard = ImportSession(
            fileName: "list.csv", sheets: [Sheet(name: "list", rows: try SpreadsheetReader.parse(
                text, extension: "csv", name: "list"))], currency: "USD")
        #expect(!wizard.canConvert && !wizard.isConverted && wizard.conversionWarnings.isEmpty)
        #expect(wizard.sheet == wizard.sheets[0])
    }
}

@Suite struct SpoolColumnsTotalTests {
    @Test func totalsThatDisagreeAreReportedWithBothFigures() throws {
        let wizard = try pair(
            [["", "100", "", "", "40"], ["", "60"]], totals: [["Totals", "150", "", "", "40"]])
        #expect(used(wizard) == ["160 g", "40 g"])
        #expect(wizard.conversionWarnings.count == 1)
        let warning = try #require(wizard.conversionWarnings.first)
        #expect(warning.contains("Red PLA (1kg)") && warning.contains("150 g") && warning.contains("160 g"))
    }

    @Test func aRoundedOrZeroTotalIsNotADisagreement() throws {
        let wizard = try pair(
            [["", "100.4", "", "", "40"], ["", "60"]], totals: [["Totals:", "160", "", "", "0"], ["", "", "", "", "40"]])
        #expect(used(wizard) == ["160.4 g", "40 g"] && wizard.conversionWarnings.isEmpty)
    }

    @Test func aFooterNumberThatIsNoTotalIsAskedAbout() throws {
        let wizard = try pair(
            [["", "100", "", "", "40"]], totals: [["Totals", "100", "", "", ""], ["", "", "", "", "25"]])
        #expect(used(wizard) == ["100 g", "Needs your total"])
        let row = wizard.preview(existing: [])[1]
        #expect(row.spools.isEmpty && row.errors.count == 1)
        #expect(row.errors[0].contains("25 g") && row.errors[0].contains("row 17") && row.errors[0].contains("40 g"))
    }

    @Test func twoIdenticalPrintsAreBothCounted() throws {
        let wizard = try pair([["", "50", "", "", "5"], ["", "50", "", "", "9"]])
        #expect(used(wizard) == ["100 g", "14 g"] && wizard.conversionWarnings.isEmpty)
    }

    @Test func anUnlabelledFooterEqualToTheSumsIsNotAPrint() throws {
        let wizard = try pair([["", "100", "", "", "40"], ["", "60"]], totals: [["", "160", "", "", "40"]])
        #expect(used(wizard) == ["160 g", "40 g"])
        #expect(wizard.conversionWarnings.count == 1)
    }

    @Test func aNumberAfterAGapThatIsNotTheSumIsCounted() throws {
        let wizard = try pair([["", "100", "", "", "40"]], totals: [["", "70"]], gap: 2)
        #expect(used(wizard) == ["170 g", "40 g"])
    }

    @Test func otherUnitsAreConvertedExactly() throws {
        #expect(used(try pair([["", "0.1", "", "", "0.2"], ["", "0.2"]], unit: "(kg)")) == ["300 g", "200 g"])
        #expect(used(try pair([["", "1", "", "", "2"]], unit: "(oz)")) == ["28.349523125 g", "56.69904625 g"])
    }

    @Test func aThreeDecimalSumIsNotReadAsThousands() throws {
        let wizard = try pair([["", "1.2", "", "", "1"], ["", "0.035"]])
        #expect(used(wizard) == ["1.2350 g", "1 g"])
        #expect(wizard.preview(existing: []).first?.spools.first?.remaining == Grams(998.765))
    }

    @Test(arguments: ["about 40", "?", "50%", "-5", "#UNCALCULATED"])
    func anAmountThatIsNoNumberStopsThatSpoolUntilCorrected(text: String) throws {
        var wizard = try pair([["Vase", "100", "", "", "40"], ["Lid", text]])
        var rows = wizard.preview(existing: [])
        #expect(rows[0].errors.count == 1 && rows[0].spools.isEmpty && rows[1].errors.isEmpty)
        #expect(used(wizard)[0].contains(text) && column(wizard, "Notes")[0].contains("Lid \(text)"))
        let problem = try #require(rows[0].problems.first)
        wizard.correct(row: rows[0].id, column: try #require(problem.column), to: "140")
        rows = wizard.preview(existing: [])
        #expect(rows[0].spools.first?.remaining == Grams(860))
    }

    @Test func aSpoolWithNoMaterialInItsNameGetsTheDefault() throws {
        var wizard = try session(Tracker.rows(
            headings: ["Red PLA (1kg)", "Weight (g)", "Length (m)", "Mystery Green", "Weight (g)", "Length (m)",
                       "Blue PETG", "Weight (g)"],
            prints: [["", "10"]], totals: []))
        #expect(wizard.isConverted && column(wizard, "Material") == ["PLA", "", "PETG"])
        #expect(wizard.preview(existing: [])[1].errors.count == 1)
        wizard.defaultMaterial = "ASA"
        #expect(wizard.preview(existing: [])[1].spools.first?.spool.material == "ASA")
    }
}

@Suite struct SpoolColumnsSwitchingTests {
    @Test func switchingStartsOverBothWays() throws {
        var wizard = try session(Tracker.rows())
        wizard.acknowledgedSpoolSize = true
        wizard.choose(nil, for: 6)
        wizard.correct(row: 2, column: 5, to: "1 g")
        wizard.setRow(3, imported: false)

        wizard.setConverted(false)
        #expect(wizard.canConvert && !wizard.isConverted && wizard.sheet == wizard.sheets[0])
        #expect(wizard.conversionWarnings.isEmpty && !wizard.acknowledgedSpoolSize && !wizard.isLeftOut(row: 3))
        wizard.choose(.manufacturer, for: 0)

        wizard.acknowledgedSpoolSize = true
        wizard.setConverted(true)
        #expect(wizard.isConverted && !wizard.acknowledgedSpoolSize && !wizard.isLeftOut(row: 3))
        #expect(wizard.status(of: 6) == .reliable && used(wizard).first == "561 g")
        #expect(wizard.preview(existing: []).flatMap(\.spools).first?.remaining == Grams(439))

        wizard.setConverted(false)
        #expect(wizard.status(of: 0) != .chosen)
    }

    @Test func theConvertedSpoolsReachTheInventory() async throws {
        var wizard = try session(Tracker.rows())
        wizard.acknowledgedSpoolSize = true
        let rows = wizard.preview(existing: [])
        #expect(wizard.importBlockers(rows).isEmpty)
        let store = try makeStore()
        try await store.importSpools(wizard.rowsToImport(rows).flatMap(\.spools), fileName: wizard.fileName)
        #expect(try await store.snapshot().spools.count == 6)
    }
}

/// The spool's row is refused until the total used is typed; the other spool is not held up.
private func asked(_ wizard: ImportSession, saying parts: [String], sourceLocation: SourceLocation = #_sourceLocation)
    throws
{
    var wizard = wizard
    var rows = wizard.preview(existing: [])
    #expect(used(wizard).first == "Needs your total", sourceLocation: sourceLocation)
    #expect(rows[0].spools.isEmpty && rows[0].errors.count == 1, sourceLocation: sourceLocation)
    #expect(rows[1].errors.isEmpty, sourceLocation: sourceLocation)
    let problem = try #require(rows[0].problems.first, sourceLocation: sourceLocation)
    #expect(problem.reason == rows[0].errors.first, sourceLocation: sourceLocation)
    for part in parts {
        #expect(problem.reason.contains(part), "\(problem.reason)", sourceLocation: sourceLocation)
    }
    wizard.correct(row: rows[0].id, column: try #require(problem.column), to: "140")
    rows = wizard.preview(existing: [])
    #expect(rows[0].spools.first?.remaining == Grams(860), sourceLocation: sourceLocation)
}

private func clean(_ wizard: ImportSession, _ figures: [String], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(wizard.isConverted && wizard.conversionWarnings.isEmpty, sourceLocation: sourceLocation)
    #expect(used(wizard) == figures, sourceLocation: sourceLocation)
    #expect(wizard.preview(existing: []).allSatisfy { $0.errors.isEmpty }, sourceLocation: sourceLocation)
}

@Suite struct SpoolColumnsTotalsLabelTests {
    @Test(arguments: ["Total", "Totals", "totals", "Total:", "Grand Total", "TOTAL (g)", "Total used", "Sum"])
    func everyWordingIsATotalsRow(label: String) throws {
        clean(try pair([["", "100", "", "", "40"], ["", "60"]], totals: [[label, "160", "", "", "40"]], gap: 0),
              ["160 g", "40 g"])
    }

    @Test func theLabelMayStandInAnyColumn() throws {
        clean(try pair([["", "100", "", "", "40"], ["", "60"]], totals: [["", "160", "", "Totals", "40"]], gap: 0),
              ["160 g", "40 g"])
        let shifted = try session(Tracker.rows(
            headings: ["", "Red PLA (1kg)", "Weight (g)", "Length (m)", "Blue PLA (1kg)", "Weight (g)"],
            prints: [["", "", "100", "", "", "40"], ["", "", "60"]], totals: [["Totals", "0", "160", "", "", "40"]],
            gap: 0))
        clean(shifted, ["160 g", "40 g"])
    }

    @Test func aPrintCalledTotalAmongOtherPrintsIsStillAPrint() throws {
        clean(try pair([["", "100", "", "Vase", "40"], ["Lid", "60", "", "Total", "5"], ["", "1"]]),
              ["161 g", "45 g"])
    }
}

@Suite struct SpoolColumnsAmbiguityTests {
    /// Two prints, then a gap: the totals start at spreadsheet row 17.
    private func below(_ totals: [[String]]) throws -> ImportSession {
        try pair([["", "100", "", "", "40"], ["", "60"]], totals: totals)
    }

    @Test func aTotalsRowFollowedByTheOtherSpoolsTotalsIsClean() throws {
        clean(try below([["Totals", "160", "", "0", ""], ["", "", "", "", "40"]]), ["160 g", "40 g"])
    }

    @Test func aStaleSecondTotalIsAskedAbout() throws {
        try asked(try below([["Totals", "160", "", "", "40"], ["", "150"]]), saying: ["150 g", "row 18", "160 g"])
    }

    @Test func aPrintAddedUnderTheTotalsAndEqualToTheSumIsAskedAbout() throws {
        try asked(try below([["Totals", "160", "", "", "40"], ["", "160"]]), saying: ["160 g", "row 18"])
    }

    @Test func aFigureAfterABlankRowUnderTheTotalsIsAskedAbout() throws {
        try asked(try below([["Totals", "", "", "", "40"], [], ["", "160"]]), saying: ["160 g", "row 19"])
    }

    @Test func aNamedEntryUnderTheTotalsIsAskedAbout() throws {
        let wizard = try below([["Totals", "160", "", "", "40"], ["Lid", "20"]])
        #expect(column(wizard, "Notes")[0].contains("Lid 20 g"))
        try asked(wizard, saying: ["20 g", "row 18"])
    }

    @Test func aNumberBesideAMatchingSumAfterAGapIsAskedAbout() throws {
        let wizard = try pair([["", "100", "", "", "40"]], totals: [["", "25", "", "", "40"]], gap: 2)
        try asked(wizard, saying: ["25 g", "row 6"])
    }

    @Test(arguments: [
        // Two spools whose last figures are the sums above them.
        [["", "100", "", "", "40"], ["", "100", "", "", "40"]],
        // One spool, the sum of two prints.
        [["", "100", "", "", "40"], ["", "60"], ["", "160"]],
    ])
    func aLastRowThatLooksLikeTotalsIsAskedAbout(prints: [[String]]) throws {
        let wizard = try pair(prints, gap: 0)
        #expect(used(wizard)[0] == "Needs your total")
        let row = wizard.preview(existing: [])[0]
        #expect(row.spools.isEmpty && row.errors.first?.contains("row \(2 + prints.count)") == true)
    }

    @Test(arguments: [
        [["", "50", "", "", "5"], ["", "50", "", "", "9"]],
        [["", "50", "", "", "5"], ["Lid", "50", "", "", "5"]],
        [["", "50", "", "", "5"], ["", "50"]],
    ])
    func twoIdenticalPrintsStayTwoPrints(prints: [[String]]) throws {
        let wizard = try pair(prints, gap: 0)
        #expect(used(wizard)[0] == "100 g" && wizard.preview(existing: []).allSatisfy { $0.errors.isEmpty })
    }
}

@Suite struct SpoolColumnsDetectionTests {
    @Test func aPrintNamedWithANumberDoesNotHideTheLayout() throws {
        let wizard = try pair([["2", "100"]])
        clean(wizard, ["100 g", "0 g"])
        #expect(column(wizard, "Notes")[0].contains("2 100 g"))
        clean(try pair([["2", "100", "", "Vase", "40"], ["3", "60", "", "Lid", "5"], ["Hook", "1", "", "Clip", "1"]]),
              ["161 g", "46 g"])
    }

    @Test(arguments: ["Grams", "Grams Used", "Print Weight (g)", "Weight(g)", "Used (g)"])
    func otherHeadingsOverTheAmounts(heading: String) throws {
        let wizard = try session(Tracker.rows(
            headings: ["Red PLA (1kg)", heading, "Length (m)", "Blue PLA (1kg)", heading, "Length (m)"],
            prints: [["", "100", "", "", "40"]], totals: []))
        clean(wizard, ["100 g", "40 g"])
    }

    @Test func aWeightColumnWithNoNameIsLeftOutAndMentioned() throws {
        let wizard = try session(Tracker.rows(
            headings: ["Red PLA (1kg)", "Weight (g)", "Length (m)", "", "Weight (g)", "Length (m)",
                       "Blue PLA (1kg)", "Weight (g)"],
            prints: [["", "10", "3", "", "20", "1", "", "30"]], totals: []))
        #expect(wizard.isConverted && used(wizard) == ["10 g", "30 g"])
        #expect(wizard.conversionWarnings.count == 1 && wizard.conversionWarnings[0].contains("Column E"))
    }

    private func table(_ text: String) throws -> ImportSession {
        ImportSession(
            fileName: "list.csv", sheets: [Sheet(name: "list", rows: try SpreadsheetReader.parse(
                text, extension: "csv", name: "list"))], currency: "USD")
    }

    @Test(arguments: [
        "Red PLA (1kg),Weight (g),Remaining (g),Blue PLA (1kg),Weight (g),Remaining (g)\nVase,10,990,Lid,5,995",
        "Usage,\nRed PLA,Date,Weight (g),Blue PLA,Date,Weight (g)\nVase,1/2/2026,10,Lid,1/3/2026,5",
    ])
    func aLayoutThatCannotBeReadIsNotImportedWithoutATick(text: String) throws {
        var wizard = try table(text)
        #expect(!wizard.canConvert && wizard.isUnreadableSpoolLayout)
        var rows = wizard.preview(existing: [])
        #expect(wizard.importBlockers(rows).contains(.unacknowledgedOrdinaryTable))
        wizard.acknowledgedOrdinaryTable = true
        rows = wizard.preview(existing: [])
        #expect(!wizard.importBlockers(rows).contains(.unacknowledgedOrdinaryTable))
    }

    @Test(arguments: [
        "Brand,Material,Color,Original Weight (g),Remaining Weight (g)\nSunlu,PLA,Red,1000,640",
        "Sunlu,PLA,Red,640 g\neSun,PETG,Blue,300 g",
        "Filament,Weight (g),,Filament,Weight (g)\nRed PLA,500,,Blue PLA,300",
        "Brand,Weight,Material,Weight\nAcme,1000,PLA,640",
    ])
    func anOrdinaryTableNeedsNoSuchTick(text: String) throws {
        let wizard = try table(text)
        #expect(!wizard.isUnreadableSpoolLayout)
        #expect(!wizard.importBlockers(wizard.preview(existing: [])).contains(.unacknowledgedOrdinaryTable))
    }

    @Test func importingAgainSaysNothingIsUpdated() throws {
        var wizard = try session(Tracker.rows())
        let first = wizard.preview(existing: [])
        #expect(wizard.reimportNotice(first) == nil)
        let existing = first.flatMap(\.spools).map(\.spool)
        let notice = try #require(wizard.reimportNotice(wizard.preview(existing: existing)))
        #expect(notice.contains("left unchanged") && notice.contains("Record new prints"))
        wizard.setConverted(false)
        #expect(wizard.reimportNotice(wizard.preview(existing: existing)) == nil)
    }
}
