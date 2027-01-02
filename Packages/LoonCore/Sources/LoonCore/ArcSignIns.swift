// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CommonCrypto
import CryptoKit
import Foundation

/// Reads the website sign-ins (cookies) each Arc profile keeps, for the one-click Arc import. Arc is built on
/// Chromium, which keeps cookies in `User Data/<profile>/Cookies` and encrypts each value with a key derived from a
/// password kept in the macOS login Keychain under "Arc Safe Storage". This type never reaches the Keychain: the app
/// hands it that password, read once with the person's Allow. See docs/import.md.
public enum ArcSignIns {
    /// The login Keychain item Arc keeps its cookie password in. Chromium names it "<product> Safe Storage"
    /// (`components/os_crypt/sync/keychain_password_mac.mm`); the public kooky cookie reader lists Arc's as this.
    public static let keychainService = "Arc Safe Storage"
    /// The cookie database version that puts the SHA-256 of the cookie's `host_key` before its value, inside the
    /// encryption (Chromium's `sqlite_persistent_cookie_store.cc`, version 24 of 2024-08-15).
    public static let hostHashVersion = 24
    /// Cookies read from one profile at most; Chromium itself keeps about 3,300.
    public static let maximumCookiesPerProfile = 20_000

    public enum SameSite: Hashable, Sendable {
        /// No attribute: the browser's default applies.
        case unspecified
        /// `SameSite=None`.
        case none
        case lax
        case strict

        /// Chromium's stored `samesite` value; its deprecated 3 (extended) means unspecified, as in Chromium.
        init(chromium value: Int) {
            switch value {
            case 0: self = .none
            case 1: self = .lax
            case 2: self = .strict
            default: self = .unspecified
            }
        }
    }

    public struct Cookie: Hashable, Sendable {
        public var name: String
        public var value: String
        /// Chromium's `host_key`: `.example.com` for a cookie its domain's subdomains share, `example.com` for one
        /// only that host gets.
        public var domain: String
        public var path: String
        /// Nil for a cookie that lasts only until the browser quits.
        public var expires: Date?
        public var isSecure: Bool
        public var isHTTPOnly: Bool
        public var sameSite: SameSite

        public init(name: String, value: String, domain: String, path: String, expires: Date?, isSecure: Bool,
                    isHTTPOnly: Bool, sameSite: SameSite) {
            self.name = name
            self.value = value
            self.domain = domain
            self.path = path
            self.expires = expires
            self.isSecure = isSecure
            self.isHTTPOnly = isHTTPOnly
            self.sameSite = sameSite
        }

        /// The host the cookie belongs to, without the leading dot of a shared one.
        public var host: String { domain.hasPrefix(".") ? String(domain.dropFirst()) : domain }
    }

    /// One profile's sign-ins.
    public struct ProfileCookies: Hashable, Sendable {
        public var cookies: [Cookie] = []
        /// Rows past their expiry, left out.
        public var expired = 0
        /// Rows whose value did not decrypt, failed its host check or is not text, left out.
        public var unreadable = 0
        /// Rows only one top-level site may use (partitioned), which a WebKit cookie cannot express, left out.
        public var partitioned = 0
        /// Rows past `maximumCookiesPerProfile`, left out.
        public var overLimit = 0
        /// Google's sign-in rows, left in Arc unread (see `staysInArc`).
        public var leftInArc = 0
    }

    /// Everything read from Arc's profiles.
    public struct Read: Hashable, Sendable {
        public var profiles: [ArcSidebarImport.ArcProfile: ProfileCookies] = [:]
        /// Cookie files that were there but could not be read, such as one in a form Loon does not know.
        public var unreadableFiles: [String] = []
    }

    /// The 16-byte AES key Chromium derives from the Keychain password, held in one buffer that is wiped when the key
    /// is released; `withBytes` lends that buffer without copying it.
    public final class Key: @unchecked Sendable {
        private var storage: [UInt8]

