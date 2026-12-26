// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Going back to a copy loses nothing: a missing library is never replaced by an empty one unasked, a copy is offered
/// only once it loads, upgrade included, a crash while it is put back leaves a library in place and the old one whole,
/// and one library's copies never push another's out.
@MainActor
@Suite struct LibraryPutBackTests {
    let dir: TempDirectory
    var backups: URL { dir.url.appendingPathComponent("Backups") }
    let day = Date(timeIntervalSinceReferenceDate: 818_000_000)

    init() throws { dir = try TempDirectory() }

    func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Writes a library at `url` with a space named `name`, closed.
    func writeLibrary(_ name: String, at url: URL, pages: Int = 0) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = try LoonStore(url: url)
        try store.perform(.renameSpace(store.space, name: name))
        for page in 0..<pages { try store.openTab("\(page)") }
        store.close()
    }

    /// Writes a library at `url` whose space's name is only in its write-ahead log, as a crash leaves one.
    func writeLibraryWithALog(_ name: String, at url: URL) throws {
        let live = dir.url.appendingPathComponent("live/loon.sqlite")
        try FileManager.default.createDirectory(at: live.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = try LoonStore(url: live)
        #expect(try RawDatabase(live).execute("PRAGMA wal_checkpoint(TRUNCATE)") == SQLITE_OK)
        try store.perform(.renameSpace(store.space, name: name))
        for suffix in ["", "-wal"] { try FileManager.default.copyItem(atPath: live.path + suffix, toPath: url.path + suffix) }
        store.close()
        try FileManager.default.removeItem(at: live.deletingLastPathComponent())
    }

    func spaceName(in url: URL) throws -> String? {
        let store = try LoonStore(url: url, createsLibrary: false)
        defer { store.close() }
        return store.state.selectedSpace.name
    }

    func copy(at url: URL) -> LibraryBackup.Copy { LibraryBackup.Copy(file: url, saved: day) }

    @Test func aMissingOrEmptyLibraryIsNotCreatedUnasked() throws {
        let log = URL(fileURLWithPath: dir.database.path + "-wal")
        let rows = Data("rows only the log holds".utf8)
        try rows.write(to: log)
        expectError(.libraryMissing) { () throws(CoreError) in try LoonStore(url: dir.database, createsLibrary: false) }
        #expect(!FileManager.default.fileExists(atPath: dir.database.path))

        try Data().write(to: dir.database)
        expectError(.libraryMissing) { () throws(CoreError) in try LoonStore(url: dir.database, createsLibrary: false) }
        #expect(try fileBytes(dir.database).isEmpty)
        #expect(try fileBytes(log) == rows, "SQLite deletes the log beside an empty file it opens")

        // A database with no tables, as a crash while a library is created leaves.
        try FileManager.default.removeItem(at: log)
        #expect(try RawDatabase(dir.database).execute("PRAGMA journal_mode = WAL") == SQLITE_OK)
        #expect(try fileBytes(dir.database).count > 0)
        expectError(.libraryMissing) { () throws(CoreError) in try LoonStore(url: dir.database, createsLibrary: false) }
    }

    @Test func aNewLibrarysDailyCopiesNeverPushTheOldOnesOut() throws {
        var now = day
        func use(days: Int) throws {
            for _ in 0..<days {
                now += 24 * 3600
                let store = try LoonStore(url: dir.database, clock: { now })
                try store.dailyBackup()?.make()
                store.close()
            }
        }
        try LoonStore(url: dir.database, clock: { now }).close()
        try use(days: 4)
        let old = names(backups)
        #expect(old.count == 3, "its own older copies still go")

        try LibraryBackup.setAside(dir.database, as: .damaged, on: now)
        try LoonStore(url: dir.database, clock: { now }).close()
        try use(days: 5)

        let all = names(backups)
        #expect(Set(all).isSuperset(of: old))
        #expect(all.count == 6, "three of each library: \(all)")
    }

    /// Copies made before a library had an id are told apart by the profiles they name.
    @Test func copiesWithoutAnIDCountForTheLibraryWhoseProfilesTheyName() throws {
        try writeLibrary("Mine", at: dir.database)
        for day in 1...4 {
            let copy = backups.appendingPathComponent("loon-daily-2025-01-0\(day).sqlite")
            if day == 1 { try writeLibrary("Another", at: copy) } else { try FileManager.default.copyItem(at: dir.database, to: copy) }
            #expect(try RawDatabase(copy).execute("DELETE FROM meta WHERE key = 'library_id'; PRAGMA journal_mode = DELETE") == SQLITE_OK)
        }
        try FileManager.default.removeItem(at: backups.appendingPathComponent("loon-daily-2025-01-01.sqlite.lock"))

        try LibraryBackup.Daily(library: dir.database, date: day).make()

        #expect(names(backups).filter { $0.hasSuffix(".sqlite") } == [
            "loon-daily-2025-01-01.sqlite", "loon-daily-2025-01-03.sqlite", "loon-daily-2025-01-04.sqlite", "loon-daily-2026-12-03.sqlite",
        ])
    }

    /// A deleted profile's tabs leave the copies within three newer ones, as docs/privacy.md promises, even when the
    /// copies name no profile the library still has.
    @Test func aLibraryWhoseProfilesWereAllReplacedStillReplacesItsOldCopies() throws {
        var now = day
        for _ in 0..<4 {
            now += 24 * 3600
            let store = try LoonStore(url: dir.database, clock: { now })
            try store.dailyBackup()?.make()
            let next = ProfileID(), last = store.profile
            try store.perform([.createProfile(id: next, name: "Next"), .selectProfile(next), .deleteProfile(last)])
            store.close()
            now += 24 * 3600
        }
        let store = try LoonStore(url: dir.database, clock: { now })
        try store.dailyBackup()?.make()
        store.close()
        #expect(names(backups) == ["loon-daily-2026-12-08.sqlite", "loon-daily-2026-12-10.sqlite", "loon-daily-2026-12-11.sqlite"])
    }

    @Test func aCopyIsTestedByOpeningAndUpgradingADuplicate() throws {
        let earlier = dir.url.appendingPathComponent("earlier.sqlite")
        try writeLibrary("Trips", at: earlier, pages: 2)
        do {
            let raw = try RawDatabase(earlier)
            #expect(raw.execute("DROP TABLE site_visits; DROP TABLE history_visits") == SQLITE_OK)
            #expect(raw.removeWhatCameAfterHistory() == SQLITE_OK)
            #expect(raw.execute("PRAGMA user_version = 2; PRAGMA journal_mode = DELETE") == SQLITE_OK)
        }
        // Read-only, as a copy brought from elsewhere may be; what is put back can still be written.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: earlier.path)
        let bytes = try fileBytes(earlier)

        #expect(try LibraryBackup.test(copy(at: earlier)) == LibraryBackup.Contents(spaces: 1, tabs: 2))
        #expect(try fileBytes(earlier) == bytes)
        try LibraryBackup.putBack(copy(at: earlier), to: dir.database, settingAsideAs: .damaged, on: day)
        #expect(try spaceName(in: dir.database) == "Trips")
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)

        let refused = dir.url.appendingPathComponent("refused.sqlite")
        try FileManager.default.copyItem(at: earlier, to: refused)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: refused.path)
        #expect(try RawDatabase(refused).execute("UPDATE nodes SET position = 7") == SQLITE_OK)
        #expect { try LibraryBackup.test(copy(at: refused)) } throws: { error in
            if case CoreError.upgradeFailed = error { true } else { false }
        }

        let newer = dir.url.appendingPathComponent("newer.sqlite")
        try writeLibrary("Newer", at: newer)
        #expect(try RawDatabase(newer).execute("PRAGMA user_version = 99") == SQLITE_OK)
        #expect(throws: CoreError.schemaTooNew(found: 99, supported: currentSchemaVersion)) { try LibraryBackup.test(copy(at: newer)) }

        let empty = dir.url.appendingPathComponent("blank.sqlite")
        #expect(try RawDatabase(empty).execute("PRAGMA journal_mode = WAL; PRAGMA journal_mode = DELETE") == SQLITE_OK)
        #expect(throws: CoreError.libraryMissing) { try LibraryBackup.test(copy(at: empty)) }
    }

    /// A library set aside is listed among the copies, by when it was last written, and comes back with the changes
    /// only its log holds.
    @Test func aSetAsideLibraryIsListedAndComesBackWithItsLog() throws {
        try writeLibraryWithALog("Only in the log", at: dir.database)
        let logged = day - 3600
        for (suffix, date) in [("", day - 7200), ("-wal", logged)] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: dir.database.path + suffix)
        }
        try LibraryBackup.setAside(dir.database, as: .older, on: day)
        // Neither a library Loon set aside: an empty file, and names it does not give.
        try Data().write(to: dir.url.appendingPathComponent("loon-damaged-2026-01-01.sqlite"))
        for name in ["loon-older-2026-01-01-.sqlite", "loon-older-mine.sqlite"] {
            try Data("mine".utf8).write(to: dir.url.appendingPathComponent(name))
        }

        let listed = LibraryBackup.copies(of: dir.database)
        try #require(listed.count == 1, "\(listed)")
        #expect(listed[0].file.lastPathComponent.hasPrefix("loon-older-2026-12-0"))
        #expect(listed[0].saved == logged)
        try LibraryBackup.putBack(listed[0], to: dir.database, settingAsideAs: .damaged, on: day)

        #expect(try spaceName(in: dir.database) == "Only in the log")
        #expect(FileManager.default.fileExists(atPath: listed[0].file.path + "-wal"), "the one set aside stays as it was")
    }

    /// The process dying after any step leaves a library file in place, and the old library, log included, whole under
    /// its own name or the one it is set aside as. Choosing the copy again then finishes.
    @Test(arguments: LibraryBackup.Step.allCases)
    func aCrashWhileACopyIsPutBackLosesNoLibrary(after step: LibraryBackup.Step) throws {
        struct Crash: Error {}
        let backup = backups.appendingPathComponent("loon-daily-2026-12-01.sqlite")
        try writeLibrary("Copy", at: backup)
        try writeLibraryWithALog("Old", at: dir.database)

        #expect(throws: Crash.self) {
            try LibraryBackup.putBack(copy(at: backup), to: dir.database, settingAsideAs: .damaged, on: day) { reached in
                if reached == step { throw Crash() }
            }
        }

        #expect(try fileBytes(dir.database).count > 0, "a library is in place")
        let setAside = LibraryBackup.copies(of: dir.database).map(\.file).filter { $0.lastPathComponent.hasPrefix("loon-damaged-") }
        #expect(setAside.count == (step == .duplicated ? 0 : 1))
        if step == .kept {
            // A library that opens after all, as when a read error has passed, leaves the one set aside alone.
            let store = try LoonStore(url: dir.database)
            try store.perform(.renameSpace(store.space, name: "Written since"))
            store.close()
        }
        let old = dir.url.appendingPathComponent("old.sqlite")
        for suffix in ["", "-wal"] {
            try FileManager.default.copyItem(atPath: (setAside.first ?? dir.database).path + suffix, toPath: old.path + suffix)
        }
        #expect(try spaceName(in: old) == "Old")

        try LibraryBackup.putBack(copy(at: backup), to: dir.database, settingAsideAs: .damaged, on: day)
        #expect(try spaceName(in: dir.database) == "Copy")
        #expect(!names(dir.url).contains { $0.contains(".restoring") })
    }

    @Test func aCopyThatCannotBeReadLeavesTheLibraryAsItWas() throws {
        try writeLibrary("Mine", at: dir.database)
        let bytes = try fileBytes(dir.database)
        let bad = dir.url.appendingPathComponent("bad.sqlite")
        try Data(repeating: 0x5A, count: 8192).write(to: bad)
        #expect(throws: (any Error).self) {
            try LibraryBackup.putBack(copy(at: bad), to: dir.database, settingAsideAs: .damaged, on: day)
        }
        #expect(try fileBytes(dir.database) == bytes)
        #expect(!names(dir.url).contains { $0.contains(".restoring") || $0.contains("-damaged-") })
    }
}
