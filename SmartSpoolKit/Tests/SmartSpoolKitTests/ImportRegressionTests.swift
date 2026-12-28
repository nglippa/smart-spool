import Foundation
import Testing
@testable import SmartSpoolKit

private func session(_ text: String, _ name: String = "list.csv") throws -> ImportSession {
    let sheets = try SpreadsheetReader.read(url: try writeFile(text, name))
    return ImportSession(fileName: name, sheets: sheets, currency: "USD")
}

/// One test per confirmed importer bug.
@Suite struct ImportRegressionTests {
    @Test func aSheetWithoutHeadingsKeepsEveryRow() throws {
        let wizard = try session("PLA,Black,Dry Box,Shelf\nPETG,Red,Dry Box,Shelf\n")
        #expect(wizard.headerRow == -1)
        #expect(wizard.totals(wizard.preview(existing: [])).spools == 2)
    }

    @Test func aBrandCalledTotalFilamentIsNotATotalsLine() throws {
        let wizard = try session("Brand,Material,Color,Amount Left (g)\nTotal Filament,PLA,Black,640\nSunlu,PLA,Red,100\nTotal filament,,,740\n")
        let rows = wizard.preview(existing: [])
        #expect(wizard.totals(rows).spools == 2)
        #expect(rows.compactMap(\.skipped) == [.total])
    }

    @Test(arguments: ["Weight", "Weight (g)", "Filament Weight"])
    func aBareWeightIsNeverTakenWithoutAsking(heading: String) throws {
        let wizard = try session("Material,\(heading)\nPLA,750\nPLA,500\nPETG,1000\n")
        #expect(wizard.field(of: 1) == nil)
        #expect(wizard.columnBlockers() == [.unresolvedColumns([1])])
    }

    @Test func aProfileThatCannotBeReadIsNeverLost() throws {
        let broken = """
            [{"name":"Old","headings":["brand"],"columns":["manufacturer"]},
             {"name":"Good","headings":["brand","material"],"columns":["manufacturer","material"],"weightUnit":"grams",
              "dayFirst":false,"currency":"USD","defaultMaterial":"","defaultOriginalGrams":1000}]
            """
        let url = try writeFile(broken, "ImportProfiles.json")
        #expect(ImportProfiles.load(from: url).map(\.name) == ["Good"])
        var wizard = try session("Brand,Material\nA,PLA\n")
        wizard.choose(.manufacturer, for: 0)
        try ImportProfiles.save(wizard.profile(named: "New"), to: url)
        #expect(ImportProfiles.load(from: url).map(\.name) == ["Good", "New"])
        let folder = url.deletingLastPathComponent()
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != url.lastPathComponent }
        #expect(kept.count == 1)
        let copy = try #require(kept.first)
        #expect(try String(contentsOf: folder.appendingPathComponent(copy), encoding: .utf8) == broken)
    }

    @Test func aPercentColumnAsksForNoUnit() throws {
        let wizard = try session("Material,Full Weight (g),Remaining %\nPLA,1000,45\n")
        #expect(!wizard.unitNeedsConfirmation)
        #expect(wizard.preview(existing: []).first?.spools.first?.remaining == Grams(450))
    }

    @Test func aStrayQuoteInTabSeparatedTextStaysInItsCell() throws {
        let text = "Brand\tMaterial\tNotes\nSunlu\tPLA\t\"great one\neSun\tPETG\t\"Galaxy\" Black\nA\tABS\t\"two\nlines\"\n"
        let sheets = try SpreadsheetReader.read(url: try writeFile(text, "list.tsv"))
        let rows = try #require(sheets.first?.rows)
        #expect(rows.map { $0[2] } == ["Notes", "\"great one", "\"Galaxy\" Black", "two\nlines"])
    }
}

private func imported(_ wizard: ImportSession) -> [NewSpool] {
    wizard.rowsToImport(wizard.preview(existing: [])).flatMap(\.spools)
}

