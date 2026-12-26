// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import LoonCoreTestSupport
import SQLite3
import Testing
@testable import LoonCore

/// The one-click Arc import also brings each Arc profile's website sign-ins (the approved plan's Arc sign-ins
/// part: a person who switches stays signed in). Every Cookies database here is invented (`ArcCookiesFixture`) and
/// encrypted with a made-up password; reads go through the file access that fails a test reaching outside the
/// fixture, Arc's real folder above all.
@MainActor
@Suite struct ArcSignInsTests {
    let dir: TempDirectory
    let arc: URL
    let scratch: URL
    let sidebar: ArcSidebarImportTests
    /// The time the tests read at.
    static let now = Date(timeIntervalSince1970: 1_797_000_000)
    static let later = ArcCookiesFixture.chromium(now.addingTimeInterval(30 * 86_400))
    static let earlier = ArcCookiesFixture.chromium(now.addingTimeInterval(-86_400))

    init() throws {
        sidebar = try ArcSidebarImportTests()
        dir = sidebar.dir
        arc = sidebar.arc
        scratch = sidebar.scratch
    }

    func write(_ fixture: ArcCookiesFixture, profile: String) throws {
        try fixture.write(to: arc.appending(path: "User Data/\(profile)/Cookies"))
    }

    func read(_ profiles: [ArcSidebarImport.ArcProfile], password: Data = ArcCookiesFixture.password) throws -> ArcSignIns.Read {
        let key = try #require(ArcSignIns.Key(password: password))
        return ArcSignIns.read(folder: arc, profiles: profiles, key: key, scratch: scratch, now: Self.now, access: sidebar.access)
    }

    typealias Row = ArcCookiesFixture.Row

