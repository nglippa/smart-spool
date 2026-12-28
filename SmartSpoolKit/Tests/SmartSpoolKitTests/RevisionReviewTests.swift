import Foundation
import Testing
@testable import SmartSpoolKit

/// Defects an independent review found in corrections and upgrades.
@Suite struct RevisionReviewTests {
    let store: InventoryStore

    init() throws { store = try InventoryStore(url: nil) }

    private func day(_ number: Int) -> Date { RevisionTests.day(number) }

    private func spool() async throws -> UUID {
        var spool = Spool()
        spool.material = "PLA"
        spool.emptySpoolWeight = Grams(200)
        spool.createdAt = day(0)
        return try await store.addSpool(NewSpool(spool)).id
    }

    private func job(_ grams: [Int], seconds: Int? = 3600) async throws -> UUID {
        let tools = grams.enumerated().map { ToolUsage(tool: $0.offset, grams: Grams(Double($0.element))) }
        let job = PrintJob(name: "Part", metadata: SliceMetadata(estimatedSeconds: seconds, tools: tools))
        return try #require(try await store.addJob(job).execution).id
    }

    private func printed(_ uses: [(UUID, Int)], on day: Int, covered: Bool = false) async throws -> UUID {
        let id = try await job(uses.map(\.1))
        try await store.finish(
            id, as: .completed,
            consumption: uses.enumerated().map {
                Consumption(
                    tool: $0.offset, spoolID: $0.element.0, grams: Grams(Double($0.element.1)), basis: .estimated,
                    coveredByWeighing: covered)
            }, date: self.day(day))
        return id
    }

    private func left(_ spool: UUID) async throws -> Double { try await store.balance(spool).value }

    private func revision(_ id: UUID) async throws -> PrintRevision {
        try #require(try await store.snapshot().revision(of: id))
    }

    @discardableResult
    private func apply(_ change: PrintChange, to id: UUID) async throws -> CorrectionPreview {
        let preview = try await store.previewCorrection(change, of: id)
        try await store.applyCorrection(change, of: id, expecting: preview)
        return preview
    }

    @Test func restoringDoesNotTrustAWeighingThatWasUndone() async throws {
        let a = try await spool()
        try await store.weigh(spoolID: a, gross: Grams(1100), date: day(2))
        let id = try await printed([(a, 100)], on: 3, covered: true)
        try await apply(.delete, to: id)
        let weighing = try #require(try await store.snapshot().ledger.first { $0.kind == .weighing })
        try await store.reverse(entryID: weighing.id)
        #expect(try await left(a) == 1000)
        let preview = try await apply(.restore, to: id)
        #expect(!preview.cautions.isEmpty)
        #expect(try await left(a) == 900)
    }

    @Test func becomingCompletedNeedsEveryTool() async throws {
        let a = try await spool()
        let id = try await job([100, 50])
        try await store.finish(
            id, as: .failed, consumption: [Consumption(tool: 0, spoolID: a, grams: Grams(20), basis: .declared)])
        var change = try await revision(id)
        change.outcome = .completed
        await #expect(throws: InventoryError.self) { _ = try await apply(.edit(change), to: id) }
        change.uses.append(Consumption(tool: 1, spoolID: a, grams: Grams(50), basis: .declared))
        try await apply(.edit(change), to: id)
        #expect(try await left(a) == 930)
    }

