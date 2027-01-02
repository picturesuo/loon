// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Darwin
import Foundation
import Security

/// A name and password Loon keeps for one origin.
struct SavedPassword: Codable, Equatable, Identifiable {
    let id: UUID
    /// The origin it was sent from, `https://accounts.example.com` or `http://localhost:8080` (`PasswordOrigin.text`).
    var origin: String
    var user: String
    var password: String
    let created: Date
    var modified: Date

    /// Its origin's registrable domain, the site every page it may go to is on; nil for an origin Loon would not keep.
    var site: String? { PasswordOrigin(text: origin)?.site }
    /// The origin as a person reads it: the host, with the scheme and port only when they are not https's own.
    var shownOrigin: String { PasswordOrigin(text: origin)?.shown ?? origin }
}

/// A profile's saved passwords and the sites never to ask about, in `Passwords.sealed` beside `Passkeys.json` in the
/// profile's folder, which goes when the profile is deleted. The file is the JSON of `Contents` sealed with
/// AES-256-GCM under a key that only the profile's Keychain item holds (`PasswordKeys`), so a copy of the file alone
/// reads as noise, and the library's `Backups` (copies of the library file only) never hold it.
struct PasswordStore {
    /// Posted after a store's contents changed.
    static let changed = Notification.Name("LoonPasswordsChanged")
    static let fileName = "Passwords.sealed"
    /// Bound into every seal, so a file sealed for something else under the same key does not open as this one.
    private static let label = Data("Loon Passwords 1".utf8)

    struct Contents: Codable, Equatable {
        var version = 1
        var logins: [SavedPassword] = []
        /// Registrable domains whose sign-ins Loon never offers to save: Never for This Site.
        var never: Set<String> = []

        /// A login brought from another browser.
        struct Incoming: Equatable {
            var origin: PasswordOrigin
            var user: String
            var password: String
        }

        /// What `bringingIn` added, which `takingBack` removes.
        struct Brought: Equatable {
            var logins: Set<UUID> = []
            /// Sites put on the Never list that were not on it.
            var never: Set<String> = []
            /// Logins left as they were because one of the same site and user was already saved.
            var alreadySaved = 0
            /// The registrable domain of each login added.
            var sites: [String] = []
        }

        /// These contents with each of `logins` added, unless a login of the same site and user name was saved before
        /// or one of the same address and user name comes earlier in `logins` (which hold the newest first), and
        /// `never`'s sites joined to the Never list.
        func bringingIn(_ logins: [Incoming], never: Set<String>, now: Date) -> (Contents, Brought) {
            struct Account: Hashable {
                var place: String?
                var user: String
            }
            let saved = Set(self.logins.map { Account(place: $0.site, user: $0.user) })
            var arrived = Set<Account>()
            var contents = self
            var brought = Brought()
            for login in logins {
                let site = login.origin.site
                if saved.contains(Account(place: site, user: login.user)) {
                    brought.alreadySaved += 1
                    continue
                }
                guard arrived.insert(Account(place: login.origin.text, user: login.user)).inserted else { continue }
                let new = SavedPassword(id: UUID(), origin: login.origin.text, user: login.user, password: login.password,
                                        created: now, modified: now)
                contents.logins.append(new)
                brought.logins.insert(new.id)
                brought.sites.append(site)
            }
            brought.never = never.subtracting(contents.never)
            contents.never.formUnion(never)
            return (contents, brought)
        }

        /// These contents without the logins and Never sites `brought` added; everything else stays.
        func takingBack(_ brought: Brought) -> Contents {
            var contents = self
            contents.logins.removeAll { brought.logins.contains($0.id) }
            contents.never.subtract(brought.never)
            return contents
        }
    }

    let folder: URL
    /// The profile the key belongs to.
    let profile: UUID
    let keys: PasswordKeys

    var file: URL { folder.appending(path: Self.fileName, directoryHint: .notDirectory) }

    /// What the file holds; nothing when there is none, without asking for the key. A file that cannot be opened
    /// throws, so nothing is ever written over passwords Loon could not read.
    func contents() throws -> Contents {
        let sealed: Data
        do {
            sealed = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return Contents()
        }
        guard let key = try keys.key(profile, false) else { throw PasswordStoreError.noKey }
        let box = try AES.GCM.SealedBox(combined: sealed)
        let data = try AES.GCM.open(box, using: key, authenticating: Self.label)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let contents = try decoder.decode(Contents.self, from: data)
        guard contents.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return contents
    }

