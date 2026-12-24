import Foundation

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
        try backup(to: safety)
        try database.copyContents(from: SQLiteDatabase(path: staged.path))
    }

    /// For a database that will not open: checks the backup, sets the damaged files aside (never
    /// deletes them) and puts the backup in their place.
    public static func recover(databaseAt url: URL, from backup: URL) async throws {
        let manager = FileManager.default
        // A newer SmartSpool's data is not damaged; replacing it with an old backup would lose work.
        if let existing = try? SQLiteDatabase(path: url.path),
            (try? existing.scalar("PRAGMA application_id").int) == Schema.applicationID,
            let version = try? existing.scalar("PRAGMA user_version").int, version > Schema.migrations.count
        {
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
        let suffix = "damaged-\(timestamp(Date()))-\(UUID().uuidString.prefix(4))"
        for name in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: url.path + name)
            guard manager.fileExists(atPath: file.path) else { continue }
            try manager.copyItem(at: file, to: URL(fileURLWithPath: url.path + "." + suffix + name))
        }
        for name in ["-wal", "-shm"] { try? manager.removeItem(atPath: url.path + name) }
        // One atomic step: there is a database at this path before, during and after.
        guard rename(incoming.path, url.path) == 0 else {
            throw InventoryError.database("The backup could not be put in place. Nothing was lost.")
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

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: date)
    }
}
