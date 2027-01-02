// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// No upgrade or damaged file can take away a library's spaces, tabs, favorites and archive: Loon copies the library
/// to a `Backups` folder beside it before an upgrade changes its format, stopping the upgrade when it cannot, and once
/// a day, keeping the three newest of each. A copy holds every row the library held but its History visits and site
/// suggestions and its tabs' back and forward history, and opens in the build that wrote it.
@MainActor
@Suite struct LibraryBackupTests {
    let dir: TempDirectory
    var backups: URL { dir.url.appendingPathComponent("Backups") }

    init() throws { dir = try TempDirectory() }

    func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Writes, at `url`, a library as the build before site memory left it (schema 2): two profiles, a folder of kept
    /// tabs with a page's saved history, a favorite, a temporary tab and an archived one. Schema 3 only adds the
    /// `site_visits` table, schema 4 only `history_visits`, schema 5 the profiles' engine and schema 6 Boosts, so today's library
    /// without those, at version 2, is that file.
    @discardableResult
    func writeSchemaTwoLibrary(at url: URL) throws -> BrowserState {
        let store = try LoonStore(url: url)
        let folder = try store.folder("Reading")
        let article = try store.openTab("article", in: .kept(store.profile), parent: folder)
        try store.openTab("guide", in: .kept(store.profile), parent: folder)
        try store.openTab("mail", in: .favorites(store.profile))
        try store.openTab("news")
        try store.perform(.closeTab(try store.openTab("gone")))
        try store.setSessionState(Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 * 13) }), for: article)
        try store.perform(.createProfile(name: "Work", firstSpaceName: "Projects"))
        let saved = store.state
        store.close()
        let raw = try RawDatabase(url)
        #expect(raw.execute("DROP TABLE site_visits; DROP TABLE history_visits") == SQLITE_OK)
        #expect(raw.removeWhatCameAfterHistory() == SQLITE_OK)
        #expect(raw.execute("PRAGMA user_version = 2") == SQLITE_OK)
        #expect(raw.scalar("SELECT count(*) FROM archive") == 1)
        return saved
    }

    /// `dump` without the rows of the tabs' back and forward history, which a copy leaves out.
    func withoutPageHistories(_ dump: String) -> String {
        dump.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("INSERT INTO tab_sessions ") }
            .joined(separator: "\n")
    }

    /// `PRAGMA quick_check`'s rows for the file at `url`.
    func quickCheck(_ url: URL) -> [String] {
        var handle: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, "PRAGMA quick_check", -1, &statement, nil) == SQLITE_OK else { return ["cannot open"] }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }

    func setPermissions(_ mode: Int, of url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// The UTC time a pre-upgrade copy's name carries, as the goal names it: `loon-v<old>-<UTC timestamp>.sqlite`.
    func utcTime(_ text: some StringProtocol) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.date(from: String(text))
    }

    @Test func anUpgradeFirstCopiesTheLibraryAsItWas() throws {
        let saved = try writeSchemaTwoLibrary(at: dir.database)
        let before = try logicalDump(dir.database)
        let start = Date()
        let store = try LoonStore(url: dir.database)
        let end = Date()
        #expect(store.state == saved)
        store.close()
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)

        let copies = names(backups)
        try #require(copies.count == 1)
        let name = copies[0]
        #expect(name.hasPrefix("loon-v2-") && name.hasSuffix(".sqlite"), "\(name)")
        let made = try #require(utcTime(name.dropFirst("loon-v2-".count).dropLast(".sqlite".count)), "\(name)")
        #expect(made >= start.addingTimeInterval(-1) && made <= end, "named for the second it was made")
        let copy = backups.appendingPathComponent(name)
        let raw = try RawDatabase(copy)
        #expect(raw.scalar("PRAGMA user_version") == 2, "copied before any step ran")
        #expect(raw.scalar("PRAGMA application_id") == Int(Schema.applicationID))
        #expect(quickCheck(copy) == ["ok"])
        #expect(try logicalDump(copy) == withoutPageHistories(before), "every other row the library held")

        // Put in place of the library, the copy opens in the build before site memory with everything it showed.
        let restored = try TempDirectory()
        try FileManager.default.copyItem(at: copy, to: restored.database)
        let earlier = try LoonStore(url: restored.database, clock: Date.init, migrations: Array(Schema.migrations.prefix(2)),
                                    busyTimeoutMilliseconds: 100)
        #expect(earlier.state == saved)
        earlier.close()

        // Opening the upgraded library again copies nothing more.
        try LoonStore(url: dir.database).close()
        #expect(names(backups) == [name])
    }

    @Test func aCopyThatFailsStopsTheUpgradeWithNothingChanged() throws {
        let saved = try writeSchemaTwoLibrary(at: dir.database)
        let before = try logicalDump(dir.database)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        setPermissions(0o555, of: backups)
        defer { setPermissions(0o755, of: backups) }

        do {
            try LoonStore(url: dir.database).close()
            Issue.record("upgraded without a copy")
        } catch {
            guard case .backupFailed(let path, let reason) = error else { Issue.record("unexpected \(error)"); return }
            let name = URL(fileURLWithPath: path).lastPathComponent
            #expect(path == backups.appendingPathComponent(name).path, "names the copy it could not write")
            #expect(name.hasPrefix("loon-v2-") && name.hasSuffix(".sqlite"), "\(name)")
            #expect(reason == "Permission denied")
        }
        #expect(names(backups).isEmpty, "no part of a copy is left")
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("PRAGMA user_version") == 2)
        #expect(raw.scalar("SELECT count(*) FROM sqlite_schema WHERE name = 'site_visits'") == 0)
        #expect(try logicalDump(dir.database) == before)

        // Once the folder takes the copy, the next open upgrades with everything kept.
        setPermissions(0o755, of: backups)
        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved)
        store.close()
        #expect(names(backups).count == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)
    }

    /// A library whose own folder cannot be written, as on a locked folder or a read-only volume, takes no copy, so at
    /// schema 2 it opens as a read-only file does: as stored and unchanged, with site suggestions and history off. Once
    /// the folder can be written, the next open copies and upgrades it.
    @Test func aLibraryInAFolderThatCannotBeWrittenOpensAsStoredWithoutAnUpgrade() throws {
        let saved = try writeSchemaTwoLibrary(at: dir.database)
        let before = try logicalDump(dir.database)
        try #require(["-wal", "-shm"].allSatisfy { exists(URL(fileURLWithPath: dir.database.path + $0)) },
                     "the library's WAL files are there, as closing it leaves them, so it is read and written in place")
        setPermissions(0o555, of: dir.url)
        defer { setPermissions(0o755, of: dir.url) }

        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved)
        #expect(!store.keepsSiteMemory && !store.keepsHistory)
        store.close()
        #expect(!exists(backups))
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 2, "not upgraded without a copy")
        #expect(try logicalDump(dir.database) == before)

        setPermissions(0o755, of: dir.url)
        let upgraded = try LoonStore(url: dir.database)
        #expect(upgraded.state == saved)
        upgraded.close()
        #expect(names(backups).count == 1)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)
    }

    /// A damaged library is not a copy that failed: when the copy cannot read the library, the open throws SQLite's
    /// error, which the app shows as a library it could not read, and leaves no copy and the file as it was.
    @Test func aDamagedLibraryIsReportedAsUnreadableNotAsAFailedCopy() throws {
        try writeSchemaTwoLibrary(at: dir.database)
        do {
            let raw = try RawDatabase(dir.database)
            #expect(raw.execute("PRAGMA wal_checkpoint(TRUNCATE)") == SQLITE_OK)
            let pageSize = raw.scalar("PRAGMA page_size")
            let archive = raw.scalar("SELECT rootpage FROM sqlite_schema WHERE name = 'archive'")
            try #require(archive > 1)
            // The archive table's first page, overwritten; the header and sqlite_schema on page 1 stay readable.
            let file = try FileHandle(forWritingTo: dir.database)
            try file.seek(toOffset: UInt64((archive - 1) * pageSize))
            try file.write(contentsOf: Data(repeating: 0xFF, count: pageSize))
            try file.close()
        }
        let bytes = try fileBytes(dir.database)

        do {
            try LoonStore(url: dir.database).close()
            Issue.record("opened a damaged library")
        } catch {
            guard case .database(let code, let message) = error else { Issue.record("unexpected \(error)"); return }
            #expect(code & 0xff == SQLITE_CORRUPT, "\(code): \(message)")
        }
        #expect(names(backups).isEmpty, "no part of a copy is left")
        #expect(try fileBytes(dir.database) == bytes)
    }

    @Test func onlyTheThreeNewestCopiesBeforeAnUpgradeAreKept() throws {
        try writeSchemaTwoLibrary(at: dir.database)
        // Earlier copies, newest last by time. The second is a version 1 copy made after a version 2 one, as when a
        // person went back to an earlier Loon with a copy and upgraded again, so name order is not time order.
        let db = try Database(path: dir.database.path, busyTimeoutMilliseconds: 100)
        let earlier = [("20250301T090000Z", 2), ("20251101T090000Z", 1), ("20260201T090000Z", 2)]
        for (time, version) in earlier {
            try LibraryBackup.copyBeforeUpgrade(db, from: version, at: try #require(utcTime(time)))
        }
        db.close()
        #expect(names(backups) == ["loon-v1-20251101T090000Z.sqlite", "loon-v2-20250301T090000Z.sqlite", "loon-v2-20260201T090000Z.sqlite"])
        // What pruning must leave alone: a daily copy, another library's copy and a person's own file. A copy a crash
        // cut short is removed.
        let daily = LibraryBackup.Daily(library: dir.database, date: try #require(utcTime("20250105T120000Z")))
        try daily.make()
        let others = ["other-v1-20240101T000000Z.sqlite", "notes.txt"]
        for file in others { try Data("kept".utf8).write(to: backups.appendingPathComponent(file)) }
        try Data("half a copy".utf8).write(to: backups.appendingPathComponent("loon-v1-20240301T000000Z.sqlite.partial"))

        try LoonStore(url: dir.database).close()

        let kept = names(backups)
        let new = kept.filter { $0.hasPrefix("loon-v2-") && $0 != "loon-v2-20260201T090000Z.sqlite" }
        try #require(new.count == 1, "\(kept)")
        #expect(kept == (["loon-daily-2025-01-05.sqlite", "loon-v1-20251101T090000Z.sqlite", "loon-v2-20260201T090000Z.sqlite"]
                         + new + others).sorted())
    }

    /// A library that fails Loon's checks during its upgrade, here a pending removal naming a profile it still has, is
    /// left at its earlier format, so every launch tries the upgrade again. The copy each attempt makes is removed and
    /// nothing is pruned, so the earlier copies before an upgrade stay instead of being replaced, three launches on,
    /// by copies of a library that cannot be opened.
    @Test func anUpgradeThatFailsTheChecksKeepsNoCopyAndRemovesNoEarlierOne() throws {
        let saved = try writeSchemaTwoLibrary(at: dir.database)
        let db = try Database(path: dir.database.path, busyTimeoutMilliseconds: 100)
        for (time, version) in [("20250301T090000Z", 2), ("20251101T090000Z", 1), ("20260201T090000Z", 2)] {
            try LibraryBackup.copyBeforeUpgrade(db, from: version, at: try #require(utcTime(time)))
        }
        db.close()
        let earlier = names(backups)
        try #require(earlier.count == LibraryBackup.kept, "the folder is full, so one more copy kept would remove the oldest")
        let bytes = try earlier.map { try fileBytes(backups.appendingPathComponent($0)) }
        let profile = try #require(saved.profiles.keys.first)
        #expect(try RawDatabase(dir.database).execute(
            "INSERT INTO meta (key, value) VALUES ('\(Persistence.pendingRemovalKey(profile))', '0')") == SQLITE_OK)
        let library = try logicalDump(dir.database)

        for launch in 1...LibraryBackup.kept {
            expectError(.upgradeFailed("profile \(profile) is both present and pending removal")) { () throws(CoreError) in
                try LoonStore(url: dir.database)
            }
            #expect(names(backups) == earlier, "after launch \(launch)")
        }
        #expect(try earlier.map { try fileBytes(backups.appendingPathComponent($0)) } == bytes)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 2)
        #expect(try logicalDump(dir.database) == library)
    }

    /// The library error window lists these copies to go back to (library error recovery): exactly the copies this type
    /// wrote, newest first, each with when it was saved.
    @Test func theCopiesListedAreTheOnesWrittenNewestFirst() throws {
        try writeSchemaTwoLibrary(at: dir.database)
        #expect(LibraryBackup.copies(of: dir.database).isEmpty, "no Backups folder yet")
        try LoonStore(url: dir.database).close()
        let beforeUpgrade = try #require(names(backups).first, "the copy the upgrade made")
        let dailyDate = try #require(utcTime("20250105T120000Z"))
        let daily = try #require(try LibraryBackup.Daily(library: dir.database, date: dailyDate).make())
        // Left out: another library's copy, a person's own file, and copies a crash cut short.
        for file in ["other-v1-20240101T000000Z.sqlite", "notes.txt", "loon-v1-20240301T000000Z.sqlite.partial",
                     "loon-daily-2025-01-06.sqlite.partial"] {
            try Data("kept".utf8).write(to: backups.appendingPathComponent(file))
        }
        let savedBeforeUpgrade = try #require(utcTime("20250104T081500Z"))
        let savedDaily = try #require(utcTime("20250105T183000Z"))
        try FileManager.default.setAttributes([.modificationDate: savedBeforeUpgrade],
                                              ofItemAtPath: backups.appendingPathComponent(beforeUpgrade).path)
        try FileManager.default.setAttributes([.modificationDate: savedDaily], ofItemAtPath: daily.path)

        let copies = LibraryBackup.copies(of: dir.database)
        #expect(copies.map(\.file.lastPathComponent) == ["loon-daily-2025-01-05.sqlite", beforeUpgrade])
        #expect(copies.map(\.saved) == [savedDaily, savedBeforeUpgrade])
    }

    @Test func aDailyCopyIsMadeOnceAUTCDayAndTheThreeNewestAreKept() async throws {
        let clock = TestClock()
        try writeSchemaTwoLibrary(at: dir.database)
        try LoonStore(url: dir.database).close()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        try store.perform(.renameSpace(store.space, name: "Today"))

        // 2023-03-08 20:26:40 UTC.
        let today = try #require(store.dailyBackup())
        #expect(today.target == backups.appendingPathComponent("loon-daily-2023-03-08.sqlite"))
        let made = try await Task.detached { try today.make() }.value
        #expect(made == today.target)
        #expect(quickCheck(today.target) == ["ok"])
        #expect(try logicalDump(today.target) == logicalDump(dir.database), "every row, read while the store has it open")
        let bytes = try fileBytes(today.target)

        clock.advance(3 * 3600) // 23:26 UTC, the same day
        let later = try #require(store.dailyBackup())
        #expect(try later.make() == nil)
        #expect(try fileBytes(today.target) == bytes)

        for _ in 0..<3 {
            clock.advance(24 * 3600)
            try store.dailyBackup()?.make()
        }
        store.close()
        #expect(names(backups).filter { $0.hasPrefix("loon-daily-") }
                == ["loon-daily-2023-03-09.sqlite", "loon-daily-2023-03-10.sqlite", "loon-daily-2023-03-11.sqlite"])
    }

    /// The choice for history in the copies: they leave out History visits and site suggestions, so Clear History,
    /// Clear Site Suggestions and the 90-day limit hold for every copy too. LOON-1070's plan: Delete My Account deletes
    /// the feedback account's email and key, so no copy holds them either. The file holds nothing of those rows, and
    /// every other row is copied.
    @Test func copiesLeaveOutHistorySiteSuggestionsAndTheFeedbackAccount() throws {
        let created = try LoonStore(url: dir.database)
        try created.setFeedbackAccount(FeedbackAccount(email: "sam@example.com", key: String(repeating: "5e", count: 32)))
        try created.openTab("kept", in: .kept(created.profile))
        try created.recordSiteVisit(to: URL(string: "https://private-site.example/")!, typed: true, in: created.profile)
        _ = try created.recordHistoryVisit(to: page("visited"), title: "A private page title", in: created.profile)
        created.close()
        let store = try LoonStore(url: dir.database)
        let daily = try #require(store.dailyBackup())
        try daily.make()
        store.close()

        // A schema 3 library (site suggestions, no History yet) with the same rows, upgraded, for the copy before it.
        let older = try TempDirectory()
        try FileManager.default.copyItem(at: dir.database, to: older.database)
        do {
            let raw = try RawDatabase(older.database)
            #expect(raw.execute("DROP TABLE history_visits") == SQLITE_OK)
            #expect(raw.removeWhatCameAfterHistory() == SQLITE_OK)
            #expect(raw.execute("PRAGMA user_version = 3") == SQLITE_OK)
        }
        try LoonStore(url: older.database).close()
        let upgradeCopies = names(older.url.appendingPathComponent("Backups")).filter { $0.hasPrefix("loon-v3-") }
        let beforeUpgrade = older.url.appendingPathComponent("Backups").appendingPathComponent(try #require(upgradeCopies.first))

        let library = try RawDatabase(dir.database)
        #expect(library.scalar("SELECT count(*) FROM history_visits") == 1 && library.scalar("SELECT count(*) FROM site_visits") == 1,
                "the library keeps them")
        let otherRows = try logicalDump(dir.database).split(separator: "\n").filter {
            !$0.hasPrefix("INSERT INTO history_visits ") && !$0.hasPrefix("INSERT INTO site_visits ")
                && !$0.hasPrefix("INSERT INTO meta VALUES('feedback_account',")
        }
        #expect(try logicalDump(dir.database).contains("INSERT INTO meta VALUES('feedback_account',"), "the library keeps it")
        #expect(try logicalDump(daily.target).split(separator: "\n") == otherRows)
        for copy in [daily.target, beforeUpgrade] {
            let raw = try RawDatabase(copy)
            #expect(raw.scalar("SELECT count(*) FROM site_visits") == 0, "\(copy.lastPathComponent)")
            #expect(quickCheck(copy) == ["ok"])
            let bytes = try fileBytes(copy)
            for trace in ["private-site.example", "A private page title", "example.test/visited", "sam@example.com", String(repeating: "5e", count: 32)] {
                #expect(bytes.range(of: Data(trace.utf8)) == nil, "\(copy.lastPathComponent) holds \(trace)")
            }
        }
        #expect(try RawDatabase(daily.target).scalar("SELECT count(*) FROM history_visits") == 0)
    }

    @Test func aNewLibraryAndAReadOnlyOneGetNoDailyCopy() throws {
        let clock = TestClock()
        let created = try LoonStore(url: dir.database, clock: { clock.now })
        try created.openTab("first")
        #expect(created.dailyBackup() == nil, "a library this open created, 2023-03-08 20:26 UTC")
        clock.advance(4 * 3600) // 00:26 UTC on the next day
        #expect(created.dailyBackup()?.target == backups.appendingPathComponent("loon-daily-2023-03-09.sqlite"),
                "from the next UTC day it is copied like any other")
        created.close()

        // SQLite gives the -wal and -shm files it creates the database file's permissions.
        let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: dir.database.path + $0) }.filter(exists)
        files.forEach { setPermissions(0o444, of: $0) }
        defer { files.forEach { setPermissions(0o644, of: $0) } }
        let readOnly = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(readOnly.dailyBackup() == nil)
        readOnly.close()
        #expect(!exists(backups))
    }

    /// A private window's library lives only in memory and leaves nothing behind, so it has no daily copy, even
    /// on a later UTC day, when a library on disk gets one.
    @Test func anInMemoryLibraryGetsNoDailyCopy() throws {
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        try store.openTab("first")
        clock.advance(24 * 3600)
        #expect(store.dailyBackup() == nil)
        store.close()
    }

    /// The copies sit in the library's folder, so the move from an earlier name (a whole folder, or a database file
    /// in a folder the person chose) leaves the first copies beside the moved library, and later launches keep them.
    @Test(arguments: [true, false])
    func copiesStayBesideALibraryMovedFromAnEarlierName(defaultFolder: Bool) throws {
        let loon = dir.url.appendingPathComponent("Loon"), crest = dir.url.appendingPathComponent("Crest")
        let source = (defaultFolder ? crest : loon).appendingPathComponent("crest.sqlite")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = try writeSchemaTwoLibrary(at: source)
        let before = try logicalDump(source)
        func launch() throws {
            try LibraryRename.run(directory: loon, database: "loon.sqlite",
                                  earlier: [LibraryRename.Era(directory: defaultFolder ? crest : nil, database: "crest.sqlite")])
            let store = try LoonStore(url: loon.appendingPathComponent("loon.sqlite"))
            #expect(store.state == saved)
            try store.dailyBackup()?.make()
            store.close()
        }

        try launch()
        let folder = loon.appendingPathComponent("Backups")
        let copies = names(folder)
        try #require(copies.count == 2, "\(copies)")
        #expect(copies[0].hasPrefix("loon-daily-") && copies[1].hasPrefix("loon-v2-"), "\(copies)")
        #expect(try logicalDump(folder.appendingPathComponent(copies[1])) == withoutPageHistories(before))
        let bytes = try copies.map { try fileBytes(folder.appendingPathComponent($0)) }

        try launch()
        #expect(!exists(crest) && !exists(loon.appendingPathComponent("crest.sqlite")))
        #expect(names(folder) == copies)
        #expect(try copies.map { try fileBytes(folder.appendingPathComponent($0)) } == bytes)
    }
}