/// Defects proved by the independent review of the import assistant. Nothing may arrive with a wrong
/// weight or count without a question, and no row may vanish without a word.
@Suite struct NothingWrongOrLostTests {
    private let thousands =
        "Brand\tMaterial\tFull Spool Weight\tAmount Left\nAcme\tPLA\t1,000\t90\nAcme\tPETG\t1,000\t50\n"

    @Test func aThousandsSeparatorIsNotADecimalPoint() throws {
        var wizard = try session(thousands, "list.tsv")
        #expect(wizard.weightUnit == .grams)
        wizard.confirmUnit(.grams)
        #expect(imported(wizard).map(\.spool.originalNetWeight) == [Grams(1000), Grams(1000)])
        #expect(imported(wizard).map(\.remaining) == [Grams(90), Grams(50)])
    }

    @Test func realDecimalCommasKeepTheirMeaning() throws {
        var wizard = try session("Material;Full Spool Weight;Amount Left\nPLA;1,000;0,75\n")
        #expect(wizard.weightUnit == .kilograms)
        wizard.confirmUnit(.kilograms)
        #expect(imported(wizard).map(\.spool.originalNetWeight) == [Grams(1000)])
        #expect(imported(wizard).map(\.remaining) == [Grams(750)])
    }

    @Test func farMoreLeftThanTheSpoolHoldsIsACorrectableError() throws {
        var wizard = try session(thousands, "list.tsv")
        wizard.confirmUnit(.kilograms)
        var rows = wizard.preview(existing: [])
        #expect(rows.allSatisfy { $0.spools.isEmpty && !$0.errors.isEmpty })
        #expect(rows[0].problems.first?.field == .remainingWeight)
        wizard.correct(row: 2, column: 3, to: "90 g")
        rows = wizard.preview(existing: [])
        #expect(rows[0].errors.isEmpty && rows[0].spools.first?.remaining == Grams(90))
    }

    @Test(arguments: [("1300", true), ("1201", true), ("1200", false), ("1010", false)])
    func theLimitIsAFifthAndFiftyGrams(left: String, isError: Bool) throws {
        let wizard = try session("Material,Original Weight (g),Amount Left (g)\nPLA,1000,\(left)\n")
        #expect(wizard.preview(existing: [])[0].errors.isEmpty != isError)
    }

    @Test func aWeighedSpoolWithTooMuchOnItIsAnError() throws {
        let wizard = try session("Material,Original Weight (g),Gross Weight (g),Empty Spool (g)\nPLA,500,1400,200\n")
        #expect(wizard.preview(existing: [])[0].problems.first?.field == .grossWeight)
    }

    @Test func anAbsurdSpoolSizeIsAnError() throws {
        let wizard = try session("Material,Original Weight (g),Amount Left (g)\nPLA,30000,500\n")
        let row = wizard.preview(existing: [])[0]
        #expect(row.spools.isEmpty && row.problems.first?.field == .originalWeight)
    }

    @Test(arguments: [("Black", "Red", "Blue", "Acme", "Bolt"), ("Black", "Red", "Blue", "Acme", "Acme")])
    func rowsWithAmountsAreNeverHeadings(a: String, b: String, c: String, first: String, second: String) throws {
        let wizard = try session(
            "\(first)\tSilk PLA\t\(a)\t750 g\n\(second)\tSilk PLA\t\(b)\t500 g\nCorp\tPLA Tough\t\(c)\t250 g\n",
            "list.tsv")
        #expect(wizard.headerRow == -1)
        let rows = wizard.preview(existing: [])
        #expect(rows.map(\.id) == [1, 2, 3])
        #expect(rows.allSatisfy { $0.skipped == nil })
        // The gram column is asked about, never silently dropped.
        #expect(wizard.unresolvedColumns == [3])
    }

    @Test func aRowOfDataUsedAsHeadingsSkipsNothingAsRepeated() throws {
        var wizard = try session("Acme,Silk PLA,Black,750 g\nAcme,Silk PLA,Black,500 g\nAcme,Silk PLA,Black,\n")
        wizard.selectHeaderRow(0)
        #expect(wizard.preview(existing: []).allSatisfy { $0.skipped == nil })
    }

