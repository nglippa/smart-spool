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
        try backup(
            to: safetyDirectory.appendingPathComponent("SmartSpool-before-restore-\(stamp).\(Self.backupExtension)"))
        try database.copyContents(from: SQLiteDatabase(path: staged.path))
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
