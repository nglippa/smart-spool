import Foundation

/// What can be said about a database before opening it.
public enum DatabaseHealth: Equatable, Sendable {
    case fine
    /// Unreadable or inconsistent.
    case damaged
    /// No database, but traces that there was one.
    case missing
    /// Written by a later version of the app.
    case newer
    /// Sound, but this version's upgrade of it does not work.
    case upgradeFailed
}

extension InventoryStore {
    public static let backupExtension = "smartspool"
    private static let automaticPrefix = "SmartSpool-auto-"

    /// Writes a consistent single-file copy of everything, photos included.
    public func backup(to destination: URL) throws {
        let manager = FileManager.default
        if let url, destination.standardizedFileURL == url.standardizedFileURL {
            throw InventoryError.invalid("Choose a different file from the live database.")
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Build beside the destination, then swap, so an interrupted backup never replaces a good one.
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? manager.removeItem(at: temporary) }
        try database.query("VACUUM INTO ?", [.text(temporary.path)])
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
    }

    /// Replaces all data with a backup's. The backup is fully validated first, and the data being
    /// replaced is saved to `safetyDirectory`.
    public func restore(from source: URL, safetyDirectory: URL) async throws {
        let manager = FileManager.default
        let working = manager.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)")
        try manager.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: working) }
        let copy = working.appendingPathComponent("candidate.sqlite")

        do {
            try manager.copyItem(at: source, to: copy)
            // A database picked straight from a folder may keep its newest changes beside it.
            if manager.fileExists(atPath: source.path + "-wal") {
                try manager.copyItem(atPath: source.path + "-wal", toPath: copy.path + "-wal")
            }
            let probe = try SQLiteDatabase(path: copy.path)
            guard try probe.scalar("PRAGMA application_id").int == Schema.applicationID,
                try probe.scalar("PRAGMA integrity_check").text == "ok"
            else {
                throw InventoryError.incompatibleDatabase("That file is not a readable SmartSpool backup.")
            }
        } catch let error as InventoryError {
            if case .database = error {
                throw InventoryError.incompatibleDatabase("That file is not a readable SmartSpool backup.")
            }
            throw error
        }

        // Opening it upgrades older backups and proves every record decodes.
        let candidate = try InventoryStore(url: copy)
        _ = try await candidate.snapshot()
        let staged = working.appendingPathComponent("staged.sqlite")
        try await candidate.backup(to: staged)

        let stamp = Self.timestamp(Date())
        var safety = safetyDirectory.appendingPathComponent("SmartSpool-before-restore-\(stamp).\(Self.backupExtension)")
        if manager.fileExists(atPath: safety.path) {
            safety = safetyDirectory.appendingPathComponent(
                "SmartSpool-before-restore-\(stamp)-\(UUID().uuidString.prefix(4)).\(Self.backupExtension)")
        }
        do {
            try backup(to: safety)
        } catch {
            throw InventoryError.database(
                "The current inventory could not be copied, so nothing was replaced. "
                    + "Quit SmartSpool and open it again; if it is damaged, it will offer to restore. "
                    + "(\(error.localizedDescription))")
        }
        try database.copyContents(from: SQLiteDatabase(path: staged.path))
    }

    /// For a database that will not open: checks the backup, sets the damaged files aside (never
    /// deletes them) and puts the backup in their place.
    public static func recover(databaseAt url: URL, from backup: URL) async throws {
        let manager = FileManager.default
        // Work on the file itself if the path is a link to it.
        let url = url.resolvingSymlinksInPath()
        // A newer SmartSpool's data is not damaged; replacing it with an old backup would lose work.
        if await inspect(databaseAt: url, backups: url.deletingLastPathComponent()) == .newer {
            throw InventoryError.incompatibleDatabase(
                "This inventory was saved by a newer SmartSpool. Update the app instead of restoring a backup.")
        }
        let working = manager.temporaryDirectory.appendingPathComponent("recover-\(UUID().uuidString)")
        try manager.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: working) }
        let staged = working.appendingPathComponent("staged.sqlite")
        do {
            let fresh = try InventoryStore(url: working.appendingPathComponent("fresh.sqlite"))
            try await fresh.restore(from: backup, safetyDirectory: working)
            try await fresh.backup(to: staged)
        }
        // Everything that can fail for lack of space happens before the originals are touched.
        let incoming = URL(fileURLWithPath: url.path + ".incoming")
        try? manager.removeItem(at: incoming)
        try manager.copyItem(at: staged, to: incoming)
        try keepAside(databaseAt: url)
        for name in ["-wal", "-shm"] { try? manager.removeItem(atPath: url.path + name) }
        // One atomic step: there is a database at this path before, during and after.
        guard rename(incoming.path, url.path) == 0 else {
            throw InventoryError.database("The backup could not be put in place. Nothing was lost.")
        }
    }

    /// Copies the database files, byte for byte, beside themselves. Nothing is deleted.
    private static func keepAside(databaseAt url: URL) throws {
        let manager = FileManager.default
        let suffix = "damaged-\(timestamp(Date()))-\(UUID().uuidString.prefix(4))"
        for name in ["", "-wal", "-shm"] {
            let file = url.path + name
            guard manager.fileExists(atPath: file) else { continue }
            try manager.copyItem(atPath: file, toPath: url.path + "." + suffix + name)
        }
    }

    /// For a missing inventory the user chooses not to restore: keeps any remains, then clears the way.
    public static func setAside(databaseAt url: URL) throws {
        try keepAside(databaseAt: url)
        for name in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + name) {
            try FileManager.default.removeItem(atPath: url.path + name)
        }
    }

    /// Looks at a database without opening the real files, which could rewrite them.
    public static func inspect(databaseAt url: URL, backups: URL) async -> DatabaseHealth {
        await inspect(databaseAt: url, backups: backups, migrations: Schema.migrations)
    }

    static func inspect(databaseAt url: URL, backups: URL, migrations: [String]) async -> DatabaseHealth {
        let manager = FileManager.default
        // A link must not be measured, or copied, in place of the file it points to.
        let url = url.resolvingSymlinksInPath()
        func size(_ path: String) -> Int {
            ((try? manager.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
        }
        // Shorter than SQLite's header: there is no database here.
        if size(url.path) < 100 {
            let saved = (try? manager.contentsOfDirectory(atPath: backups.path)) ?? []
            let hadData = size(url.path + "-wal") > 0 || saved.contains { $0.hasSuffix("." + backupExtension) }
            return hadData ? .missing : .fine
        }
        let working = manager.temporaryDirectory.appendingPathComponent("inspect-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: working) }
        let copy = working.appendingPathComponent("copy.sqlite")
        do {
            try manager.createDirectory(at: working, withIntermediateDirectories: true)
            try manager.copyItem(atPath: url.path, toPath: copy.path)
            if manager.fileExists(atPath: url.path + "-wal") {
                try manager.copyItem(atPath: url.path + "-wal", toPath: copy.path + "-wal")
            }
        } catch {
            // Could not look (no space, no permission): let the normal open report what is wrong.
            return .fine
        }
        do {
            let probe = try SQLiteDatabase(path: copy.path)
            if try probe.scalar("PRAGMA application_id").int == Schema.applicationID,
                let version = try probe.scalar("PRAGMA user_version").int, version > migrations.count
            {
                return .newer
            }
            // Damage can sit in pages that loading never reads but a backup would fail on.
            guard try probe.scalar("PRAGMA integrity_check").text == "ok" else { return .damaged }
            _ = try await InventoryStore(url: copy, migrations: migrations).snapshot()
            return .fine
        } catch InventoryError.upgradeFailed {
            return .upgradeFailed
        } catch {
            return .damaged
        }
    }

    /// Creates at most one automatic backup per day and keeps the newest `keep`.
    @discardableResult
    public func automaticBackup(in directory: URL, keep: Int = 30, now: Date = Date()) throws -> URL? {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let today = Self.automaticPrefix + String(Self.timestamp(now).prefix(10))
        func automatic() throws -> [URL] {
            try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(Self.automaticPrefix) && $0.pathExtension == Self.backupExtension }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        guard try !automatic().contains(where: { $0.lastPathComponent.hasPrefix(today) }) else { return nil }
        // Never rotate good backups away for an empty library.
        guard try database.scalar("SELECT count(*) FROM spools").int != 0 else { return nil }

        let destination = directory.appendingPathComponent(
            "\(Self.automaticPrefix)\(Self.timestamp(now)).\(Self.backupExtension)")
        try backup(to: destination)
        for old in try automatic().dropLast(max(keep, 1)) {
            try manager.removeItem(at: old)
        }
        return destination
    }

    public static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: date)
    }
}
