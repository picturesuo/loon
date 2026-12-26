// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Compression
import Foundation

/// A deliberately small ZIP reader for extension archives.
///
/// It reads the central directory, supports only stored and DEFLATE entries,
/// and refuses encryption, ZIP64, symbolic links and anything whose local
/// header disagrees with the central directory. Every entry is decompressed
/// with a hard output cap and checked against its declared size and CRC-32,
/// so a lying header cannot expand past the import limits.
struct ZipReader {
    struct Entry {
        var path: String
        var isDirectory: Bool
        var method: UInt16
        var crc32: UInt32
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    let data: Data
    let entries: [Entry]

    init(data: Data, maxEntries: Int) throws(ExtensionImportError) {
        self.data = data
        entries = try Self.readCentralDirectory(data, maxEntries: maxEntries)
    }

    /// Returns the entry's bytes, failing if they exceed `limit` or do not match the directory record.
    func contents(of entry: Entry, limit: Int) throws(ExtensionImportError) -> Data {
        guard entry.uncompressedSize <= limit else { throw .fileTooLarge(entry.path) }
        let local = entry.localHeaderOffset
        guard data.readUInt32(at: local) == 0x0403_4b50 else { throw .malformedArchive("bad local header for \(entry.path)") }
        guard let nameLength = data.readUInt16(at: local + 26), let extraLength = data.readUInt16(at: local + 28) else {
            throw .malformedArchive("truncated local header for \(entry.path)")
        }
        let nameStart = local + 30
        guard let localName = data.slice(nameStart, Int(nameLength)),
              String(decoding: localName, as: UTF8.self) == entry.path
        else { throw .malformedArchive("local header name differs from directory for \(entry.path)") }
        let start = nameStart + Int(nameLength) + Int(extraLength)
        guard let compressed = data.slice(start, entry.compressedSize) else {
            throw .malformedArchive("truncated data for \(entry.path)")
        }

        let output: Data
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw .malformedArchive("stored size mismatch for \(entry.path)") }
            output = compressed
        case 8:
            output = try Self.inflate(compressed, expected: entry.uncompressedSize, path: entry.path)
        default:
            throw .unsupportedArchiveFeature("compression method \(entry.method) in \(entry.path)")
        }
        guard output.count == entry.uncompressedSize else { throw .malformedArchive("size mismatch for \(entry.path)") }
        guard CRC32.checksum(output) == entry.crc32 else { throw .malformedArchive("checksum mismatch for \(entry.path)") }
        return output
    }

    private static func readCentralDirectory(_ data: Data, maxEntries: Int) throws(ExtensionImportError) -> [Entry] {
        // The end-of-central-directory record is 22 bytes plus a comment of at most 65535 bytes.
        let minimumEnd = max(0, data.count - 22 - 0xFFFF)
        var eocd: Int?
        var cursor = data.count - 22
        while cursor >= minimumEnd {
            if data.readUInt32(at: cursor) == 0x0605_4b50 { eocd = cursor; break }
            cursor -= 1
        }
        guard let eocd else { throw .malformedArchive("missing end of central directory") }
        guard let disk = data.readUInt16(at: eocd + 4), let cdDisk = data.readUInt16(at: eocd + 6),
              let countOnDisk = data.readUInt16(at: eocd + 8), let count = data.readUInt16(at: eocd + 10),
              let cdSize = data.readUInt32(at: eocd + 12), let cdOffset = data.readUInt32(at: eocd + 16)
        else { throw .malformedArchive("truncated end of central directory") }
        guard disk == 0, cdDisk == 0, countOnDisk == count else { throw .unsupportedArchiveFeature("multi-disk archive") }
        guard count != 0xFFFF, cdSize != 0xFFFF_FFFF, cdOffset != 0xFFFF_FFFF else { throw .unsupportedArchiveFeature("ZIP64") }
        guard Int(count) <= maxEntries else { throw .tooManyEntries }
        guard Int(cdOffset) + Int(cdSize) <= eocd else { throw .malformedArchive("central directory out of bounds") }

        var entries: [Entry] = []
        var offset = Int(cdOffset)
        for _ in 0..<Int(count) {
            guard data.readUInt32(at: offset) == 0x0201_4b50,
                  let madeBy = data.readUInt16(at: offset + 4),
                  let flags = data.readUInt16(at: offset + 8),
                  let method = data.readUInt16(at: offset + 10),
                  let crc = data.readUInt32(at: offset + 16),
                  let compressedSize = data.readUInt32(at: offset + 20),
                  let uncompressedSize = data.readUInt32(at: offset + 24),
                  let nameLength = data.readUInt16(at: offset + 28),
                  let extraLength = data.readUInt16(at: offset + 30),
                  let commentLength = data.readUInt16(at: offset + 32),
                  let externalAttributes = data.readUInt32(at: offset + 38),
                  let localOffset = data.readUInt32(at: offset + 42),
                  let nameBytes = data.slice(offset + 46, Int(nameLength))
            else { throw .malformedArchive("bad central directory entry") }
            guard compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF, localOffset != 0xFFFF_FFFF else {
                throw .unsupportedArchiveFeature("ZIP64")
            }
            guard let name = String(bytes: nameBytes, encoding: .utf8) else { throw .unsafePath("<non-UTF-8 name>") }
            if flags & 0x0001 != 0 { throw .unsupportedArchiveFeature("encrypted entry \(name)") }

            // Unix-created archives keep the file mode in the high 16 bits of the external attributes.
            let hostSystem = madeBy >> 8
            let mode = externalAttributes >> 16
            let fileType = mode & 0o170000
            if hostSystem == 3, fileType == 0o120000 { throw .unsupportedEntryType(name) }
            if hostSystem == 3, fileType != 0, fileType != 0o100000, fileType != 0o040000 { throw .unsupportedEntryType(name) }

            let isDirectory = name.hasSuffix("/") || (hostSystem == 3 && fileType == 0o040000)
            entries.append(Entry(
                path: isDirectory ? String(name.dropLast(name.hasSuffix("/") ? 1 : 0)) : name,
                isDirectory: isDirectory,
                method: method,
                crc32: crc,
                compressedSize: Int(compressedSize),
                uncompressedSize: Int(uncompressedSize),
                localHeaderOffset: Int(localOffset)
            ))
            offset += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        return entries
    }

    private static func inflate(_ input: Data, expected: Int, path: String) throws(ExtensionImportError) -> Data {
        // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what ZIP method 8 stores.
        var output = Data()
        let chunkSize = 64 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { destination.deallocate() }
        var stream = compression_stream(dst_ptr: destination, dst_size: 0, src_ptr: UnsafePointer(destination), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw .malformedArchive("cannot initialize decompressor")
        }
        defer { compression_stream_destroy(&stream) }

        var failure: ExtensionImportError?
        input.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            stream.src_ptr = source.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(destination)
            stream.src_size = source.count
            while true {
                stream.dst_ptr = destination
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    // Stop as soon as the stream claims more than the directory declared.
                    if output.count + produced > expected { failure = .malformedArchive("\(path) inflates past its declared size"); return }
                    output.append(destination, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return
                case COMPRESSION_STATUS_OK:
                    if produced == 0, stream.src_size == 0 { failure = .malformedArchive("truncated deflate stream in \(path)"); return }
                default:
                    failure = .malformedArchive("corrupt deflate stream in \(path)")
                    return
                }
            }
        }
        if let failure { throw failure }
        return output
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    func slice(_ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset <= count - length else { return nil }
        let start = startIndex + offset
        return self[start..<(start + length)]
    }

    func readUInt16(at offset: Int) -> UInt16? {
        guard let bytes = slice(offset, 2) else { return nil }
        return bytes.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) }
    }

    func readUInt32(at offset: Int) -> UInt32? {
        guard let bytes = slice(offset, 4) else { return nil }
        return bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    }
}
