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

    public var id: String { name }
}

/// A small JSON file beside the inventory. Losing it costs only a few clicks, so a damaged file reads
/// as empty.
public enum ImportProfiles {
    public static func load(from url: URL) -> [ImportProfile] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ImportProfile].self, from: data)) ?? []
    }

    /// Adds the profile, replacing one of the same name.
    public static func save(_ profile: ImportProfile, to url: URL) throws {
        var all = load(from: url).filter { $0.name != profile.name }
        all.append(profile)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(all).write(to: url, options: .atomic)
    }
}
