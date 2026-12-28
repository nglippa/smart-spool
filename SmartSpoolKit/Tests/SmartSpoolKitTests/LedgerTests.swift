import Foundation
import Testing
@testable import SmartSpoolKit

func makeStore() throws -> InventoryStore { try InventoryStore(url: nil) }

func pla(
    _ name: String = "Galaxy Black", net: Double = 1000, empty: Double? = 200, price: Decimal? = 25
) -> Spool {
    Spool(
        manufacturer: "Prusament", productName: "PLA", material: "PLA", colorName: name,
        originalNetWeight: Grams(net), emptySpoolWeight: empty.map { Grams($0) }, purchasePrice: price)
}

func job(_ grams: [Double], hash: String? = nil) -> PrintJob {
    PrintJob(
        name: "Benchy", fileHash: hash,
        metadata: SliceMetadata(
            estimatedSeconds: 3600,
            tools: grams.enumerated().map { ToolUsage(tool: $0.offset, grams: Grams($0.element)) }))
}

@Suite struct LedgerTests {
    @Test func newSpoolStartsWithInitialEntry() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let snapshot = try await store.snapshot()
        #expect(spool.code.hasPrefix("SS-"))
        #expect(snapshot.remaining(spool.id) == Grams(1000))
        #expect(snapshot.ledger.map(\.kind) == [.initial])
    }

    @Test func partlyUsedSpoolKeepsItsRemainingWeight() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla(), remaining: Grams(412.5)))
        #expect(try await store.balance(spool.id) == Grams(412.5))
    }

    @Test func identicalProductsStaySeparate() async throws {
        let store = try makeStore()
        let first = try await store.addSpool(NewSpool(pla()))
        let second = try await store.addSpool(NewSpool(pla()))
        try await store.adjust(spoolID: first.id, kind: .waste, delta: Grams(-100))
        #expect(first.code != second.code)
        #expect(try await store.balance(first.id) == Grams(900))
        #expect(try await store.balance(second.id) == Grams(1000))
    }

    @Test func manySmallDeductionsDoNotDrift() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        for _ in 0..<1000 {
            try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-0.1))
        }
        #expect(try await store.balance(spool.id) == Grams(900))
    }

    @Test func inventoryCannotGoNegative() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla(), remaining: Grams(50)))
        await #expect(throws: InventoryError.self) {
            try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-50.001))
        }
        #expect(try await store.balance(spool.id) == Grams(50))
    }

    @Test func databaseItselfRejectsNegativeAndRewrites() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        await #expect(throws: InventoryError.self) {
            try await store.post(
                LedgerEntry(spoolID: spool.id, kind: .waste, delta: Grams(-2000), basis: .declared), key: "bypass")
        }
        for sql in ["UPDATE ledger SET delta_mg = 1", "DELETE FROM ledger"] {
            await #expect(throws: InventoryError.self) { try await store.executeRaw(sql) }
        }
        #expect(try await store.balance(spool.id) == Grams(1000))
    }

    @Test func weighingSubtractsEmptySpool() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        let net = try await store.weigh(spoolID: spool.id, gross: Grams(843))
        let entry = try await store.snapshot().ledger.last
        #expect(net == Grams(643))
        #expect(entry?.delta == Grams(-357))
        #expect(entry?.basis == .measured)
        #expect(entry?.grossWeight == Grams(843))
    }

    @Test func weighingRejectsImpossibleReadings() async throws {
        let store = try makeStore()
        let light = try await store.addSpool(NewSpool(pla()))
        let unknownEmpty = try await store.addSpool(NewSpool(pla(empty: nil)))
        await #expect(throws: InventoryError.self) { try await store.weigh(spoolID: light.id, gross: Grams(150)) }
        await #expect(throws: InventoryError.self) {
            try await store.weigh(spoolID: unknownEmpty.id, gross: Grams(900))
        }
    }

    @Test func reversalRestoresWeightAndKeepsHistory() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-100))
        let entry = try #require(try await store.snapshot().ledger.last)
        try await store.reverse(entryID: entry.id)
        let snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spool.id) == Grams(1000))
        #expect(snapshot.ledger.count == 3)
        #expect(snapshot.consumption().isEmpty)
        await #expect(throws: InventoryError.alreadyReversed) { try await store.reverse(entryID: entry.id) }
    }

    @Test func reversingAfterWeighingKeepsTheMeasuredWeight() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.adjust(spoolID: spool.id, kind: .waste, delta: Grams(-100))
        let waste = try #require(try await store.snapshot().ledger.last)
        try await store.weigh(spoolID: spool.id, gross: Grams(1050))  // 850 net
        try await store.reverse(entryID: waste.id)
        #expect(try await store.balance(spool.id) == Grams(850))
        #expect(try await store.snapshot().consumption().isEmpty)
    }

    @Test func voidingHidesSpoolButKeepsLedger() async throws {
        let store = try makeStore()
        let spool = try await store.addSpool(NewSpool(pla()))
        try await store.voidSpool(spool.id)
        let snapshot = try await store.snapshot()
        #expect(snapshot.visibleSpools.isEmpty)
        #expect(snapshot.totalExpenditure.amounts.isEmpty)
        #expect(snapshot.ledger.count == 2)
    }
}

