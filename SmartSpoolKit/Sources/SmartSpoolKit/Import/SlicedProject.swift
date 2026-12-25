import Foundation

/// A sliced .3mf, as written by "Export plate sliced file" in Orca-based slicers: a zip holding one G-code per plate.
enum SlicedProject {
    private static let fileLimit = 256 << 20
    /// A day-long print is far larger than anything a spreadsheet holds.
    private static let plateLimit = 512 << 20

    static func read(_ handle: FileHandle, size: Int, name: String) throws -> SliceMetadata {
        guard size <= fileLimit else {
            throw ImportError("“\(name)” is too large to open. In your slicer, choose Export G-code file instead.")
        }
        try handle.seek(toOffset: 0)
        var archive = try ZipArchive(
            try handle.read(upToCount: size) ?? Data(), name: name, advice: "Export it again from your slicer.",
            entryLimit: plateLimit, totalLimit: plateLimit)

        let plates = archive.paths.filter(isPlate)
        guard let plate = plates.first else {
            throw ImportError(
                "“\(name)” is a project or compressed file, which has no filament estimates SmartSpool can read. "
                    + "In your slicer, slice it, choose Export G-code and import that file instead.")
        }
        guard plates.count == 1 else {
            throw ImportError(
                "“\(name)” holds \(plates.count) sliced plates, which are separate prints. "
                    + "Export each plate on its own and import those files.")
        }
        guard let gcode = try archive.contents(plate) else {
            throw ImportError("“\(name)” is damaged and cannot be opened. Export it again from your slicer.")
        }
        return try TextGCode.read(gcode, name: name)
    }

    /// "metadata/plate_3.gcode", not its ".md5" companion.
    private static func isPlate(_ path: String) -> Bool {
        guard path.hasPrefix("metadata/plate_"), path.hasSuffix(".gcode") else { return false }
        let number = path.dropFirst("metadata/plate_".count).dropLast(".gcode".count)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }
}
