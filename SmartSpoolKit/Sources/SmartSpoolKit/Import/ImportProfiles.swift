import Foundation

/// The answers a user gave for one spreadsheet layout, under a name they chose.
public struct ImportProfile: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var headings: [String]
    /// Field name for each column; empty for a column that is not imported.
    public var columns: [String]
    public var weightUnit: String
    public var dayFirst: Bool
    public var currency: String
    public var defaultMaterial: String
    public var defaultOriginalGrams: Double
    public var defaultEmptyGrams: Double?

    // Added after 1.1.0. Optional, so profiles saved earlier still load.
    public var sheetName: String?
    public var headerRow: Int?
    /// Spreadsheet row numbers.
    public var firstDataRow: Int?
    public var lastDataRow: Int?
    /// How long the sheet was, which tells whether `lastDataRow` still means anything.
    public var rowCount: Int?
    public var defaultManufacturer: String?
    public var defaultLocation: String?
    public var defaultDiameter: Double?
    /// Unit chosen for each column; empty for none.
    public var columnUnits: [String]?

    public var id: String { name }
}

/// A small JSON file beside the inventory. An entry that cannot be read is skipped, and the file it came
/// from is copied aside before anything is written over it.
public enum ImportProfiles {
    private struct Entry: Decodable {
        var profile: ImportProfile?
        init(from decoder: Decoder) { profile = try? ImportProfile(from: decoder) }
    }

    public static func load(from url: URL) -> [ImportProfile] { read(url).profiles }

    private static func read(_ url: URL) -> (profiles: [ImportProfile], isComplete: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], true) }
        guard let data = try? Data(contentsOf: url),
            let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return ([], false) }
        let profiles = entries.compactMap(\.profile)
        return (profiles, profiles.count == entries.count)
    }

    /// Adds the profile, replacing one of the same name.
    public static func save(_ profile: ImportProfile, to url: URL) throws {
        try rewrite(url) { $0.filter { $0.name != profile.name } + [profile] }
    }

    public static func delete(named name: String, from url: URL) throws {
        try rewrite(url) { $0.filter { $0.name != name } }
    }

    private static func rewrite(_ url: URL, _ change: ([ImportProfile]) -> [ImportProfile]) throws {
        let old = read(url)
        let manager = FileManager.default
        let folder = url.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if !old.isComplete {
            // If the copy fails, so does the write: the old file stays.
            let name = "\(url.deletingPathExtension().lastPathComponent)-kept-\(UUID().uuidString.prefix(8)).json"
            try manager.copyItem(at: url, to: folder.appendingPathComponent(name))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(change(old.profiles)).write(to: url, options: .atomic)
    }
}
