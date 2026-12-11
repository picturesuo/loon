// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CommonCrypto
import CryptoKit
import Foundation
import SQLite3

/// An invented Arc `Cookies` database, written the way Chromium writes one on macOS (see docs/import.md): each
/// value "v10" plus AES-128-CBC under a key made from `password`, and from version 24 the SHA-256 of the row's host
/// before the value. The password is made up; no real Keychain item or Arc data is used. Shared by LoonCore's and the
/// browser's tests.
public struct ArcCookiesFixture {
    public static let password = Data("loon-test-safe-storage-password".utf8)

    public struct Row {
        public var host: String
        public var name: String
        public var path = "/"
        /// Stored encrypted, unless `plainValue` is set.
        public var value: String
        public var plainValue = false
        /// Overrides the encrypted bytes, for rows that must not decrypt.
        public var rawEncrypted: Data?
        /// Hash this host instead of the row's own, for a value moved from another host.
        public var hashedHost: String?
        /// Microseconds since 1601; 0 for a session cookie.
        public var expires: Int
        public var secure = false
        public var httpOnly = false
        public var sameSite = -1
        public var partition = ""

        public init(host: String, name: String, path: String = "/", value: String, plainValue: Bool = false,
                    rawEncrypted: Data? = nil, hashedHost: String? = nil, expires: Int, secure: Bool = false,
                    httpOnly: Bool = false, sameSite: Int = -1, partition: String = "") {
            self.host = host
            self.name = name
            self.path = path
            self.value = value
            self.plainValue = plainValue
            self.rawEncrypted = rawEncrypted
            self.hashedHost = hashedHost
            self.expires = expires
            self.secure = secure
            self.httpOnly = httpOnly
            self.sameSite = sameSite
            self.partition = partition
        }
    }

    public var version: Int
    public var rows: [Row]
    /// Whether the table has Chromium's `top_frame_site_key` column, which older databases lack.
    public var hasPartitionColumn = true
    public var password = ArcCookiesFixture.password

    public init(version: Int, rows: [Row], hasPartitionColumn: Bool = true) {
        self.version = version
        self.rows = rows
        self.hasPartitionColumn = hasPartitionColumn
    }

    /// Microseconds since 1601 for `date`.
    public static func chromium(_ date: Date) -> Int { Int((date.timeIntervalSince1970 + 11_644_473_600) * 1_000_000) }

    static func key(_ password: Data) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 16)
        let salt = Array("saltysalt".utf8)
        _ = password.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), raw.bindMemory(to: CChar.self).baseAddress, raw.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        return key
    }

    public static func encrypt(_ plain: Data, password: Data) -> Data {
        let key = key(password)
        let iv = [UInt8](repeating: 0x20, count: 16)
        var out = [UInt8](repeating: 0, count: plain.count + 16)
        var written = 0
        _ = plain.withUnsafeBytes { input in
            CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv,
                    input.baseAddress, input.count, &out, out.count, &written)
        }
        return Data("v10".utf8) + Data(out.prefix(written))
    }

    public func encrypted(_ row: Row) -> Data {
        if let raw = row.rawEncrypted { return raw }
        var plain = Data(row.value.utf8)
        if version >= 24 { plain = Data(SHA256.hash(data: Data((row.hashedHost ?? row.host).utf8))) + plain }
        return Self.encrypt(plain, password: password)
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        let partition = hasPartitionColumn ? "top_frame_site_key TEXT NOT NULL," : ""
        sqlite3_exec(db, """
            CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
            INSERT INTO meta VALUES ('version', '\(version)');
            CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, \(partition) name TEXT NOT NULL,
              value TEXT NOT NULL, encrypted_value BLOB NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL,
              is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL,
              has_expires INTEGER NOT NULL, is_persistent INTEGER NOT NULL, priority INTEGER NOT NULL, samesite INTEGER NOT NULL);
            """, nil, nil, nil)
        let columns = hasPartitionColumn ? "?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 1, ?" : "?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 1, ?"
        var statement: OpaquePointer?
        let names = hasPartitionColumn
            ? "creation_utc, host_key, top_frame_site_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, last_access_utc, has_expires, is_persistent, priority, samesite"
            : "creation_utc, host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, last_access_utc, has_expires, is_persistent, priority, samesite"
        guard sqlite3_prepare_v2(db, "INSERT INTO cookies (\(names)) VALUES (\(columns))", -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, row) in rows.enumerated() {
            sqlite3_reset(statement)
            var column: Int32 = 1
            func int(_ value: Int) { sqlite3_bind_int64(statement, column, Int64(value)); column += 1 }
            func text(_ value: String) { sqlite3_bind_text(statement, column, value, -1, transient); column += 1 }
            func blob(_ value: Data) {
                // An empty Data has no base address, which SQLite would store as NULL.
                if value.isEmpty { sqlite3_bind_zeroblob(statement, column, 0); column += 1; return }
                _ = value.withUnsafeBytes { sqlite3_bind_blob(statement, column, $0.baseAddress, Int32($0.count), transient) }
                column += 1
            }
            int(13_000_000_000_000_000 + index)
            text(row.host)
            if hasPartitionColumn { text(row.partition) }
            text(row.name)
            text(row.plainValue ? row.value : "")
            blob(row.plainValue ? Data() : encrypted(row))
            text(row.path)
            int(row.expires)
            int(row.secure ? 1 : 0)
            int(row.httpOnly ? 1 : 0)
            int(row.expires > 0 ? 1 : 0)
            int(row.expires > 0 ? 1 : 0)
            int(row.sameSite)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