    @Test func headingsCopiedAgainAreStillLeftOut() throws {
        let wizard = try session("Brand,Material,Amount Left (g)\nA,PLA,100\nBrand,Material,Amount Left (g)\n")
        #expect(wizard.preview(existing: []).compactMap(\.skipped) == [.repeatedHeading])
    }

    @Test func savedGramsAreAskedAboutAgainForKilogramNumbers() throws {
        var first = try session("Brand,Material,Full Weight,Left\nA,PLA,1000,600\n")
        first.choose(.originalWeight, for: 2)
        first.confirmUnit(.grams)
        let profile = first.profile(named: "shelf")

        var second = try session("Brand,Material,Full Weight,Left\nA,PLA,1,0.6\n")
        let appliedSecond = second.apply(profile)
        #expect(appliedSecond)
        #expect(second.unitNeedsConfirmation)
        #expect(!second.profileNotes.isEmpty)

        var third = try session("Brand,Material,Full Weight,Left\nA,PLA,750,200\n")
        let appliedThird = third.apply(profile)
        #expect(appliedThird)
        #expect(!third.unitNeedsConfirmation)
    }

    @Test func aSavedUnitThatMakesNoSenseIsAskedAbout() throws {
        var first = try session("Brand,Material,Original Weight,Amount Left\nA,PLA,2.2,1\n")
        first.confirmUnit(.pounds)
        let profile = first.profile(named: "pounds")
        var same = try session("Brand,Material,Original Weight,Amount Left\nA,PLA,2.2,0.5\n")
        let appliedSame = same.apply(profile)
        #expect(appliedSame)
        #expect(!same.unitNeedsConfirmation)
        var grams = try session("Brand,Material,Original Weight,Amount Left\nA,PLA,1000,500\n")
        let appliedGrams = grams.apply(profile)
        #expect(appliedGrams)
        #expect(grams.unitNeedsConfirmation)
    }

    @Test(arguments: ["0.6", "0.25", "2,5"])
    func aBareFractionReadAsGramsIsAnError(left: String) throws {
        var wizard = try session("Material;Original Weight;Remaining\nPLA;1000;\(left)\n")
        wizard.confirmUnit(.grams)
        var row = wizard.preview(existing: [])[0]
        #expect(row.spools.isEmpty && row.problems.first?.field == .remainingWeight)
        #expect(row.problems.first?.suggestion.contains(" g") == true)
        wizard.correct(row: 2, column: 2, to: "0.6 g")
        row = wizard.preview(existing: [])[0]
        #expect(row.spools.first?.remaining == Grams(0.6))
    }

    @Test func aBareFullSizeUnderFiftyGramsIsAnError() throws {
        var wizard = try session("Material,Original Weight,Remaining\nPLA,40,40\n")
        wizard.confirmUnit(.grams)
        #expect(wizard.preview(existing: [])[0].problems.first?.field == .originalWeight)
        wizard.correct(row: 2, column: 1, to: "40 g")
        #expect(wizard.preview(existing: [])[0].errors.isEmpty)
    }

    @Test(arguments: [
        "# of Spools", "# Rolls", "No. of rolls", "Rolls Owned", "Spools on hand", "Number of Reels", "Spools",
    ])
    func countHeadingsAreQuantity(heading: String) throws {
        let wizard = try session("Brand,Material,Original Weight (g),\(heading)\nA,PLA,1000,3\nA,PETG,1000,4\n")
        #expect(wizard.field(of: 3) == .quantity)
        #expect(imported(wizard).count == 7)
    }

    @Test(arguments: [("Remainder", "400"), ("Balance", "400"), ("Number", "3")])
    func aLooselyNamedColumnMustBeAnswered(heading: String, value: String) throws {
        let wizard = try session("Brand,Material,Original Weight (g),\(heading)\nA,PLA,1000,\(value)\nA,PETG,1000,\(value)\n")
        #expect(wizard.unresolvedColumns == [3])
    }

