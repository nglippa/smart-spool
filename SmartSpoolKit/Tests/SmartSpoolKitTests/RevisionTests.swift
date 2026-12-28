import Foundation
import Testing
@testable import SmartSpoolKit

/// Correcting, deleting and restoring finished prints.
@Suite struct RevisionTests {
    /// Fixed days, so "before" and "after" a count never depend on the clock.
    static func day(_ number: Int) -> Date { Date(timeIntervalSince1970: 1_750_000_000 + Double(number) * 86_400) }

    let store: InventoryStore

    init() throws { store = try InventoryStore(url: nil) }

    private func spool(_ grams: Int = 1000, empty: Int? = 200) async throws -> UUID {
        var spool = Spool()
        spool.material = "PLA"
        spool.originalNetWeight = Grams(Double(grams))
        spool.emptySpoolWeight = empty.map { Grams(Double($0)) }
        spool.createdAt = Self.day(0)
        return try await store.addSpool(NewSpool(spool)).id
    }

    /// A completed print, one tool per pair.
    @discardableResult
    private func printed(_ uses: [(UUID, Int)], on date: Date = RevisionTests.day(1), name: String = "Part")
        async throws -> UUID
    {
        let tools = uses.enumerated().map { ToolUsage(tool: $0.offset, grams: Grams(Double($0.element.1))) }
        let job = PrintJob(name: name, metadata: SliceMetadata(estimatedSeconds: 3600, tools: tools))
        let id = try #require(try await store.addJob(job).execution).id
        let consumption = uses.enumerated().map {
            // "Not included" is the answer for anything printed after a weighing.
            Consumption(
                tool: $0.offset, spoolID: $0.element.0, grams: Grams(Double($0.element.1)), basis: .estimated,
                coveredByWeighing: false)
        }
        try await store.finish(id, as: .completed, consumption: consumption, date: date)
        return id
    }

    private func left(_ spool: UUID) async throws -> Double { try await store.balance(spool).value }

    private func revision(_ id: UUID) async throws -> PrintRevision {
        try #require(try await store.snapshot().revision(of: id))
    }

    /// The same print with tool 0 changed.
    private func revision(_ id: UUID, grams: Int? = nil, spool: UUID? = nil, answer: Bool? = nil) async throws
        -> PrintRevision
    {
        var change = try await revision(id)
        if let grams { change.uses[0].grams = Grams(Double(grams)) }
        if let spool { change.uses[0].spoolID = spool }
        change.uses[0].coveredByWeighing = answer
        return change
    }

    @discardableResult
    private func apply(_ change: PrintChange, to id: UUID) async throws -> CorrectionPreview {
        let preview = try await store.previewCorrection(change, of: id)
        try await store.applyCorrection(change, of: id, expecting: preview)
        return preview
    }

    private func entryCount() async throws -> Int { try await store.snapshot().ledger.count }

    // MARK: - Amounts