    @Test func bothValueFormsDecryptWithTheirAttributes() throws {
        // Version 24 puts the host's hash before the value; version 23 does not.
        try write(ArcCookiesFixture(version: 24, rows: [
            Row(host: ".example.com", name: "session", value: "abc123=+/;", expires: Self.later, secure: true, httpOnly: true, sameSite: 1),
            Row(host: "mail.example.com", name: "prefs", path: "/inbox", value: "dark", expires: 0, sameSite: 2),
        ]), profile: "Default")
        try write(ArcCookiesFixture(version: 23, rows: [
            Row(host: ".work.test", name: "sid", value: "üñí", expires: Self.later, secure: true, sameSite: 0),
        ]), profile: "Profile 1")
        let result = try read([.default, .custom(directory: "Profile 1")])

        let expires = ArcSidebarImport.chromiumDate(microseconds: Self.later)
        #expect(result.profiles[.default]?.cookies == [
            ArcSignIns.Cookie(name: "session", value: "abc123=+/;", domain: ".example.com", path: "/", expires: expires,
                              isSecure: true, isHTTPOnly: true, sameSite: .lax),
            ArcSignIns.Cookie(name: "prefs", value: "dark", domain: "mail.example.com", path: "/inbox", expires: nil,
                              isSecure: false, isHTTPOnly: false, sameSite: .strict),
        ])
        #expect(result.profiles[.custom(directory: "Profile 1")]?.cookies == [
            ArcSignIns.Cookie(name: "sid", value: "üñí", domain: ".work.test", path: "/", expires: expires,
                              isSecure: true, isHTTPOnly: false, sameSite: .none),
        ])
        #expect(result.unreadableFiles.isEmpty)
    }

    @Test func expiredBrokenAndPartitionedRowsAreLeftOutAndCounted() throws {
        try write(ArcCookiesFixture(version: 24, rows: [
            Row(host: "good.test", name: "keep", value: "1", expires: Self.later),
            Row(host: "old.test", name: "gone", value: "1", expires: Self.earlier),
            // Not Chromium's macOS form at all, the right prefix with a cut block, and a value moved from another host.
            Row(host: "bad.test", name: "garbage", value: "", rawEncrypted: Data("not encrypted".utf8), expires: Self.later),
            Row(host: "bad.test", name: "cut", value: "", rawEncrypted: Data("v10".utf8) + Data(repeating: 7, count: 20), expires: Self.later),
            Row(host: "bad.test", name: "moved", value: "stolen", hashedHost: "other.test", expires: Self.later),
            Row(host: "bad.test", name: "binary", value: "", rawEncrypted: ArcCookiesFixture.encrypt(
                Data(SHA256.hash(data: Data("bad.test".utf8))) + Data([0xFF, 0xFE]), password: ArcCookiesFixture.password), expires: Self.later),
            Row(host: "embed.test", name: "chips", value: "1", expires: Self.later, partition: "https://top.test"),
            // Some Chromium cookies were never encrypted; their value is plain.
            Row(host: "plain.test", name: "p", value: "visible", plainValue: true, expires: Self.later),
        ]), profile: "Default")
        let cookies = try #require(try read([.default]).profiles[.default])
        #expect(cookies.cookies.map(\.name) == ["keep", "p"])
        #expect(cookies.cookies.map(\.value) == ["1", "visible"])
        #expect(cookies.expired == 1)
        #expect(cookies.unreadable == 4)
        #expect(cookies.partitioned == 1)
    }

    /// Chosen after a run against a real Arc setup: Google ended the sign-ins a Loon copy used while Arc stayed open,
    /// so Google's and YouTube's sign-ins stay in Arc and every other site comes over.
    @Test func googleSignInsStayInArcUnread() throws {
        try write(ArcCookiesFixture(version: 24, rows: [
            Row(host: ".google.com", name: "SID", value: "g", expires: Self.later),
            Row(host: "mail.google.com", name: "OSID", value: "g", expires: Self.later),
            // Left in Arc before it is decrypted: a value that would not decrypt is not counted as unreadable.
            Row(host: "accounts.google.com", name: "LSID", value: "", rawEncrypted: Data("v10".utf8) + Data(repeating: 7, count: 20),
                expires: Self.later),
            Row(host: ".google.co.uk", name: "NID", value: "g", expires: Self.later),
            Row(host: ".youtube.com", name: "LOGIN_INFO", value: "y", expires: Self.later),
            Row(host: ".googleblog.com", name: "a", value: "1", expires: Self.later),
            Row(host: "notgoogle.com", name: "b", value: "2", expires: Self.later),
            Row(host: "google.example.test", name: "c", value: "3", expires: Self.later),
            Row(host: "google.cnn.com", name: "d", value: "4", expires: Self.later),
            Row(host: ".google.com.au", name: "NID", value: "g", expires: Self.later),
        ]), profile: "Default")
        let cookies = try #require(try read([.default]).profiles[.default])
        #expect(cookies.cookies.map(\.domain) == [".googleblog.com", "google.cnn.com", "google.example.test", "notgoogle.com"])
        #expect(cookies.leftInArc == 6)
        #expect(cookies.unreadable == 0)
    }

    @Test func everySameSiteValueMapsAsChromiumMeansIt() throws {
        // Chromium's stored values: -1 unspecified, 0 none, 1 lax, 2 strict, 3 a retired value read as unspecified.
        try write(ArcCookiesFixture(version: 24, rows: [-1, 0, 1, 2, 3].map {
            Row(host: "s.test", name: "s\($0)", value: "v", expires: Self.later, sameSite: $0)
        }), profile: "Default")
        let cookies = try #require(try read([.default]).profiles[.default]).cookies
        #expect(cookies.map(\.sameSite) == [.unspecified, .none, .lax, .strict, .unspecified])
    }

    @Test func aDatabaseWithoutThePartitionColumnIsRead() throws {
        try write(ArcCookiesFixture(version: 18, rows: [Row(host: "old.test", name: "a", value: "b", expires: Self.later)],
                                    hasPartitionColumn: false), profile: "Default")
        #expect(try read([.default]).profiles[.default]?.cookies.map(\.value) == ["b"])
    }

    @Test func theWrongKeyBringsNothing() throws {
        try write(ArcCookiesFixture(version: 24, rows: [
            Row(host: "a.test", name: "a", value: "1", expires: Self.later),
            Row(host: "b.test", name: "b", value: "2", expires: Self.later),
        ]), profile: "Default")
        let cookies = try #require(try read([.default], password: Data("another password".utf8)).profiles[.default])
        #expect(cookies.cookies.isEmpty)
        #expect(cookies.unreadable == 2)
    }

    @Test func theCopyIsReadWithItsLogAndDeleted() throws {
        try write(ArcCookiesFixture(version: 24, rows: [Row(host: "a.test", name: "a", value: "1", expires: Self.later)]),
                  profile: "Default")
        // A row only in the write-ahead log, as while Arc holds the database open.
        let url = arc.appending(path: "User Data/Default/Cookies")
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil)
        let extra = ArcCookiesFixture(version: 24, rows: [])
        let blob = extra.encrypted(Row(host: "wal.test", name: "w", value: "from the log", expires: Self.later))
        let hex = blob.map { String(format: "%02x", $0) }.joined()
        sqlite3_exec(db, """
            INSERT INTO cookies VALUES (1, 'wal.test', '', 'w', '', X'\(hex)', '/', \(Self.later), 0, 0, 0, 1, 1, 1, -1)
            """, nil, nil, nil)
        defer { sqlite3_close(db) }
        #expect(FileManager.default.fileExists(atPath: url.path + "-wal"))

        let cookies = try #require(try read([.default]).profiles[.default]).cookies
        #expect(cookies.map(\.value) == ["1", "from the log"])
        #expect((try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.isEmpty ?? true, "the copy was deleted")
    }

    @Test func aProfileWithoutCookiesIsLeftOutAndABrokenFileIsNamed() throws {
        try FileManager.default.createDirectory(at: arc.appending(path: "User Data/Profile 2"), withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: arc.appending(path: "User Data/Profile 2/Cookies"))
        let result = try read([.default, .custom(directory: "Profile 2"), .custom(directory: "../escape")])
        #expect(result.profiles.isEmpty)
        #expect(result.unreadableFiles == ["User Data/Profile 2/Cookies"])
    }
}