    @Test(arguments: ["Sealed rolls", "Spool tally", "Count now"])
    func anUnknownCountColumnMustBeAnswered(heading: String) throws {
        let wizard = try session("Brand,Material,Original Weight (g),\(heading)\nA,PLA,1000,3\nA,PETG,1000,4\n")
        #expect(wizard.unresolvedColumns == [3])
    }

    @Test(arguments: [
        "Brand,Material,Weight (g),Used\nA,PLA,500,yes\nA,PETG,250,yes\nA,ABS,750,no\n",
        "Brand,Material,Weight (g),Left\nA,PLA,500,\nA,PETG,250,\n",
        "Brand,Material,Weight,Amount Left (g)\nA,PLA,1000,200\n",
        "Brand,Material,Grams,Amount Left (g)\nA,PLA,1000,200\n",
    ])
    func aBareWeightAlwaysNeedsAnAnswer(csv: String) throws {
        let wizard = try session(csv)
        #expect(wizard.status(of: 2) == .unresolved)
        #expect(wizard.columns[2].candidates.first == .originalWeight)
    }

    @Test func theLatestTypedValueWins() throws {
        var wizard = try session("Brand,Material,Weight with spool (g),Remaining (g)\nA,PLA,800,\n")
        wizard.correct(row: 2, field: .remainingWeight, to: "6OO")
        #expect(wizard.preview(existing: [])[0].problems.first?.field == .remainingWeight)
        wizard.correct(row: 2, column: 3, to: "600")
        #expect(wizard.preview(existing: [])[0].spools.first?.remaining == Grams(600))
        wizard.correct(row: 2, field: .remainingWeight, to: "500")
        #expect(wizard.preview(existing: [])[0].spools.first?.remaining == Grams(500))
    }

    @Test func savedDataRowsAreNotUsedOnASheetOfAnotherLength() throws {
        var first = try session("Brand,Material,Amount Left (g)\nA,PLA,1\nB,PLA,2\nC,PLA,3\n")
        first.setDataRows(first: 3, last: 4)
        let profile = first.profile(named: "range")

        var longer = try session("Brand,Material,Amount Left (g)\nA,PLA,1\nB,PLA,2\nC,PLA,3\nD,PLA,4\n")
        let appliedLonger = longer.apply(profile)
        #expect(appliedLonger)
        #expect(longer.firstDataRow == nil && longer.lastDataRow == nil)
        #expect(longer.profileNotes.contains { $0.contains("data row") })

        var same = try session("Brand,Material,Amount Left (g)\nD,PLA,1\nE,PLA,2\nF,PLA,3\n")
        let appliedSame = same.apply(profile)
        #expect(appliedSame)
        #expect(same.firstDataRow == 3 && same.lastDataRow == 4)
    }

    @Test func aDifferentSuggestionAsksForTheUnitAgain() throws {
        var wizard = try session("Material,Original Weight,Amount Left\nPLA,1,1\nPETG,1000,500\n")
        wizard.setDataRows(first: nil, last: 2)
        wizard.confirmUnit(.kilograms)
        #expect(!wizard.unitNeedsConfirmation)
        wizard.setDataRows(first: nil, last: nil)
        #expect(wizard.unitNeedsConfirmation)
    }
}

@Suite struct EditedAmountBasisTests {
    @Test(arguments: [
        (true, true, Basis.estimated, Basis.measured), (true, false, .declared, .measured),
        (false, true, .measured, .declared), (false, true, .estimated, .estimated),
        (false, true, .declared, .declared), (false, false, .estimated, .declared),
        (false, false, .measured, .declared),
    ])
    func theScaleTickIsHonoured(ticked: Bool, untouched: Bool, recorded: Basis, expected: Basis) {
        #expect(Basis.forEditedAmount(measuredTicked: ticked, untouched: untouched, recorded: recorded) == expected)
    }
}
