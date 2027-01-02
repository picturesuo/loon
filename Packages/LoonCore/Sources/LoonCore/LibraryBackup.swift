// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3

/// Copies of the library in a `Backups` folder beside it, to go back to after an upgrade that went wrong, a damaged
/// file or a return to an earlier Loon. Each copy is every row at one moment (`VACUUM INTO`) except History visits,
/// site suggestions, the tabs' back and forward history and the feedback account, written under a temporary name, checked with
/// `PRAGMA quick_check`, flushed to the drive and only then given its name, so a copy's name always means a whole,
/// checked copy. A copy is one file in rollback journal mode with the library's schema version, which the build that
/// wrote that version opens as its own library.
///
/// - Before an upgrade, `Persistence.migrate` copies the library as it stands to `<name>-v<version>-<UTC time>.sqlite`
///   (`loon-v2-20261209T141502Z.sqlite`) before any step runs; a copy that fails stops the upgrade. The copy is kept
///   once the upgrade commits, and removed when it does not.
/// - Once a day, `Daily` copies it to `<name>-daily-<UTC date>.sqlite` (`loon-daily-2026-12-09.sqlite`).
///
/// `<name>` is the database file's name without its extension. Each kind keeps its `kept` newest copies of the library
/// and removes older ones. Another library's copies under the same name, as after a new library was started in place of
/// a damaged one, are told apart by `Owner` and stay, as does every other file in the folder.
public enum LibraryBackup {
    public static let folderName = "Backups"
    /// How many copies of each kind are kept.
    public static let kept = 3

    /// The folder holding the copies of the library at `library`.
    public static func folder(of library: URL) -> URL {
        library.deletingLastPathComponent().appending(path: folderName, directoryHint: .isDirectory)
    }

    /// A library to go back to, as `copies(of:)` finds it: a copy in the `Backups` folder, or a library set aside.
    public struct Copy: Sendable, Equatable {
        public var file: URL
        /// When it was last written: the later modification time of its file and its write-ahead log.
        public var saved: Date

        public init(file: URL, saved: Date) {
            self.file = file
            self.saved = saved
        }
    }

