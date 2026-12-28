import Foundation

/// Everything the UI needs, read in one consistent pass.
public struct LibrarySnapshot: Codable, Sendable, Hashable {
    public var spools: [Spool] = []
    public var balances: [UUID: Grams] = [:]
    /// Oldest first.
    public var ledger: [LedgerEntry] = []
    public var jobs: [PrintJob] = []
    public var executions: [PrintExecution] = []
    /// Prints the user deleted, kept so they can be restored. Not part of `executions`.
    public var deletedExecutions: [PrintExecution] = []
    public var printers: [Printer] = []
    public var importBatches: [ImportBatch] = []
    public var settings = AppSettings()

    public init() {}

    public func spool(_ id: UUID?) -> Spool? { spools.first { $0.id == id } }
    public func job(_ id: UUID?) -> PrintJob? { jobs.first { $0.id == id } }
    public func remaining(_ id: UUID) -> Grams { balances[id] ?? .zero }

    /// Entry ids that have been reversed.
    public var reversedEntryIDs: Set<UUID> { Set(ledger.compactMap(\.reversesID)) }
}

/// Only tests set these, to watch an upgrade or to spoil its safety copy.
struct UpgradeHooks: Sendable {
    /// The copy has been written and is about to be checked.
    var copyWritten: @Sendable (URL) throws -> Void = { _ in }
    /// The next thing to run is the first migration statement.
    var willMigrate: @Sendable () throws -> Void = {}
}

