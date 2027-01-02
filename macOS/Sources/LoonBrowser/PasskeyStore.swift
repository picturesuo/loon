// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// A passkey Loon made for a site.
struct Passkey: Codable, Equatable {
    /// The credential ID the site knows it by.
    let id: Data
    /// The site it was made for: WebAuthn's relying party ID, the only one it is ever used for.
    let site: String
    /// The site's own ID for the account, handed back to it on every sign-in.
    let userID: Data
    /// The account's name as the site gave it, tidied for showing (`PasskeyStore.shownName`).
    let account: String
    let created: Date
    /// The private key, sealed by this Mac's Secure Enclave: of no use on any other Mac.
    let key: Data
}

/// A profile's passkeys and the sites Loon offered to make one for, in `Passkeys.json` in the profile's folder, which
/// goes when the profile is deleted.
struct PasskeyStore {
    /// Posted after a store's passkeys changed.
    static let changed = Notification.Name("LoonPasskeysChanged")

    struct Contents: Codable {
        var version = 1
        var passkeys: [Passkey] = []
        /// The registrable domains Touch ID was offered for after a sign-in; each is offered once.
        var offered: Set<String> = []

        init() {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decode(Int.self, forKey: .version)
            passkeys = try values.decode([Passkey].self, forKey: .passkeys)
            // Not in a file an earlier build wrote.
            offered = try values.decodeIfPresent(Set<String>.self, forKey: .offered) ?? []
        }
    }

    let folder: URL
    var file: URL { folder.appending(path: "Passkeys.json", directoryHint: .notDirectory) }

    /// The passkeys, oldest first.
    func passkeys() throws -> [Passkey] { try contents().passkeys }

    /// What the file holds; nothing when there is none. A file that cannot be read throws, so nothing is ever
    /// written over passkeys Loon did not understand.
    func contents() throws -> Contents {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return Contents()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let contents = try decoder.decode(Contents.self, from: data)
        guard contents.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return contents
    }

    /// Keeps `passkey`, in place of an earlier one for the same account on the same site.
    func add(_ passkey: Passkey) throws {
        try change { contents in
            contents.passkeys.removeAll { $0.site == passkey.site && $0.userID == passkey.userID }
            contents.passkeys.append(passkey)
        }
    }

    func remove(_ id: Data) throws {
        try change { $0.passkeys.removeAll { $0.id == id } }
    }

    /// Touch ID was offered for `site`, a registrable domain, and is not offered again.
    func rememberOffer(_ site: String) throws {
        try change { $0.offered.insert(site) }
    }

    private func change(_ edit: (inout Contents) -> Void) throws {
        var contents = try contents()
        edit(&contents)
        try write(contents)
    }

    /// Written beside the file and moved over it, so a crash leaves the old file or the new one. Only the person's
    /// own user account can read it, from the moment it is made.
    private func write(_ contents: Contents) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(contents)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard EaselStorage.isRealDirectory(folder) else { throw CocoaError(.fileWriteUnknown) }
        let new = folder.appending(path: ".Passkeys-\(UUID().uuidString)", directoryHint: .notDirectory)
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

    /// A site's name for an account as Loon shows it: one line, without characters that hide or reorder text, cut at
    /// 64 characters.
    static func shownName(_ name: String) -> String {
        let shown = wholeName(name)
        return shown.count > 64 ? shown.prefix(63) + "…" : shown
    }

    /// `shownName` uncut, for a label that wraps.
    static func wholeName(_ name: String) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate,
                                                    .privateUse, .unassigned]
        var kept = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where !hidden.contains(scalar.properties.generalCategory) { kept.append(scalar) }
        return String(kept).trimmingCharacters(in: .whitespaces)
    }
}