    /// The copies in the `Backups` folder of the library at `library` and the libraries set aside beside it, found by
    /// the names this type gives them, newest first. A copy still being written, an empty file and any other file are
    /// left out.
    public static func copies(of library: URL) -> [Copy] {
        let names = Names(library)
        func files(in folder: URL, named matches: (String) -> Bool) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
                .filter(matches).map { folder.appending(path: $0) }
        }
        let backups = files(in: folder(of: library)) { names.dailyOrder($0) != nil || names.beforeUpgradeOrder($0) != nil }
        let setAside = files(in: library.deletingLastPathComponent(), named: names.isSetAside)
        return (backups + setAside).compactMap { file in
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true, values.fileSize != 0,
                  let written = values.contentModificationDate else { return nil }
            let log = URL(filePath: file.path(percentEncoded: false) + "-wal")
            let logged = try? log.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return Copy(file: file, saved: max(written, logged ?? written))
        }.sorted { $0.saved > $1.saved }
    }

    /// Whether the folder holding the library `db` holds can be written, and so can take a `Backups` folder.
    static func canWriteFolder(of db: Database) -> Bool {
        access(URL(filePath: db.path).deletingLastPathComponent().path(percentEncoded: false), W_OK) == 0
    }

    /// Copies the library `db` holds, at schema `version`, before an upgrade changes it. Removes no earlier copy: the
    /// caller follows with `keepBeforeUpgrade` once the upgrade commits, or `discardBeforeUpgrade` when it does not.
    /// Throws `backupFailed` naming the copy, with nothing in the library changed, when it cannot be written; an error
    /// reading the library itself, such as a damaged file, is thrown as SQLite gave it.
    @discardableResult
    static func copyBeforeUpgrade(_ db: Database, from version: Int, at date: Date = Date()) throws(CoreError) -> URL {
        let library = URL(filePath: db.path)
        let target = folder(of: library).appending(path: Names(library).beforeUpgrade(version, at: date))
        try copy(db, to: target)
        return target
    }

    /// Keeps the `kept` newest copies made before an upgrade of the library `db` holds, once the upgrade the newest was
    /// made for has committed.
    static func keepBeforeUpgrade(of db: Database) {
        prune(copiesOf: db, order: Names(URL(filePath: db.path)).beforeUpgradeOrder)
    }

    /// Removes `copy`, made for an upgrade that did not commit. The library is unchanged and the next open copies it
    /// again, so keeping this one would only push an earlier copy out: a library that fails the upgrade at every launch
    /// would, `kept` launches on, have replaced every copy made before it with copies of itself.
    static func discardBeforeUpgrade(_ copy: URL) {
        // One that cannot be removed stays, beside the earlier copies; nothing was pruned for it.
        try? remove(copy)
    }

    /// One day's copy of a library, which `make()` writes while the store keeps the library open. It reads the file
    /// through a read-only connection of its own; in WAL mode that neither waits for the store's writes nor holds them
    /// up, so it can run on any thread.
    public struct Daily: Sendable, Equatable {
        public let library: URL
        public let date: Date

        /// The copy for `date`'s UTC day.
        public var target: URL { folder(of: library).appending(path: Names(library).daily(at: date)) }

        /// Empties the page histories an earlier build left in the folder's copies, whatever day it is. Then writes the
        /// copy unless the folder already holds one for this UTC day, and keeps the `kept` newest daily copies. Returns
        /// the copy written, or nil when there was one already. Blocks while it copies. Throws as `copyBeforeUpgrade`
        /// does.
        @discardableResult
        public func make() throws(CoreError) -> URL? {
            let target = target
            removePageHistories(fromCopiesOf: library)
            guard !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else { return nil }
            let db = try Database(path: library.path(percentEncoded: false), busyTimeoutMilliseconds: 2000, readOnly: true)
            defer { db.close() }
            try copy(db, to: target)
            prune(copiesOf: db, order: Names(library).dailyOrder)
            return target
        }
    }

    /// Writes each copy that still holds page histories again without them, form text and all, under the same name and
    /// time. One that cannot be read or written stays as it was, and the next call tries it again. A library set aside is
    /// no copy: it stays whole, its History and the rows only its log holds among them.
    static func removePageHistories(fromCopiesOf library: URL) {
        let backups = folder(of: library).lastPathComponent
        for earlier in copies(of: library) where earlier.file.deletingLastPathComponent().lastPathComponent == backups {
            guard let db = try? Database(path: earlier.file.path(percentEncoded: false), busyTimeoutMilliseconds: 0, readOnly: true)
            else { continue }
            defer { db.close() }
            guard let histories = try? db.scalarInt("SELECT count(*) FROM tab_sessions"), histories > 0 else { continue }
            try? copy(db, to: earlier.file, saved: earlier.saved)
        }
    }

    // MARK: Copying

    /// Writes a whole copy of `db` to `target`: under a temporary name beside it, checked, flushed, then renamed.
    /// `saved` is the time a rewritten copy keeps, by which the newest is found.
    private static func copy(_ db: Database, to target: URL, saved: Date? = nil) throws(CoreError) {
        let folder = target.deletingLastPathComponent()
        let partial = folder.appending(path: target.lastPathComponent + partialSuffix)
        // Checked first so that a folder that cannot be written says why, which SQLite's error does not.
        guard mkdir(folder.path(percentEncoded: false), 0o755) == 0 || errno == EEXIST,
              access(folder.path(percentEncoded: false), W_OK) == 0 else {
            throw .backupFailed(path: target.path(percentEncoded: false), reason: String(cString: strerror(errno)))
        }
        var readingLibrary = false
        do throws(CoreError) {
            // A copy under this name that a crash cut short; `VACUUM INTO` refuses a file that exists.
            try remove(partial)
            readingLibrary = true
            try db.run("VACUUM INTO ?", [.text(partial.path(percentEncoded: false))])
            readingLibrary = false
            try leaveOutPrivate(partial)
            try check(partial)
            if let saved {
                do {
                    try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: partial.path(percentEncoded: false))
                } catch { throw CoreError.invalidState("cannot keep the copy's time: \(error.localizedDescription)") }
            }
            try LibraryRename.fullSync(partial)
            guard rename(partial.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
                throw CoreError.database(code: errno, message: "cannot name the copy: \(String(cString: strerror(errno)))")
            }
            try LibraryRename.fullSync(folder)
        } catch {
            try? remove(partial)
            // `VACUUM INTO` is the only step that reads the library; a damaged file after it is the new copy.
            if readingLibrary, case .database(let code, _) = error, readingFailed(code) { throw error }
            throw failure(target, error)
        }
    }

    /// Whether SQLite's (extended) result `code` from `VACUUM INTO` says the library could not be read: that statement
    /// writes a new file, so a damaged or foreign database there is the library, and the copy's folder is not to blame.
    private static func readingFailed(_ code: Int32) -> Bool {
        code & 0xff == SQLITE_CORRUPT || code & 0xff == SQLITE_NOTADB
    }

    /// Empties the History visits, site suggestions and page histories of a copy, so that clearing them and the 90-day
    /// limit hold for the copies too, and so that the copy made before an upgrade never holds the form text earlier
    /// builds saved in page histories; and leaves out the feedback account, so Delete My Account leaves its address and
    /// key in no copy. A restored copy has its tabs, favorites, archive and settings. Secure delete and a vacuum leave
    /// nothing of those rows in the file.
    private static func leaveOutPrivate(_ copy: URL) throws(CoreError) {
        let db = try Database(path: copy.path(percentEncoded: false), busyTimeoutMilliseconds: 0)
        defer { db.close() }
        let tables = try db.query("SELECT name FROM sqlite_schema WHERE type = 'table' AND name IN ('history_visits', 'site_visits', 'tab_sessions', 'meta')") {
            s throws(CoreError) in s.text(0)
        }
        guard !tables.isEmpty else { return }
        // No journal: a copy cut short here is still a .partial file, which is removed whole.
        try db.execute("PRAGMA journal_mode = OFF; PRAGMA secure_delete = ON;")
        for table in tables where table != "meta" { try db.execute("DELETE FROM \(table)") }
        if tables.contains("meta") { try db.run("DELETE FROM meta WHERE key = ?", [.text(LoonStore.feedbackAccountKey)]) }
        try db.execute("VACUUM")
    }

    /// Refuses a copy that is not a whole database.
    private static func check(_ copy: URL) throws(CoreError) {
        let db = try Database(path: copy.path(percentEncoded: false), busyTimeoutMilliseconds: 0, readOnly: true)
        defer { db.close() }
        let result = try db.query("PRAGMA quick_check") { s throws(CoreError) in s.text(0) }
        guard result == ["ok"] else { throw .invalidState("the copy failed its check: \(result.joined(separator: "; "))") }
    }

    private static func remove(_ file: URL) throws(CoreError) {
        guard unlink(file.path(percentEncoded: false)) == 0 || errno == ENOENT else {
            throw .database(code: errno, message: "cannot remove \(file.lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }

    private static func failure(_ target: URL, _ error: CoreError) -> CoreError {
        let reason = switch error {
        case .database(_, let message), .invalidState(let message): message
        default: "\(error)"
        }
        return .backupFailed(path: target.path(percentEncoded: false), reason: reason)
    }

    // MARK: Keeping

    private static let partialSuffix = ".partial"

    /// Which library a file holds.
    private struct Owner {
        /// `Persistence.libraryIDKey`'s value; nil in a file no Loon since that row was added has opened.
        var id: String?
        var profiles: Set<String>

        init(reading db: Database) throws(CoreError) {
            id = try Persistence.metaValue(Persistence.libraryIDKey, in: db)
            profiles = Set(try db.query("SELECT id FROM profiles") { s throws(CoreError) in s.text(0) })
        }

        init(of file: URL) throws(CoreError) {
            let db = try Database(path: file.path(percentEncoded: false), busyTimeoutMilliseconds: 0, readOnly: true)
            defer { db.close() }
            try self.init(reading: db)
        }

        /// Without two ids to compare, a profile in both says so: every library makes its own.
        func isSame(as other: Owner) -> Bool {
            if let id, let otherID = other.id { return id == otherID }
            return !profiles.isDisjoint(with: other.profiles)
        }
    }

    /// Removes all but the `kept` newest copies of the library `db` holds that `order` ranks (a greater rank is newer),
    /// and any temporary files a crash left behind. A file `order` does not rank, another library's copy and one that
    /// cannot be read are left alone.
    private static func prune(copiesOf db: Database, order: (String) -> String?) {
        let folder = folder(of: URL(filePath: db.path))
        guard let owner = try? Owner(reading: db),
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        let copies = files.compactMap { file in order(file).map { (file: file, rank: $0) } }
            .filter { copy in (try? Owner(of: folder.appending(path: copy.file))).map(owner.isSame) ?? false }
            .sorted { $0.rank > $1.rank }
        let leftovers = files.filter { $0.hasSuffix(partialSuffix) && order(String($0.dropLast(partialSuffix.count))) != nil }
        // A file that cannot be removed stays until the next copy; it never undoes the copy just made.
        for file in copies.dropFirst(kept).map(\.file) + leftovers {
            try? remove(folder.appending(path: file))
        }
    }

    /// The copies' file names for one library, after its database file's name without the extension (`loon`).
    struct Names {
        var stem: String

        init(_ library: URL) { stem = library.deletingPathExtension().lastPathComponent }

        func beforeUpgrade(_ version: Int, at date: Date) -> String { "\(stem)-v\(version)-\(Self.time(date)).sqlite" }

        func daily(at date: Date) -> String { "\(stem)-daily-\(Self.day(date)).sqlite" }

        /// A pre-upgrade copy's rank, by its time, or nil for any other name.
        func beforeUpgradeOrder(_ file: String) -> String? {
            guard let middle = middle(of: file, after: "\(stem)-v") else { return nil }
            let parts = middle.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, Self.matches(parts[0], String(repeating: "d", count: parts[0].count)), !parts[0].isEmpty,
                  Self.matches(parts[1], "ddddddddTddddddZ") else { return nil }
            return String(parts[1])
        }

        /// The name of the library set aside on `date`'s day here, `number` telling apart those of one day.
        func setAside(_ kind: SetAside, on date: Date, number: Int) -> String {
            let day = Self.day(date, in: .current)
            return "\(stem)-\(kind.rawValue)-\(day)\(number == 1 ? "" : "-\(number)").sqlite"
        }

        /// Whether `setAside` gives such a name.
        func isSetAside(_ file: String) -> Bool {
            SetAside.allCases.contains { kind in
                guard let middle = middle(of: file, after: "\(stem)-\(kind.rawValue)-") else { return false }
                let day = middle.prefix(10), number = middle.dropFirst(10)
                return Self.matches(day, "dddd-dd-dd")
                    && (number.isEmpty || number.count > 1 && Self.matches(number, "-" + String(repeating: "d", count: number.count - 1)))
            }
        }

        /// A daily copy's rank, by its day, or nil for any other name.
        func dailyOrder(_ file: String) -> String? {
            guard let day = middle(of: file, after: "\(stem)-daily-"), Self.matches(day, "dddd-dd-dd") else { return nil }
            return String(day)
        }

        private func middle(of file: String, after prefix: String) -> Substring? {
            guard file.hasPrefix(prefix), file.hasSuffix(".sqlite"), file.count > prefix.count + ".sqlite".count else { return nil }
            return file.dropFirst(prefix.count).dropLast(".sqlite".count)
        }

        /// UTC unless asked, so names never repeat or run backwards when the Mac's time zone changes.
        private static func components(_ date: Date, in zone: TimeZone = .gmt) -> DateComponents {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        }

        /// `20261209T141502Z`: sorts in time order as text.
        static func time(_ date: Date) -> String {
            let c = components(date)
            return String(format: "%04d%02d%02dT%02d%02d%02dZ", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                          c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        }

        /// `2026-12-09`: sorts in time order as text.
        static func day(_ date: Date, in zone: TimeZone = .gmt) -> String {
            let c = components(date, in: zone)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }

        /// Whether `text` has an ASCII digit wherever `pattern` has `d` and the same character elsewhere.
        private static func matches(_ text: Substring, _ pattern: String) -> Bool {
            text.count == pattern.count && zip(text, pattern).allSatisfy { c, p in p == "d" ? ("0"..."9").contains(c) : c == p }
        }
    }
}
