// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3

/// Moves a library saved under one of Loon's earlier names (Loom, before it Crest, and before that CRS) to its
/// current names before a store opens it: first its folder, then its database file, then the copies in its `Backups`
/// folder. Each move is one `rename(2)` on the same volume, made while holding the single-writer locks an earlier
/// build could be holding, so a crash leaves either the old or the new name and the next launch finishes the move.
/// A library found under more than one name, current or earlier, is refused and nothing is moved, merged or removed.
public enum LibraryRename {
    /// Where a library was kept under one earlier name.
    public struct Era: Equatable, Sendable {
        /// The default library folder under that name, or nil when this launch uses a folder the
        /// person chose, which keeps its name.
        public var directory: URL?
        /// The database file name under that name.
        public var database: String

        public init(directory: URL?, database: String) {
            self.directory = directory
            self.database = database
        }
    }

    /// A point after which a test can stop the rename, as a crash there would.
    enum Step: Sendable { case movedFolder, leftWAL, movedDatabase, movedBackup, removedLegacyLock }

    /// - Parameters:
    ///   - directory: the library folder Loon uses now.
    ///   - database: the database file name Loon uses now.
    ///   - earlier: the library's earlier names, newest first.
    ///   - whileLocked: run once before anything is renamed, while every lock an earlier build could hold on this
    ///     library is held, and the current library's lock too when its folder exists; the shell moves what the
    ///     app's earlier bundle identifier names there. What it throws stops the rename with nothing moved.
    /// - Throws: `CoreError.conflictingLibraries` when more than one of the names holds a library or a copy,
    ///   `.storeLocked` when another copy holds an earlier library or the current one, `.notALoonDatabase` for a
    ///   foreign file under an earlier name, and `.database` when the file system refuses a step.
    ///   Nothing has moved past the last completed step.
    public static func run(directory: URL, database: String, earlier: [Era],
                           whileLocked: (() throws(CoreError) -> Void)? = nil) throws(CoreError) {
        try run(directory: directory, database: database, earlier: earlier, whileLocked: whileLocked, afterStep: nil)
    }

    static func run(directory: URL, database: String, earlier: [Era], whileLocked: (() throws(CoreError) -> Void)? = nil,
                    afterStep: ((Step) -> CoreError?)?) throws(CoreError) {
        func stop(_ step: Step) throws(CoreError) {
            if let error = afterStep?(step) { throw error }
        }
        let names = earlier.map(\.database)
        // Held until the end, by database name. A lock taken in an earlier folder is the same
        // file after the folder moves, so it keeps holding under the new folder.
        var locks: [String: FileLock] = [:]
        defer { locks.values.forEach { $0.release() } }
        /// Takes the lock of every earlier name an earlier build could hold in `folder`: `own`,
        /// and each name whose database or lock file is there.
        func lockEarlier(in folder: URL, own: String?) throws(CoreError) {
            for name in names where locks[name] == nil
                && (name == own || exists(folder.appending(path: name)) || exists(lockFile(folder, name))) {
                locks[name] = try FileLock(path: path(lockFile(folder, name)))
            }
        }

        let folders = earlier.compactMap { era in era.directory.map { (url: $0, database: era.database) } }
        func earlierFolders() -> [URL] { folders.map(\.url).filter(isDirectory) }
        func checkFolders() throws(CoreError) -> URL? {
            let found = earlierFolders()
            guard let source = found.first else { return nil }
            if found.count > 1 || exists(directory) { throw conflict(found + [directory].filter(exists)) }
            // Libraries under two file names in the folder would be refused after the move; refuse before it.
            let files = (names + [database]).map { source.appending(path: $0) }.filter(exists)
            if files.count > 1 { throw conflict(files) }
            return source
        }
        var folderSource = try checkFolders()
        if let source = folderSource {
            do {
                try lockEarlier(in: source, own: folders.first { $0.url == source }?.database)
            } catch .storeLocked {
                throw .storeLocked
            } catch {
                // Another copy moved the folder between the check and the lock.
                if isDirectory(source) { throw error }
            }
            // Checked again under the locks: another copy may have finished first.
            folderSource = isDirectory(source) ? try checkFolders() : nil
        }
        // The current library's own lock, which a running copy of this build holds, is released before the store
        // takes it; only the step the shell runs here needs it.
        var current: FileLock?
        defer { current?.release() }
        if let whileLocked {
            if folderSource == nil, isDirectory(directory) {
                try lockEarlier(in: directory, own: nil)
                current = try FileLock(path: path(lockFile(directory, database)))
            }
            try whileLocked()
        }
        current?.release()
        if let source = folderSource {
            try rename(source, to: directory)
            try stop(.movedFolder)
        }

        let file = directory.appending(path: database)
        func earlierFiles() -> [URL] { names.map { directory.appending(path: $0) }.filter(exists) }
        func checkFiles() throws(CoreError) -> URL? {
            let found = earlierFiles()
            guard let source = found.first else { return nil }
            let current = [file, sidecar(file, "-wal")].filter(exists)
            if found.count > 1 || !current.isEmpty { throw conflict(found + current.prefix(1)) }
            return source
        }
        if let source = try checkFiles() {
            try lockEarlier(in: directory, own: source.lastPathComponent)
            if let source = try checkFiles() {
                try leaveWAL(source)
                try stop(.leftWAL)
                try fullSync(source)
                try rename(source, to: file)
                try stop(.movedDatabase)
            }
        }

        try renameBackups(in: directory, to: database, from: names, stop: stop)

        // An earlier lock file outlives the move; remove it once nothing can be holding it.
        for name in names where !exists(directory.appending(path: name)) && exists(lockFile(directory, name)) {
            if locks[name] == nil { locks[name] = try? FileLock(path: path(lockFile(directory, name))) }
            guard locks[name] != nil, !exists(directory.appending(path: name)) else { continue }
            guard unlink(path(lockFile(directory, name))) == 0 else { throw posixError("cannot remove \(name).lock") }
            try fullSync(directory)
            try stop(.removedLegacyLock)
        }
    }

