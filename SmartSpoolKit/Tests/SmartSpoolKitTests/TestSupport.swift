import Compression
import Foundation
@testable import SmartSpoolKit

/// Holds every folder this test run creates; deleted when the test process exits.
private let testRunDirectory: URL = {
    atexit { try? FileManager.default.removeItem(at: testRunDirectory) }
    return FileManager.default.temporaryDirectory
        .appendingPathComponent("SmartSpoolTests-\(UUID().uuidString)", isDirectory: true)
}()

/// A new, empty folder. Tests need not delete it: it goes when the run ends, pass or fail.
func makeTempDirectory() throws -> URL {
    let url = testRunDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeFile(_ data: Data, _ name: String, in directory: URL? = nil) throws -> URL {
    let url = try (directory ?? makeTempDirectory()).appendingPathComponent(name)
    try data.write(to: url)
    return url
}

func writeFile(_ text: String, _ name: String, in directory: URL? = nil) throws -> URL {
    try writeFile(Data(text.utf8), name, in: directory)
}

func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
}

// MARK: - Independent encoders for building fixtures

extension Data {
    mutating func appendLE(_ value: Int, _ bytes: Int) {
        for index in 0..<bytes { append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
    }
}

/// Bit-by-bit CRC-32, deliberately unlike the table-driven one under test.
func referenceCRC32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    }
    return ~crc
}

func rawDeflate(_ data: Data) -> Data {
    var output = [UInt8](repeating: 0, count: data.count * 2 + 1024)
    let written = output.withUnsafeMutableBufferPointer { destination in
        data.withUnsafeBytes { source in
            compression_encode_buffer(
                destination.baseAddress!, destination.count, source.bindMemory(to: UInt8.self).baseAddress!,
                source.count, nil, COMPRESSION_ZLIB)
        }
    }
    return Data(output[0..<written])
}

func zlibWrapped(_ data: Data) -> Data {
    var a: UInt32 = 1
    var b: UInt32 = 0
    for byte in data {
        a = (a + UInt32(byte)) % 65_521
        b = (b + a) % 65_521
    }
    var result = Data([0x78, 0x9C]) + rawDeflate(data)
    let adler = b << 16 | a
    for shift in [24, 16, 8, 0] { result.append(UInt8(truncatingIfNeeded: adler >> UInt32(shift))) }
    return result
}

struct BGBlock {
    var type: Int
    var compression: Int
    var payload: Data
    var thumbnail = false

    static func metadata(_ type: Int, _ text: String, compression: Int = 0) -> BGBlock {
        BGBlock(type: type, compression: compression, payload: Data(text.utf8))
    }
}

func makeBGCode(_ blocks: [BGBlock], checksum: Int = 1) -> Data {
    var file = Data("GCDE".utf8)
    file.appendLE(1, 4)
    file.appendLE(checksum, 2)
    for block in blocks {
        let stored = block.compression == 1 ? zlibWrapped(block.payload) : block.payload
        var bytes = Data()
        bytes.appendLE(block.type, 2)
        bytes.appendLE(block.compression, 2)
        bytes.appendLE(block.payload.count, 4)
        if block.compression != 0 { bytes.appendLE(stored.count, 4) }
        if block.type == 5 {
            bytes.appendLE(0, 2)
            bytes.appendLE(16, 2)
            bytes.appendLE(16, 2)
        } else {
            bytes.appendLE(0, 2)
        }
        bytes.append(stored)
        if checksum == 1 { bytes.appendLE(Int(referenceCRC32(bytes)), 4) }
        file.append(bytes)
    }
    return file
}

/// A zip archive from (path, contents) pairs, deflating every other entry.
/// The reader does not check CRCs, and computing them dominates the time for very large entries.
func makeZip(_ files: [(String, String)], checksums: Bool = true) -> Data {
    var archive = Data()
    var directory = Data()
    for (index, (path, text)) in files.enumerated() {
        let contents = Data(text.utf8)
        let method = index % 2 == 0 ? 8 : 0
        let stored = method == 8 ? rawDeflate(contents) : contents
        let offset = archive.count
        let crc = checksums ? Int(referenceCRC32(contents)) : 0
        archive.appendLE(0x0403_4B50, 4)
        archive.appendLE(20, 2)
        archive.appendLE(0, 2)
        archive.appendLE(method, 2)
        archive.appendLE(0, 4)
        archive.appendLE(crc, 4)
        archive.appendLE(stored.count, 4)
        archive.appendLE(contents.count, 4)
        archive.appendLE(path.utf8.count, 2)
        archive.appendLE(0, 2)
        archive.append(Data(path.utf8))
        archive.append(stored)

        directory.appendLE(0x0201_4B50, 4)
        directory.appendLE(20, 2)
        directory.appendLE(20, 2)
        directory.appendLE(0, 2)
        directory.appendLE(method, 2)
        directory.appendLE(0, 4)
        directory.appendLE(crc, 4)
        directory.appendLE(stored.count, 4)
        directory.appendLE(contents.count, 4)
        directory.appendLE(path.utf8.count, 2)
        directory.appendLE(0, 2)
        directory.appendLE(0, 2)
        directory.appendLE(0, 2)
        directory.appendLE(0, 2)
        directory.appendLE(0, 4)
        directory.appendLE(offset, 4)
        directory.append(Data(path.utf8))
    }
    let start = archive.count
    archive.append(directory)
    archive.appendLE(0x0605_4B50, 4)
    archive.appendLE(0, 4)
    archive.appendLE(files.count, 2)
    archive.appendLE(files.count, 2)
    archive.appendLE(directory.count, 4)
    archive.appendLE(start, 4)
    archive.appendLE(0, 2)
    return archive
}
