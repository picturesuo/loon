// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// The ad and tracker blocker starts on (the approved plan's answer to "should blocking start on, with a per-site
/// switch?"), View > Block Ads and Trackers turns it off for every profile, and the site panel's Allow Ads is
/// remembered per profile for the site, stored the way per-site zoom is.
@MainActor
@Suite struct AdBlockingSettingsTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func blockingStartsOnAndTurningItOffIsKeptForTheLibrary() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.blocksAdsAndTrackers)
        try store.setBlocksAdsAndTrackers(false)
        #expect(!store.blocksAdsAndTrackers)
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(!reopened.blocksAdsAndTrackers)
        try reopened.setBlocksAdsAndTrackers(true)
        reopened.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'content_blocking'") == 0, "on is the absence of the row")
        #expect(try LoonStore(url: dir.database).blocksAdsAndTrackers)
    }

    @Test func anAllowedSiteIsRememberedInItsProfileOnlyAcrossReopening() throws {
        let store = try LoonStore(url: dir.database)
        let first = store.profile
        let second = ProfileID()
        try store.perform(.createProfile(id: second, name: "Work"))
        try store.setAdsAllowed(true, onSite: "https://news.example", in: first)
        try store.setAdsAllowed(true, onSite: "http://localhost:8080", in: first)
        #expect(store.adsAllowed(onSite: "https://news.example", in: first))
        #expect(!store.adsAllowed(onSite: "https://news.example", in: second))
        #expect(!store.adsAllowed(onSite: "http://news.example", in: first), "another scheme is another site")
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.adsAllowedSites == [first: ["https://news.example", "http://localhost:8080"]])
        try reopened.setAdsAllowed(false, onSite: "http://localhost:8080", in: first)
        #expect(reopened.adsAllowedSites == [first: ["https://news.example"]])
        reopened.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'ads_allowed:\(first):https://news.example' AND value = '1'") == 1)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'ads_allowed:%'") == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged")
    }

    @Test func onlyWellFormedSitesOfPresentProfilesAreAccepted() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        for site in ["https://example.com/path", "https://user@example.com", "HTTPS://example.com", "example.com", ""] {
            expectError(.invalidOperation("not a site: \(site)")) { () throws(CoreError) in
                try store.setAdsAllowed(true, onSite: site, in: profile)
            }
        }
        let missing = ProfileID()
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in
            try store.setAdsAllowed(true, onSite: "https://example.com", in: missing)
        }
        #expect(store.adsAllowedSites.isEmpty)
        store.close()
        expectError(.closed) { () throws(CoreError) in try store.setAdsAllowed(true, onSite: "https://example.com", in: profile) }
        expectError(.closed) { () throws(CoreError) in try store.setBlocksAdsAndTrackers(false) }
    }

    @Test func deletingAProfileForgetsItsAllowedSites() throws {
        let store = try LoonStore(url: dir.database)
        let kept = store.profile
        let deleted = ProfileID()
        try store.perform(.createProfile(id: deleted, name: "Work"))
        try store.setAdsAllowed(true, onSite: "https://news.example", in: kept)
        try store.setAdsAllowed(true, onSite: "https://news.example", in: deleted)
        try store.perform(.deleteProfile(deleted))
        #expect(store.adsAllowedSites == [kept: ["https://news.example"]])
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'ads_allowed:\(deleted):%'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'ads_allowed:%'") == 1)
    }

    /// A damaged row only loses that choice: the library opens, the row stays as it was and ads stay blocked there.
    @Test func malformedRowsAreIgnoredAndLeftUntouched() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        try store.setAdsAllowed(true, onSite: "https://good.example", in: profile)
        store.close()
        let raw = try RawDatabase(dir.database)
        for key in ["ads_allowed:\(profile):https://path.example/page", "ads_allowed:not-a-uuid:https://good.example",
                    "ads_allowed:\(ProfileID()):https://good.example", "ads_allowed:\(profile)"] {
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('\(key)', '1')") == SQLITE_OK)
        }
        let rows = raw.scalar("SELECT count(*) FROM meta")
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.adsAllowedSites == [profile: ["https://good.example"]])
        reopened.close()
        #expect(raw.scalar("SELECT count(*) FROM meta") == rows)
    }
}
