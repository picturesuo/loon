// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// A deleted profile's site and extension data is removed by the shell after the deletion
/// commits. The store keeps a durable record of each such profile until the shell retires it.
@MainActor
@Suite struct PendingProfileRemovalTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    func storeWithProfiles(_ count: Int) throws -> (LoonStore, [ProfileID]) {
        let store = try LoonStore(url: dir.database)
        let ids = (0..<count).map { _ in ProfileID() }
        for (i, id) in ids.enumerated() { try store.perform(.createProfile(id: id, name: "Extra \(i)")) }
        return (store, ids)
    }

    @Test func deletingAProfileRecordsItsRemovalInTheSameCommit() throws {
        let (store, ids) = try storeWithProfiles(1)
        #expect(store.pendingProfileRemovals.isEmpty)
        let effects = try store.perform(.deleteProfile(ids[0]))
        #expect(effects.deletedProfiles == [ids[0]])
        #expect(store.pendingProfileRemovals == [ids[0]])
        // The process ends without any further call: the record is already on disk.
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pendingProfileRemovals == [ids[0]])
        #expect(reopened.state.profiles[ids[0]] == nil)
        reopened.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'pending_profile_removal:\(ids[0])'") == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged")
    }

    @Test func aFailedDeletionRecordsNothing() throws {
        let (store, ids) = try storeWithProfiles(1)
        try store.openTab("kept", in: .kept(store.state.profiles[ids[0]]!.lastSelectedSpaceID))
        let before = store.state
        store.afterEachWrite = { .database(code: SQLITE_FULL, message: "disk full (simulated)") }
        expectError(.database(code: SQLITE_FULL, message: "disk full (simulated)")) { () throws(CoreError) in
            try store.perform(.deleteProfile(ids[0], discardKeptItems: true))
        }
        store.afterEachWrite = nil
        #expect(store.state == before)
        #expect(store.pendingProfileRemovals.isEmpty)
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pendingProfileRemovals.isEmpty)
        #expect(reopened.state.profiles[ids[0]] != nil)
        reopened.close()
    }

    @Test func completingRetiresExactlyThatRecord() throws {
        let (store, ids) = try storeWithProfiles(2)
        try store.perform([.deleteProfile(ids[0]), .deleteProfile(ids[1])])
        #expect(store.pendingProfileRemovals == Set(ids))
        try store.completeProfileRemoval(ids[0])
        #expect(store.pendingProfileRemovals == [ids[1]])
        expectError(.notFound("pending removal of profile \(ids[0])")) { () throws(CoreError) in
            try store.completeProfileRemoval(ids[0])
        }
        let live = store.profile
        expectError(.notFound("pending removal of profile \(live)")) { () throws(CoreError) in
            try store.completeProfileRemoval(live)
        }
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.pendingProfileRemovals == [ids[1]])
        try reopened.completeProfileRemoval(ids[1])
        reopened.close()
        #expect(try LoonStore.loadAndClosePending(dir.database).isEmpty)
    }

    @Test func aDeletedProfilesIdCannotBeReusedWhileItsDataIsPending() throws {
        let (store, ids) = try storeWithProfiles(2)
        try store.perform(.deleteProfile(ids[0]))
        expectError(.duplicateID("profile \(ids[0])")) { () throws(CoreError) in
            try store.perform(.createProfile(id: ids[0], name: "Again"))
        }
        // Not even in the batch that deletes it.
        let before = store.state
        expectError(.duplicateID("profile \(ids[1])")) { () throws(CoreError) in
            try store.perform([.deleteProfile(ids[1]), .createProfile(id: ids[1], name: "Same batch")])
        }
        #expect(store.state == before)
        #expect(store.pendingProfileRemovals == [ids[0]])
        try store.completeProfileRemoval(ids[0])
        try store.perform(.createProfile(id: ids[0], name: "Again"))
        store.close()
    }

    @Test func aRecordNamingAPresentProfileIsRefusedAndLeftUntouched() throws {
        let (store, ids) = try storeWithProfiles(1)
        store.close()
        let raw = try RawDatabase(dir.database)
        raw.execute("INSERT INTO meta (key, value) VALUES ('pending_profile_removal:\(ids[0])', '0')")
        let bytes = try fileBytes(dir.database)
        expectError(.invalidState("profile \(ids[0]) is both present and pending removal")) { () throws(CoreError) in
            try LoonStore(url: dir.database)
        }
        #expect(try fileBytes(dir.database) == bytes)
    }
}

extension LoonStore {
    static func loadAndClosePending(_ url: URL) throws -> Set<ProfileID> {
        let store = try LoonStore(url: url)
        defer { store.close() }
        return store.pendingProfileRemovals
    }
}