@Suite struct PrintLifecycleTests {
    private func setUp(_ grams: [Double]) async throws -> (InventoryStore, [Spool], PrintExecution) {
        let store = try makeStore()
        var spools: [Spool] = []
        for index in grams.indices {
            spools.append(try await store.addSpool(NewSpool(pla("Color \(index)"))))
        }
        let execution = try #require(try await store.addJob(job(grams)).execution)
        return (store, spools, execution)
    }

    private func use(_ spool: Spool, _ grams: Double, tool: Int = 0) -> Consumption {
        Consumption(tool: tool, spoolID: spool.id, grams: Grams(grams), basis: .estimated)
    }

    @Test func importingAndPlanningDeductNothing() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.assign([ToolAssignment(tool: 0, spoolID: spools[0].id)], to: execution.id)
        try await store.setState(.planned, of: execution.id)
        try await store.setState(.printing, of: execution.id)
        #expect(try await store.balance(spools[0].id) == Grams(1000))
        #expect(execution.state == .imported)
    }

    @Test func duplicateFileIsNotImportedTwice() async throws {
        let store = try makeStore()
        let first = try await store.addJob(job([10], hash: "abc"))
        let second = try await store.addJob(job([10], hash: "abc"))
        #expect(!first.isDuplicate)
        #expect(second.isDuplicate)
        #expect(second.job.id == first.job.id)
        #expect(try await store.snapshot().jobs.count == 1)
    }

    @Test func completingTwiceDeductsOnce() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.finish(execution.id, as: .completed, consumption: [use(spools[0], 120)])
        try await store.finish(execution.id, as: .completed, consumption: [use(spools[0], 120)])
        #expect(try await store.balance(spools[0].id) == Grams(880))
    }

    @Test func concurrentCompletionDeductsOnce() async throws {
        let (store, spools, execution) = try await setUp([120])
        let consumption = [use(spools[0], 120)]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask { try? await store.finish(execution.id, as: .completed, consumption: consumption) }
            }
        }
        #expect(try await store.balance(spools[0].id) == Grams(880))
    }

    @Test func multiMaterialDeductsEachSpool() async throws {
        let (store, spools, execution) = try await setUp([100, 30])
        try await store.finish(
            execution.id, as: .completed,
            consumption: [use(spools[0], 100), use(spools[1], 30, tool: 1)])
        #expect(try await store.balance(spools[0].id) == Grams(900))
        #expect(try await store.balance(spools[1].id) == Grams(970))
    }

    @Test func oneShortSpoolRollsBackTheWholeCompletion() async throws {
        let (store, spools, execution) = try await setUp([100, 30])
        try await store.setRemaining(spoolID: spools[1].id, to: Grams(5))
        await #expect(throws: InventoryError.self) {
            try await store.finish(
                execution.id, as: .completed,
                consumption: [use(spools[0], 100), use(spools[1], 30, tool: 1)])
        }
        let snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spools[0].id) == Grams(1000))
        #expect(snapshot.executions.first?.state == .imported)
    }

    @Test func completionNeedsASpoolForEveryTool() async throws {
        let (store, spools, execution) = try await setUp([100, 30])
        await #expect(throws: InventoryError.self) {
            try await store.finish(execution.id, as: .completed, consumption: [use(spools[0], 100)])
        }
        #expect(try await store.balance(spools[0].id) == Grams(1000))
    }

    @Test func failedPrintRecordsOnlyActualUse() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.finish(execution.id, as: .failed, consumption: [use(spools[0], 35)])
        let snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spools[0].id) == Grams(965))
        #expect(snapshot.ledger.last?.kind == .printFailed)
        #expect(snapshot.wastedFilament.count == 1)
    }

    @Test func canceledBeforeExtrusionDeductsNothing() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.finish(execution.id, as: .canceled, consumption: [])
        #expect(try await store.balance(spools[0].id) == Grams(1000))
    }

    @Test func finishedPrintsNeedReopeningToChange() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.finish(execution.id, as: .completed, consumption: [use(spools[0], 120)])
        await #expect(throws: InventoryError.self) {
            try await store.finish(execution.id, as: .failed, consumption: [use(spools[0], 10)])
        }
        await #expect(throws: InventoryError.self) { try await store.setState(.printing, of: execution.id) }

        try await store.reopen(execution.id)
        #expect(try await store.balance(spools[0].id) == Grams(1000))
        try await store.finish(execution.id, as: .failed, consumption: [use(spools[0], 10)])
        #expect(try await store.balance(spools[0].id) == Grams(990))
    }

    @Test func repeatPrintsAreSeparateExecutions() async throws {
        let (store, spools, first) = try await setUp([120])
        try await store.finish(first.id, as: .completed, consumption: [use(spools[0], 120)])
        let second = try await store.printAgain(jobID: first.jobID)
        #expect(second.number == 2)
        #expect(second.spoolID(forTool: 0) == spools[0].id)
        try await store.finish(second.id, as: .completed, consumption: [use(spools[0], 120)])
        let snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spools[0].id) == Grams(760))
        #expect(snapshot.cost(ofExecution: second.id)?.amounts["USD"] == 3)
        #expect(snapshot.completedPrintSeconds == 7200)
    }

    @Test func jobsWithHistoryCannotBeDeleted() async throws {
        let (store, spools, execution) = try await setUp([120])
        try await store.finish(execution.id, as: .completed, consumption: [use(spools[0], 120)])
        await #expect(throws: InventoryError.self) { try await store.deleteJob(execution.jobID) }
    }
}

