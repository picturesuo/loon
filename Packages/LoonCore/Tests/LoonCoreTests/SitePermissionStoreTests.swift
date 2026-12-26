// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Camera and Microphone are Ask, Allow or Block per site and profile, Ask by default, kept in the library's `meta`
/// table (the site panel's plan: "Camera and Microphone each offer Ask (default), Allow and Block, stored per site in
/// the profile's meta table"). A deleted profile's answers go with it, as its zooms and allowed ad sites do.
@MainActor
@Suite struct SitePermissionStoreTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func answersAreKeptPerProfileSiteAndCapabilityAcrossReopening() throws {
        let store = try LoonStore(url: dir.database)
        let first = store.profile
        let second = ProfileID()
        try store.perform(.createProfile(id: second, name: "Work"))
        #expect(store.sitePermission(.camera, onSite: "https://meet.example", in: first) == .ask, "Ask is the default")
        try store.setSitePermission(.allow, for: .camera, onSite: "https://meet.example", in: first)
        try store.setSitePermission(.block, for: .microphone, onSite: "https://meet.example", in: first)
        try store.setSitePermission(.block, for: .camera, onSite: "http://localhost:8080", in: first)
        #expect(store.sitePermission(.camera, onSite: "https://meet.example", in: second) == .ask, "another profile asks")
        #expect(store.sitePermission(.camera, onSite: "http://meet.example", in: first) == .ask, "another scheme is another site")
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.sitePermissions == [first: ["https://meet.example": [.camera: .allow, .microphone: .block],
                                                     "http://localhost:8080": [.camera: .block]]])
        #expect(reopened.sitePermission(.microphone, onSite: "https://meet.example", in: first) == .block)
        try reopened.setSitePermission(.ask, for: .camera, onSite: "http://localhost:8080", in: first)
        try reopened.setSitePermission(.block, for: .camera, onSite: "https://meet.example", in: first)
        #expect(reopened.sitePermissions == [first: ["https://meet.example": [.camera: .block, .microphone: .block]]])
        reopened.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'site_permission:\(first):camera:https://meet.example' AND value = 'block'") == 1)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'site_permission:\(first):microphone:https://meet.example' AND value = 'block'") == 1)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'site_permission:%'") == 2, "Ask leaves no row")
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged")
    }

    @Test func onlyWellFormedSitesOfPresentProfilesAreAccepted() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        for site in ["https://example.com/path", "https://user@example.com", "HTTPS://example.com", "example.com", ""] {
            expectError(.invalidOperation("not a site: \(site)")) { () throws(CoreError) in
                try store.setSitePermission(.allow, for: .camera, onSite: site, in: profile)
            }
        }
        let missing = ProfileID()
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in
            try store.setSitePermission(.allow, for: .camera, onSite: "https://example.com", in: missing)
        }
        #expect(store.sitePermissions.isEmpty)
        store.close()
        expectError(.closed) { () throws(CoreError) in
            try store.setSitePermission(.allow, for: .camera, onSite: "https://example.com", in: profile)
        }
    }

    @Test func deletingAProfileForgetsItsAnswers() throws {
        let store = try LoonStore(url: dir.database)
        let kept = store.profile
        let deleted = ProfileID()
        try store.perform(.createProfile(id: deleted, name: "Work"))
        try store.setSitePermission(.allow, for: .camera, onSite: "https://meet.example", in: kept)
        try store.setSitePermission(.block, for: .microphone, onSite: "https://meet.example", in: deleted)
        try store.perform(.deleteProfile(deleted))
        #expect(store.sitePermissions == [kept: ["https://meet.example": [.camera: .allow]]])
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'site_permission:\(deleted):%'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'site_permission:%'") == 1)
    }

    /// A damaged row, or one a later build wrote, only loses that answer: the library opens, the row stays as it was
    /// and the site asks.
    @Test func rowsThisBuildCannotReadAreIgnoredAndLeftUntouched() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        try store.setSitePermission(.block, for: .camera, onSite: "https://good.example", in: profile)
        store.close()
        let raw = try RawDatabase(dir.database)
        for (key, value) in [("site_permission:\(profile):camera:https://path.example/page", "block"),
                             ("site_permission:\(profile):location:https://good.example", "block"),
                             ("site_permission:\(profile):microphone:https://good.example", "sometimes"),
                             ("site_permission:\(profile):microphone:https://other.example", "ask"),
                             ("site_permission:not-a-uuid:camera:https://good.example", "allow"),
                             ("site_permission:\(ProfileID()):camera:https://good.example", "allow"),
                             ("site_permission:\(profile):camera", "allow")] {
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('\(key)', '\(value)')") == SQLITE_OK)
        }
        let rows = raw.scalar("SELECT count(*) FROM meta")
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.sitePermissions == [profile: ["https://good.example": [.camera: .block]]])
        reopened.close()
        #expect(raw.scalar("SELECT count(*) FROM meta") == rows)
    }
}