/// The only writer of inventory data. Every mutation is a single SQLite transaction.
public actor InventoryStore {
    let database: SQLiteDatabase
    public nonisolated let url: URL?

    /// Pass `nil` for a throwaway in-memory store (tests, demo mode).
    public init(url: URL?) throws {
        try self.init(url: url, migrations: Schema.migrations)
    }

    /// `migrations` and `hooks` are replaced only by tests, to make an upgrade fail.
    init(url: URL?, migrations: [String], hooks: UpgradeHooks = UpgradeHooks()) throws {
        self.url = url
        if let url {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        database = try SQLiteDatabase(path: url?.path ?? ":memory:")
        // Another copy setting up the same file can make SQLite report "locked" without waiting.
        var attempt = 0
        while true {
            do {
                try Self.prepare(database, url: url, migrations: migrations, hooks: hooks)
                return
            } catch InventoryError.database(let message) where message.contains("locked") && attempt < 100 {
                attempt += 1
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    private static func prepare(
        _ database: SQLiteDatabase, url: URL?, migrations: [String], hooks: UpgradeHooks
    ) throws {
        // One statement, so another copy creating the database cannot be seen half done.
        let identity = try database.query(
            """
            SELECT (SELECT application_id FROM pragma_application_id), (SELECT user_version FROM pragma_user_version),
                (SELECT count(*) FROM sqlite_master WHERE type = 'table')
            """)
        let applicationID = identity[0][0].int ?? 0
        let version = identity[0][1].int ?? 0
        let tables = identity[0][2].int ?? 0

        if applicationID != Schema.applicationID && (applicationID != 0 || tables != 0) {
            throw InventoryError.incompatibleDatabase("That file is not a SmartSpool database.")
        }
        if version > migrations.count {
            throw InventoryError.incompatibleDatabase(
                "This data was saved by a newer version of SmartSpool. Update the app to open it.")
        }

        try database.execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL;")
        guard version < migrations.count else { return }

        var copy: URL?
        do {
            try database.transaction {
                // Read again under the write lock: another copy may have upgraded it meanwhile.
                let version = try database.scalar("PRAGMA user_version").int ?? 0
                guard version < migrations.count else { return }
                // Keep a copy of existing data before changing its shape. Made while holding the write
                // lock, so nothing can be recorded between the copy and the change.
                if version > 0, let url {
                    copy = try copyBeforeUpgrade(database, at: url, version: version, hooks: hooks)
                }
                try hooks.willMigrate()
                for migration in migrations.dropFirst(Int(version)) {
                    try database.execute(migration)
                }
                try database.execute(
                    "PRAGMA application_id = \(Schema.applicationID); PRAGMA user_version = \(migrations.count);")
            }
        } catch InventoryError.database(let message) where version > 0 {
            guard message.contains("locked") else { throw InventoryError.upgradeFailed(message) }
            // Nothing was changed, and the next attempt makes its own copy.
            if let copy { try? FileManager.default.removeItem(at: copy) }
            throw InventoryError.database(message)
        }
    }

    /// A timestamped copy beside the database, never over an earlier one. It gets its name only after it has
    /// been written in full and checked against the data it was made from.
    private static func copyBeforeUpgrade(
        _ database: SQLiteDatabase, at url: URL, version: Int64, hooks: UpgradeHooks
    ) throws -> URL {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let stamp = timestamp(Date()).replacingOccurrences(of: "_", with: "-")
        let name = "SmartSpool-before-upgrade-v\(version)-\(stamp)"
        var copy = directory.appendingPathComponent("\(name).\(backupExtension)")
        if manager.fileExists(atPath: copy.path) {
            copy = directory.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(4)).\(backupExtension)")
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).partial")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? manager.removeItem(atPath: temporary.path + suffix) }
        }
        do {
            // A second connection, because VACUUM cannot run inside the transaction that holds the lock.
            try SQLiteDatabase(path: url.path).query("VACUUM INTO ?", [.text(temporary.path)])
            let written = try FileHandle(forWritingTo: temporary)
            try written.synchronize()
            try written.close()
            try hooks.copyWritten(temporary)
            try check(copyAt: temporary, against: database, version: version)
            try manager.moveItem(at: temporary, to: copy)
        } catch InventoryError.database(let message) where message.contains("locked") {
            throw InventoryError.database(message)
        } catch {
            // Most likely no room. That is not damage, and must not lead to restoring over good data.
            throw InventoryError.upgradeFailed("The safety copy could not be made: \(error.localizedDescription)")
        }
        return copy
    }

    /// Sound, of the same schema version, and holding as many rows in every table.
    private static func check(copyAt url: URL, against database: SQLiteDatabase, version: Int64) throws {
        func rowCounts(_ database: SQLiteDatabase) throws -> [String: Int64] {
            let tables = try database.query(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite!_%' ESCAPE '!'")
            return try Dictionary(uniqueKeysWithValues: tables.compactMap(\.first?.text).map { table in
                (table, try database.scalar("SELECT count(*) FROM \"\(table)\"").int ?? -1)
            })
        }
        let copy = try SQLiteDatabase(path: url.path)
        guard try copy.scalar("PRAGMA integrity_check").text == "ok",
            try copy.scalar("PRAGMA user_version").int == version,
            try copy.scalar("PRAGMA application_id").int == database.scalar("PRAGMA application_id").int,
            try rowCounts(copy) == rowCounts(database)
        else {
            throw InventoryError.database("The copy does not match the inventory.")
        }
    }

    // MARK: - Encoding

    func encode<T: Encodable>(_ value: T) throws -> SQLValue {
        .blob(try JSONEncoder().encode(value))
    }

    func decode<T: Decodable>(_ type: T.Type, _ value: SQLValue) throws -> T {
        guard let data = value.blob else { throw InventoryError.database("A record is missing its data.") }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw InventoryError.database("A stored \(T.self) record could not be read.")
        }
    }

    private func all<T: Decodable>(_ type: T.Type, from table: String) throws -> [T] {
        try database.query("SELECT data FROM \(table) ORDER BY rowid").map { try decode(type, $0[0]) }
    }

    func record<T: Decodable>(_ type: T.Type, from table: String, id: UUID, named name: String) throws -> T {
        let value = try database.scalar("SELECT data FROM \(table) WHERE id = ?", [.uuid(id)])
        if case .null = value { throw InventoryError.notFound(name) }
        return try decode(type, value)
    }

    public func snapshot() throws -> LibrarySnapshot {
        var snapshot = LibrarySnapshot()
        snapshot.spools = try all(Spool.self, from: "spools")
        snapshot.ledger = try database.query("SELECT data FROM ledger ORDER BY seq")
            .map { try decode(LedgerEntry.self, $0[0]) }
        for entry in snapshot.ledger {
            snapshot.balances[entry.spoolID, default: .zero] += entry.delta
        }
        snapshot.jobs = try all(PrintJob.self, from: "jobs")
        let executions = try all(PrintExecution.self, from: "executions")
        snapshot.executions = executions.filter { $0.deletedAt == nil }
        snapshot.deletedExecutions = executions.filter { $0.deletedAt != nil }
        snapshot.printers = try all(Printer.self, from: "printers")
        snapshot.importBatches = try all(ImportBatch.self, from: "import_batches")
        snapshot.settings = try settings()
        return snapshot
    }

    public func settings() throws -> AppSettings {
        let value = try database.scalar("SELECT data FROM settings WHERE id = 1")
        if case .null = value { return AppSettings() }
        return try decode(AppSettings.self, value)
    }

    public func save(_ settings: AppSettings) throws {
        guard settings.lowStockThreshold >= .zero else {
            throw InventoryError.invalid("The low-stock threshold cannot be negative.")
        }
        try database.query(
            "INSERT INTO settings(id, data) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data",
            [try encode(settings)])
    }

    public func save(_ printer: Printer) throws {
        guard !printer.name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw InventoryError.invalid("Give the printer a name.")
        }
        try database.query(
            "INSERT INTO printers(id, data) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data",
            [.uuid(printer.id), try encode(printer)])
    }

    public func deletePrinter(_ id: UUID) throws {
        try database.query("DELETE FROM printers WHERE id = ?", [.uuid(id)])
    }
}