    /// Whether reading the file would wait on the Keychain: it is there and its key is not read yet. Then `readKey`
    /// first, off the main thread.
    var needsKey: Bool {
        !keys.isRead(profile) && FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    func readKey() async { await keys.read(profile) }

    /// The logins whose site is `site`, newest first.
    func logins(on site: String) throws -> [SavedPassword] {
        try contents().logins.filter { $0.site == site }.sorted { $0.modified > $1.modified }
    }

    /// Keeps `user` and `password` for `origin`, in place of the password an earlier login of the same name on the
    /// same origin had.
    func save(user: String, password: String, for origin: PasswordOrigin, now: Date = Date()) throws {
        try change { contents in
            if let index = contents.logins.firstIndex(where: { $0.origin == origin.text && $0.user == user }) {
                contents.logins[index].password = password
                contents.logins[index].modified = now
            } else {
                contents.logins.append(SavedPassword(id: UUID(), origin: origin.text, user: user, password: password,
                                                     created: now, modified: now))
            }
        }
    }

    /// Replaces the login with `login`'s id by `login`; throws `alreadySaved` when another login of its origin has its
    /// name, since two rows of one name in Loon's list could not be told apart.
    func update(_ login: SavedPassword, now: Date = Date()) throws {
        try change { contents in
            guard let index = contents.logins.firstIndex(where: { $0.id == login.id }) else { return }
            if contents.logins.contains(where: { $0.id != login.id && $0.origin == login.origin && $0.user == login.user }) {
                throw PasswordStoreError.alreadySaved
            }
            var changed = login
            changed.modified = now
            contents.logins[index] = changed
        }
    }

    func remove(_ id: UUID) throws {
        try change { $0.logins.removeAll { $0.id == id } }
    }

    /// Never for This Site, or with `false` taking a site off that list.
    func setNever(_ site: String, _ never: Bool = true) throws {
        try change { contents in
            if never { contents.never.insert(site) } else { contents.never.remove(site) }
        }
    }

    /// Adds `logins` brought from another browser and puts `never` on the Never list, in one write. See
    /// `Contents.bringingIn`.
    func bringIn(_ logins: [Contents.Incoming], never: Set<String>, now: Date = Date()) throws -> Contents.Brought {
        var brought = Contents.Brought()
        try change { contents in (contents, brought) = contents.bringingIn(logins, never: never, now: now) }
        return brought
    }

    /// Takes back what `bringIn` added, in one write: see `Contents.takingBack`.
    func takeBack(_ brought: Contents.Brought) throws {
        try change { $0 = $0.takingBack(brought) }
    }

    private func change(_ edit: (inout Contents) throws -> Void) throws {
        var contents = try contents()
        let before = contents
        try edit(&contents)
        guard contents != before else { return }
        try write(contents)
    }

    /// Sealed, then written beside the file and moved over it as `PasskeyStore` writes, so a crash leaves the old file
    /// or the new one. Only the person's own user account can read it, from the moment it is made.
    private func write(_ contents: Contents) throws {
        guard let key = try keys.key(profile, true) else { throw PasswordStoreError.noKey }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let sealed = try AES.GCM.seal(try encoder.encode(contents), using: key, authenticating: Self.label)
        guard let data = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard EaselStorage.isRealDirectory(folder) else { throw CocoaError(.fileWriteUnknown) }
        let new = folder.appending(path: ".Passwords-\(UUID().uuidString)", directoryHint: .notDirectory)
        let descriptor = open(new.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(new.path(percentEncoded: false), file.path(percentEncoded: false)) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

enum PasswordStoreError: LocalizedError {
    /// The file is there but its key is not: the Keychain item was deleted, or macOS refused it.
    case noKey
    /// Another login of the same origin has that name.
    case alreadySaved

    var errorDescription: String? {
        switch self {
        case .noKey: "The key to this profile’s passwords isn’t in your Keychain, or macOS didn’t give it to Loon."
        case .alreadySaved: "That account is already saved for this site."
        }
    }
}

/// Where each profile's password file key lives: one item for each profile, never one for each password, since
/// macOS shows any program an item's site and account names without asking.
struct PasswordKeys: Sendable {
    /// The profile's key; with `make`, a new one is made and kept when there is none. Nil when there is none.
    var key: @Sendable (_ profile: UUID, _ make: Bool) throws -> SymmetricKey?
    /// Deletes the profile's key, for a deleted profile. Having none is no error.
    var delete: @Sendable (_ profile: UUID) throws -> Void
    /// Asks the Keychain again next time for a key it refused before.
    var retry: @Sendable () -> Void = {}
    /// Whether `key` answers the profile at once, from what it already read or was refused.
    var isRead: @Sendable (_ profile: UUID) -> Bool = { _ in true }
    /// Reads the profile's key off the main thread, once however many callers wait, so that macOS's password box,
    /// which comes after each Loon update (see `keychain`), holds no window while it waits.
    var read: @Sendable (_ profile: UUID) async -> Void = { _ in }

    static let service = "Loon Passwords"

    /// Generic password items in `keychain`, or with nil in the login Keychain. The login Keychain ties an item to the
    /// exact build that made it (its partition is `cdhash:` and the build's hash, since Loon's certificate is not
    /// Apple's). So the first read by each later release, as by any other program, waits on macOS's box for the
    /// person's Mac password (or fails with errSecInteractionNotAllowed where no box may show); Always Allow there
    /// adds that build.
    static func keychain(_ keychain: SecKeychain? = nil) -> PasswordKeys {
        nonisolated(unsafe) let keychain = keychain
        @Sendable func query(_ profile: UUID) -> [CFString: Any] {
            var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                          kSecAttrAccount: profile.uuidString]
            if let keychain { query[kSecMatchSearchList] = [keychain] }
            return query
        }
        return PasswordKeys(key: { profile, make in
            var read = query(profile)
            read[kSecMatchLimit] = kSecMatchLimitOne
            read[kSecReturnData] = true
            var item: CFTypeRef?
            let found = SecItemCopyMatching(read as CFDictionary, &item)
            if found == errSecSuccess, let data = item as? Data, data.count == 32 { return SymmetricKey(data: data) }
            guard found == errSecItemNotFound else { throw PasswordKeyError(status: found) }
            guard make else { return nil }
            let key = SymmetricKey(size: .bits256)
            var add = query(profile)
            add.removeValue(forKey: kSecMatchSearchList)
            if let keychain { add[kSecUseKeychain] = keychain }
            add[kSecAttrLabel] = service
            add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            add[kSecValueData] = key.withUnsafeBytes { Data($0) }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw PasswordKeyError(status: added) }
            return key
        }, delete: { profile in
            let status = SecItemDelete(query(profile) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PasswordKeyError(status: status) }
        })
    }

    /// `keys`, with each key read kept for the rest of the run, so the Keychain is asked once for each profile. A
    /// read the Keychain refused is kept too, until `retry`: one refusal never becomes a macOS box on every page.
    static func cached(_ keys: PasswordKeys) -> PasswordKeys {
        let held = MemoryKeys()
        @Sendable func key(_ profile: UUID, _ make: Bool) throws -> SymmetricKey? {
            if let key = try held.key(profile, false) { return key }
            if let failure = held.failure(profile) { throw failure }
            do {
                guard let key = try keys.key(profile, make) else { return nil }
                held.keep(key, for: profile)
                return key
            } catch {
                held.fail(profile, error)
                throw error
            }
        }
        return PasswordKeys(key: key, delete: { profile in
            held.delete(profile)
            try keys.delete(profile)
        }, retry: { held.forgetFailures() }, isRead: { held.isRead($0) }, read: { profile in
            await held.reading(profile) {
                // A file with no key is a failure too, so `isRead` holds and no caller waits on it again.
                if (try? key(profile, false)) == nil, !held.isRead(profile) {
                    held.fail(profile, PasswordKeyError(status: errSecItemNotFound))
                }
            }.value
        })
    }

    /// Keys held in memory for this run: a hidden run's (tests and background checks), so none reaches the Keychain.
    static func memory() -> PasswordKeys {
        let held = MemoryKeys()
        return PasswordKeys(key: { profile, make in try held.key(profile, make) }, delete: { held.delete($0) })
    }
}

struct PasswordKeyError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "The Keychain answered \(status)."
    }
}

