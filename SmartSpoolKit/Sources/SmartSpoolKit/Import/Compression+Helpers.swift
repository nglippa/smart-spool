import Compression
import Foundation

enum Inflate {
    /// Raw DEFLATE (RFC 1951) to exactly `size` bytes; `nil` if the data is damaged or a different size.
    static func raw(_ data: Data, size: Int) -> Data? {
        guard size >= 0 else { return nil }
        if size == 0 { return Data() }
        guard !data.isEmpty else { return nil }
        // One spare byte so that output longer than declared is noticed instead of silently cut.
        var output = [UInt8](repeating: 0, count: size + 1)
        let written = output.withUnsafeMutableBufferPointer { destination in
            data.withUnsafeBytes { source -> Int in
                guard let input = source.bindMemory(to: UInt8.self).baseAddress,
                    let target = destination.baseAddress
                else { return 0 }
                return compression_decode_buffer(
                    target, destination.count, input, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { return nil }
        return Data(output[0..<size])
    }

    /// A zlib stream (RFC 1950): two header bytes, DEFLATE data, Adler-32 trailer.
    static func zlib(_ data: Data, size: Int) -> Data? {
        guard data.count > 2 else { return size == 0 ? Data() : nil }
        let bytes = [UInt8](data.prefix(2))
        guard bytes[0] & 0x0F == 8, (Int(bytes[0]) * 256 + Int(bytes[1])) % 31 == 0, bytes[1] & 0x20 == 0
        else { return nil }
        return raw(Data(data.dropFirst(2)), size: size)
    }
}

/// CRC-32 with the zlib polynomial.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { state ^ 0xFFFF_FFFF }

    mutating func update(_ data: Data) {
        var crc = state
        Self.table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                for byte in bytes {
                    crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
                }
            }
        }
        state = crc
    }
}

extension Data {
    /// Little-endian integer at `offset` from the start; `nil` when out of range.
    func littleEndian(at offset: Int, bytes: Int) -> Int? {
        guard offset >= 0, bytes > 0, bytes <= 4, offset <= count - bytes else { return nil }
        var value = 0
        for index in 0..<bytes {
            value |= Int(self[startIndex + offset + index]) << (8 * index)
        }
        return value
    }
}