    @Test func aPreviewIsNoGoodOnceThePrintHasChanged() async throws {
        let a = try await spool()
        let id = try await printed([(a, 100)], on: 1)
        var note = try await revision(id)
        note.note = "mine"
        let preview = try await store.previewCorrection(.edit(note), of: id)
        var rename = try await revision(id)
        rename.name = "Theirs"
        try await apply(.edit(rename), to: id)
        await #expect(throws: InventoryError.self) {
            try await store.applyCorrection(.edit(note), of: id, expecting: preview)
        }
        let deletion = try await store.previewCorrection(.delete, of: id)
        try await apply(.delete, to: id)
        try await apply(.restore, to: id)
        await #expect(throws: InventoryError.self) {
            try await store.applyCorrection(.delete, of: id, expecting: deletion)
        }
    }

    @Test func toolsSharingASpoolGetOneAnswer() async throws {
        let a = try await spool()
        let b = try await spool()
        try await store.weigh(spoolID: b, gross: Grams(700), date: day(1))
        let id = try await printed([(a, 100), (a, 50)], on: 2)
        var change = try await revision(id)
        change.uses = change.uses.map {
            Consumption(tool: $0.tool, spoolID: b, grams: $0.grams, basis: $0.basis)
        }
        #expect(try await store.previewCorrection(.edit(change), of: id).questions == [b])
        change.uses[0].coveredByWeighing = true
        change.uses[1].coveredByWeighing = false
        await #expect(throws: InventoryError.self) {
            _ = try await store.previewCorrection(.edit(change), of: id)
        }
        // One answer is enough for both.
        change.uses[1].coveredByWeighing = nil
        try await apply(.edit(change), to: id)
        #expect(try await left(b) == 500)
        #expect(try await left(a) == 1000)
    }

    @Test func aToolMovedOntoASpoolThePrintAlreadyUsesFollowsIt() async throws {
        let a = try await spool()
        let b = try await spool()
        try await store.weigh(spoolID: b, gross: Grams(700), date: day(1))
        let id = try await printed([(a, 100), (b, 50)], on: 2)
        var change = try await revision(id)
        change.uses[0].spoolID = b
        let preview = try await apply(.edit(change), to: id)
        #expect(preview.questions.isEmpty)
        #expect(try await left(b) == 350)
    }

    @Test func aHandAdjustmentIsPointedOutWhenOnlyTheDateMovesTheBalance() async throws {
        let a = try await spool()
        let id = try await printed([(a, 100)], on: 1)
        try await store.weigh(spoolID: a, gross: Grams(1100), date: day(3))
        try await store.adjust(spoolID: a, kind: .manualAdjustment, delta: -Grams(100), date: day(4))
        var change = try await revision(id)
        change.finishedAt = day(5)
        change.uses[0].coveredByWeighing = false
        let preview = try await store.previewCorrection(.edit(change), of: id)
        #expect(preview.effects.map(\.after.value) == [700])
        #expect(preview.cautions.count == 1)
    }

    @Test func repeatingAnEditThatClearsTheTimeOrZeroesAToolChangesNothing() async throws {
        let a = try await spool()
        let id = try await printed([(a, 100)], on: 1)
        var change = try await revision(id)
        change.seconds = nil
        change.uses[0].grams = .zero
        change.uses[0].basis = .estimated
        let preview = try await apply(.edit(change), to: id)
        let after = try await store.snapshot()
        try await store.applyCorrection(.edit(change), of: id, expecting: preview)
        #expect(try await store.snapshot() == after)
        #expect(after.seconds(of: try #require(after.executions.first)) == nil)
    }

    private func oldDatabase() throws -> URL {
        let database = try makeTempDirectory().appendingPathComponent("SmartSpool.sqlite")
        try FileManager.default.copyItem(at: fixture("upgrade-1.1.0/inventory.smartspool"), to: database)
        return database
    }

    private func copies(beside database: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: database.deletingLastPathComponent().path)
            .count { $0.contains("before-upgrade") }
    }

    @Test func waitingForAnotherWriterMakesOneCopy() async throws {
        let database = try oldDatabase()
        let other = try SQLiteDatabase(path: database.path)
        try other.execute("PRAGMA journal_mode = WAL; BEGIN IMMEDIATE")
        let release = Task.detached {
            // Longer than one busy wait, so opening has to try again.
            try await Task.sleep(for: .seconds(6))
            return true
        }
        let opening = Task.detached { try InventoryStore(url: database) }
        _ = try await release.value
        try other.execute("COMMIT")
        _ = try await opening.value
        #expect(try copies(beside: database) == 1)
    }

    /// No room for the safety copy is not damage, and must not lead to restoring over good data.
    @Test func aCopyThatCannotBeWrittenIsNotCalledDamage() throws {
        let database = try oldDatabase()
        let directory = database.deletingLastPathComponent()
        // The database and its log already exist; only new files are refused.
        let raw = try SQLiteDatabase(path: database.path)
        try raw.execute("PRAGMA journal_mode = WAL; SELECT 1 FROM spools")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        #expect {
            _ = try InventoryStore(url: database)
        } throws: { error in
            if case InventoryError.upgradeFailed = error { true } else { false }
        }
        #expect(try raw.scalar("PRAGMA user_version").int == 3)
        withExtendedLifetime(raw) {}
    }
}
