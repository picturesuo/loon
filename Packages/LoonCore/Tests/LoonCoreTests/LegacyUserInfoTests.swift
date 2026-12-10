// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Builds before URL userinfo was dropped could store `user:password@` in `nodes.url`,
/// `nodes.home_url` and `archive.url`. Opening such a library rewrites exactly those characters
/// out of those columns, once, atomically, and changes nothing else. Every check reads the raw
/// SQL text: loading the store strips userinfo in memory, so the model alone cannot tell a
/// scrubbed file from an unscrubbed one.
@MainActor
@Suite struct LegacyUserInfoTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// The rows a library written by an older build might hold, by node or archive entry.
    struct Legacy {
        var unselected: NodeID
        var kept: NodeID
        var archived: NodeID
        var selected: NodeID
        var plain: NodeID
        var payload: NodeID
        var mail: NodeID
    }

    /// Stored text before, and the text expected after the scrub.
    static let unselectedURL = ("https://us%40er:p%3Ass%20w@host.test:8443/a%20b?q=a@b&x=1#frag@x",
                                "https://host.test:8443/a%20b?q=a@b&x=1#frag@x")
    static let keptURL = ("http://keptuser:KEPT-SECRET@[::1]:8080/k", "http://[::1]:8080/k")
    static let keptHome = ("https://homeuser:HOME-SECRET@home.test/start", "https://home.test/start")
    static let archivedURL = ("http://arch:ARCH-SECRET@archive.test/old?y=2", "http://archive.test/old?y=2")
    static let emptyPassword = ("http://emptypass:@empty.test/e", "http://empty.test/e")
    /// No userinfo, but `@` in the path, query and fragment: never changed.
    static let plainURL = "https://medium.test/@writer/post?mail=a@b.test#@top"
    /// Not hierarchical: the first `://` sits inside the payload, so a naive slice would cut it.
    static let payloadURL = "data:text/plain,see%20http://u:PAYLOAD@h.test/x"
    static let mailURL = "mailto:someone@mail.test"

    /// A library with customization, a page zoom, a pending profile removal, a session blob and
    /// every kind of URL row, then rewritten on disk the way an older build stored them.
    func legacyLibrary() throws -> Legacy {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        var settings = store.state.spaces[space]!.settings
        settings.compactMode = true
        settings.sidebarWidth = 333
        try store.perform([.updateSpaceSettings(space, settings), .renameSpace(space, name: "Legacy")])
        let doomed = ProfileID()
        try store.perform([.createProfile(id: doomed, name: "Doomed"), .deleteProfile(doomed)])
        try store.setPageZoom(1.5, forSite: "https://host.test:8443", in: store.profile)

        let unselected = try store.openTab("unselected")
        let kept = try store.openTab("kept", in: .kept(space))
        let archived = try store.openTab("archived")
        try store.perform(.closeTab(archived))
        let plain = try store.openTab("plain")
        let payload = try store.openTab("payload")
        let mail = try store.openTab("mail")
        let selected = try store.openTab("selected")
        try store.setSessionState(Data((0..<512).map { UInt8(truncatingIfNeeded: $0 * 13) }), for: unselected)
        store.close()

        let raw = try RawDatabase(dir.database)
        func set(_ table: String, _ column: String, _ id: NodeID, _ text: String) {
            #expect(raw.execute("UPDATE \(table) SET \(column) = '\(text)' WHERE id = '\(id)'") == SQLITE_OK)
        }
        set("nodes", "url", unselected, Self.unselectedURL.0)
        set("nodes", "url", kept, Self.keptURL.0)
        set("nodes", "home_url", kept, Self.keptHome.0)
        set("archive", "url", archived, Self.archivedURL.0)
        set("nodes", "url", selected, Self.emptyPassword.0)
        set("nodes", "url", plain, Self.plainURL)
        set("nodes", "url", payload, Self.payloadURL)
        set("nodes", "url", mail, Self.mailURL)
        return Legacy(unselected: unselected, kept: kept, archived: archived, selected: selected, plain: plain,
                      payload: payload, mail: mail)
    }

    func text(_ table: String, _ column: String, _ id: NodeID) throws -> String? {
        try RawDatabase(dir.database).text("SELECT \(column) FROM \(table) WHERE id = '\(id)'")
    }

    /// Every stored value except the three URL columns, as text, for before/after comparison.
    func everythingButURLs() throws -> [String] {
        let raw = try RawDatabase(dir.database)
        return raw.rows("""
            SELECT id, kind, section, owner_id, parent_id, position, title, custom_title, is_expanded, display_mode,
                   created_at, last_active_at FROM nodes ORDER BY id
            """)
            + raw.rows("SELECT id, profile_id, space_id, title, archived_at, reason FROM archive ORDER BY id")
            + raw.rows("SELECT * FROM profiles ORDER BY id")
            + raw.rows("SELECT * FROM spaces ORDER BY id")
            + raw.rows("SELECT key, value FROM meta ORDER BY key")
            + raw.rows("SELECT node_id, hex(data), updated_at FROM tab_sessions ORDER BY node_id")
            + raw.rows("PRAGMA user_version") + raw.rows("PRAGMA application_id")
    }

    @Test func openingRemovesLegacyUserinfoFromEveryStoredURLColumn() throws {
        let legacy = try legacyLibrary()
        let store = try LoonStore(url: dir.database)
        store.close()

        #expect(try text("nodes", "url", legacy.unselected) == Self.unselectedURL.1)
        #expect(try text("nodes", "url", legacy.kept) == Self.keptURL.1)
        #expect(try text("nodes", "home_url", legacy.kept) == Self.keptHome.1)
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.1)
        #expect(try text("nodes", "url", legacy.selected) == Self.emptyPassword.1)
        // The same result the in-memory model already shows, byte for byte.
        for (stored, scrubbed) in [Self.unselectedURL, Self.keptURL, Self.keptHome, Self.archivedURL, Self.emptyPassword] {
            #expect(URL(string: stored)!.removingUserInfo.absoluteString == scrubbed)
        }
        let raw = try RawDatabase(dir.database)
        for secret in ["us%40er", "KEPT-SECRET", "HOME-SECRET", "ARCH-SECRET", "emptypass"] {
            #expect(raw.scalar("""
                SELECT count(*) FROM nodes WHERE instr(ifnull(url, ''), '\(secret)') OR instr(ifnull(home_url, ''), '\(secret)')
                """) == 0)
            #expect(raw.scalar("SELECT count(*) FROM archive WHERE instr(ifnull(url, ''), '\(secret)')") == 0)
        }
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "no schema change")
    }

    @Test func nothingButTheUserinfoChanges() throws {
        let legacy = try legacyLibrary()
        let before = try everythingButURLs()
        let store = try LoonStore(url: dir.database)
        #expect(store.state.spaces[store.space]?.settings.compactMode == true)
        #expect(store.pageZoom(forSite: "https://host.test:8443", in: store.profile) == 1.5)
        #expect(store.pendingProfileRemovals.count == 1)
        #expect(try store.sessionState(for: legacy.unselected)?.count == 512, "opaque session state is kept")
        store.close()

        #expect(try everythingButURLs() == before)
        #expect(try text("nodes", "url", legacy.plain) == Self.plainURL, "@ outside the authority is not userinfo")
        #expect(try text("nodes", "url", legacy.payload) == Self.payloadURL, "a non-hierarchical URL is left as stored")
        #expect(try text("nodes", "url", legacy.mail) == Self.mailURL)
    }

    @Test func aScrubbedLibraryIsNotWrittenAgain() throws {
        _ = try legacyLibrary()
        try LoonStore(url: dir.database).close()
        let after = try everythingButURLs()
        let watcher = try RawDatabase(dir.database)
        let version = watcher.scalar("PRAGMA data_version")

        let store = try LoonStore(url: dir.database)
        #expect(watcher.scalar("PRAGMA data_version") == version, "the second open commits nothing")
        store.close()
        #expect(try everythingButURLs() == after)
    }

    @Test func aFailedRewriteRollsBackEveryValueAndTheLibraryStillOpens() throws {
        let legacy = try legacyLibrary()
        let before = try everythingButURLs()
        var writes = 0
        // The first value is rewritten, then the second write fails: the first must come back.
        let store = try LoonStore(url: dir.database, clock: Date.init, migrations: Schema.migrations, busyTimeoutMilliseconds: 100,
                                   afterEachLegacyUserInfoWrite: {
            writes += 1
            return writes == 2 ? .database(code: SQLITE_IOERR, message: "simulated failure") : nil
        })
        #expect(writes == 2)
        #expect(store.state.nodes[legacy.unselected]?.url?.absoluteString == Self.unselectedURL.1, "shown without userinfo")
        store.close()
        #expect(try text("nodes", "url", legacy.unselected) == Self.unselectedURL.0)
        #expect(try text("nodes", "url", legacy.kept) == Self.keptURL.0)
        #expect(try text("nodes", "home_url", legacy.kept) == Self.keptHome.0)
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.0)
        #expect(try text("nodes", "url", legacy.selected) == Self.emptyPassword.0)
        #expect(try everythingButURLs() == before)

        // The next open tries again and succeeds.
        try LoonStore(url: dir.database).close()
        #expect(try text("nodes", "url", legacy.unselected) == Self.unselectedURL.1)
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.1)
    }

    @Test func aReadOnlyLegacyLibraryStillOpensAndIsScrubbedOnceWritable() throws {
        let legacy = try legacyLibrary()
        try LoonStore(url: dir.database).close()  // Leaves no -wal behind once closed cleanly.
        // Undo the first scrub so the read-only open meets legacy rows again.
        try RawDatabase(dir.database).execute("UPDATE archive SET url = '\(Self.archivedURL.0)' WHERE id = '\(legacy.archived)'")
        // SQLite gives the -wal and -shm files it creates the database file's permissions.
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        defer { setPermissions(0o644) }

        let store = try LoonStore(url: dir.database)
        #expect(store.state.archive[legacy.archived]?.url?.absoluteString == Self.archivedURL.1, "shown without userinfo")
        store.close()
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.0, "a read-only file is not written")

        setPermissions(0o644)
        try LoonStore(url: dir.database).close()
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.1)
    }

    @Test func aLibraryThatFailsToLoadIsNotScrubbed() throws {
        let legacy = try legacyLibrary()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('pending_profile_removal:not-a-uuid', '1')") == SQLITE_OK)
        let before = try everythingButURLs()

        expectError(.invalidState("malformed id not-a-uuid")) { () throws(CoreError) in try LoonStore(url: dir.database) }
        #expect(try text("nodes", "url", legacy.unselected) == Self.unselectedURL.0, "a refused library is left as it is")
        #expect(try text("archive", "url", legacy.archived) == Self.archivedURL.0)
        #expect(try everythingButURLs() == before)
    }
}

extension RawDatabase {
    func text(_ sql: String) -> String? {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    /// Every row of `sql`, each as its columns' text joined by "|".
    func rows(_ sql: String) -> [String] {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        var result: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columns = (0..<sqlite3_column_count(statement)).map { index in
                sqlite3_column_text(statement, index).map { String(cString: $0) } ?? "NULL"
            }
            result.append(columns.joined(separator: "|"))
        }
        return result
    }
}
