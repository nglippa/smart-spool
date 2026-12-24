import Foundation

/// The drop box between the slicer helper and the app: one JSON file per sliced export.
public enum SlicerInbox {
    private static let flagName = "integration-disabled"
    private static let entryLimit = 5 << 20

    public static func deposit(_ slice: ImportedSlice, into inbox: URL) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let hash = slice.fileHash
        let usable = !hash.isEmpty && hash.count <= 128 && hash.allSatisfy { $0.isASCII && $0.isHexDigit }
        // Exporting the same file twice replaces the waiting entry.
        let name = usable ? hash : UUID().uuidString
        try JSONEncoder().encode(slice).write(
            to: inbox.appendingPathComponent(name + ".json"), options: .atomic)
    }

    /// Waiting entries, oldest first. Unreadable ones are moved to "Rejected".
    public static func pending(in inbox: URL) -> [(url: URL, slice: ImportedSlice)] {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let urls =
            (try? manager.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []

        var found: [(url: URL, slice: ImportedSlice, date: Date)] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            if (values?.fileSize ?? 0) <= entryLimit,
                let data = try? Data(contentsOf: url),
                let slice = try? JSONDecoder().decode(ImportedSlice.self, from: data), isPlausible(slice)
            {
                found.append((url, slice, values?.contentModificationDate ?? .distantPast))
            } else {
                reject(url, in: inbox)
            }
        }
        return
            found.sorted { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
            .map { ($0.url, $0.slice) }
    }

    public static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
    }

    public static func isEnabled(root: URL) -> Bool {
        !FileManager.default.fileExists(atPath: root.appendingPathComponent(flagName).path)
    }

    public static func setEnabled(_ enabled: Bool, root: URL) throws {
        let flag = root.appendingPathComponent(flagName)
        if enabled {
            try remove(flag)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data().write(to: flag, options: .atomic)
        }
    }

    /// Guards the app's weight arithmetic against a hand-edited or damaged entry.
    private static func isPlausible(_ slice: ImportedSlice) -> Bool {
        let tools = slice.metadata.tools
        let seconds = slice.metadata.estimatedSeconds ?? 0
        return seconds >= 0 && seconds <= 366 * 86_400 && tools.count <= 64
            && tools.allSatisfy { tool in
                tool.tool >= 0 && tool.tool < 64
                    && (tool.grams.map { $0 >= .zero && $0 <= Grams(100_000) } ?? true)
            }
    }

    private static func reject(_ url: URL, in inbox: URL) {
        let folder = inbox.appendingPathComponent("Rejected", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        }
        try? FileManager.default.moveItem(at: url, to: target)
    }
}
