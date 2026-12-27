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

/// A profile's passkeys, in `Passkeys.json` in the profile's folder, which goes when the profile is deleted.
struct PasskeyStore {
    /// Posted after a store's passkeys changed.
    static let changed = Notification.Name("LoonPasskeysChanged")

    private struct Contents: Codable {
        var version = 1
        var passkeys: [Passkey]
    }

    let folder: URL
    var file: URL { folder.appending(path: "Passkeys.json", directoryHint: .notDirectory) }

    /// The passkeys, oldest first; none when there is no file. A file that cannot be read throws, so nothing is ever
    /// written over passkeys Loon did not understand.
    func passkeys() throws -> [Passkey] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let contents = try decoder.decode(Contents.self, from: data)
        guard contents.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return contents.passkeys
    }

    /// Keeps `passkey`, in place of an earlier one for the same account on the same site.
    func add(_ passkey: Passkey) throws {
        try write(passkeys().filter { $0.site != passkey.site || $0.userID != passkey.userID } + [passkey])
    }

    func remove(_ id: Data) throws {
        try write(passkeys().filter { $0.id != id })
    }

    /// Written beside the file and moved over it, so a crash leaves the old file or the new one. Only the person's
    /// own user account can read it, from the moment it is made.
    private func write(_ passkeys: [Passkey]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Contents(passkeys: passkeys))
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
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate,
                                                    .privateUse, .unassigned]
        var kept = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where !hidden.contains(scalar.properties.generalCategory) { kept.append(scalar) }
        let shown = String(kept).trimmingCharacters(in: .whitespaces)
        return shown.count > 64 ? shown.prefix(63) + "…" : shown
    }
}
