// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Compression
import Foundation

/// Builds ZIP archives byte by byte, including deliberately malicious ones.
struct ZipBuilder {
    struct Entry {
        var name: String
        var data: Data
        var deflate = true
        /// Unix mode stored in the external attributes, for example `0o100644` or `0o120777` for a symlink.
        var mode: UInt32 = 0o100644
        /// Overrides for lying headers.
        var declaredSize: Int?
        var declaredCRC: UInt32?
        var localName: String?
    }

    var entries: [Entry] = []

    mutating func add(_ name: String, _ string: String, deflate: Bool = true, mode: UInt32 = 0o100644) {
        entries.append(Entry(name: name, data: Data(string.utf8), deflate: deflate, mode: mode))
    }

    mutating func add(_ entry: Entry) {
        entries.append(entry)
    }

    /// Adds every file under `directory`, prefixed with `prefix`.
    mutating func addDirectory(_ directory: URL, prefix: String = "") throws {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let url as URL in files where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            let relative = String(url.standardizedFileURL.path.dropFirst(directory.standardizedFileURL.path.count + 1))
            entries.append(Entry(name: prefix + relative, data: try Data(contentsOf: url)))
        }
    }

    func build() -> Data {
        var archive = Data()
        var central = Data()
        for entry in entries {
            let payload = entry.deflate ? Self.deflate(entry.data) : entry.data
            let crc = entry.declaredCRC ?? Self.crc32(entry.data)
            let size = UInt32(entry.declaredSize ?? entry.data.count)
            let method: UInt16 = entry.deflate ? 8 : 0
            let offset = UInt32(archive.count)
            let name = Data(entry.name.utf8)
            let localName = Data((entry.localName ?? entry.name).utf8)

            archive.append(le32(0x0403_4b50))
            archive.append(le16(20)); archive.append(le16(0x0800)); archive.append(le16(method))
            archive.append(le16(0)); archive.append(le16(0))
            archive.append(le32(crc)); archive.append(le32(UInt32(payload.count))); archive.append(le32(size))
            archive.append(le16(UInt16(localName.count))); archive.append(le16(0))
            archive.append(localName)
            archive.append(payload)

            central.append(le32(0x0201_4b50))
            central.append(le16(0x031E)) // made by Unix, spec 3.0
            central.append(le16(20)); central.append(le16(0x0800)); central.append(le16(method))
            central.append(le16(0)); central.append(le16(0))
            central.append(le32(crc)); central.append(le32(UInt32(payload.count))); central.append(le32(size))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0))
            central.append(le32(entry.mode << 16))
            central.append(le32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        archive.append(le32(0x0605_4b50))
        archive.append(le16(0)); archive.append(le16(0))
        archive.append(le16(UInt16(entries.count))); archive.append(le16(UInt16(entries.count)))
        archive.append(le32(UInt32(central.count))); archive.append(le32(centralOffset))
        archive.append(le16(0))
        return archive
    }

    func write(to url: URL) throws {
        try build().write(to: url)
    }

    static func deflate(_ data: Data) -> Data {
        let capacity = data.count + 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        let written = data.withUnsafeBytes { source in
            compression_encode_buffer(buffer, capacity, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
        }
        return Data(bytes: buffer, count: written)
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}
