import Foundation
import Testing
@testable import SmartSpoolKit

@Suite struct ReviewRegressionTests {
    private func printed(_ store: InventoryStore) async throws -> (Spool, PrintExecution) {
        let spool = try await store.addSpool(NewSpool(pla()))
        let execution = try #require(try await store.addJob(job([100])).execution)
        try await store.finish(
            execution.id, as: .completed,
            consumption: [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated)])
        return (spool, execution)
    }

    @Test func rerecordingAfterAWeighingDoesNotDeductTwice() async throws {
        let store = try makeStore()
        let (spool, execution) = try await printed(store)
        try await store.weigh(spoolID: spool.id, gross: Grams(1100))  // 900 g really there
        try await store.reopen(execution.id)
        var snapshot = try await store.snapshot()
        #expect(snapshot.spoolsNeedingCountAnswer(executionID: execution.id) == [spool.id])

        try await store.finish(
            execution.id, as: .completed,
            consumption: [
                Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated, coveredByWeighing: true)
            ])
        snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spool.id) == Grams(900))
        #expect(snapshot.used(byExecution: execution.id) == Grams(100))

        // And it can be undone again without moving the measured weight.
        try await store.reopen(execution.id)
        #expect(try await store.balance(spool.id) == Grams(900))
        #expect(try await store.snapshot().used(byExecution: execution.id) == .zero)
    }

    /// The spool is weighed again, lower than the print used, before that print is reopened.
    @Test func reopeningACoveredPrintWorksOnANearlyEmptySpool() async throws {
        let store = try makeStore()
        let (spool, execution) = try await printed(store)
        try await store.weigh(spoolID: spool.id, gross: Grams(1100))
        try await store.reopen(execution.id)
        try await store.finish(
            execution.id, as: .completed,
            consumption: [
                Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated, coveredByWeighing: true)
            ])
        try await store.weigh(spoolID: spool.id, gross: Grams(250))  // 50 g left
        try await store.reopen(execution.id)
        #expect(try await store.balance(spool.id) == Grams(50))
    }

    @Test func removingASpoolKeepsItsPrintHistory() async throws {
        let store = try makeStore()
        let (spool, execution) = try await printed(store)
        try await store.voidSpool(spool.id)
        let snapshot = try await store.snapshot()
        #expect(snapshot.used(byExecution: execution.id) == Grams(100))
        #expect(snapshot.cost(ofExecution: execution.id)?.amounts["USD"] == Decimal(string: "2.5"))
    }

    @Test func recordingTheSameHandEnteredPrintTwiceDeductsOnce() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let manual = job([100])
        for _ in 0..<2 {
            try await store.recordPrint(manual, spoolID: spool.id, grams: Grams(100), completed: true)
        }
        #expect(try await store.balance(spool.id) == Grams(900))
        #expect(try await store.snapshot().jobs.count == 1)
    }

    @Test func failedHandEnteredPrintLeavesNothingBehind() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla(), remaining: Grams(10)))
        await #expect(throws: InventoryError.self) {
            try await store.recordPrint(job([100]), spoolID: spool.id, grams: Grams(100), completed: true)
        }
        #expect(try await store.snapshot().jobs.isEmpty)
    }

    @Test func printerLinkIsKeptWhenAlreadyPrinting() async throws {
        let store = try makeStore()
        let execution = try #require(try await store.addJob(job([1])).execution)
        try await store.setState(.printing, of: execution.id)
        try await store.setState(.printing, of: execution.id, printerID: UUID(), printerJobID: 7)
        #expect(try await store.snapshot().executions.first?.printerJobID == 7)
    }

    @Test func removedSpoolsDoNotBlockOtherAssignments() async throws {
        let store = try makeStore()
        let old = try await store.addSpool(NewSpool(pla("Old")))
        let new = try await store.addSpool(NewSpool(pla("New")))
        let execution = try #require(try await store.addJob(job([1, 1])).execution)
        try await store.assign([ToolAssignment(tool: 0, spoolID: old.id)], to: execution.id)
        try await store.voidSpool(old.id)
        try await store.assign(
            [ToolAssignment(tool: 0, spoolID: old.id), ToolAssignment(tool: 1, spoolID: new.id)], to: execution.id)
    }

    @Test func dotGroupedGramsAreThousandsNotFractions() {
        let sheet = Sheet(name: "s", rows: [["Brand", "Weight (g)", "Remaining (g)"], ["X", "2.500", "1.250"]])
        let mapping = SpreadsheetImporter.guess(sheet, currency: "EUR")
        var withMaterial = mapping
        withMaterial.defaultMaterial = "PLA"
        // A column headed only "Weight" is the user's to answer.
        withMaterial.columns[.originalWeight] = 1
        let row = SpreadsheetImporter.preview(sheet, mapping: withMaterial, existing: []).first
        #expect(row?.spools.first?.spool.originalNetWeight == Grams(2500))
        #expect(row?.spools.first?.remaining == Grams(1250))
        #expect(row?.warnings.contains { $0.contains("was read as") } == true)
    }

    @Test func exportThenImportKeepsArchivedAndLastDried() async throws {
        let store = try makeStore()
        var spool = pla()
        spool.isArchived = true
        spool.lastDriedDate = ISO8601DateFormatter().date(from: "2026-05-04T12:00:00Z")
        try await store.addSpool(NewSpool(spool))
        let csv = CSVExporter.inventory(try await store.snapshot())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).csv")
        try Data(csv.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sheet = try #require(try SpreadsheetReader.read(url: url).first)
        let imported = SpreadsheetImporter.preview(
            sheet, mapping: SpreadsheetImporter.guess(sheet, currency: "USD"), existing: []
        ).first?.spools.first?.spool
        #expect(imported?.isArchived == true)
        #expect(imported?.lastDriedDate != nil)
    }
}