    @Test func correctingTheAmountReturnsTheDifference() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        let preview = try await apply(.edit(try await revision(id, grams: 100)), to: id)
        #expect(try await left(a) == 900)
        #expect(preview.effects.map(\.before.value) == [850])
        #expect(preview.effects.map(\.after.value) == [900])
        #expect(preview.cautions.isEmpty)
        #expect(try await store.snapshot().used(byExecution: id).value == 100)
    }

    @Test func repeatedEditsNeverDrift() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        for grams in [100, 120, 0, 300, 100] {
            try await apply(.edit(try await revision(id, grams: grams)), to: id)
            #expect(try await left(a) == Double(1000 - grams))
        }
    }

    @Test func theSameEditTwiceChangesNothingTheSecondTime() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        let change = PrintChange.edit(try await revision(id, grams: 100))
        let preview = try await apply(change, to: id)
        let entries = try await entryCount()
        try await store.applyCorrection(change, of: id, expecting: preview)
        #expect(try await entryCount() == entries)
        #expect(try await left(a) == 900)
    }

    @Test func previewingChangesNothing() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        let before = try await store.snapshot()
        _ = try await store.previewCorrection(.edit(try await revision(id, grams: 10)), of: id)
        _ = try await store.previewCorrection(.delete, of: id)
        #expect(try await store.snapshot() == before)
    }

    @Test func aPreviewThatNoLongerHoldsIsRefused() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        let change = PrintChange.edit(try await revision(id, grams: 100))
        let preview = try await store.previewCorrection(change, of: id)
        try await store.adjust(spoolID: a, kind: .waste, delta: -Grams(5))
        await #expect(throws: InventoryError.self) {
            try await store.applyCorrection(change, of: id, expecting: preview)
        }
        #expect(try await left(a) == 845)
    }

    @Test func moreThanTheSpoolHoldsIsRefusedWhole() async throws {
        let a = try await spool()
        let b = try await spool()
        let id = try await printed([(a, 100), (b, 100)])
        var change = try await revision(id)
        change.uses[0].grams = Grams(50)
        change.uses[1].grams = Grams(2000)
        let entries = try await entryCount()
        await #expect(throws: InventoryError.self) { _ = try await apply(.edit(change), to: id) }
        #expect(try await entryCount() == entries)
        #expect(try await left(a) == 900)
    }

    // MARK: - Metadata

    @Test func renamingAndAnnotatingAddNoLedgerEntries() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        var change = try await revision(id)
        change.name = "Lid"
        change.note = "Second attempt"
        change.seconds = 7200
        let entries = try await entryCount()
        try await apply(.edit(change), to: id)
        let snapshot = try await store.snapshot()
        #expect(snapshot.ledger.count == entries)
        let execution = try #require(snapshot.executions.first { $0.id == id })
        #expect(snapshot.name(of: execution) == "Lid")
        #expect(snapshot.seconds(of: execution) == 7200)
        #expect(execution.note == "Second attempt")
        #expect(snapshot.completedPrintSeconds == 7200)
        #expect(CSVExporter.ledger(snapshot).contains("Lid"))
    }

    @Test func aNewFinishDateMovesTheConsumptionWithIt() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)], on: Self.day(1))
        var change = try await revision(id)
        change.finishedAt = Self.day(5)
        try await apply(.edit(change), to: id)
        let used = try await store.snapshot().consumption()
        #expect(used.map(\.date) == [Self.day(5)])
        #expect(try await left(a) == 850)
    }

    // MARK: - Counts after the print

    @Test(arguments: [true, false])
    func aCountAfterThePrintKeepsItsAmountThroughEverything(byScale: Bool) async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        if byScale {
            try await store.weigh(spoolID: a, gross: Grams(1000), date: Self.day(2))
        } else {
            try await store.setRemaining(spoolID: a, to: Grams(800))
        }
        let edited = try await apply(.edit(try await revision(id, grams: 100)), to: id)
        #expect(!edited.cautions.isEmpty)
        #expect(try await left(a) == 800)
        try await apply(.edit(try await revision(id, grams: 400)), to: id)
        #expect(try await left(a) == 800)
        #expect(try await store.snapshot().used(byExecution: id).value == 400)
        try await apply(.delete, to: id)
        #expect(try await left(a) == 800)
        try await apply(.restore, to: id)
        #expect(try await left(a) == 800)
        #expect(try await store.snapshot().used(byExecution: id).value == 400)
    }

    @Test func aPrintTheWeighingAlreadyIncludedStaysIncluded() async throws {
        let a = try await spool()
        try await store.weigh(spoolID: a, gross: Grams(900), date: Self.day(3))
        let job = PrintJob(name: "Old", metadata: SliceMetadata(tools: [ToolUsage(tool: 0, grams: Grams(150))]))
        let id = try #require(try await store.addJob(job).execution).id
        try await store.finish(
            id, as: .completed,
            consumption: [Consumption(tool: 0, spoolID: a, grams: Grams(150), basis: .estimated, coveredByWeighing: true)],
            date: Self.day(2))
        #expect(try await left(a) == 700)
        try await apply(.edit(try await revision(id, grams: 40)), to: id)
        #expect(try await left(a) == 700)
        try await apply(.delete, to: id)
        #expect(try await left(a) == 700)
    }

    @Test func movingTheFinishDateBeforeAWeighingAsksAgain() async throws {
        let a = try await spool()
        try await store.weigh(spoolID: a, gross: Grams(1200), date: Self.day(3))
        let job = PrintJob(name: "Late", metadata: SliceMetadata(tools: [ToolUsage(tool: 0, grams: Grams(150))]))
        let id = try #require(try await store.addJob(job).execution).id
        try await store.finish(
            id, as: .completed,
            consumption: [Consumption(tool: 0, spoolID: a, grams: Grams(150), basis: .estimated, coveredByWeighing: false)],
            date: Self.day(4))
        #expect(try await left(a) == 850)
        var change = try await revision(id)
        change.finishedAt = Self.day(2)
        let asked = try await store.previewCorrection(.edit(change), of: id)
        #expect(asked.questions == [a])
        await #expect(throws: InventoryError.self) {
            try await store.applyCorrection(.edit(change), of: id, expecting: asked)
        }
        change.uses[0].coveredByWeighing = true
        try await apply(.edit(change), to: id)
        #expect(try await left(a) == 1000)
    }

    @Test func aHandAdjustmentSinceThePrintIsPointedOut() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        try await store.adjust(spoolID: a, kind: .manualAdjustment, delta: Grams(50))
        let preview = try await store.previewCorrection(.edit(try await revision(id, grams: 100)), of: id)
        #expect(preview.cautions.count == 1)
        #expect(preview.effects.map(\.after.value) == [950])
    }

    // MARK: - Spools

    @Test func movingAPrintToAnotherSpool() async throws {
        let a = try await spool()
        let b = try await spool()
        let id = try await printed([(a, 150)])
        try await apply(.edit(try await revision(id, spool: b)), to: id)
        #expect(try await left(a) == 1000)
        #expect(try await left(b) == 850)
    }

    @Test func aSpoolWeighedAfterThePrintFinishedAlreadyAllowsForIt() async throws {
        let a = try await spool()
        let b = try await spool()
        let id = try await printed([(a, 150)], on: Self.day(1))
        try await store.weigh(spoolID: b, gross: Grams(700), date: Self.day(2))
        let preview = try await apply(.edit(try await revision(id, spool: b)), to: id)
        #expect(preview.questions.isEmpty)
        #expect(try await left(a) == 1000)
        #expect(try await left(b) == 500)
        try await apply(.edit(try await revision(id, grams: 10)), to: id)
        #expect(try await left(b) == 500)
    }

    @Test(arguments: [(true, 500.0), (false, 350.0)])
    func aSpoolWeighedBeforeTheFinishDateNeedsAnAnswer(included: Bool, expected: Double) async throws {
        let a = try await spool()
        let b = try await spool()
        try await store.weigh(spoolID: b, gross: Grams(700), date: Self.day(1))
        let id = try await printed([(a, 150)], on: Self.day(2))
        let unanswered = try await store.previewCorrection(.edit(try await revision(id, spool: b)), of: id)
        #expect(unanswered.questions == [b])
        try await apply(.edit(try await revision(id, spool: b, answer: included)), to: id)
        #expect(try await left(a) == 1000)
        #expect(try await left(b) == expected)
    }

    @Test func onlyTheChangedToolIsRewritten() async throws {
        let a = try await spool()
        let b = try await spool()
        let id = try await printed([(a, 100), (b, 200)])
        let untouched = try await store.snapshot().ledger.filter { $0.spoolID == b }
        try await apply(.edit(try await revision(id, grams: 60)), to: id)
        #expect(try await left(a) == 940)
        #expect(try await store.snapshot().ledger.filter { $0.spoolID == b } == untouched)
    }

    @Test func aRemovedSpoolStaysAtZero() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        try await store.voidSpool(a)
        try await apply(.edit(try await revision(id, grams: 100)), to: id)
        #expect(try await left(a) == 0)
        try await apply(.delete, to: id)
        #expect(try await left(a) == 0)
    }

    // MARK: - Delete and restore

    @Test func deletingReturnsTheFilamentAndRestoringTakesItAgain() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        try await apply(.delete, to: id)
        var snapshot = try await store.snapshot()
        #expect(try await left(a) == 1000)
        #expect(snapshot.executions.isEmpty)
        #expect(snapshot.deletedExecutions.map(\.id) == [id])
        #expect(snapshot.consumption().isEmpty)

        let entries = snapshot.ledger.count
        try await apply(.delete, to: id)
        #expect(try await entryCount() == entries)

        try await apply(.restore, to: id)
        try await apply(.restore, to: id)
        snapshot = try await store.snapshot()
        #expect(try await left(a) == 850)
        #expect(snapshot.executions.map(\.id) == [id])
        #expect(snapshot.used(byExecution: id).value == 150)
    }

    @Test func aDeletedPrintRestoredAfterAWeighingIsNotTakenTwice() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        try await apply(.delete, to: id)
        try await store.weigh(spoolID: a, gross: Grams(1050), date: Self.day(3))
        try await apply(.restore, to: id)
        #expect(try await left(a) == 850)
        #expect(try await store.snapshot().used(byExecution: id).value == 150)
    }

    @Test func restoringNeedsTheFilamentToStillBeThere() async throws {
        let a = try await spool()
        let id = try await printed([(a, 600)])
        try await apply(.delete, to: id)
        try await printed([(a, 900)], name: "Bigger")
        await #expect(throws: InventoryError.self) { _ = try await apply(.restore, to: id) }
        #expect(try await left(a) == 100)
    }

    @Test func aDeletedPrintCannotBeReopenedOrLoseItsJob() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        let jobID = try #require(try await store.snapshot().executions.first).jobID
        try await apply(.delete, to: id)
        await #expect(throws: InventoryError.self) { try await store.reopen(id) }
        await #expect(throws: InventoryError.self) { try await store.deleteJob(jobID) }
        #expect(try await store.snapshot().deletedExecutions.count == 1)
    }

    @Test func reopeningAfterAnEditReturnsWhatTheEditLeft() async throws {
        let a = try await spool()
        let id = try await printed([(a, 150)])
        try await apply(.edit(try await revision(id, grams: 100)), to: id)
        try await store.reopen(id)
        #expect(try await left(a) == 1000)
    }

    /// Prints finished after a spool's latest weighing come off it; those before are part of the reading.
    @Test(arguments: 0..<25)
    func randomCorrectionsAgreeWithASimpleModel(seed: Int) async throws {
        var random = SplitMix64(state: UInt64(seed) &+ 7)
        let spools = [try await spool(100_000), try await spool(100_000)]
        var reading = [spools[0]: (day: 0, grams: 100_000), spools[1]: (day: 0, grams: 100_000)]
        var prints: [(id: UUID, spool: UUID, grams: Int, day: Int, deleted: Bool)] = []
        var day = 0
        for _ in 0..<40 {
            day += 1
            let target = spools.randomElement(using: &random)!
            let grams = Int.random(in: 1...200, using: &random)
            let choice = Int.random(in: 0..<6, using: &random)
            if prints.isEmpty || choice == 0 {
                let id = try await printed([(target, grams)], on: Self.day(day))
                prints.append((id, target, grams, day, false))
                continue
            }
            let index = prints.indices.randomElement(using: &random)!
            let item = prints[index]
            switch choice {
            case 1:
                try await store.weigh(spoolID: target, gross: Grams(Double(50_000 + grams)), date: Self.day(day))
                reading[target] = (day, 50_000 + grams - 200)
            case 2 where !item.deleted:
                try await apply(.edit(try await revision(item.id, grams: grams)), to: item.id)
                prints[index].grams = grams
            case 3 where !item.deleted:
                // Only used when asked: whether the last weighing came after this print.
                let included = item.day <= reading[target]!.day
                try await apply(.edit(try await revision(item.id, spool: target, answer: included)), to: item.id)
                prints[index].spool = target
            case 4:
                try await apply(.delete, to: item.id)
                prints[index].deleted = true
            default:
                try await apply(.restore, to: item.id)
                prints[index].deleted = false
            }
            for spool in spools {
                let base = reading[spool]!
                let used = prints.filter { !$0.deleted && $0.spool == spool && $0.day > base.day }.map(\.grams).reduce(0, +)
                #expect(try await left(spool) == Double(base.grams - used), "seed \(seed), day \(day)")
            }
        }
    }
}
