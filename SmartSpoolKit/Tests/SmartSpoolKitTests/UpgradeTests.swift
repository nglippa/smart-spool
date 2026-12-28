import Foundation
import Testing
@testable import SmartSpoolKit

/// Installing a new version over an old one. The fixtures were written by the released 1.0.0 and 1.1.0
/// code, together with what that code said they contained.
@Suite struct UpgradeTests {
    private func installed(_ version: String) throws -> URL {
        let directory = try makeTempDirectory()
        let database = directory.appendingPathComponent("SmartSpool.sqlite")
        try FileManager.default.copyItem(at: fixture("upgrade-\(version)/inventory.smartspool"), to: database)
        return database
    }

    private func expected(_ version: String) throws -> LibrarySnapshot {
        var text = try String(contentsOf: fixture("upgrade-\(version)/snapshot.json"), encoding: .utf8)
        // Fields added since are absent from the old file. Edited as text so prices keep every digit.
        text.insert(contentsOf: "\"deletedExecutions\":[],", at: text.index(after: text.startIndex))
        return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(text.utf8))
    }

    private func copies(beside database: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: database.deletingLastPathComponent().path)
            .filter { $0.contains("before-upgrade") || $0.hasSuffix(".partial") }.sorted()
    }

    @Test(arguments: ["1.0.0", "1.1.0"])
    func everyRecordAndBalanceSurvives(version: String) async throws {
        let database = try installed(version)
        let before = try expected(version)
        let store = try InventoryStore(url: database)
        let after = try await store.snapshot()

        #expect(after.spools == before.spools)
        #expect(after.ledger == before.ledger)
        #expect(after.balances == before.balances)
        #expect(after.jobs == before.jobs)
        #expect(after.executions == before.executions)
        #expect(after.printers == before.printers)
        #expect(after.importBatches == before.importBatches)
        #expect(after.settings == before.settings)
        let photographed = try #require(after.spools.first { $0.colorName == "Orange" })
        #expect(try await store.photo(for: photographed.id) != nil)

        let copy = try #require(try copies(beside: database).first)
        #expect(copy.wholeMatch(of: /SmartSpool-before-upgrade-v3-\d{4}-\d{2}-\d{2}-\d{6}\.smartspool/) != nil)
        // The copy is the data as the old version left it.
        let kept = try SQLiteDatabase(path: database.deletingLastPathComponent().appendingPathComponent(copy).path)
        #expect(try kept.scalar("PRAGMA user_version").int == 3)
        #expect(try kept.scalar("PRAGMA integrity_check").text == "ok")
    }

    @Test(arguments: ["1.0.0", "1.1.0"])
    func oldPrintsCanBeCorrected(version: String) async throws {
        let store = try InventoryStore(url: try installed(version))
        var snapshot = try await store.snapshot()
        let execution = try #require(snapshot.executions.first { snapshot.name(of: $0) == "Bracket" })
        let spool = execution.assignments[0].spoolID
        let before = snapshot.remaining(spool)
        // This spool was weighed after the print, so correcting it changes only the record.
        var change = try #require(snapshot.revision(of: execution.id))
        change.uses[0].grams = Grams(10)
        let preview = try await store.previewCorrection(.edit(change), of: execution.id)
        try await store.applyCorrection(.edit(change), of: execution.id, expecting: preview)
        snapshot = try await store.snapshot()
        #expect(snapshot.remaining(spool) == before)
        #expect(snapshot.used(byExecution: execution.id) == Grams(10))
    }

    @Test func savedImportProfilesStillLoad() throws {
        let profiles = ImportProfiles.load(from: fixture("upgrade-1.1.0/ImportProfiles.json"))
        #expect(profiles.map(\.name) == ["My filament sheet"])
    }

    @Test func anEarlierCopyIsNeverOverwrittenNorTrusted() throws {
        let database = try installed("1.1.0")
        let earlier = database.deletingLastPathComponent().appendingPathComponent("SmartSpool-before-upgrade-v3.smartspool")
        try Data("half a copy".utf8).write(to: earlier)
        _ = try InventoryStore(url: database)
        let copies = try copies(beside: database)
        #expect(copies.count == 2)
        #expect(try Data(contentsOf: earlier) == Data("half a copy".utf8))
        let fresh = database.deletingLastPathComponent().appendingPathComponent(try #require(copies.first { $0 != earlier.lastPathComponent }))
        #expect(try SQLiteDatabase(path: fresh.path).scalar("PRAGMA integrity_check").text == "ok")
    }

    private func isUpgradeFailure(_ error: any Error) -> Bool {
        if case InventoryError.upgradeFailed = error { true } else { false }
    }

    /// Records, balances and finished prints, as the old version left them.
    private func expectUntouched(_ after: LibrarySnapshot, _ version: String) throws {
        let before = try expected(version)
        #expect(after.spools == before.spools)
        #expect(after.ledger == before.ledger)
        #expect(after.balances == before.balances)
        #expect(after.jobs == before.jobs)
        #expect(after.executions == before.executions)
        #expect(after.executions.contains { $0.state.isFinished })
        #expect(after.printers == before.printers)
        #expect(after.importBatches == before.importBatches)
        #expect(after.settings == before.settings)
    }

    @Test func theCopyIsCompleteBeforeTheFirstMigrationStatement() throws {
        let database = try installed("1.1.0")
        let directory = database.deletingLastPathComponent()
        let seen = Seen()
        let hooks = UpgradeHooks(willMigrate: {
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
            where name.contains("before-upgrade") || name.hasSuffix(".partial") {
                let copy = try SQLiteDatabase(path: directory.appendingPathComponent(name).path)
                let version = try copy.scalar("PRAGMA user_version").int ?? 0
                let check = try copy.scalar("PRAGMA integrity_check").text ?? ""
                seen.add("\(name.hasSuffix(".smartspool")) \(version) \(check)")
            }
            // Nothing has been changed yet.
            let live = try SQLiteDatabase(path: database.path)
            seen.add("live \(try live.scalar("PRAGMA user_version").int ?? 0)")
        })
        _ = try InventoryStore(url: database, migrations: Schema.migrations, hooks: hooks)
        #expect(seen.values == ["true 3 ok", "live 3"])
    }

    @Test func aFailedMigrationChangesNothingAndTheCopyRecoversIt() async throws {
        let database = try installed("1.1.0")
        let directory = database.deletingLastPathComponent()
        // Damages what it can reach, then fails.
        let broken = Schema.migrations + [
            "CREATE TABLE half_done(id TEXT); DELETE FROM import_batches; DELETE FROM printers; "
                + "UPDATE jobs SET data = x'00'; UPDATE executions SET data = x'00'",
            "THIS IS NOT SQL",
        ]
        #expect {
            _ = try InventoryStore(url: database, migrations: broken)
        } throws: { isUpgradeFailure($0) }
        let raw = try SQLiteDatabase(path: database.path)
        #expect(try raw.scalar("PRAGMA user_version").int == 3)
        #expect(try raw.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'half_done'").int == 0)

        // The copy on its own brings everything back, photos included.
        let name = try #require(try copies(beside: database).first)
        let restored = try InventoryStore(url: nil)
        try await restored.restore(from: directory.appendingPathComponent(name), safetyDirectory: try makeTempDirectory())
        let recovered = try await restored.snapshot()
        try expectUntouched(recovered, "1.1.0")
        let photographed = try #require(recovered.spools.first { $0.colorName == "Orange" })
        #expect(try await restored.photo(for: photographed.id) != nil)

        // The next good version opens it as if nothing had happened.
        try expectUntouched(try await InventoryStore(url: database).snapshot(), "1.1.0")
    }

    /// No room, a damaged copy, a copy missing a row, or a copy of something else: all stop the upgrade.
    @Test(arguments: ["unwritten", "garbage", "DELETE FROM photos", "DROP TABLE settings", "PRAGMA user_version = 2"])
    func aCopyThatCannotBeTrustedBlocksTheUpgrade(fault: String) async throws {
        let database = try installed("1.1.0")
        let migrated = Seen()
        let hooks = UpgradeHooks(
            copyWritten: { copy in
                switch fault {
                case "unwritten": throw CocoaError(.fileWriteOutOfSpace)
                case "garbage": try Data(repeating: 7, count: 8192).write(to: copy)
                default: try SQLiteDatabase(path: copy.path).execute(fault)
                }
            },
            willMigrate: { migrated.add("migrating") })
        #expect {
            _ = try InventoryStore(url: database, migrations: Schema.migrations, hooks: hooks)
        } throws: { isUpgradeFailure($0) }
        #expect(migrated.values == [])
        // Nothing is left that looks like a good copy.
        #expect(try copies(beside: database) == [])
        #expect(try SQLiteDatabase(path: database.path).scalar("PRAGMA user_version").int == 3)
        try expectUntouched(try await InventoryStore(url: database).snapshot(), "1.1.0")
    }

    @Test func repeatedAttemptsEachKeepTheirOwnCopy() throws {
        let database = try installed("1.1.0")
        for _ in 0..<3 {
            #expect(throws: InventoryError.self) {
                _ = try InventoryStore(url: database, migrations: Schema.migrations + ["THIS IS NOT SQL"])
            }
        }
        #expect(try copies(beside: database).count == 3)
    }

    /// Looking before opening rehearses the upgrade on a copy, so a failure never reaches the real file.
    @Test func aFailingUpgradeIsFoundBeforeTheRealFileIsTouched() async throws {
        let database = try installed("1.1.0")
        let bytes = try Data(contentsOf: database)
        let health = await InventoryStore.inspect(
            databaseAt: database, backups: database.deletingLastPathComponent(),
            migrations: Schema.migrations + ["THIS IS NOT SQL"])
        #expect(health == .upgradeFailed)
        #expect(try Data(contentsOf: database) == bytes)
    }

    /// The files exactly as a force quit or power cut would leave them part-way through an upgrade.
    @Test func anUpgradeCutOffHalfWayLeavesTheOldData() async throws {
        let database = try installed("1.1.0")
        let writer = try SQLiteDatabase(path: database.path)
        // A tiny cache, so the unfinished changes really reach the disk.
        try writer.execute(
            "PRAGMA journal_mode = WAL; PRAGMA cache_size = 1; BEGIN IMMEDIATE; CREATE TABLE half_done(x BLOB); "
                + "INSERT INTO half_done VALUES (zeroblob(200000)); PRAGMA user_version = 4")
        let cut = try makeTempDirectory().appendingPathComponent("SmartSpool.sqlite")
        for name in ["", "-wal"] {
            try FileManager.default.copyItem(atPath: database.path + name, toPath: cut.path + name)
        }
        try writer.execute("ROLLBACK")
        let left = try SQLiteDatabase(path: cut.path)
        #expect(try left.scalar("PRAGMA user_version").int == 3)
        let after = try await InventoryStore(url: cut).snapshot()
        #expect(after.balances == (try expected("1.1.0")).balances)
        #expect(try SQLiteDatabase(path: cut.path).scalar("SELECT count(*) FROM sqlite_master WHERE name = 'half_done'").int == 0)
    }

    @Test func aBackupFromAnOlderVersionRestores() async throws {
        let store = try InventoryStore(url: nil)
        let safety = try makeTempDirectory()
        try await store.restore(from: fixture("upgrade-1.0.0/inventory.smartspool"), safetyDirectory: safety)
        #expect(try await store.snapshot().balances == (try expected("1.0.0")).balances)
    }
}

/// What a hook saw.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] { lock.withLock { stored } }
    func add(_ value: String) { lock.withLock { stored.append(value) } }
}
