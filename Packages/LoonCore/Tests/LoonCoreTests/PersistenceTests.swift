// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

@MainActor
@Suite struct PersistenceTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// A store with some content, closed, returning the state it saved.
    func seed() throws -> BrowserState {
        let store = try LoonStore(url: dir.database)
        let folder = try store.folder("Folder")
        try store.openTab("kept", in: .kept(store.space), parent: folder)
        try store.openTab("temp")
        let state = store.state
        store.close()
        return state
    }

    @Test func stateSurvivesAFreshStoreInstance() throws {
        let saved = try seed()
        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA application_id") == Int(Schema.applicationID))
        store.close()
    }

    @Test func aSecondStoreOnTheSameFileIsRefused() throws {
        let store = try LoonStore(url: dir.database)
        expectError(.storeLocked) { () throws(CoreError) in try LoonStore(url: dir.database) }
        store.close()
        let again = try LoonStore(url: dir.database)
        again.close()
        expectError(.closed) { () throws(CoreError) in try again.perform(.archiveIdleTabs(keeping: [])) }
    }

    @Test func newerSchemaIsRefusedAndLeftUntouched() throws {
        _ = try seed()
        try RawDatabase(dir.database).execute("PRAGMA user_version = 99")
        let bytes = try fileBytes(dir.database)
        expectError(.schemaTooNew(found: 99, supported: currentSchemaVersion)) { () throws(CoreError) in try LoonStore(url: dir.database) }
        #expect(try fileBytes(dir.database) == bytes)
    }

    @Test func foreignDatabasesAreRefusedAndLeftUntouched() throws {
        let raw = try RawDatabase(dir.database)
        raw.execute("CREATE TABLE bookmarks (url TEXT); INSERT INTO bookmarks VALUES ('https://example.test')")
        let bytes = try fileBytes(dir.database)
        expectError(.notALoonDatabase) { () throws(CoreError) in try LoonStore(url: dir.database) }
        #expect(try fileBytes(dir.database) == bytes)
        #expect(raw.scalar("SELECT count(*) FROM bookmarks") == 1)
    }

    @Test func nonDatabaseFilesAreRefusedAndLeftUntouched() throws {
        let junk = Data(repeating: 0x5A, count: 8192)
        try junk.write(to: dir.database)
        do {
            _ = try LoonStore(url: dir.database)
            Issue.record("opened a junk file")
        } catch {
            guard case .database(let code, _) = error else { Issue.record("unexpected \(error)"); return }
            #expect(code == SQLITE_NOTADB)
        }
        #expect(try fileBytes(dir.database) == junk)
    }

    @Test func databasesBreakingInvariantsAreRefusedNotRepaired() throws {
        _ = try seed()
        // Two root kept items with the same position.
        let raw = try RawDatabase(dir.database)
        raw.execute("UPDATE nodes SET parent_id = NULL, position = 0 WHERE section = 'kept'")
        let rows = raw.scalar("SELECT count(*) FROM nodes")
        do {
            _ = try LoonStore(url: dir.database)
            Issue.record("opened an inconsistent database")
        } catch {
            guard case .invalidState(let reason) = error else { Issue.record("unexpected \(error)"); return }
            #expect(reason.contains("not dense"))
        }
        #expect(raw.scalar("SELECT count(*) FROM nodes") == rows, "nothing was deleted to make it load")

        // A folder parented under its own child: Folder -> Loop -> Folder.
        raw.execute("""
            INSERT INTO nodes SELECT '00000000-0000-0000-0000-0000000000AA', 'folder', section, owner_id,
                id, 0, 'Loop', NULL, NULL, NULL, 1, NULL, 0, 0
            FROM nodes WHERE kind = 'folder';
            UPDATE nodes SET parent_id = '00000000-0000-0000-0000-0000000000AA', position = 0
                WHERE kind = 'folder' AND title = 'Folder';
            UPDATE nodes SET parent_id = (SELECT id FROM nodes WHERE title = 'Folder'), position = 1
                WHERE kind = 'tab' AND section = 'kept';
            """)
        do {
            _ = try LoonStore(url: dir.database)
            Issue.record("opened a cyclic tree")
        } catch {
            guard case .invalidState(let reason) = error else { Issue.record("unexpected \(error)"); return }
            #expect(reason.contains("cycle"))
        }
    }

    /// A refusal changes no row. SQLite may still checkpoint a leftover write-ahead log into the file,
    /// so this compares the library's contents (a logical dump), never its bytes.
    @Test func aRefusedLibraryWithAHotWriteAheadLogKeepsItsContents() throws {
        _ = try seed()
        // Copy the files while a writer still holds the broken rows only in its log, as after a crash.
        let raw = try RawDatabase(dir.database)
        raw.execute("UPDATE nodes SET parent_id = NULL, position = 0 WHERE section = 'kept'")
        let hot = try TempDirectory(), reference = try TempDirectory()
        for name in ["loom.sqlite", "loom.sqlite-wal"] {
            let source = dir.url.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: hot.url.appendingPathComponent(name))
            try FileManager.default.copyItem(at: source, to: reference.url.appendingPathComponent(name))
        }
        #expect(try fileBytes(hot.url.appendingPathComponent("loom.sqlite-wal")).count > 0, "the broken rows are only in the log")
        let before = try logicalDump(reference.database)
        #expect(before.contains("INSERT INTO nodes"))

        do {
            _ = try LoonStore(url: hot.database)
            Issue.record("opened an inconsistent database")
        } catch {
            guard case .invalidState = error else { Issue.record("unexpected \(error)"); return }
        }
        #expect(try logicalDump(hot.database) == before)
    }

    @Test func aFailedMigrationRollsBackCompletely() throws {
        let saved = try seed()
        let next = currentSchemaVersion + 1
        let broken = Schema.migrations + [
            Migration(version: next) { db throws(CoreError) in
                try db.execute("ALTER TABLE spaces ADD COLUMN placement TEXT NOT NULL DEFAULT 'left'")
                try db.execute("UPDATE spaces SET placement = 'right'")
                throw .database(code: SQLITE_IOERR, message: "simulated failure")
            },
        ]
        expectError(.database(code: SQLITE_IOERR, message: "simulated failure")) { () throws(CoreError) in
            try LoonStore(url: dir.database, clock: Date.init, migrations: broken, busyTimeoutMilliseconds: 100)
        }
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion)
        #expect(raw.execute("SELECT placement FROM spaces") != SQLITE_OK, "the new column was rolled back")

        // A working migration then applies, and the data is intact.
        let fixed = Schema.migrations + [
            Migration(version: next) { db throws(CoreError) in
                try db.execute("ALTER TABLE spaces ADD COLUMN placement TEXT NOT NULL DEFAULT 'left'")
            },
        ]
        let store = try LoonStore(url: dir.database, clock: Date.init, migrations: fixed, busyTimeoutMilliseconds: 100)
        #expect(store.state == saved)
        store.close()
        #expect(raw.scalar("PRAGMA user_version") == next)
        expectError(.schemaTooNew(found: next, supported: currentSchemaVersion)) { () throws(CoreError) in try LoonStore(url: dir.database) }
    }

    @Test func aWriteFailingMidTransactionChangesNothing() throws {
        let store = try LoonStore(url: dir.database)
        let folder = try store.folder("Folder")
        for i in 0..<5 { try store.openTab("tab\(i)", in: .kept(store.space), parent: folder) }
        let other = SpaceID()
        try store.perform(.createSpace(id: other, profileID: store.profile, name: "Other"))
        let before = store.state

        // Moving the folder rewrites six node rows; fail after the third.
        var writes = 0
        store.afterEachWrite = {
            writes += 1
            return writes == 3 ? .database(code: SQLITE_FULL, message: "disk full (simulated)") : nil
        }
        expectError(.database(code: SQLITE_FULL, message: "disk full (simulated)")) { () throws(CoreError) in
            try store.perform(.move([folder], to: Location(.kept(other))))
        }
        #expect(writes == 3)
        #expect(store.state == before, "published state is unchanged")
        store.afterEachWrite = nil

        // The store keeps working and the file holds only committed state.
        try store.perform(.renameSpace(other, name: "Renamed"))
        let committed = store.state
        store.close()
        let fresh = try LoonStore(url: dir.database)
        #expect(fresh.state == committed)
        #expect(fresh.state.nodes[folder]?.container == .kept(before.selectedSpaceID))
        fresh.close()
    }

    @Test func aWriteBlockedByAnotherConnectionFailsCleanly() throws {
        let store = try LoonStore(url: dir.database, clock: Date.init, migrations: Schema.migrations, busyTimeoutMilliseconds: 50)
        let before = store.state
        let blocker = try RawDatabase(dir.database)
        #expect(blocker.execute("BEGIN IMMEDIATE") == SQLITE_OK)

        do {
            try store.perform(.createSpace(profileID: store.profile, name: "Blocked"))
            Issue.record("write succeeded under another writer")
        } catch {
            guard case .database(let code, _) = error else { Issue.record("unexpected \(error)"); return }
            #expect(code & 0xFF == SQLITE_BUSY)
        }
        #expect(store.state == before)

        blocker.execute("ROLLBACK")
        try store.perform(.createSpace(profileID: store.profile, name: "Unblocked"))
        #expect(store.state.spaces.count == 2)
        store.close()
    }

    @Test func sessionStateIsStoredDiscardedWithItsTabAndOpaque() throws {
        let store = try LoonStore(url: dir.database)
        let tab = try store.openTab("page")
        let blob = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 * 7) })
        try store.setSessionState(blob, for: tab)
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(try reopened.sessionState(for: tab) == blob)
        try reopened.perform(.deleteNode(tab))
        #expect(try reopened.sessionState(for: tab) == nil)
        expectError(.notFound("tab \(tab)")) { () throws(CoreError) in try reopened.setSessionState(blob, for: tab) }
        reopened.close()
        #expect(try RawDatabase(dir.database).scalar("SELECT count(*) FROM tab_sessions") == 0)
    }
}
