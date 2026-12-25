import Foundation

/// Just enough of the zip format to open an .xlsx or sliced .3mf file, with limits against zip bombs.
struct ZipArchive {
    private struct Entry {
        var method: Int
        var flags: Int
        var compressed: Int
        var uncompressed: Int
        var offset: Int
    }

    static let entryLimit = 64 << 20
    static let totalLimit = 160 << 20

    private let data: Data
    private var entries: [String: Entry] = [:]
    private var inflated = 0
    private let entryLimit: Int
    private let totalLimit: Int
    private let damaged: ImportError

    /// The names of everything inside, lowercased.
    var paths: [String] { Array(entries.keys) }

    init(
        _ data: Data, name: String, advice: String = "Save it again from your spreadsheet.",
        entryLimit: Int = ZipArchive.entryLimit, totalLimit: Int = ZipArchive.totalLimit
    ) throws {
        self.entryLimit = entryLimit
        self.totalLimit = totalLimit
        self.data = Data(data)
        damaged = ImportError("“\(name)” is damaged and cannot be opened. \(advice)")

        // The end-of-central-directory record sits within the last 64 KB.
        var end: Int?
        var position = data.count - 22
        while position >= 0 && position >= data.count - 22 - 65_535 {
            if self.data.littleEndian(at: position, bytes: 4) == 0x0605_4B50 {
                end = position
                break
            }
            position -= 1
        }
        guard let end,
            let count = self.data.littleEndian(at: end + 10, bytes: 2),
            var cursor = self.data.littleEndian(at: end + 16, bytes: 4),
            count != 0xFFFF, cursor != 0xFFFF_FFFF, count <= 10_000
        else { throw damaged }

        for _ in 0..<count {
            guard self.data.littleEndian(at: cursor, bytes: 4) == 0x0201_4B50,
                let flags = self.data.littleEndian(at: cursor + 8, bytes: 2),
                let method = self.data.littleEndian(at: cursor + 10, bytes: 2),
                let compressed = self.data.littleEndian(at: cursor + 20, bytes: 4),
                let uncompressed = self.data.littleEndian(at: cursor + 24, bytes: 4),
                let nameLength = self.data.littleEndian(at: cursor + 28, bytes: 2),
                let extraLength = self.data.littleEndian(at: cursor + 30, bytes: 2),
                let commentLength = self.data.littleEndian(at: cursor + 32, bytes: 2),
                let offset = self.data.littleEndian(at: cursor + 42, bytes: 4),
                nameLength <= self.data.count - cursor - 46
            else { throw damaged }
            let start = self.data.startIndex + cursor + 46
            let entryName = String(decoding: self.data[start..<(start + nameLength)], as: UTF8.self)
            entries[entryName.lowercased()] = Entry(
                method: method, flags: flags, compressed: compressed, uncompressed: uncompressed, offset: offset)
            cursor += 46 + nameLength + extraLength + commentLength
        }
    }

    /// The file's contents, or `nil` if the archive has no such entry.
    mutating func contents(_ path: String) throws -> Data? {
        guard let entry = entries[path.lowercased()] else { return nil }
        let tooLarge = ImportError("That file expands to more data than SmartSpool can safely open.")
        guard entry.uncompressed <= entryLimit, entry.uncompressed <= totalLimit - inflated else {
            throw tooLarge
        }
        guard entry.flags & 1 == 0,
            data.littleEndian(at: entry.offset, bytes: 4) == 0x0403_4B50,
            let nameLength = data.littleEndian(at: entry.offset + 26, bytes: 2),
            let extraLength = data.littleEndian(at: entry.offset + 28, bytes: 2)
        else { throw damaged }
        let start = entry.offset + 30 + nameLength + extraLength
        guard start <= data.count, entry.compressed <= data.count - start else { throw damaged }
        let stored = Data(data[(data.startIndex + start)..<(data.startIndex + start + entry.compressed)])
        inflated += entry.uncompressed
        switch entry.method {
        case 0:
            guard stored.count == entry.uncompressed else { throw damaged }
            return stored
        case 8:
            guard let result = Inflate.raw(stored, size: entry.uncompressed) else { throw damaged }
            return result
        default:
            throw damaged
        }
    }
}
