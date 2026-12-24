import CryptoKit
import Foundation

/// What SmartSpool learned from one sliced file.
public struct ImportedSlice: Codable, Sendable, Hashable {
    public var fileName: String
    /// SHA-256 (hex) of the whole file.
    public var fileHash: String
    public var metadata: SliceMetadata

    public init(fileName: String, fileHash: String, metadata: SliceMetadata) {
        self.fileName = fileName
        self.fileHash = fileHash
        self.metadata = metadata
    }

    public func job(source: JobSource) -> PrintJob {
        var name = fileName
        for suffix in [".pp", ".gcode", ".bgcode", ".gco"] where name.lowercased().hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return PrintJob(
            name: name.isEmpty ? fileName : name, fileName: fileName, fileHash: fileHash, source: source,
            metadata: metadata)
    }
}

/// Reads text and binary G-code. The file is only ever opened for reading.
public enum SliceReader {
    public static func read(url: URL, displayName: String? = nil) throws -> ImportedSlice {
        let supplied = displayName.map { ($0 as NSString).lastPathComponent } ?? ""
        let name = supplied.isEmpty ? url.lastPathComponent : supplied
        let unreadable = ImportError(
            "“\(name)” could not be opened. Check that the file still exists and that SmartSpool may read it.")

        let resolved = url.resolvingSymlinksInPath()
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
            let handle = try? FileHandle(forReadingFrom: resolved)
        else { throw unreadable }
        defer { try? handle.close() }

        do {
            let size = Int(clamping: try handle.seekToEnd())
            guard size > 0 else { throw ImportError("“\(name)” is empty. Export the G-code again from your slicer.") }
            try handle.seek(toOffset: 0)
            let magic = try handle.read(upToCount: 4) ?? Data()

            if name.lowercased().hasSuffix(".3mf") || url.pathExtension.lowercased() == "3mf" {
                throw ImportError(projectFileMessage(name))
            }
            if magic.starts(with: [0x50, 0x4B]) && (magic.dropFirst(2).first.map { $0 < 0x10 } ?? false) {
                throw ImportError(projectFileMessage(name))
            }

            let metadata =
                magic == Data("GCDE".utf8)
                ? try BinaryGCode.read(handle, size: size, name: name)
                : try TextGCode.read(handle, size: size, name: name)

            return ImportedSlice(fileName: name, fileHash: try hash(handle), metadata: metadata)
        } catch let error as ImportError {
            throw error
        } catch {
            throw unreadable
        }
    }

    private static func projectFileMessage(_ name: String) -> String {
        "“\(name)” is a project or compressed file, which has no filament estimates SmartSpool can read. "
            + "In your slicer, choose Export G-code and import that file instead."
    }

    private static func hash(_ handle: FileHandle) throws -> String {
        try handle.seek(toOffset: 0)
        var hasher = SHA256()
        var more = true
        while more {
            try autoreleasepool {
                if let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                    hasher.update(data: chunk)
                } else {
                    more = false
                }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
