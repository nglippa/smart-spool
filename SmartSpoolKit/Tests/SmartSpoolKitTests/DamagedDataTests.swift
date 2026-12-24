import Foundation
import Testing
@testable import SmartSpoolKit

/// Real SQLite files, damaged the ways files get damaged: pages overwritten, cut short, emptied.
private struct Library {
    let directory: URL
    var database: URL { directory.appendingPathComponent("SmartSpool.sqlite") }
    var backups: URL { directory.appendingPathComponent("Backups") }
    var backup: URL { backups.appendingPathComponent("good.smartspool") }
    var original = LibrarySnapshot()
    var bytes = Data()

    /// Enough records, some of them large, to span many pages of every kind.
    static func make() async throws -> Library {
        var library = Library(directory: try makeTempDirectory())
        try FileManager.default.createDirectory(at: library.backups, withIntermediateDirectories: true)
        do {
            let store = try InventoryStore(url: library.database)
            for index in 0..<30 {
                var spool = pla("spool \(index)")
                if index % 10 == 0 { spool.notes = String(repeating: "x", count: 9000) }
                try await store.addSpool(NewSpool(spool))
            }
            let first = try await store.snapshot().spools[0].id
            for index in 0..<10 {
                var item = job([5])
                item.fileHash = "\(index)"
                item.metadata.slicedAt = Date()
                let execution = try #require(try await store.addJob(item).execution)
                try await store.finish(
                    execution.id, as: .completed,
                    consumption: [Consumption(tool: 0, spoolID: first, grams: Grams(5), basis: .estimated)])
            }
            library.original = try await store.snapshot()
            try await store.backup(to: library.backup)
        }
        try SQLiteDatabase(path: library.database.path).execute("PRAGMA wal_checkpoint(TRUNCATE)")
        for name in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: library.database.path + name) }
        library.bytes = try Data(contentsOf: library.database)
        return library
    }

    var pageSize: Int { Int(bytes[16]) << 8 | Int(bytes[17]) }

    /// Puts `data` in place of the database, with no log beside it.
    func install(_ data: Data) throws {
        for name in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + name) }
        try data.write(to: database)
    }

    /// The files recovery set aside: the database itself, or its log with `suffix: "-wal"`.
    func preservedCopies(suffix: String = "") throws -> [Data] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { name in
                guard name.contains(".damaged-") else { return false }
                return suffix.isEmpty ? !name.hasSuffix("-wal") && !name.hasSuffix("-shm") : name.hasSuffix(suffix)
            }
            .map { try Data(contentsOf: directory.appendingPathComponent($0)) }
    }

    func clearPreserved() throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.contains(".damaged-") {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    func health() async -> DatabaseHealth {
        await InventoryStore.inspect(databaseAt: database, backups: backups)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private func same(_ a: LibrarySnapshot, _ b: LibrarySnapshot) -> Bool {
    a.spools == b.spools && a.ledger == b.ledger && a.jobs == b.jobs && a.executions == b.executions
}

@Suite struct DamagedDataTests {
    /// Every page in turn, zeroed and then filled with junk: either the data is all there and can
    /// still be backed up, or the app says so and a backup brings it back with the damaged file kept.
    @Test(arguments: [UInt8(0x00), UInt8(0xA7)])
    func noSingleBadPageLosesDataSilently(fill: UInt8) async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let pages = library.bytes.count / library.pageSize
        #expect(pages > 20)
        var damaged = 0
        for page in 0..<pages {
            var data = library.bytes
            let start = page * library.pageSize
            data.replaceSubrange(start..<start + library.pageSize, with: repeatElement(fill, count: library.pageSize))
            try library.install(data)

            let health = await library.health()
            #expect(try Data(contentsOf: library.database) == data, "looking changed the file (page \(page))")
            if health == .fine {
                let store = try InventoryStore(url: library.database)
                #expect(same(try await store.snapshot(), library.original), "page \(page)")
                try await store.backup(to: library.directory.appendingPathComponent("page.smartspool"))
                continue
            }
            damaged += 1
            #expect(health == .damaged, "page \(page)")
            try await InventoryStore.recover(databaseAt: library.database, from: library.backup)
            #expect(try library.preservedCopies() == [data], "page \(page)")
            #expect(await library.health() == .fine)
            #expect(same(try await InventoryStore(url: library.database).snapshot(), library.original))
            try library.clearPreserved()
        }
        #expect(damaged > pages / 3)
    }

    @Test func aCutShortDatabaseIsRecovered() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        var random = SplitMix64(state: 21)
        for length in [100, 4096, library.bytes.count / 2, library.bytes.count - 1]
            + (0..<20).map({ _ in Int.random(in: 100..<library.bytes.count, using: &random) })
        {
            let data = Data(library.bytes.prefix(length))
            try library.install(data)
            #expect(await library.health() == .damaged, "\(length) bytes")
            try await InventoryStore.recover(databaseAt: library.database, from: library.backup)
            #expect(same(try await InventoryStore(url: library.database).snapshot(), library.original))
            #expect(try library.preservedCopies() == [data])
            try library.clearPreserved()
        }
    }

    /// A negative length means the file is deleted outright.
    @Test(arguments: [-1, 0, 1, 99])
    func anEmptiedOrDeletedDatabaseIsNotTakenForANewInstall(length: Int) async throws {
        let library = try await Library.make()
        defer { library.remove() }
        try library.install(Data(library.bytes.prefix(max(length, 0))))
        if length < 0 { try FileManager.default.removeItem(at: library.database) }
        #expect(await library.health() == .missing)
        try await InventoryStore.recover(databaseAt: library.database, from: library.backup)
        #expect(same(try await InventoryStore(url: library.database).snapshot(), library.original))
    }

    @Test func aFirstLaunchIsNotAMissingDatabase() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let health = await InventoryStore.inspect(
            databaseAt: directory.appendingPathComponent("SmartSpool.sqlite"),
            backups: directory.appendingPathComponent("Backups"))
        #expect(health == .fine)
    }

    @Test func aLinkToAHealthyDatabaseIsNotReportedMissing() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let link = library.directory.appendingPathComponent("link.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library.database)
        let health = await InventoryStore.inspect(databaseAt: link, backups: library.backups)
        #expect(health == .fine)
        #expect(try Data(contentsOf: library.database) == library.bytes)
    }

    @Test func startingEmptyKeepsWhatWasThere() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let remains = Data(library.bytes.prefix(50))
        try library.install(remains)
        try InventoryStore.setAside(databaseAt: library.database)
        #expect(!FileManager.default.fileExists(atPath: library.database.path))
        #expect(try library.preservedCopies() == [remains])
    }

    /// The newest changes live in the log. Recovery must keep it exactly as it was.
    @Test func recoveryKeepsTheDamagedFileAndItsLogByteForByte() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let live = library.directory.appendingPathComponent("live.sqlite")
        try library.bytes.write(to: live)
        let store = try InventoryStore(url: live)
        for index in 0..<8 { try await store.addSpool(NewSpool(pla("late \(index)"))) }
        // Copied while still open, as after a crash: the main file with a full log beside it.
        var main = try Data(contentsOf: live)
        let log = try Data(contentsOf: URL(fileURLWithPath: live.path + "-wal"))
        #expect(!log.isEmpty)
        // The header stays readable, which is when merely looking used to fold the log into the file.
        let last = main.count - library.pageSize
        main.replaceSubrange(last..<main.count, with: repeatElement(0xA7, count: library.pageSize))
        try library.install(main)
        try log.write(to: URL(fileURLWithPath: library.database.path + "-wal"))

        _ = await library.health()
        try await InventoryStore.recover(databaseAt: library.database, from: library.backup)
        #expect(try library.preservedCopies() == [main])
        #expect(try library.preservedCopies(suffix: "-wal") == [log])
        _ = store
    }

    @Test func aRecordThatCannotBeReadIsReportedAsDamage() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        try SQLiteDatabase(path: library.database.path).execute("UPDATE jobs SET data = x'7b7d'")
        #expect(await library.health() == .damaged)
        try await InventoryStore.recover(databaseAt: library.database, from: library.backup)
        #expect(same(try await InventoryStore(url: library.database).snapshot(), library.original))
    }

    @Test func aDamagedBackupNeverReplacesAnything() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let good = try Data(contentsOf: library.backup)
        var zeroed = good
        zeroed.replaceSubrange(good.count / 2..<good.count / 2 + 4096, with: repeatElement(0, count: 4096))
        var junkHeader = good
        junkHeader.replaceSubrange(0..<100, with: repeatElement(0xA7, count: 100))
        let damaged = [
            Data(), Data(good.prefix(99)), Data(good.prefix(good.count / 2)), zeroed, junkHeader, Data("junk".utf8),
        ]
        for (index, data) in damaged.enumerated() {
            let backup = try writeFile(data, "bad-\(index).smartspool", in: library.directory)
            do {
                let store = try InventoryStore(url: library.database)
                await #expect(throws: (any Error).self, "backup \(index)") {
                    try await store.restore(from: backup, safetyDirectory: library.backups)
                }
                #expect(same(try await store.snapshot(), library.original), "backup \(index)")
            }
            await #expect(throws: (any Error).self, "backup \(index)") {
                try await InventoryStore.recover(databaseAt: library.database, from: backup)
            }
            #expect(same(try await InventoryStore(url: library.database).snapshot(), library.original))
        }
    }

    /// The disk refuses the write part-way: the files must be as they were.
    @Test func aRecoveryThatCannotWriteChangesNothing() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let locked = library.directory.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let database = locked.appendingPathComponent("SmartSpool.sqlite")
        let junk = Data(repeating: 0xA7, count: 8192)
        try junk.write(to: database)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        await #expect(throws: (any Error).self) {
            try await InventoryStore.recover(databaseAt: database, from: library.backup)
        }
        #expect(try Data(contentsOf: database) == junk)
    }

    @Test func restoringADatabaseFileIncludesItsLog() async throws {
        let library = try await Library.make()
        defer { library.remove() }
        let source = library.directory.appendingPathComponent("elsewhere.sqlite")
        let writer = try InventoryStore(url: source)
        for index in 0..<6 { try await writer.addSpool(NewSpool(pla("\(index)"))) }
        let store = try InventoryStore(url: library.database)
        try await store.restore(from: source, safetyDirectory: library.backups)
        #expect(try await store.snapshot().spools.count == 6)
        _ = writer
    }
}