private final class MemoryKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [UUID: SymmetricKey] = [:]
    private var failures: [UUID: any Error] = [:]
    private var reads: [UUID: Task<Void, Never>] = [:]

    func key(_ profile: UUID, _ make: Bool) throws -> SymmetricKey? {
        lock.withLock {
            if let key = keys[profile] { return key }
            guard make else { return nil }
            let key = SymmetricKey(size: .bits256)
            keys[profile] = key
            return key
        }
    }

    func keep(_ key: SymmetricKey, for profile: UUID) {
        lock.withLock { keys[profile] = key }
    }

    func delete(_ profile: UUID) {
        lock.withLock {
            keys.removeValue(forKey: profile)
            failures.removeValue(forKey: profile)
        }
    }

    func isRead(_ profile: UUID) -> Bool { lock.withLock { keys[profile] != nil || failures[profile] != nil } }

    /// The one read of `profile`'s key under way, started with `read` when there is none.
    func reading(_ profile: UUID, _ read: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        lock.withLock {
            if let task = reads[profile] { return task }
            let task = Task.detached(priority: .userInitiated) { [self] in
                read()
                lock.withLock { _ = reads.removeValue(forKey: profile) }
            }
            reads[profile] = task
            return task
        }
    }

    func failure(_ profile: UUID) -> (any Error)? { lock.withLock { failures[profile] } }
    func fail(_ profile: UUID, _ error: any Error) { lock.withLock { failures[profile] = error } }
    func forgetFailures() { lock.withLock { failures = [:] } }
}
