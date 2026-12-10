// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// A profile's engine (the approved plan for Chromium profiles): New Profile offers WebKit, the default, or
/// Chromium; the choice is kept for the profile's life in one additive column, and every profile of a library
/// from before it is WebKit's.
@MainActor
@Suite struct ProfileEngineTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func aChromiumProfileKeepsItsEngineAcrossReopeningAndANewProfileIsWebKit() throws {
        let store = try LoonStore(url: dir.database)
        let chromium = ProfileID(), webkit = ProfileID()
        try store.perform(.createProfile(id: chromium, name: "Work", engine: .chromium))
        try store.perform(.createProfile(id: webkit, name: "Home"))
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.profiles[chromium]?.engine == .chromium)
        #expect(reopened.state.profiles[webkit]?.engine == .webkit)
        #expect(reopened.state.profiles[reopened.profile]?.engine == .webkit, "the first profile of a new library")
        try reopened.perform(.renameProfile(chromium, name: "Office"))
        reopened.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.text("SELECT engine FROM profiles WHERE id = '\(chromium)'") == "chromium", "a rename keeps the engine")
    }

    @Test func aLibraryFromBeforeEnginesOpensWithEveryProfileOnWebKitAndOlderBuildsRefuseItAfter() throws {
        // Made by the build before engines: every schema up to history.
        let beforeEngines = Array(Schema.migrations.prefix(Schema.historyVersion))
        let old = try LoonStore(url: dir.database, clock: Date.init, migrations: beforeEngines, busyTimeoutMilliseconds: 100)
        let second = ProfileID()
        try old.perform(.createProfile(id: second, name: "Second"))
        try old.openTab("kept", in: .kept(old.space))
        let saved = old.state
        old.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("PRAGMA user_version") == Schema.historyVersion)
        #expect(raw.scalar("SELECT count(*) FROM pragma_table_info('profiles') WHERE name = 'engine'") == 0)

        let upgraded = try LoonStore(url: dir.database)
        #expect(upgraded.state == saved)
        #expect(upgraded.state.profiles.values.allSatisfy { $0.engine == .webkit })
        upgraded.close()
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)
        #expect(raw.scalar("SELECT count(*) FROM profiles WHERE engine = 'webkit'") == 2)

        let bytes = try fileBytes(dir.database)
        expectError(.schemaTooNew(found: currentSchemaVersion, supported: Schema.historyVersion)) { () throws(CoreError) in
            try LoonStore(url: dir.database, clock: Date.init, migrations: beforeEngines, busyTimeoutMilliseconds: 100)
        }
        #expect(try fileBytes(dir.database) == bytes)
    }

    @Test func theDatabaseRefusesAnEngineItDoesNotKnow() throws {
        let store = try LoonStore(url: dir.database)
        let id = store.profile
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("UPDATE profiles SET engine = 'gecko' WHERE id = '\(id)'") == SQLITE_CONSTRAINT)
    }

    /// A library from before engines that cannot be written is read as stored, unchanged, every profile on WebKit.
    @Test func aReadOnlyLibraryFromBeforeEnginesOpensUnchangedOnWebKit() throws {
        let old = try LoonStore(url: dir.database, clock: Date.init, migrations: Array(Schema.migrations.prefix(Schema.historyVersion)),
                                busyTimeoutMilliseconds: 100)
        let saved = old.state
        old.close()
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        defer { setPermissions(0o644) }

        let readOnly = try LoonStore(url: dir.database)
        #expect(readOnly.state == saved)
        #expect(readOnly.state.profiles.values.allSatisfy { $0.engine == .webkit })
        readOnly.close()
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == Schema.historyVersion)
    }
}