extension LibraryBackupTests {
    /// Boosts belong to the library and its daily copy, in creation order, not edit order.
    @Test func boostsInTheDailyCopy() throws {
        let url = try #require(URL(string: "https://www.YouTube.com/watch"))
        var first = try #require(Boost(name: "Reading", url: url))
        #expect(first.site == "youtube.com")
        #expect(Boost.site(of: URL(string: "https://music.youtube.com")) == "music.youtube.com")
        let second = try #require(Boost(name: "Comments", url: url))
        let removed = try #require(Boost(name: "Sidebar", url: url))
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        try store.perform([.addBoost(first), .addBoost(removed), .addBoost(second)])
        first.css = "body { font-size: 18px }"
        first.look.font = "Georgia"
        first.source = .arc
        first.selectors = ["#comments"]
        first.scriptText = "document.title = 'Not run'"
        try store.perform([.deleteBoost(removed.id), .changeBoost(first), .switchBoost(second.id, enabled: false)])
        clock.advance(24 * 3600)
        let backup = try #require(try store.dailyBackup()?.make())
        let copy = try LoonStore(url: backup)
        defer { copy.close(); store.close() }
        let rows = copy.state.boosts
        #expect(rows.map(\.id) == [first.id, second.id])
        #expect(rows.last?.enabled == false)
        first.changed = try #require(rows.first?.changed)
        #expect(rows.first == first)
    }
}
