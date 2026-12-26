// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Going back to a copy. Nothing here deletes a library or a copy: a copy is tested and put back from a duplicate, and
/// the library it replaces is kept in the same folder under a name saying why it was set aside.
extension LibraryBackup {
    /// Why a library was set aside, which its name says (`loon-damaged-2026-12-09.sqlite`).
    public enum SetAside: String, CaseIterable, Sendable {
        case damaged
        /// From a newer Loon.
        case newer
        /// From an earlier Loon, and this one could not update it.
        case older
    }

    /// What a copy that loads holds.
    public struct Contents: Sendable, Equatable {
        public var spaces: Int
        public var tabs: Int

        public init(spaces: Int, tabs: Int) {
            self.spaces = spaces
            self.tabs = tabs
        }
    }

    /// Opens a duplicate of `copy` exactly as the library would be, any upgrade included, so a copy that passes opens
    /// once it is put back. Throws why this Loon cannot open it.
    @MainActor
    public static func test(_ copy: Copy) throws -> Contents {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "Loon Copy Test \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "library.sqlite")
        try duplicate(copy.file, to: file)
        let store = try LoonStore(url: file, createsLibrary: false)
        defer { store.close() }
        return Contents(spaces: store.state.spaces.count, tabs: store.state.nodes.values.count { $0.kind != .folder })
    }

    /// Whether there is no library at `library`: no file, or one with nothing in it.
    static func isMissing(_ library: URL) -> Bool {
        var info = stat()
        guard stat(library.path(percentEncoded: false), &info) == 0 else { return errno == ENOENT }
        return info.st_size == 0
    }

    /// Renames the library at `library`, and the files SQLite keeps beside it, to `<name>-<kind>-<day>` in the same
    /// folder, adding `-2`, `-3` and so on when that name is taken. Throws `storeLocked` while a store has it open.
    public static func setAside(_ library: URL, as kind: SetAside, on date: Date) throws {
        let lock = try FileLock(path: library.path(percentEncoded: false) + ".lock")
        defer { lock.release() }
        let kept = try setAsideName(for: library, as: kind, on: date)
        // The main file goes last, so that a new library never opens beside a write-ahead log left from the old one.
        for suffix in companions + [""] where exists(library, suffix) {
            try FileManager.default.moveItem(at: beside(library, suffix), to: beside(kept, suffix))
        }
    }

    /// A point after which a test can stop `putBack`, as a crash there would.
    enum Step: CaseIterable, Sendable { case duplicated, kept, removedCompanions, replaced }

    /// Puts a duplicate of `copy` in place of the library at `library`, which is set aside as `kind`; `copy` stays
    /// where it is. Throws, with the library as it was, when it cannot. Throws `storeLocked` while a store has it open.
    public static func putBack(_ copy: Copy, to library: URL, settingAsideAs kind: SetAside, on date: Date) throws {
        try putBack(copy, to: library, settingAsideAs: kind, on: date, afterStep: { _ in })
    }

    static func putBack(_ copy: Copy, to library: URL, settingAsideAs kind: SetAside, on date: Date,
                        afterStep: (Step) throws -> Void) throws {
        let lock = try FileLock(path: library.path(percentEncoded: false) + ".lock")
        defer { lock.release() }
        let folder = library.deletingLastPathComponent()
        let incoming = beside(library, ".restoring")
        try duplicate(copy.file, to: incoming)
        try afterStep(.duplicated)

        // The library is kept under its second name before the copy takes the first in one rename, so at every moment a
        // file is there and the old library is whole under one name or the other.
        let kept = try setAsideName(for: library, as: kind, on: date)
        let present = (companions + [""]).filter { exists(library, $0) }
        do {
            for suffix in present { try keep(beside(library, suffix), as: beside(kept, suffix)) }
            try LibraryRename.fullSync(folder)
        } catch {
            for suffix in present { try? FileManager.default.removeItem(at: beside(kept, suffix)) }
            try? FileManager.default.removeItem(at: incoming)
            throw error
        }
        try afterStep(.kept)
        // Gone before the copy arrives: SQLite would replay the old library's log into it.
        for suffix in companions { try? FileManager.default.removeItem(at: beside(library, suffix)) }
        try afterStep(.removedCompanions)
        guard rename(incoming.path(percentEncoded: false), library.path(percentEncoded: false)) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            for suffix in present where !suffix.isEmpty { try? keep(beside(kept, suffix), as: beside(library, suffix)) }
            throw error
        }
        try afterStep(.replaced)
        try LibraryRename.fullSync(folder)
    }

    // MARK: Files

    /// The files SQLite keeps beside a database, which belong with it wherever it goes.
    private static let companions = ["-wal", "-shm", "-journal"]

    private static func beside(_ file: URL, _ suffix: String) -> URL {
        file.deletingLastPathComponent().appending(path: file.lastPathComponent + suffix)
    }

    private static func exists(_ file: URL, _ suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: beside(file, suffix).path(percentEncoded: false))
    }

    /// Writes the whole library in `file` and its log to `target` as one writable, flushed file, replacing what an
    /// earlier try left there. A failure leaves nothing at `target`.
    private static func duplicate(_ file: URL, to target: URL) throws {
        func clear() { for suffix in companions + [""] { try? FileManager.default.removeItem(at: beside(target, suffix)) } }
        clear()
        do {
            // Not the shared memory file: SQLite makes it again from the log.
            for suffix in ["-wal", "-journal", ""] where suffix.isEmpty || exists(file, suffix) {
                let part = beside(target, suffix)
                try FileManager.default.copyItem(at: beside(file, suffix), to: part)
                // A locked or read-only copy would be put back as a library Loon cannot write.
                try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: part.path(percentEncoded: false))
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: part.path(percentEncoded: false))
            }
            try LibraryRename.leaveWAL(target)
            try LibraryRename.fullSync(target)
        } catch {
            clear()
            throw error
        }
    }

    /// Keeps `file` as `target` too. A clone comes first: with a hard link, a library that opens after a crash here, as
    /// when a read error has passed, would write into the one set aside. Neither reads the file, which a failing disk
    /// may refuse; a volume without both takes a copy.
    private static func keep(_ file: URL, as target: URL) throws {
        if clonefile(file.path(percentEncoded: false), target.path(percentEncoded: false), 0) == 0 { return }
        if link(file.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 { return }
        try FileManager.default.copyItem(at: file, to: target)
    }

    /// The first free name for the library at `library` set aside on `date`, for it and its companions alike.
    private static func setAsideName(for library: URL, as kind: SetAside, on date: Date) throws -> URL {
        let names = Names(library)
        return (1...).lazy
            .map { library.deletingLastPathComponent().appending(path: names.setAside(kind, on: date, number: $0)) }
            .first { name in !(companions + [""]).contains { exists(name, $0) } }!
    }
}