@Suite struct PersistenceTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sstest-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func dataSurvivesReopening() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("db.sqlite")
        let id: UUID
        do {
            let store = try InventoryStore(url: url)
            id = try await store.addSpool(NewSpool(pla()), photo: Data([1, 2, 3])).id
            try await store.save(AppSettings(lowStockThreshold: Grams(42), currency: "CAD"))
        }
        let reopened = try InventoryStore(url: url)
        #expect(try await reopened.balance(id) == Grams(1000))
        #expect(try await reopened.photo(for: id) == Data([1, 2, 3]))
        #expect(try await reopened.settings().currency == "CAD")
    }

    @Test func versionOneDatabaseIsUpgradedWithACopyKept() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("db.sqlite")
        do {
            let database = try SQLiteDatabase(path: url.path)
            try database.execute(Schema.migrations[0])
            try database.execute("PRAGMA application_id = \(Schema.applicationID); PRAGMA user_version = 1;")
        }
        let store = try InventoryStore(url: url)
        try await store.importSpools([NewSpool(pla())], fileName: "a.csv")
        #expect(try await store.snapshot().importBatches.count == 1)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .contains { $0.hasPrefix("SmartSpool-before-upgrade-v1-") && $0.hasSuffix(".smartspool") })
    }

    @Test func refusesNewerAndForeignDatabases() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let newer = directory.appendingPathComponent("newer.sqlite")
        try SQLiteDatabase(path: newer.path)
            .execute("PRAGMA application_id = \(Schema.applicationID); PRAGMA user_version = 99;")
        let foreign = directory.appendingPathComponent("foreign.sqlite")
        try SQLiteDatabase(path: foreign.path).execute("CREATE TABLE other(x)")
        #expect(throws: InventoryError.self) { _ = try InventoryStore(url: newer) }
        #expect(throws: InventoryError.self) { _ = try InventoryStore(url: foreign) }
    }

    @Test func backupAndRestoreRoundTrip() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try InventoryStore(url: directory.appendingPathComponent("db.sqlite"))
        let kept = try await store.addSpool(NewSpool(pla()))
        let backup = directory.appendingPathComponent("manual.smartspool")
        try await store.backup(to: backup)
        try await store.addSpool(NewSpool(pla("Added later")))

        let safety = directory.appendingPathComponent("Backups")
        try await store.restore(from: backup, safetyDirectory: safety)
        let snapshot = try await store.snapshot()
        #expect(snapshot.spools.map(\.id) == [kept.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: safety.path).count == 1)
    }

    @Test func corruptBackupLeavesDataAlone() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try InventoryStore(url: directory.appendingPathComponent("db.sqlite"))
        try await store.addSpool(NewSpool(pla()))
        let junk = directory.appendingPathComponent("junk.smartspool")
        try Data("not a database at all, just text".utf8).write(to: junk)
        await #expect(throws: InventoryError.self) {
            try await store.restore(from: junk, safetyDirectory: directory)
        }
        #expect(try await store.snapshot().spools.count == 1)
    }

    @Test func automaticBackupsRunDailyAndRotate() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try makeStore()
        #expect(try await store.automaticBackup(in: directory) == nil)  // nothing to protect yet
        try await store.addSpool(NewSpool(pla()))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for day in 0..<5 {
            let now = start.addingTimeInterval(Double(day) * 86_400)
            #expect(try await store.automaticBackup(in: directory, keep: 3, now: now) != nil)
            #expect(try await store.automaticBackup(in: directory, keep: 3, now: now) == nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 3)
    }

    @Test func importRollbackKeepsSpoolsInUse() async throws {
        let store = try makeStore()
        let batch = try await store.importSpools([NewSpool(pla("A")), NewSpool(pla("B"))], fileName: "a.csv")
        let used = try #require(try await store.snapshot().spools.first)
        try await store.adjust(spoolID: used.id, kind: .waste, delta: Grams(-10))
        let kept = try await store.rollbackImport(batch.id)
        #expect(kept.map(\.id) == [used.id])
        #expect(try await store.snapshot().visibleSpools.map(\.id) == [used.id])
        await #expect(throws: InventoryError.self) { try await store.rollbackImport(batch.id) }
    }

    @Test func invalidImportRowImportsNothing() async throws {
        let store = try makeStore()
        await #expect(throws: InventoryError.self) {
            try await store.importSpools([NewSpool(pla()), NewSpool(pla(net: 0))], fileName: "a.csv")
        }
        #expect(try await store.snapshot().spools.isEmpty)
    }
}

extension InventoryStore {
    func executeRaw(_ sql: String) throws { try database.execute(sql) }
}
