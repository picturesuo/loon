// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the passwords each Arc profile saved, for Loon's own password manager. Arc is built on Chromium, which keeps
/// them in `User Data/<profile>/Login Data`, table `logins`, each password encrypted as Arc's cookies are, with the
/// same key (`ArcSignIns.Key`). This type never reaches the Keychain, and leaves Arc's files as they are. See
/// docs/import.md.
public enum ArcPasswords {
    public struct Login: Hashable, Sendable {
        /// Chromium's `origin_url`: the address of the page the sign-in form was on, which may carry a path.
        public var address: String
        public var user: String
        public var password: String

        public init(address: String, user: String, password: String) {
            self.address = address
            self.user = user
            self.password = password
        }
    }

    /// One profile's passwords.
    public struct ProfileLogins: Hashable, Sendable {
        /// Newest first, by when the password was last changed.
        public var logins: [Login] = []
        /// The addresses of pages Arc was told never to save a password for (`blacklisted_by_user`).
        public var never: [String] = []
        /// Rows whose password did not decrypt or is not text, left out.
        public var unreadable = 0
        /// Rows with a password of a kind other than a web page's form (HTTP authentication), which no form fill
        /// reaches, left out.
        public var notForms = 0

        /// Rows with no password, such as a sign-in through another site: nothing to bring, so not counted.
        public var isEmpty: Bool { logins.isEmpty && never.isEmpty && unreadable == 0 && notForms == 0 }
    }

    public struct Read: Hashable, Sendable {
        /// Profiles whose file holds no row are left out.
        public var profiles: [ArcSidebarImport.ArcProfile: ProfileLogins] = [:]
        /// Password files that were there but could not be read.
        public var unreadableFiles: [String] = []
    }

    /// The password file, relative to Arc's folder, of `profile`.
    public static func loginDataFile(_ profile: ArcSidebarImport.ArcProfile) -> String { "User Data/\(profile.directory)/Login Data" }

    /// Reads each of `profiles`' password files under Arc's folder `root`, decrypting with `key`, from a copy made in
    /// `scratch` and deleted after, as `ArcSignIns.read` does.
    public static func read(folder root: URL, profiles: [ArcSidebarImport.ArcProfile], key: ArcSignIns.Key, scratch: URL,
                            access: ArcSidebarImport.FileAccess = .disk) -> Read {
        var result = Read()
        for profile in Set(profiles).sorted(by: { $0.directory < $1.directory })
        where ArcSidebarImport.isPlainFolderName(profile.directory) {
            let path = loginDataFile(profile)
            do {
                let logins = try ArcSignIns.readCopy(of: root.appending(path: path), prefix: "arc-logins-", scratch: scratch,
                                                     access: access) { database in try readLogins(database, key: key) }
                if let logins, !logins.isEmpty { result.profiles[profile] = logins }
            } catch {
                result.unreadableFiles.append(path)
            }
        }
        return result
    }

    static func readLogins(_ database: Database, key: ArcSignIns.Key) throws -> ProfileLogins {
        // Chromium keeps `date_created` when a password changes and sets `date_password_modified`, which is 0 for a row
        // whose password change was never dated, so the newest password of a sign-in is the one changed last.
        let hasModified = try database.query("SELECT 1 FROM pragma_table_info('logins') WHERE name = 'date_password_modified'") {
            _ throws(CoreError) in true
        }.isEmpty == false
        let changed = hasModified ? "CASE WHEN date_password_modified > 0 THEN date_password_modified ELSE date_created END" : "date_created"
        // `scheme` 0 is a web page's form; 1 to 3 are HTTP authentication, which no form fill reaches.
        let rows = try database.query("""
            SELECT origin_url, username_value, password_value, blacklisted_by_user, scheme FROM logins
            ORDER BY \(changed) DESC, id DESC
            """) { s throws(CoreError) in
            (address: s.text(0), user: s.text(1), password: s.blob(2), never: s.bool(3), scheme: s.int(4))
        }
        var result = ProfileLogins()
        for row in rows {
            if row.never {
                result.never.append(row.address)
                continue
            }
            guard !row.password.isEmpty else { continue }
            guard row.scheme == 0 else { result.notForms += 1; continue }
            guard let password = ArcSignIns.decrypt(row.password, key: key, hashesHost: false), !password.isEmpty else {
                result.unreadable += 1
                continue
            }
            result.logins.append(Login(address: row.address, user: row.user, password: password))
        }
        return result
    }
}
