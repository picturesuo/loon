// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// History (the approved Arc comparison plan's history piece): as Arc's ⌘Y, each profile keeps the pages it
/// visited for 90 days, one visit per address within 30 minutes, searchable by every word of title or address
/// ignoring case and accents, and cleared by the last hour, today, today and yesterday, or all, where all also
/// forgets the sites behind site completion. It lives in its own table added by a schema bump.
@MainActor
@Suite struct HistoryTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// Noon, 8 December 2026 in UTC, the clock the Clear ranges are checked against.
    static let noon = ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z")!

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func addresses(_ visits: [HistoryVisit]) -> [String] { visits.map(\.url.absoluteString) }

    // MARK: Recording

    @Test func aCommittedPageIsRecordedWithoutUserNameOrPasswordAndItsTitleFollows() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        let recorded = try #require(try store.recordHistoryVisit(
            to: URL(string: "https://user:secret@example.test/menu?day=1#lunch")!, title: "", in: profile))
        #expect(recorded.url.absoluteString == "https://example.test/menu?day=1#lunch")
        try store.updateHistoryTitle("Café Menu", for: URL(string: "https://example.test/menu?day=1#lunch")!, in: profile)
        for other in ["about:blank", "file:///tmp/page.html", "data:text/html,hi", "safari-web-extension://x/page.html"] {
            #expect(try store.recordHistoryVisit(to: URL(string: other)!, title: "Other", in: profile) == nil, "\(other)")
        }
        try store.updateHistoryTitle("Never recorded", for: URL(string: "https://elsewhere.test/")!, in: profile)
        let expected = HistoryVisit(id: recorded.id, profileID: profile, url: recorded.url, title: "Café Menu", visitedAt: clock.now)
        #expect(try store.historyVisits(in: profile) == [expected])
        store.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM history_visits") == 1)
        for secret in ["user", "secret"] {
            #expect(raw.scalar("SELECT count(*) FROM history_visits WHERE instr(url, '\(secret)') OR instr(search_text, '\(secret)')") == 0)
        }
        let reopened = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(try reopened.historyVisits(in: profile) == [expected])
        reopened.close()
    }

    @Test func loadsOfOneAddressWithinThirtyMinutesAreOneVisit() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        let start = clock.now
        try store.recordHistoryVisit(to: page("a"), title: "A", in: profile)
        clock.advance(28 * 60)
        try store.recordHistoryVisit(to: page("b"), title: "B", in: profile)
        clock.advance(60)
        try store.recordHistoryVisit(to: page("a"), title: "", in: profile)
        // 29 minutes after the first load: the same visit, moved to now, keeping its title.
        #expect(try store.historyVisits(in: profile).map { "\($0.url.lastPathComponent) \($0.title) \($0.visitedAt.timeIntervalSince(start))" }
                == ["a A 1740.0", "b B 1680.0"])
        clock.advance(31 * 60)
        try store.recordHistoryVisit(to: page("a"), title: "A again", in: profile)
        // 31 minutes after that last load: a visit of its own.
        #expect(try store.historyVisits(in: profile).map { "\($0.url.lastPathComponent) \($0.title)" } == ["a A again", "a A", "b B"])
        store.close()
    }

    @Test func visitsOlderThanNinetyDaysArePrunedAtLaunch() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let home = store.profile
        let work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        for profile in [home, work] { try store.recordHistoryVisit(to: page("old"), title: "Old", in: profile) }
        clock.advance(2 * 86_400)
        for profile in [home, work] { try store.recordHistoryVisit(to: page("recent"), title: "Recent", in: profile) }
        store.close()

        // 89 days after the first visits: both stay.
        clock.advance(87 * 86_400)
        let early = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(addresses(try early.historyVisits(in: home)) == [page("recent"), page("old")].map(\.absoluteString))
        early.close()
        // 90 days and a second: the first visits go in every profile; the later ones stay.
        clock.advance(86_400 + 1)
        let later = try LoonStore(url: dir.database, clock: { clock.now })
        for profile in [home, work] {
            #expect(addresses(try later.historyVisits(in: profile)) == [page("recent").absoluteString])
        }
        later.close()
    }

    // MARK: Clearing and deleting

    @Test(arguments: [
        (HistoryClearRange.lastHour, ["yesterday", "this-morning", "two-days-ago"]),
        (.today, ["yesterday", "two-days-ago"]),
        (.todayAndYesterday, ["two-days-ago"]),
        (.all, []),
    ])
    func clearHistoryRemovesItsRangeOnly(range: HistoryClearRange, left: [String]) throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        // Newest last; each offset is from noon on 8 December.
        let visits: [(String, TimeInterval)] = [
            ("two-days-ago", -2 * 86_400), ("yesterday", -14 * 3_600), ("this-morning", -3 * 3_600), ("just-now", -30 * 60),
        ]
        for (path, offset) in visits {
            clock.now = Self.noon.addingTimeInterval(offset)
            try store.recordHistoryVisit(to: page(path), title: path, in: profile)
            try store.recordSiteVisit(to: page(path), typed: false, in: profile)
        }
        clock.now = Self.noon
        try store.clearHistory(range, in: profile, calendar: utc)
        #expect(try store.historyVisits(in: profile).map(\.title).sorted() == left.sorted())
        #expect(store.siteVisits[profile] == nil ? range == .all : range != .all, "only all clears the sites")
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM history_visits") == left.count)
        #expect(raw.scalar("SELECT count(*) FROM site_visits") == (range == .all ? 0 : 1))
    }

    @Test func eachProfileListsClearsAndDeletesOnlyItsOwnVisits() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        let work = ProfileID(), gone = ProfileID()
        try store.perform([.createProfile(id: work, name: "Work"), .createProfile(id: gone, name: "Gone")])
        let homeVisit = try #require(try store.recordHistoryVisit(to: page("home"), title: "Home", in: home))
        let workVisit = try #require(try store.recordHistoryVisit(to: page("work"), title: "Work", in: work))
        try store.recordHistoryVisit(to: page("gone"), title: "Gone", in: gone)
        #expect(addresses(try store.historyVisits(in: home)) == [page("home").absoluteString])

        #expect(try store.deleteHistoryVisit(workVisit.id, in: home) == false, "another profile's visit is not deleted")
        #expect(try store.historyVisits(in: work).map(\.id) == [workVisit.id])
        #expect(try store.deleteHistoryVisit(homeVisit.id, in: home))
        #expect(try store.deleteHistoryVisit(homeVisit.id, in: home) == false, "a deleted visit is gone")
        try store.recordHistoryVisit(to: page("home"), title: "Home", in: home)
        try store.clearHistory(.all, in: work)
        #expect(try store.historyVisits(in: work).isEmpty)
        #expect(try store.historyVisits(in: home).count == 1)

        try store.perform(.deleteProfile(gone))
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM history_visits WHERE profile_id = '\(gone)'") == 0, "a deleted profile's visits go with it")
        #expect(raw.scalar("SELECT count(*) FROM history_visits WHERE profile_id = '\(home)'") == 1)
        let missing = ProfileID()
        let reopened = try LoonStore(url: dir.database)
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in
            try reopened.recordHistoryVisit(to: page("x"), title: "", in: missing)
        }
        reopened.close()
    }

    // MARK: Search

    @Test func searchMatchesEveryWordOfTitleOrAddressIgnoringCaseAndAccents() async throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        let pages: [(String, String)] = [
            ("https://menu.example/cafe", "Café Menu"), ("https://news.example/zurich", "ZÜRICH Weather"),
            ("https://docs.example/swift", "Swift docs"),
        ]
        for (address, title) in pages {
            try store.recordHistoryVisit(to: URL(string: address)!, title: title, in: profile)
            clock.advance(1)
        }
        func titles(_ query: String) throws -> [String] { try store.historyVisits(in: profile, matching: query).map(\.title) }
        #expect(try titles("") == ["Swift docs", "ZÜRICH Weather", "Café Menu"], "newest first")
        #expect(try titles("cafe MENU") == ["Café Menu"])
        #expect(try titles("CAFÉ") == ["Café Menu"])
        #expect(try titles("zurich weather") == ["ZÜRICH Weather"])
        #expect(try titles("docs.example") == ["Swift docs"], "the address counts")
        #expect(try titles("swift weather").isEmpty, "every word must match")
        #expect(try store.historyVisits(in: profile, limit: 2).count == 2)

        let reader = try #require(try store.makeHistoryReader())
        #expect(try await reader.visits(in: profile, matching: "cafe").map(\.title) == ["Café Menu"])
        #expect(try await reader.visits(in: ProfileID()).isEmpty)
        reader.close()
        store.close()
    }

    // MARK: Schema

    /// The plan's table comes with a schema bump: a schema 3 library upgrades with its state and site memory kept,
    /// a schema 3 build refuses the upgraded file unchanged, and a read-only schema 3 library opens as stored with
    /// history off until a writable open upgrades it.
    @Test func aSchemaThreeLibraryUpgradesAndSchemaThreeBuildsRefuseIt() throws {
        let first = try LoonStore(url: dir.database)
        try first.openTab("kept", in: .kept(first.space))
        try first.recordSiteVisit(to: page("site"), typed: true, in: first.profile)
        let saved = first.state, sites = first.siteVisits
        first.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("DROP TABLE history_visits") == SQLITE_OK)
        #expect(raw.removeBoostsAndProfileEngines() == SQLITE_OK)
        #expect(raw.execute("PRAGMA user_version = 3") == SQLITE_OK)
        let dump = try logicalDump(dir.database)

        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        let readOnly = try LoonStore(url: dir.database)
        #expect(readOnly.state == saved)
        #expect(!readOnly.keepsHistory && readOnly.keepsSiteMemory)
        #expect(try readOnly.recordHistoryVisit(to: page("a"), title: "A", in: readOnly.profile) == nil)
        #expect(try readOnly.historyVisits(in: readOnly.profile).isEmpty)
        #expect(try readOnly.makeHistoryReader() == nil)
        readOnly.close()
        setPermissions(0o644)
        #expect(raw.scalar("PRAGMA user_version") == 3, "a read-only file is not upgraded")
        #expect(try logicalDump(dir.database) == dump, "nor written")

        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved)
        #expect(store.siteVisits == sites)
        #expect(store.keepsHistory)
        try store.recordHistoryVisit(to: page("a"), title: "A", in: store.profile)
        store.close()
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)

        let bytes = try fileBytes(dir.database)
        expectError(.schemaTooNew(found: currentSchemaVersion, supported: 3)) { () throws(CoreError) in
            try LoonStore(url: dir.database, clock: Date.init, migrations: Array(Schema.migrations.prefix(3)), busyTimeoutMilliseconds: 100)
        }
        #expect(try fileBytes(dir.database) == bytes)
    }

    // MARK: Scale

    /// 50,000 visits, about 550 a day for 90 days, in one profile beside a second: searching and pruning stay on
    /// the (profile, time) index, and their times are printed for the record.
    @Test func fiftyThousandVisitsSearchAndPruneOnTheTimeIndex() async throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        let other = ProfileID()
        try store.perform(.createProfile(id: other, name: "Other"))
        store.close()

        let count = 50_000
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("BEGIN") == SQLITE_OK)
        var statement: OpaquePointer?
        sqlite3_prepare_v2(raw.handle, "INSERT INTO history_visits (profile_id, url, title, visited_at, search_text) VALUES (?, ?, ?, ?, ?)",
                           -1, &statement, nil)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for index in 0..<count {
            let url = URL(string: "https://site\(index % 700).example/articles/\(index)?ref=feed")!
            let title = index == 7 ? "Crème brûlée recipe" : "Article \(index) on site \(index % 700)"
            let time = clock.now.addingTimeInterval(-Double(index) * (90 * 86_400) / Double(count)).timeIntervalSinceReferenceDate
            sqlite3_bind_text(statement, 1, (index % 10 == 0 ? other : profile).description, -1, transient)
            sqlite3_bind_text(statement, 2, url.absoluteString, -1, transient)
            sqlite3_bind_text(statement, 3, title, -1, transient)
            sqlite3_bind_double(statement, 4, time)
            sqlite3_bind_text(statement, 5, History.searchText(title: title, url: url), -1, transient)
            #expect(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_reset(statement)
        }
        sqlite3_finalize(statement)
        #expect(raw.execute("COMMIT") == SQLITE_OK)
        #expect(raw.scalar("SELECT count(*) FROM history_visits") == count)
        let plan = raw.rows("EXPLAIN QUERY PLAN SELECT id FROM history_visits WHERE profile_id = 'p' AND instr(search_text, 'x') > 0 ORDER BY visited_at DESC, id DESC LIMIT 10")
        #expect(plan.joined().contains("history_visits_by_time"), "\(plan)")
        let prunePlan = raw.rows("EXPLAIN QUERY PLAN DELETE FROM history_visits WHERE profile_id = 'p' AND visited_at < 1")
        #expect(prunePlan.joined().contains("history_visits_by_time"), "\(prunePlan)")

        // Opening with a clock a day later prunes the visits the day pushed past 90 days.
        clock.advance(86_400)
        let opening = ContinuousClock.now
        let reopened = try LoonStore(url: dir.database, clock: { clock.now })
        let openTime = ContinuousClock.now - opening
        let pruned = count - raw.scalar("SELECT count(*) FROM history_visits")
        #expect(pruned > 0 && pruned < count / 50)

        let reader = try #require(try reopened.makeHistoryReader())
        let searching = ContinuousClock.now
        let matches = try await reader.visits(in: profile, matching: "creme brulee")
        let searchTime = ContinuousClock.now - searching
        let listing = ContinuousClock.now
        let all = try await reader.visits(in: profile)
        let listTime = ContinuousClock.now - listing
        #expect(matches.map(\.title) == ["Crème brûlée recipe"])
        #expect(all.count == raw.scalar("SELECT count(*) FROM history_visits WHERE profile_id = '\(profile)'"))
        print("History at \(count) visits: open with pruning of \(pruned) \(openTime), search \(searchTime), list of \(all.count) \(listTime)")
        reader.close()
        reopened.close()
    }
}
