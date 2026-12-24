import Foundation

/// The libbgcode container. G-code blocks are checksummed but never decoded.
enum BinaryGCode {
    private enum Block: Int {
        case file = 0, gcode, slicer, printer, print, thumbnail
    }

    private static let metadataLimit = 16 << 20

    static func read(_ handle: FileHandle, size: Int, name: String) throws -> SliceMetadata {
        let truncated = ImportError("“\(name)” is incomplete. Export the G-code again from your slicer.")
        let damaged = ImportError("“\(name)” is damaged (its checksum does not match). Export it again from your slicer.")
        var position = 0

        func take(_ count: Int) throws -> Data {
            guard count >= 0, count <= size - position else { throw truncated }
            if count == 0 { return Data() }
            guard let data = try handle.read(upToCount: count), data.count == count else { throw truncated }
            position += count
            return data
        }
        func integer(_ data: Data, _ offset: Int, _ bytes: Int) throws -> Int {
            guard let value = data.littleEndian(at: offset, bytes: bytes) else { throw truncated }
            return value
        }

        try handle.seek(toOffset: 0)
        let header = try take(10)
        guard try integer(header, 4, 4) == 1 else {
            throw ImportError("“\(name)” uses a newer binary G-code version that SmartSpool cannot read yet.")
        }
        let checksum = try integer(header, 8, 2)
        guard checksum <= 1 else {
            throw ImportError("“\(name)” uses a checksum type that SmartSpool cannot read.")
        }

        var sections: [Block: [String: String]] = [:]
        var warnings: [String] = []
        var gcodeBlocks = 0
        var blocks = 0
        var metadataBytes = 0

        while position < size {
            blocks += 1
            guard blocks <= 1_000_000 else { throw damaged }
            var head = try take(8)
            let type = try integer(head, 0, 2)
            let compression = try integer(head, 2, 2)
            let uncompressed = try integer(head, 4, 4)
            var stored = uncompressed
            if compression != 0 {
                let extra = try take(4)
                stored = try integer(extra, 0, 4)
                head.append(extra)
            }
            guard let block = Block(rawValue: type), compression <= 3 else {
                throw ImportError("“\(name)” contains data SmartSpool does not understand. It may be damaged.")
            }
            let parameters = try take(block == .thumbnail ? 6 : 2)

            var crc = CRC32()
            crc.update(head)
            crc.update(parameters)

            var body = Data()
            if block == .gcode || block == .thumbnail {
                if block == .gcode { gcodeBlocks += 1 }
                guard stored <= size - position else { throw truncated }
                var remaining = stored
                while remaining > 0 {
                    try autoreleasepool {
                        let chunk = try take(min(remaining, 1 << 20))
                        if checksum == 1 { crc.update(chunk) }
                        remaining -= chunk.count
                    }
                }
            } else {
                metadataBytes += uncompressed
                guard stored <= metadataLimit, uncompressed <= metadataLimit, metadataBytes <= 4 * metadataLimit
                else {
                    throw ImportError("“\(name)” has an unreasonably large settings section. It may be damaged.")
                }
                body = try take(stored)
                crc.update(body)
            }

            if checksum == 1 {
                let expected = try integer(try take(4), 0, 4)
                guard UInt32(expected) == crc.value else { throw damaged }
            }
            if block == .gcode || block == .thumbnail { continue }

            let text: Data
            switch compression {
            case 0: text = body
            case 1:
                guard let inflated = Inflate.zlib(body, size: uncompressed) else { throw damaged }
                text = inflated
            default:
                warnings.append("Part of this file uses a compression SmartSpool cannot read, so some details are missing.")
                continue
            }
            guard try integer(parameters, 0, 2) == 0 else {
                warnings.append("Part of this file is in an unknown format, so some details are missing.")
                continue
            }
            for line in String(decoding: text, as: UTF8.self).split(whereSeparator: \.isNewline) {
                if let (key, value) = TextGCode.pair(String(line), "=") { sections[block, default: [:]][key] = value }
            }
        }

        guard gcodeBlocks > 0 else { throw truncated }

        var fields = SliceFields()
        fields.warnings = warnings
        if let producer = sections[.file]?["Producer"] { TextGCode.setSlicer(producer, &fields) }
        if let produced = sections.values.lazy.compactMap({ $0["Produced on"] }).first {
            fields.slicedAt = TextGCode.producedDate(produced)
        }
        let printer = sections[.printer] ?? [:]
        fields.stats = printer.merging(sections[.print] ?? [:]) { _, preferred in preferred }
        fields.config = printer.merging(sections[.slicer] ?? [:]) { _, preferred in preferred }
        return fields.metadata()
    }
}