        /// Derives the key from the Keychain password: PBKDF2 with HMAC-SHA1, salt "saltysalt", 1003 rounds, 128
        /// bits (Chromium's `components/os_crypt/sync/os_crypt_mac.mm`). Nil only if CommonCrypto fails.
        public init?(password: Data) {
            var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
            let salt = Array("saltysalt".utf8)
            let status = password.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), raw.bindMemory(to: CChar.self).baseAddress, raw.count,
                                     salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
            }
            guard status == kCCSuccess else { return nil }
            storage = key
        }

        deinit { Self.wipe(&storage) }

        func withBytes<T>(_ body: (UnsafeRawBufferPointer) -> T) -> T { storage.withUnsafeBytes(body) }

        static func wipe(_ bytes: inout [UInt8]) {
            bytes.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = memset_s(base, raw.count, 0, raw.count)
            }
        }
    }

    /// Whether a cookie for `host` stays in Arc: Google's and YouTube's, on any of their country domains
    /// (`google.com`, `mail.google.com`, `google.co.uk`, `youtube.com`). Google ends a sign-in it sees used by two
    /// browsers at once, so a copy used in Loon while Arc stays open signs the person out of Google in Arc; a
    /// real-Arc run showed exactly that. The country part is one label of two or three letters (`com`, `de`), or
    /// `co` or `com` and a country (`co.uk`, `com.au`), so another site's `google.cnn.com` still comes over.
    public static func staysInArc(host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: true)
        guard let index = labels.lastIndex(where: { $0 == "google" || $0 == "youtube" }) else { return false }
        let suffix = Array(labels[(index + 1)...])
        guard (1...2).contains(suffix.count), suffix.allSatisfy({ (2...3).contains($0.count) }) else { return false }
        return suffix.count == 1 || suffix[0] == "co" || suffix[0] == "com"
    }

    /// The cookie file, relative to Arc's folder, of `profile`.
    public static func cookiesFile(_ profile: ArcSidebarImport.ArcProfile) -> String { "User Data/\(profile.directory)/Cookies" }

    /// Reads each of `profiles`' cookie files under Arc's folder `root`, decrypting with `key`. Each file (with its
    /// write-ahead log or journal) is copied into `scratch` and read from the copy, which is then deleted, because
    /// Arc may hold the original open. Rows that expired by `now` are left out, and Google's sign-ins stay in Arc unread. A profile with no cookie file is
    /// left out; one that cannot be read is named in `unreadableFiles`.
    public static func read(folder root: URL, profiles: [ArcSidebarImport.ArcProfile], key: Key, scratch: URL, now: Date = Date(),
                            access: ArcSidebarImport.FileAccess = .disk) -> Read {
        var result = Read()
        for profile in Set(profiles).sorted(by: { $0.directory < $1.directory })
        where ArcSidebarImport.isPlainFolderName(profile.directory) {
            let path = cookiesFile(profile)
            do {
                if let cookies = try readCookies(root.appending(path: path), key: key, scratch: scratch, now: now, access: access) {
                    result.profiles[profile] = cookies
                }
            } catch {
                result.unreadableFiles.append(path)
            }
        }
        return result
    }

    static func readCookies(_ url: URL, key: Key, scratch: URL, now: Date, access: ArcSidebarImport.FileAccess) throws -> ProfileCookies? {
        try readCopy(of: url, prefix: "arc-cookies-", scratch: scratch, access: access) { database in
            try readCookies(database, key: key, now: now)
        }
    }

    /// The name prefixes of the folders the Arc import copies Arc's databases into, for `removeLeftoverCopies`.
    static let copyPrefixes = ["arc-cookies-", "arc-logins-", "arc-history-"]

    /// Deletes copies of Arc's cookie, password and history files that a read left in `scratch` when Loon quit or crashed
    /// before it ended; at launch, while no read is under way.
    public static func removeLeftoverCopies(in scratch: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path(percentEncoded: false))) ?? []
        for name in names where copyPrefixes.contains(where: name.hasPrefix) {
            try? FileManager.default.removeItem(at: scratch.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// `body` run on a copy of the database `url` (with its write-ahead log or journal) made in a folder of its own
    /// in `scratch`, which is deleted after, because Arc may hold the original open; nil when there is no such file.
    static func readCopy<T>(of url: URL, prefix: String, scratch: URL, access: ArcSidebarImport.FileAccess,
                            _ body: (Database) throws -> T) throws -> T? {
        guard try access.size(url) != nil else { return nil }
        let folder = scratch.appending(path: "\(prefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: url.lastPathComponent)
        try access.copy(url, copy)
        for suffix in ["-wal", "-journal"] {
            let side = URL(filePath: url.path(percentEncoded: false) + suffix)
            if try access.size(side) != nil { try access.copy(side, URL(filePath: copy.path(percentEncoded: false) + suffix)) }
        }
        let database = try Database(path: copy.path(percentEncoded: false), busyTimeoutMilliseconds: 0)
        defer { database.close() }
        return try body(database)
    }

    static func readCookies(_ database: Database, key: Key, now: Date) throws -> ProfileCookies {
        let version = try database.query("SELECT value FROM meta WHERE key = 'version'") { s throws(CoreError) in Int(s.text(0)) ?? 0 }
            .first ?? 0
        let hashesHost = version >= hostHashVersion
        let hasPartitionColumn = try database.query("SELECT 1 FROM pragma_table_info('cookies') WHERE name = 'top_frame_site_key'") {
            _ throws(CoreError) in true
        }.isEmpty == false
        let partition = hasPartitionColumn ? "top_frame_site_key" : "''"
        let rows = try database.query("""
            SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite, \(partition)
            FROM cookies ORDER BY host_key, name, path
            """) { s throws(CoreError) in
            (host: s.text(0), name: s.text(1), value: s.text(2), encrypted: s.blob(3), path: s.text(4), expires: s.int(5),
             secure: s.bool(6), httpOnly: s.bool(7), sameSite: s.int(8), partition: s.text(9))
        }
        var result = ProfileCookies()
        for row in rows {
            if !row.partition.isEmpty { result.partitioned += 1; continue }
            if staysInArc(host: row.host) { result.leftInArc += 1; continue }
            // Chromium's time: microseconds since 1601; 0 for a cookie that ends with the session.
            let expires = row.expires > 0 ? ArcSidebarImport.chromiumDate(microseconds: row.expires) : nil
            if let expires, expires <= now { result.expired += 1; continue }
            let value: String
            if row.encrypted.isEmpty {
                value = row.value
            } else if let decrypted = decrypt(row.encrypted, key: key, host: row.host, hashesHost: hashesHost) {
                value = decrypted
            } else {
                result.unreadable += 1
                continue
            }
            guard !row.host.isEmpty, !row.name.isEmpty || !value.isEmpty else { result.unreadable += 1; continue }
            guard result.cookies.count < maximumCookiesPerProfile else { result.overLimit += 1; continue }
            result.cookies.append(Cookie(name: row.name, value: value, domain: row.host, path: row.path.isEmpty ? "/" : row.path,
                                         expires: expires, isSecure: row.secure, isHTTPOnly: row.httpOnly,
                                         sameSite: SameSite(chromium: row.sameSite)))
        }
        return result
    }

    /// A cookie value Chromium encrypted on macOS: "v10", then AES-128-CBC with an IV of 16 spaces and PKCS#7
    /// padding. From database version 24 the plaintext starts with the SHA-256 of the cookie's `host_key`, which
    /// must match and is removed. Nil when it does not decrypt, fails that check or is not UTF-8.
    static func decrypt(_ encrypted: Data, key: Key, host: String = "", hashesHost: Bool) -> String? {
        let prefix = Data("v10".utf8)
        guard encrypted.count > prefix.count, encrypted.prefix(prefix.count) == prefix else { return nil }
        let cipher = Data(encrypted.dropFirst(prefix.count))
        guard cipher.count % kCCBlockSizeAES128 == 0 else { return nil }
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var plain = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        defer { Key.wipe(&plain) }
        var written = 0
        let status = key.withBytes { keyBytes in
            cipher.withUnsafeBytes { input in
                CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, keyBytes.count, iv, input.baseAddress, input.count,
                        &plain, plain.count, &written)
            }
        }
        guard status == kCCSuccess else { return nil }
        var start = 0
        if hashesHost {
            let hash = Array(SHA256.hash(data: Data(host.utf8)))
            guard written >= hash.count, Array(plain[0..<hash.count]) == hash else { return nil }
            start = hash.count
        }
        return String(bytes: plain[start..<written], encoding: .utf8)
    }
}
