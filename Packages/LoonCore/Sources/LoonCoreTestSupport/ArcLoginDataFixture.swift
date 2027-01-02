// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3

/// An invented Arc `Login Data` database, with Chromium's `logins` table as it is on macOS (see docs/import.md): each
/// password "v10" plus AES-128-CBC under a key made from `ArcCookiesFixture.password`. Every site, name and password is
/// made up; no real Keychain item or Arc data is used. Shared by LoonCore's and the browser's tests.
public struct ArcLoginDataFixture {
    public struct Row {
        public var address: String
        public var user: String
        /// Stored encrypted, unless `rawPassword` is set.
        public var password: String
        /// Overrides the stored bytes, for rows that must not decrypt or that hold none.
        public var rawPassword: Data?
        public var never = false
        /// Chromium's `scheme`: 0 for a web page's form, 1 to 3 for HTTP authentication.
        public var scheme = 0
        /// Microseconds since 1601; a later row is newer.
        public var created: Int
        /// When the password last changed, microseconds since 1601; 0 for never, as Chromium keeps it.
        public var modified: Int

        public init(address: String, user: String, password: String, rawPassword: Data? = nil, never: Bool = false,
                    scheme: Int = 0, created: Int = 13_000_000_000_000_000, modified: Int = 0) {
            self.address = address
            self.user = user
            self.password = password
            self.rawPassword = rawPassword
            self.never = never
            self.scheme = scheme
            self.created = created
            self.modified = modified
        }

        /// A never-save row, which Chromium keeps with an empty name and password.
        public static func never(_ address: String) -> Row { Row(address: address, user: "", password: "", rawPassword: Data(), never: true) }
    }

    public var rows: [Row]
    public var password = ArcCookiesFixture.password

    public init(rows: [Row]) { self.rows = rows }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, """
            CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
            INSERT INTO meta VALUES ('version', '41');
            CREATE TABLE logins (origin_url VARCHAR NOT NULL, action_url VARCHAR, username_element VARCHAR,
              username_value VARCHAR, password_element VARCHAR, password_value BLOB, submit_element VARCHAR,
              signon_realm VARCHAR NOT NULL, date_created INTEGER NOT NULL, blacklisted_by_user INTEGER NOT NULL,
              scheme INTEGER NOT NULL, password_type INTEGER, times_used INTEGER, form_data BLOB, display_name VARCHAR,
              icon_url VARCHAR, federation_url VARCHAR, skip_zero_click INTEGER, generation_upload_status INTEGER,
              possible_username_pairs BLOB, id INTEGER PRIMARY KEY AUTOINCREMENT, date_last_used INTEGER NOT NULL DEFAULT 0,
              moving_blocked_for BLOB, date_password_modified INTEGER NOT NULL DEFAULT 0,
              UNIQUE (origin_url, username_element, username_value, password_element, signon_realm));
            """, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
            INSERT INTO logins (origin_url, action_url, username_element, username_value, password_element, password_value,
              submit_element, signon_realm, date_created, blacklisted_by_user, scheme, date_password_modified)
              VALUES (?, ?, 'email', ?, 'pass', ?, '', ?, ?, ?, ?, ?)
            """, -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_reset(statement)
            let stored = row.rawPassword ?? ArcCookiesFixture.encrypt(Data(row.password.utf8), password: password)
            sqlite3_bind_text(statement, 1, row.address, -1, transient)
            sqlite3_bind_text(statement, 2, row.address, -1, transient)
            sqlite3_bind_text(statement, 3, row.user, -1, transient)
            // An empty Data has no base address, which SQLite would store as NULL.
            if stored.isEmpty {
                sqlite3_bind_zeroblob(statement, 4, 0)
            } else {
                _ = stored.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), transient) }
            }
            let realm = URL(string: row.address).flatMap { url in url.scheme.map { "\($0)://\(url.host() ?? "")/" } } ?? row.address
            sqlite3_bind_text(statement, 5, realm, -1, transient)
            sqlite3_bind_int64(statement, 6, Int64(row.created))
            sqlite3_bind_int64(statement, 7, row.never ? 1 : 0)
            sqlite3_bind_int64(statement, 8, Int64(row.scheme))
            sqlite3_bind_int64(statement, 9, Int64(row.modified))
            guard sqlite3_step(statement) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
