import Foundation
import Testing
@testable import SmartSpoolKit

/// Built next to the test bundle; how many folders up depends on the build system.
private var harness: URL {
    var directory = Bundle.module.bundleURL
    repeat {
        directory.deleteLastPathComponent()
        let candidate = directory.appendingPathComponent("SmartSpoolCrashHarness")
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    } while directory.pathComponents.count > 1
    return directory.appendingPathComponent("SmartSpoolCrashHarness")
}

/// Starts the harness, waits until it is writing, and kills it without warning after `delay`.
private func killDuring(_ arguments: [String], after delay: Duration) async throws {
    let process = Process()
    let output = Pipe()
    process.executableURL = harness
    process.arguments = arguments
    process.standardOutput = output
    // Not waitUntilExit(): off the main thread it can miss the exit and wait forever.
    let (exited, exit) = AsyncStream.makeStream(of: Void.self)
    process.terminationHandler = { _ in exit.finish() }
    try process.run()
    let ready = output.fileHandleForReading.availableData
    try #require(!ready.isEmpty, "the harness did not start")
    try await Task.sleep(for: delay)
    try #require(process.isRunning, "the harness stopped by itself, so nothing was interrupted")
    kill(process.processIdentifier, SIGKILL)
    for await _ in exited {}
}

/// Everything that must hold however the last run ended.
private func requireConsistent(_ url: URL, _ context: Comment) async throws {
    let database = try SQLiteDatabase(path: url.path)
    try #require(try database.scalar("PRAGMA integrity_check").text == "ok", context)
    try #require(try database.query("PRAGMA foreign_key_check").isEmpty, context)

    let snapshot = try await InventoryStore(url: url).snapshot()
    let reversed = snapshot.reversedEntryIDs
    for spool in snapshot.spools {
        let entries = snapshot.ledger.filter { $0.spoolID == spool.id }
        try #require(entries.filter { $0.kind == .initial }.count == 1, context)
        try #require(entries.map(\.delta).total() == snapshot.remaining(spool.id), context)
        try #require(snapshot.remaining(spool.id) >= .zero, context)
    }
    for execution in snapshot.executions {
        let open = snapshot.ledger.filter {
            $0.executionID == execution.id && $0.kind.isConsumption && !reversed.contains($0.id)
        }
        // Interrupted between steps, a print may be unrecorded, but never half recorded.
        try #require(open.count == (execution.state.isFinished ? 3 : 0), context)
    }
    for execution in snapshot.deletedExecutions {
        let open = snapshot.ledger.filter {
            $0.executionID == execution.id && $0.kind.isConsumption && !reversed.contains($0.id)
        }
        try #require(open.isEmpty, context)
    }
    for batch in snapshot.importBatches {
        try #require(snapshot.spools.filter { $0.importBatchID == batch.id }.count == batch.spoolCount, context)
    }
    let batched = Set(snapshot.spools.compactMap(\.importBatchID))
    try #require(batched == Set(snapshot.importBatches.map(\.id)), context)
}

@Suite(.serialized, .timeLimit(.minutes(5))) struct CrashTests {
    @Test func killedWhileRecordingPrintsAndImporting() async throws {
        var random = SplitMix64(state: 7)
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartSpool.sqlite")
        var finished = 0
        for round in 0..<40 {
            try await killDuring(
                [url.path, "work"], after: .milliseconds(Int.random(in: 1...60, using: &random)))
            try await requireConsistent(url, "round \(round)")
            let snapshot = try await InventoryStore(url: url).snapshot()
            finished = (snapshot.executions + snapshot.deletedExecutions).filter(\.state.isFinished).count
        }
        #expect(finished > 40, "the harness must have done real work between kills")
    }

    @Test func killedWhileRestoringABackup() async throws {
        var random = SplitMix64(state: 11)
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = directory.appendingPathComponent("SmartSpool.sqlite")

        // Two backups of clearly different sizes: 2 spools and 60.
        var backups: [URL] = []
        for count in [2, 60] {
            let store = try InventoryStore(url: directory.appendingPathComponent("source-\(count).sqlite"))
            for _ in 0..<count { try await store.addSpool(NewSpool(pla())) }
            let backup = directory.appendingPathComponent("\(count).smartspool")
            try await store.backup(to: backup)
            backups.append(backup)
        }
        _ = try InventoryStore(url: live)
        for round in 0..<20 {
            try await killDuring(
                [live.path, "restore", backups[0].path, backups[1].path, directory.appendingPathComponent("safety").path],
                after: .milliseconds(Int.random(in: 1...120, using: &random)))
            try await requireConsistent(live, "round \(round)")
            let count = try await InventoryStore(url: live).snapshot().spools.count
            #expect([0, 2, 60].contains(count), "round \(round): a mix of two libraries (\(count) spools)")
        }
    }
}

/// Two stores on one database file behave like two copies of the app racing each other.
@Suite struct ConcurrencyTests {
    private func pair() async throws -> (InventoryStore, InventoryStore, URL) {
        let url = try makeTempDirectory().appendingPathComponent("SmartSpool.sqlite")
        return (try InventoryStore(url: url), try InventoryStore(url: url), url)
    }

    @Test func sixtyCompletionsOfOnePrintDeductOnce() async throws {
        let (first, second, url) = try await pair()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let spool = try await first.addSpool(NewSpool(pla()))
        let execution = try #require(try await first.addJob(job([100])).execution)
        let use = [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated)]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<60 {
                let store = index.isMultiple(of: 2) ? first : second
                group.addTask { try await store.finish(execution.id, as: .completed, consumption: use) }
            }
            try await group.waitForAll()
        }
        #expect(try await first.balance(spool.id) == Grams(900))
    }

    @Test func competingPrintsNeverOverdrawASpool() async throws {
        let (first, second, url) = try await pair()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let spool = try await first.addSpool(NewSpool(pla(), remaining: Grams(250)))
        var executions: [UUID] = []
        for _ in 0..<12 {
            // Sliced after the spool was entered, so nothing could already be counted.
            var item = job([100])
            item.metadata.slicedAt = Date()
            executions.append(try #require(try await first.addJob(item).execution).id)
        }
        let use = [Consumption(tool: 0, spoolID: spool.id, grams: Grams(100), basis: .estimated)]
        let succeeded = await withTaskGroup(of: Bool.self) { group in
            for (index, id) in executions.enumerated() {
                let store = index.isMultiple(of: 2) ? first : second
                group.addTask { (try? await store.finish(id, as: .completed, consumption: use)) != nil }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(succeeded == 2)
        #expect(try await first.balance(spool.id) == Grams(50))
    }

    @Test func theSameFileImportedFromTwoPlacesBecomesOneJob() async throws {
        let (first, second, url) = try await pair()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                let store = index.isMultiple(of: 2) ? first : second
                group.addTask {
                    var copy = job([5])
                    copy.fileHash = "same-file"
                    _ = try await store.addJob(copy)
                }
            }
            try await group.waitForAll()
        }
        #expect(try await first.snapshot().jobs.count == 1)
        #expect(try await first.snapshot().executions.count == 1)
    }
}