    /// Gives each copy `LibraryBackup` made under an earlier database name (`loom-daily-2026-12-09.sqlite`) the
    /// current one (`loon-daily-2026-12-09.sqlite`), so the current library's copies keep counting them. Runs only
    /// once no earlier database is left beside `database`. A copy whose new name is taken refuses the move, naming
    /// both, before any copy is renamed. Other files in the folder are left alone.
    private static func renameBackups(in directory: URL, to database: String, from names: [String],
                                      stop: (Step) throws(CoreError) -> Void) throws(CoreError) {
        guard names.allSatisfy({ !exists(directory.appending(path: $0)) }) else { return }
        let folder = LibraryBackup.folder(of: directory.appending(path: database))
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: path(folder)) else { return }
        let target = LibraryBackup.Names(directory.appending(path: database)).stem
        var moves: [(from: URL, to: URL)] = []
        for name in names {
            let earlier = LibraryBackup.Names(directory.appending(path: name))
            guard earlier.stem != target else { continue }
            for file in files.sorted() where earlier.beforeUpgradeOrder(file) != nil || earlier.dailyOrder(file) != nil {
                let renamed = target + String(file.dropFirst(earlier.stem.count))
                moves.append((folder.appending(path: file), folder.appending(path: renamed)))
            }
        }
        if let taken = moves.first(where: { exists($0.to) }) { throw conflict([taken.from, taken.to]) }
        for move in moves {
            try rename(move.from, to: move.to)
            try stop(.movedBackup)
        }
    }

    /// Checkpoints the write-ahead log into the database and leaves WAL mode, so the library is
    /// one file whose rename moves all of it. The store turns WAL back on when it opens the file.
    private static func leaveWAL(_ url: URL) throws(CoreError) {
        let db = try Database(path: path(url), busyTimeoutMilliseconds: 2000)
        defer { db.close() }
        try Persistence.refuseForeign(db)
        let mode = try db.query("PRAGMA journal_mode = DELETE") { s throws(CoreError) in s.text(0) }
        guard mode == ["delete"] else { throw .database(code: SQLITE_BUSY, message: "the library is still in WAL mode") }
        db.close()
        for suffix in ["-wal", "-journal"] where exists(sidecar(url, suffix)) {
            throw .database(code: SQLITE_BUSY, message: "\(url.lastPathComponent)\(suffix) is still present")
        }
        // The shared-memory index only describes a log, and there is none now.
        let index = sidecar(url, "-shm")
        if exists(index), unlink(path(index)) != 0 { throw posixError("cannot remove \(index.lastPathComponent)") }
    }

    /// Renames `source` to `target`, then flushes the folder holding them to stable storage.
    private static func rename(_ source: URL, to target: URL) throws(CoreError) {
        guard Darwin.rename(path(source), path(target)) == 0 else {
            throw posixError("cannot rename \(source.lastPathComponent) to \(target.lastPathComponent)")
        }
        try fullSync(target.deletingLastPathComponent())
    }

    /// Flushes a file or folder to the drive itself, not only to its cache (`F_FULLFSYNC`).
    public static func fullSync(_ url: URL) throws(CoreError) {
        let descriptor = open(path(url), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError("cannot open \(url.lastPathComponent)") }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 else { throw posixError("cannot sync \(url.lastPathComponent)") }
    }

    private static func conflict(_ libraries: [URL]) -> CoreError {
        .conflictingLibraries(libraries.map(path))
    }

    private static func posixError(_ what: String) -> CoreError {
        let code = errno
        return .database(code: code, message: "\(what): \(String(cString: strerror(code)))")
    }

    /// The single-writer lock file a store keeps beside the database `name` in `folder`.
    private static func lockFile(_ folder: URL, _ name: String) -> URL { folder.appending(path: name + ".lock") }

    private static func sidecar(_ url: URL, _ suffix: String) -> URL {
        url.deletingLastPathComponent().appending(path: url.lastPathComponent + suffix)
    }

    private static func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: path(url)) }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path(url), isDirectory: &directory) && directory.boolValue
    }
}
