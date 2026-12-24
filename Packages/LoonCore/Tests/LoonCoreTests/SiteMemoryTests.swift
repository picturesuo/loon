// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Site completion (the approved Loon plan's piece 4): typing "you" completes to youtube.com and "YouTube"
/// opens its home page once the site was visited. The memory behind it keeps only sites, per profile, at
/// most 500, in its own table added by a schema migration, survives reopening, is cleared on request and
/// goes with its profile. The precedence, whole-address and overflow cases guard bugs fixed in this change.
@MainActor
@Suite struct SiteMemoryTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    func visit(_ site: String, visits: Int = 1, typed: Int = 0, at seconds: Double = 0) -> SiteVisit {
        SiteVisit(site: site, visitCount: visits, typedCount: typed, lastVisit: Date(timeIntervalSinceReferenceDate: seconds))
    }

    // MARK: Completion

    @Test func theStartOfAVisitedSiteCompletesToItsAddressWithoutWWW() throws {
        let youtube = visit("https://www.youtube.com", visits: 3)
        let memory = [youtube, visit("http://localhost:8080")]

        let you = try #require(SiteMemory.completion(for: "you", among: memory))
        #expect(you.text == "youtube.com")
        #expect(you.suffix == "tube.com")
        #expect(you.homeURL == URL(string: "https://www.youtube.com/"))

        // The site's name, typed with any capitals, keeps what was typed and opens the same site.
        let name = try #require(SiteMemory.completion(for: "YouTube", among: memory))
        #expect(name.text == "YouTube.com")
        #expect(name.suffix == ".com")
        #expect(name.site == youtube)

        #expect(SiteMemory.completion(for: "www.y", among: memory)?.text == "www.youtube.com", "an unfinished www. start completes")
        #expect(SiteMemory.completion(for: "youtube.com", among: memory) == nil, "a whole address opens as typed")
        #expect(SiteMemory.completion(for: "loc", among: memory)?.text == "localhost:8080")
        #expect(SiteMemory.completion(for: "loc", among: memory)?.homeURL == URL(string: "http://localhost:8080/"))
    }

    @Test func textThatIsNoVisitedSiteStartCompletesNothing() {
        let memory = [visit("https://www.youtube.com"), visit("https://example.com")]
        for typed in ["", "tube", "yt", "you tube", "youtube.com/feed", "https://you", "you?", " you", "user@you",
                      "wikipedia"] {
            #expect(SiteMemory.completion(for: typed, among: memory) == nil, "\(typed)")
        }
        #expect(SiteMemory.completion(for: "you", among: []) == nil)
    }

    @Test func theMostVisitedSiteWinsThenTheMostRecent() {
        let often = visit("https://youth.example", visits: 2, typed: 2, at: 10)
        let rarely = visit("https://youtube.com", visits: 3, typed: 0, at: 20)
        #expect(SiteMemory.completion(for: "you", among: [rarely, often])?.site == often, "typed visits count twice: 4 over 3")
        let recent = visit("https://young.example", visits: 4, typed: 0, at: 30)
        #expect(SiteMemory.completion(for: "you", among: [often, recent, rarely])?.site == recent, "4 each; the later visit")
        let shorter = visit("https://yo.example", visits: 4, typed: 0, at: 30)
        #expect(SiteMemory.completion(for: "yo", among: [recent, shorter])?.site == shorter)
    }

    /// What was typed outranks how often a site was visited, so a popular longer site never replaces a whole
    /// address or the exact name typed.
    @Test func aWholeAddressOrExactNameBeatsAMoreVisitedLongerSite() throws {
        let youtube = visit("https://www.youtube.com", visits: 1)
        let kids = visit("https://www.youtubekids.com", visits: 50, typed: 50)
        let exact = try #require(SiteMemory.completion(for: "YouTube", among: [kids, youtube]))
        #expect(exact.site == youtube, "the site named exactly, not the more visited one")
        #expect(exact.homeURL == URL(string: "https://www.youtube.com/"))
        #expect(SiteMemory.completion(for: "you", among: [kids, youtube])?.site == kids, "a start alone still ranks by visits")
        let elsewhere = visit("https://youtube.example.org", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "YouTube", among: [elsewhere, youtube])?.site == youtube,
                "the name's own domain, not a busier host on another domain that starts with the name")
        let rival = visit("https://youtube.test", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "YouTube", among: [rival, youtube])?.site == youtube,
                "the name's .com domain, not a busier two-label host with the same name")
        #expect(SiteMemory.completion(for: "YouTube", among: [rival])?.site == rival, "with no .com, the name's host")
        let quiet = visit("https://youtube.test", visits: 1)
        #expect(SiteMemory.completion(for: "YouTube", among: [elsewhere, quiet])?.site == quiet,
                "with no .com, the name with one label after it before a busier name with more")
        let bare = visit("https://youtube", visits: 50, typed: 50)
        let bareWWW = visit("https://www.youtube", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "YouTube", among: [bare, youtube])?.site == youtube,
                "the name's .com, not a busier one-label host whose address is the name typed")
        #expect(SiteMemory.completion(for: "YouTube", among: [bareWWW, youtube])?.site == youtube,
                "nor one whose shown form is the name typed")
        #expect(SiteMemory.completion(for: "YouTube", among: [bare])?.site == bare, "alone, the one-label host still completes")
        let docs = visit("https://docs", visits: 1), docsTest = visit("https://docs.test", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "docs", among: [docsTest, docs])?.site == docs,
                "with no .com remembered, the host whose address is the name typed beats a busier same-name host")
        #expect(SiteMemory.completion(for: "docs", among: [docsTest, docs, visit("https://docs.com", visits: 1)])?.site.site
                == "https://docs.com", "a remembered .com still comes first")
        let britain = visit("https://www.youtube.co.uk", visits: 1)
        #expect(SiteMemory.completion(for: "youtube", among: [kids, britain])?.site == britain,
                "a host starting with the name still beats a longer name")

        let local = visit("http://localhost:8080", visits: 1)
        let outside = visit("https://localhost.test", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "localhost", among: [outside, local])?.site == local,
                "a local host typed whole stays on this Mac, completing only its own ports")
        #expect(SiteMemory.completion(for: "localhost", among: [outside]) == nil, "never a public host it starts")
        let busyLocal = visit("http://localhost:8080", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "localhost", among: [busyLocal, visit("http://localhost", visits: 1)])?.site.site
                == "http://localhost", "the local host typed exactly keeps its own default port over a busier port")
        let alias = visit("https://www.localhost:8080", visits: 50, typed: 50)
        #expect(SiteMemory.completion(for: "localhost", among: [alias, local])?.site == local,
                "the stored host typed, not a busier www. alias shown without its www.")
        #expect(SiteMemory.completion(for: "localhost", among: [alias]) == nil, "nor the alias alone")
        #expect(SiteMemory.completion(for: "loc", among: [outside, local])?.site == outside, "an unfinished name still ranks by visits")

        let plain = visit("http://localhost:80", visits: 1)
        let busy = visit("http://localhost:8080", visits: 9)
        #expect(SiteMemory.completion(for: "localhost:80", among: [busy, plain]) == nil, "the whole address opens as typed")
        #expect(SiteMemory.completion(for: "localhost:80", among: [busy]) == nil, "a typed port is never extended to another")
        let com = visit("https://example.com", visits: 9)
        #expect(SiteMemory.completion(for: "example.co", among: [com]) == nil, "a typed address is never turned into another")
        #expect(SiteMemory.completion(for: "example.c", among: [com])?.text == "example.com", "an unfinished one still completes")
    }

    /// A whole address typed is opened as the address field resolves it, never as a remembered origin (an
    /// `http://` one for a host the field opens over `https://`), an alias or a longer host; and the field
    /// never shows text the site's address does not start with.
    @Test func aWholeAddressCompletesNothingAndTheShownTextAlwaysStartsTheSite() throws {
        let ten = visit("http://127.0.0.10", visits: 9)
        #expect(SiteMemory.completion(for: "127.0.0.1", among: [ten]) == nil, "a whole IPv4 address is never extended")
        #expect(SiteMemory.completion(for: "127.0.0", among: [ten])?.text == "127.0.0.10", "an unfinished one still completes")
        #expect(SiteMemory.completion(for: "[::1]", among: [visit("http://[::1]:8080", visits: 9)]) == nil)

        #expect(SiteMemory.completion(for: "example.com", among: [visit("http://example.com", visits: 9)]) == nil,
                "a public host typed whole is not opened over the remembered http")
        #expect(SiteMemory.completion(for: "example.com", among: [visit("https://www.example.com", visits: 50)]) == nil,
                "nor as its www alias")
        #expect(SiteMemory.completion(for: "example.xn--p1ai", among: [visit("https://example.xn--p1ai.test", visits: 9)]) == nil,
                "a host whose last label is IDNA is whole too")
        #expect(SiteMemory.completion(for: "example.xn--p1ai", among: [visit("https://example.xn--p1ai", visits: 9)]) == nil,
                "a recognised IDNA host opens as typed")
        #expect(SiteMemory.completion(for: "example.xn-", among: [visit("https://example.xn--p1ai", visits: 9)])?.text
                == "example.xn--p1ai", "text short of an IDNA label still completes")

        // The reviewed choice for `www.` text the address field already reads as an address: it opens as
        // typed, so `www.you` no longer completes and `www.localhost` keeps the field's http.
        let youtube = visit("https://www.youtube.com", visits: 9)
        #expect(SiteMemory.completion(for: "www.you", among: [youtube]) == nil, "a recognised www. address opens as typed")
        #expect(SiteMemory.completion(for: "www.example", among: [visit("https://www.example.com", visits: 9)]) == nil)
        #expect(SiteMemory.completion(for: "www.localhost", among: [visit("https://www.localhost:8080", visits: 9)]) == nil)
        #expect(SiteMemory.completion(for: "www.y", among: [youtube])?.text == "www.youtube.com", "a www. start short of a label still completes")

        let plain = visit("https://youtube.com", visits: 3)
        #expect(SiteMemory.completion(for: "www.youtube", among: [plain]) == nil, "youtube.com does not start with www.youtube")
        #expect(SiteMemory.completion(for: "www.you", among: [plain]) == nil)
    }

    @Test func countsAsLargeAsTheLibraryHoldsNeitherOverflowRankingNorRecording() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        store.close()
        let raw = try RawDatabase(dir.database)
        for site in ["https://huge.example", "https://hulking.example"] {
            #expect(raw.execute("""
                INSERT INTO site_visits VALUES ('\(profile)', '\(site)', 9223372036854775807, 9223372036854775807, 5.0)
                """) == SQLITE_OK)
        }
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.siteCompletion(for: "hu", in: profile)?.site.site == "https://huge.example", "equal scores: the shorter")
        try reopened.recordSiteVisit(to: URL(string: "https://huge.example/")!, typed: true, in: profile)
        #expect(reopened.siteVisits[profile]?["https://huge.example"]?.visitCount == .max)
        #expect(reopened.siteVisits[profile]?["https://huge.example"]?.typedCount == .max)
        reopened.close()
    }

    // MARK: Recording

    @Test func onlyTheSiteIsRecordedWithItsCountsAndItSurvivesReopening() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        try store.recordSiteVisit(to: URL(string: "https://user:secret@www.youtube.com/watch?v=private#t=3")!, typed: false, in: profile)
        clock.advance(60)
        try store.recordSiteVisit(to: URL(string: "https://www.youtube.com/feed/history")!, typed: true, in: profile)
        for other in ["about:blank", "file:///tmp/page.html", "data:text/html,hi"] {
            try store.recordSiteVisit(to: URL(string: other)!, typed: true, in: profile)
        }
        let expected = SiteVisit(site: "https://www.youtube.com", visitCount: 2, typedCount: 1, lastVisit: clock.now)
        #expect(store.siteVisits == [profile: ["https://www.youtube.com": expected]])
        store.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.rows("SELECT profile_id, site, visit_count, typed_count, last_visit FROM site_visits")
                == ["\(profile)|https://www.youtube.com|2|1|700000060.0"])
        for secret in ["watch", "private", "feed", "history", "secret", "user"] {
            #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE instr(site, '\(secret)')") == 0, "\(secret)")
            #expect(raw.scalar("SELECT count(*) FROM meta WHERE instr(key, '\(secret)') OR instr(value, '\(secret)')") == 0, "\(secret)")
        }

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.siteVisits == [profile: ["https://www.youtube.com": expected]])
        #expect(reopened.siteCompletion(for: "you", in: profile)?.text == "youtube.com")
        reopened.close()
    }

    @Test func eachProfileRemembersAndClearsOnlyItsOwnSites() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        let work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        try store.recordSiteVisit(to: URL(string: "https://www.youtube.com/")!, typed: true, in: home)
        try store.recordSiteVisit(to: URL(string: "https://example.com/")!, typed: false, in: work)
        #expect(store.siteCompletion(for: "you", in: home) != nil)
        #expect(store.siteCompletion(for: "you", in: work) == nil)

        try store.clearSiteVisits(in: home)
        #expect(store.siteCompletion(for: "you", in: home) == nil)
        #expect(store.siteVisits.keys.sorted { $0.description < $1.description } == [work])
        let missing = ProfileID()
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in
            try store.recordSiteVisit(to: URL(string: "https://example.com/")!, typed: false, in: missing)
        }
        store.close()
        expectError(.closed) { () throws(CoreError) in try store.clearSiteVisits(in: work) }
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE profile_id = '\(home)'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE profile_id = '\(work)'") == 1)
    }

    @Test func the501stSiteForgetsTheLeastRecentlyVisited() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let profile = store.profile
        for index in 0..<500 {
            try store.recordSiteVisit(to: URL(string: "https://site\(index).example/")!, typed: false, in: profile)
            clock.advance(1)
        }
        // Visiting the oldest again makes site1 the least recent.
        try store.recordSiteVisit(to: URL(string: "https://site0.example/again")!, typed: false, in: profile)
        clock.advance(1)
        #expect(store.siteVisits[profile]?.count == 500)
        try store.recordSiteVisit(to: URL(string: "https://newest.example/")!, typed: false, in: profile)
        #expect(store.siteVisits[profile]?.count == 500)
        #expect(store.siteVisits[profile]?["https://site1.example"] == nil)
        #expect(store.siteVisits[profile]?["https://site0.example"]?.visitCount == 2)
        #expect(store.siteVisits[profile]?["https://newest.example"] != nil)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM site_visits") == 500)
        #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE site = 'https://site1.example'") == 0)
    }

    @Test func deletingAProfileForgetsItsSitesWithTheDeletion() throws {
        let store = try LoonStore(url: dir.database)
        let kept = store.profile
        let deleted = ProfileID()
        try store.perform(.createProfile(id: deleted, name: "Gone"))
        try store.recordSiteVisit(to: URL(string: "https://kept.example/")!, typed: false, in: kept)
        try store.recordSiteVisit(to: URL(string: "https://secret.example/")!, typed: true, in: deleted)

        let raw = try RawDatabase(dir.database)
        let siteRow = "SELECT profile_id, site, visit_count, typed_count FROM site_visits WHERE profile_id = '\(deleted)'"
        let before = raw.rows(siteRow)
        #expect(before == ["\(deleted)|https://secret.example|1|1"])

        // The deletion's first write removes the profile's sites; a structural write after it fails, and the
        // whole deletion rolls back on disk, the site row included.
        var writes = 0
        store.afterEachWrite = {
            writes += 1
            return writes == 2 ? .database(code: SQLITE_FULL, message: "disk full (simulated)") : nil
        }
        expectError(.database(code: SQLITE_FULL, message: "disk full (simulated)")) { () throws(CoreError) in
            try store.perform(.deleteProfile(deleted))
        }
        store.afterEachWrite = nil
        #expect(writes == 2)
        #expect(raw.rows(siteRow) == before, "the site row is still on disk")
        #expect(raw.scalar("SELECT count(*) FROM profiles WHERE id = '\(deleted)'") == 1, "and so is the profile")
        #expect(store.siteVisits[deleted]?.count == 1, "a deletion that fails to write keeps them")
        #expect(store.state.profiles[deleted] != nil)

        try store.perform(.deleteProfile(deleted))
        #expect(Array(store.siteVisits.keys) == [kept])
        store.close()
        #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE profile_id = '\(deleted)'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE profile_id = '\(kept)'") == 1)
    }

    /// The approved plan's table comes with a schema migration: a library from before it opens with
    /// everything it held, and a build from before it refuses the migrated library instead of deleting a
    /// profile and leaving its sites behind.
    @Test func aLibraryFromBeforeSiteMemoryUpgradesAndOlderBuildsRefuseIt() throws {
        let schema2 = Array(Schema.migrations.prefix(2))
        // A schema 2 library is today's without the tables schemas 3 and 4 add, so the older file is made by
        // taking them away.
        let first = try LoonStore(url: dir.database)
        let folder = try first.folder("Folder")
        try first.openTab("kept", in: .kept(first.space), parent: folder)
        try first.openTab("temp")
        let saved = first.state
        first.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("DROP TABLE site_visits; DROP TABLE history_visits") == 0)
        #expect(raw.removeBoostsAndProfileEngines() == 0)
        #expect(raw.execute("PRAGMA user_version = 2") == 0)
        #expect(raw.scalar("PRAGMA user_version") == 2)
        #expect(raw.scalar("SELECT count(*) FROM sqlite_schema WHERE name = 'site_visits'") == 0)

        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved)
        #expect(store.siteVisits.isEmpty)
        try store.recordSiteVisit(to: URL(string: "https://www.youtube.com/watch")!, typed: true, in: store.profile)
        store.close()
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)
        #expect(raw.scalar("SELECT count(*) FROM site_visits") == 1)

        let bytes = try fileBytes(dir.database)
        expectError(.schemaTooNew(found: currentSchemaVersion, supported: 2)) { () throws(CoreError) in
            try LoonStore(url: dir.database, clock: Date.init, migrations: schema2, busyTimeoutMilliseconds: 100)
        }
        #expect(try fileBytes(dir.database) == bytes)
    }

    /// A schema 2 library this build refuses while loading it is not upgraded, so the build that wrote it can
    /// still open it, as the store promises of every refusal.
    @Test func aSchemaTwoLibraryRefusedWhileLoadingKeepsItsVersionAndContents() throws {
        let first = try LoonStore(url: dir.database)
        let folder = try first.folder("Folder")
        try first.openTab("kept", in: .kept(first.space), parent: folder)
        first.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("DROP TABLE site_visits; DROP TABLE history_visits") == 0)
        #expect(raw.removeBoostsAndProfileEngines() == 0)
        #expect(raw.execute("PRAGMA user_version = 2") == 0)
        // Two kept items at the root in the same place: schema 2 rows this build refuses to load.
        #expect(raw.execute("UPDATE nodes SET parent_id = NULL, position = 0 WHERE section = 'kept'") == 0)
        let dump = try logicalDump(dir.database)

        do {
            _ = try LoonStore(url: dir.database)
            Issue.record("opened an inconsistent library")
        } catch {
            guard case .invalidState(let reason) = error else { Issue.record("unexpected \(error)"); return }
            #expect(reason.contains("not dense"))
        }
        #expect(raw.scalar("PRAGMA user_version") == 2)
        #expect(raw.scalar("SELECT count(*) FROM sqlite_schema WHERE name = 'site_visits'") == 0)
        #expect(try logicalDump(dir.database) == dump)
    }

    /// The reviewed choice for a library that cannot be written: a schema 2 file the build before site memory
    /// could open still opens, as stored and unchanged, with site suggestions off; the next writable open
    /// upgrades it.
    @Test func aReadOnlySchemaTwoLibraryOpensUnchangedAndUpgradesOnceWritable() throws {
        let first = try LoonStore(url: dir.database)
        try first.openTab("kept", in: .kept(first.space))
        let saved = first.state
        first.close()
        do {
            let raw = try RawDatabase(dir.database)
            #expect(raw.execute("DROP TABLE site_visits; DROP TABLE history_visits") == SQLITE_OK)
            #expect(raw.removeBoostsAndProfileEngines() == SQLITE_OK)
            #expect(raw.execute("PRAGMA user_version = 2") == SQLITE_OK)
        }
        let dump = try logicalDump(dir.database)
        // SQLite gives the -wal and -shm files it creates the database file's permissions.
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        defer { setPermissions(0o644) }

        let readOnly = try LoonStore(url: dir.database)
        #expect(readOnly.state == saved)
        #expect(readOnly.sidebarGlass == .neutral)
        #expect(!readOnly.keepsSiteMemory)
        try readOnly.recordSiteVisit(to: URL(string: "https://www.youtube.com/watch")!, typed: true, in: readOnly.profile)
        #expect(readOnly.siteVisits.isEmpty, "no visit is recorded")
        #expect(readOnly.siteCompletion(for: "you", in: readOnly.profile) == nil, "and none completes")
        try readOnly.clearSiteVisits(in: readOnly.profile)
        readOnly.close()
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 2, "a read-only file is not upgraded")
        #expect(try logicalDump(dir.database) == dump, "nor written")

        setPermissions(0o644)
        let writable = try LoonStore(url: dir.database)
        #expect(writable.state == saved)
        #expect(writable.keepsSiteMemory)
        try writable.recordSiteVisit(to: URL(string: "https://www.youtube.com/watch")!, typed: true, in: writable.profile)
        #expect(writable.siteCompletion(for: "you", in: writable.profile)?.text == "youtube.com")
        writable.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)
        #expect(raw.scalar("SELECT count(*) FROM site_visits") == 1)
    }

    /// A row whose site is not a plain origin (written by hand or a later build) only loses that site and
    /// stays as it was.
    @Test func rowsWithoutAPlainSiteAreIgnoredAndLeftAlone() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        try store.recordSiteVisit(to: URL(string: "https://good.example/")!, typed: false, in: profile)
        store.close()
        let raw = try RawDatabase(dir.database)
        let malformed = ["https://path.example/private", "ftp://files.example", "https://Upper.example", "not a site"]
        for site in malformed {
            #expect(raw.execute("INSERT INTO site_visits VALUES ('\(profile)', '\(site)', 1, 0, 1.0)") == SQLITE_OK)
        }
        #expect(raw.execute("INSERT INTO site_visits VALUES ('\(profile)', 'https://typed.example', 1, 2, 1.0)") != SQLITE_OK,
                "more typed visits than visits is refused")
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.siteVisits[profile].map { Array($0.keys) } == ["https://good.example"])
        reopened.close()
        for site in malformed {
            #expect(raw.scalar("SELECT count(*) FROM site_visits WHERE site = '\(site)'") == 1, "\(site) stays as it was")
        }
    }
}
