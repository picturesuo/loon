// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// Loon brings the passwords each Arc profile saved (the approved plan's arc-passwords part: "copy each Arc profile's
/// Login Data, read logins, decrypt v10 with ArcSignIns.Key", leaving Arc's files unchanged). Every Login Data here is
/// invented (`ArcLoginDataFixture`) and encrypted with a made-up password; reads go through the file access that fails
/// a test reaching outside the fixture, Arc's real folder above all.
@MainActor
@Suite struct ArcPasswordsTests {
    let sidebar: ArcSidebarImportTests
    var arc: URL { sidebar.arc }
    var scratch: URL { sidebar.scratch }
    typealias Row = ArcLoginDataFixture.Row

    init() throws { sidebar = try ArcSidebarImportTests() }

    func write(_ rows: [Row], profile: String) throws {
        try ArcLoginDataFixture(rows: rows).write(to: arc.appending(path: "User Data/\(profile)/Login Data"))
    }

    func read(_ profiles: [ArcSidebarImport.ArcProfile], password: Data = ArcCookiesFixture.password) throws -> ArcPasswords.Read {
        let key = try #require(ArcSignIns.Key(password: password))
        return ArcPasswords.read(folder: arc, profiles: profiles, key: key, scratch: scratch, access: sidebar.access)
    }

    @Test func eachProfilesPasswordsDecryptNewestFirstWithItsNeverList() throws {
        try write([
            Row(address: "https://accounts.example.test/signin?next=%2F", user: "sam@example.test", password: "correct horse 🐎",
                created: 13_000_000_000_000_001),
            Row(address: "https://example.test/", user: "", password: "no-name", created: 13_000_000_000_000_002),
            // Made first, but its password changed last: Chromium keeps `date_created` and sets the other date.
            Row(address: "https://changed.example.test/", user: "c", password: "changed-later", created: 13_000_000_000_000_000,
                modified: 13_000_000_000_000_003),
            .never("https://shop.example.test/login"),
            Row(address: "https://broken.example.test/", user: "x", password: "", rawPassword: Data("v10broken".utf8)),
            Row(address: "https://federated.example.test/", user: "y", password: "", rawPassword: Data()),
            Row(address: "https://basic.example.test/", user: "z", password: "basic", scheme: 1),
        ], profile: "Default")
        try write([Row(address: "https://work.test/", user: "w", password: "w-pass")], profile: "Profile 1")
        try write([], profile: "Profile 2")
        let before = try Data(contentsOf: arc.appending(path: "User Data/Default/Login Data"))

        let result = try read([.default, .custom(directory: "Profile 1"), .custom(directory: "Profile 2")])

        let home = try #require(result.profiles[.default])
        #expect(home.logins == [
            ArcPasswords.Login(address: "https://changed.example.test/", user: "c", password: "changed-later"),
            ArcPasswords.Login(address: "https://example.test/", user: "", password: "no-name"),
            ArcPasswords.Login(address: "https://accounts.example.test/signin?next=%2F", user: "sam@example.test",
                               password: "correct horse 🐎"),
        ])
        #expect(home.never == ["https://shop.example.test/login"])
        #expect(home.unreadable == 1)
        #expect(home.notForms == 1, "the HTTP authentication row; the sign-in through another site has no password to count")
        #expect(result.profiles[.custom(directory: "Profile 1")]?.logins.map(\.password) == ["w-pass"])
        #expect(result.profiles[.custom(directory: "Profile 2")] == nil, "a file with no rows is left out")
        #expect(result.unreadableFiles.isEmpty)
        #expect(try Data(contentsOf: arc.appending(path: "User Data/Default/Login Data")) == before, "Arc's file is unchanged")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.isEmpty ?? true, "the copies were deleted")
    }

    @Test func anotherKeyReadsNoPassword() throws {
        try write([Row(address: "https://example.test/", user: "a", password: "secret")], profile: "Default")
        let result = try read([.default], password: Data("some other password".utf8))
        #expect(result.profiles[.default]?.logins == [])
        #expect(result.profiles[.default]?.unreadable == 1)
    }

    @Test func aProfileWithoutPasswordsIsLeftOutAndABrokenFileIsNamed() throws {
        try FileManager.default.createDirectory(at: arc.appending(path: "User Data/Profile 2"), withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: arc.appending(path: "User Data/Profile 2/Login Data"))
        let result = try read([.default, .custom(directory: "Profile 2"), .custom(directory: "../escape")])
        #expect(result.profiles.isEmpty)
        #expect(result.unreadableFiles == ["User Data/Profile 2/Login Data"])
        #expect((try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.isEmpty ?? true, "the copy was deleted")
    }

    /// A read that Loon quit or crashed during leaves its copy; the next launch deletes it, and nothing else.
    @Test func copiesALaunchFindsAreDeletedAndNothingElse() throws {
        for name in ["arc-logins-1", "arc-cookies-2", "keep-me", "arc-history-3", "arc-other"] {
            try FileManager.default.createDirectory(at: scratch.appending(path: "\(name)/x"), withIntermediateDirectories: true)
        }
        ArcSignIns.removeLeftoverCopies(in: scratch)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).sorted() == ["arc-other", "keep-me"])
    }

    /// Settings > Passwords' Bring from Arc… finds the profile an earlier import went into, so each Arc profile's
    /// passwords go where its sidebar went.
    @Test func theProfileAnEarlierImportWentIntoIsFound() throws {
        let library = try sidebar.read()
        let store = try LoonStore(url: sidebar.dir.database)
        let home = store.profile
        #expect(ArcSidebarImport.importedInto(library.sidebar, state: store.state) == nil, "nothing came over yet")
        let plan = try ArcSidebarImport.plan(library, into: home, state: store.state)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        let other = ProfileID()
        try store.perform([.createProfile(id: other, name: "Other")])
        #expect(ArcSidebarImport.importedInto(library.sidebar, state: store.state, preferred: other) == home)
        let work = try #require(store.state.orderedProfiles.first { $0.name == "Work" }).id
        #expect(ArcSidebarImport.loonProfileID(for: .custom(directory: "Profile 1"), into: home) == work)
    }
}
