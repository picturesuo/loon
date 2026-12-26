// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// The zoom a person chose for a site is kept per profile in the library, without changing the
/// schema, and only ever names the site.
@MainActor
@Suite struct PageZoomTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func aSiteIsTheSchemeHostAndNonDefaultPortOnly() {
        #expect(PageZoom.site(of: URL(string: "https://user:secret@Example.COM/a/b?q=private#frag")) == "https://example.com")
        #expect(PageZoom.site(of: URL(string: "https://example.com:443/x")) == "https://example.com")
        #expect(PageZoom.site(of: URL(string: "http://example.com:80/")) == "http://example.com")
        #expect(PageZoom.site(of: URL(string: "http://localhost:8080/page?x=1")) == "http://localhost:8080")
        #expect(PageZoom.site(of: URL(string: "HTTP://127.0.0.1:443/")) == "http://127.0.0.1:443")
        #expect(PageZoom.site(of: URL(string: "http://[::1]:8000/")) == "http://[::1]:8000")
        #expect(PageZoom.site(of: URL(string: "https://example.com")) != PageZoom.site(of: URL(string: "http://example.com")))
        for other in ["about:blank", "file:///Users/someone/page.html", "data:text/html,hi", "mailto:a@b.c", "https:///nohost"] {
            #expect(PageZoom.site(of: URL(string: other)) == nil, "\(other)")
        }
        #expect(PageZoom.site(of: nil) == nil)
    }

    @Test func stepsStayOnAGridThatReturnsToActualSize() {
        var zoom = 1.0
        for _ in 0..<7 { zoom = PageZoom.zoom(zoom, steps: 1) }
        #expect(abs(zoom - pow(1.1, 7)) < 1e-12)
        for _ in 0..<7 { zoom = PageZoom.zoom(zoom, steps: -1) }
        #expect(zoom == 1)
        #expect(PageZoom.zoom(1, steps: 2) == pow(1.1, 2))
        // The range is the same as before: 0.3 to 5.
        #expect(PageZoom.zoom(1, steps: 100) == 5)
        #expect(PageZoom.zoom(5, steps: 1) == 5)
        #expect(PageZoom.zoom(1, steps: -100) == 0.3)
        #expect(PageZoom.zoom(0.3, steps: -1) == 0.3)
        #expect(PageZoom.zoom(5, steps: -1) < 5)
        #expect(PageZoom.zoom(.nan, steps: 1) == 1.1)
    }

    @Test func aZoomIsRememberedPerProfileAndSiteAcrossReopening() throws {
        let store = try LoonStore(url: dir.database)
        let first = store.profile
        let second = ProfileID()
        try store.perform(.createProfile(id: second, name: "Work"))
        try store.setPageZoom(1.21, forSite: "https://example.com", in: first)
        try store.setPageZoom(0.9, forSite: "https://example.com", in: second)
        try store.setPageZoom(1.5, forSite: "http://localhost:8080", in: first)
        #expect(store.pageZoom(forSite: "https://example.com", in: first) == 1.21)
        #expect(store.pageZoom(forSite: "https://example.com", in: second) == 0.9)
        #expect(store.pageZoom(forSite: "https://other.example", in: first) == nil)
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pageZooms == [first: ["https://example.com": 1.21, "http://localhost:8080": 1.5],
                                       second: ["https://example.com": 0.9]])
        // Actual size forgets the site.
        try reopened.setPageZoom(1, forSite: "http://localhost:8080", in: first)
        try reopened.setPageZoom(nil, forSite: "https://example.com", in: second)
        #expect(reopened.pageZooms == [first: ["https://example.com": 1.21]])
        reopened.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'page_zoom:%'") == 1)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'page_zoom:\(first):https://example.com' AND value = '1.21'") == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged, so earlier builds of this schema still open the file")
    }

    @Test func onlyWellFormedSitesAndZoomsAreAccepted() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        for site in ["https://example.com/path", "https://user@example.com", "https://example.com?q=1", "HTTPS://example.com",
                     "https://example.com:443", "file:///tmp", "example.com", ""] {
            expectError(.invalidOperation("not a site: \(site)")) { () throws(CoreError) in
                try store.setPageZoom(1.5, forSite: site, in: profile)
            }
        }
        for zoom in [0.29, 5.01, .nan, .infinity, 0, -1] {
            expectError(.invalidSettings("page zoom \(zoom)")) { () throws(CoreError) in
                try store.setPageZoom(zoom, forSite: "https://example.com", in: profile)
            }
        }
        let missing = ProfileID()
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in
            try store.setPageZoom(1.5, forSite: "https://example.com", in: missing)
        }
        #expect(store.pageZooms.isEmpty)
        store.close()
        expectError(.closed) { () throws(CoreError) in try store.setPageZoom(1.5, forSite: "https://example.com", in: profile) }
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'page_zoom:%'") == 0)
    }

    /// A damaged or unexpected zoom row only loses that zoom: the library opens, the row stays
    /// as it was (nothing is repaired silently) and the site shows at actual size.
    @Test func malformedRowsAreIgnoredAndLeftUntouched() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        try store.setPageZoom(1.21, forSite: "https://good.example", in: profile)
        store.close()
        let gone = ProfileID()
        let raw = try RawDatabase(dir.database)
        let malformed = [
            ("page_zoom:\(profile):https://text.example", "large"),
            ("page_zoom:\(profile):https://nan.example", "nan"),
            ("page_zoom:\(profile):https://huge.example", "9"),
            ("page_zoom:\(profile):https://tiny.example", "0.1"),
            ("page_zoom:\(profile):https://one.example", "1"),
            ("page_zoom:\(profile):https://path.example/private/page", "1.5"),
            ("page_zoom:\(profile):https://user@cred.example", "1.5"),
            ("page_zoom:\(profile):file:///tmp", "1.5"),
            ("page_zoom:\(profile)", "1.5"),
            ("page_zoom:not-a-uuid:https://good.example", "1.5"),
            ("page_zoom:\(gone):https://good.example", "1.5"),
        ]
        for (key, value) in malformed {
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('\(key)', '\(value)')") == SQLITE_OK)
        }
        let rowsBefore = raw.scalar("SELECT count(*) FROM meta")
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pageZooms == [profile: ["https://good.example": 1.21]])
        #expect(reopened.pageZoom(forSite: "https://huge.example", in: profile) == nil)
        reopened.close()
        #expect(raw.scalar("SELECT count(*) FROM meta") == rowsBefore, "no row was repaired or removed")
        // Choosing a zoom for such a site replaces its row.
        let again = try LoonStore(url: dir.database)
        try again.setPageZoom(1.1, forSite: "https://huge.example", in: profile)
        #expect(again.pageZoom(forSite: "https://huge.example", in: profile) == 1.1)
        again.close()
        #expect(raw.scalar("SELECT count(*) FROM meta") == rowsBefore)
    }

    /// A library from before page zoom existed opens unchanged, with no zoom remembered.
    @Test func aLibraryWithoutZoomsOpensUnchanged() throws {
        let store = try LoonStore(url: dir.database)
        try store.openTab("a")
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'page_zoom:%'") == 0)
        raw.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let bytes = try fileBytes(dir.database)
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pageZooms.isEmpty)
        reopened.close()
        raw.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        #expect(try fileBytes(dir.database) == bytes)
    }

    /// Deleting a profile forgets its zooms in the same commit; other profiles keep theirs.
    @Test func deletingAProfileForgetsItsZoomsWithTheDeletion() throws {
        let store = try LoonStore(url: dir.database)
        let kept = store.profile
        let deleted = ProfileID()
        try store.perform(.createProfile(id: deleted, name: "Gone"))
        try store.setPageZoom(1.5, forSite: "https://example.com", in: kept)
        try store.setPageZoom(2, forSite: "https://example.com", in: deleted)
        try store.setPageZoom(0.5, forSite: "https://secret.example", in: deleted)

        // A deletion that fails to write keeps them.
        store.afterEachWrite = { .database(code: SQLITE_FULL, message: "disk full (simulated)") }
        expectError(.database(code: SQLITE_FULL, message: "disk full (simulated)")) { () throws(CoreError) in
            try store.perform(.deleteProfile(deleted))
        }
        store.afterEachWrite = nil
        #expect(store.pageZooms[deleted]?.count == 2)

        try store.perform(.deleteProfile(deleted))
        #expect(store.pageZooms == [kept: ["https://example.com": 1.5]])
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'page_zoom:\(deleted):%'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'page_zoom:\(kept):%'") == 1)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'pending_profile_removal:\(deleted)'") == 1)
    }
}
