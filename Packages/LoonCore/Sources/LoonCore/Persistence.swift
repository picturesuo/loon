// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3

/// One versioned schema step, run in its own transaction with the bump of
/// `PRAGMA user_version`.
struct Migration: Sendable {
    var version: Int
    var run: @Sendable (Database) throws(CoreError) -> Void
}

enum Schema {
    /// "CRS1" as a big-endian integer, written to `PRAGMA application_id`. CRS was Loon's
    /// first name. This is the library file format's marker, not a name anyone sees: every
    /// existing library carries it, so it is frozen (see "Compatibility identifiers" in
    /// docs/macos.md) and changes only with a format that older builds must not open.
    static let applicationID: Int32 = 0x4352_5331

    /// The version whose migration adds `site_visits`.
    static let siteVisitsVersion = 3
    /// The version whose migration adds `history_visits`.
    static let historyVersion = 4
    /// The version whose migration adds `profiles.engine`.
    static let engineVersion = 5

    static let migrations: [Migration] = [
        Migration(version: 1) { db throws(CoreError) in
            try db.execute("""
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT;
            CREATE TABLE profiles (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                position INTEGER NOT NULL,
                last_space_id TEXT NOT NULL
            ) STRICT;
            CREATE TABLE spaces (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) DEFERRABLE INITIALLY DEFERRED,
                name TEXT NOT NULL,
                icon TEXT,
                position INTEGER NOT NULL,
                accent TEXT NOT NULL,
                tint TEXT NOT NULL,
                sidebar_width REAL NOT NULL,
                compact_mode INTEGER NOT NULL,
                archive_after REAL,
                selected_node_id TEXT
            ) STRICT;
            CREATE TABLE nodes (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL CHECK (kind IN ('folder', 'tab', 'webApp')),
                section TEXT NOT NULL CHECK (section IN ('kept', 'temporary', 'favorites')),
                owner_id TEXT NOT NULL,
                parent_id TEXT REFERENCES nodes(id) DEFERRABLE INITIALLY DEFERRED,
                position INTEGER NOT NULL,
                title TEXT NOT NULL,
                custom_title TEXT,
                url TEXT,
                home_url TEXT,
                is_expanded INTEGER NOT NULL,
                display_mode TEXT,
                created_at REAL NOT NULL,
                last_active_at REAL NOT NULL
            ) STRICT;
            CREATE INDEX nodes_by_parent ON nodes (section, owner_id, parent_id, position);
            CREATE TABLE archive (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) DEFERRABLE INITIALLY DEFERRED,
                space_id TEXT REFERENCES spaces(id) DEFERRABLE INITIALLY DEFERRED,
                url TEXT,
                title TEXT NOT NULL,
                archived_at REAL NOT NULL,
                reason TEXT NOT NULL
            ) STRICT;
            CREATE TABLE tab_sessions (
                node_id TEXT PRIMARY KEY,
                data BLOB NOT NULL,
                updated_at REAL NOT NULL
            ) STRICT;
            """)
            try Persistence.write(from: nil, to: .initial(), in: db)
            // A new library starts with the accepted look saved with its first space, so a space made before a tint
            // is chosen never becomes the look. Only a new library runs this migration; an earlier one keeps
            // drawing each space's own tint until one is chosen.
            try db.run("INSERT INTO meta (key, value) VALUES (?, ?)",
                       [.text(Persistence.sidebarGlassKey), .text(SidebarGlass.neutral.rawValue)])
            try Persistence.writeSidebarTint(SpaceSettings.defaultSidebarTint, in: db)
        },
        // Easels: a node kind the first table's check refuses, and their items. SQLite cannot change a check, so
        // the nodes table is rebuilt with the same columns and rows (with foreign keys off, as `migrate` runs
        // every step; `foreign_key_check` then proves every reference still holds). An earlier build refuses the
        // file from here on as made by a newer Loon, and leaves it as it is.
        Migration(version: 2) { db throws(CoreError) in
            let columns = "id, kind, section, owner_id, parent_id, position, title, custom_title, url, home_url, is_expanded, display_mode, created_at, last_active_at"
            try db.execute("""
            CREATE TABLE nodes_v2 (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL CHECK (kind IN ('folder', 'tab', 'webApp', 'easel')),
                section TEXT NOT NULL CHECK (section IN ('kept', 'temporary', 'favorites')),
                owner_id TEXT NOT NULL,
                parent_id TEXT REFERENCES nodes(id) DEFERRABLE INITIALLY DEFERRED,
                position INTEGER NOT NULL,
                title TEXT NOT NULL,
                custom_title TEXT,
                url TEXT,
                home_url TEXT,
                is_expanded INTEGER NOT NULL,
                display_mode TEXT,
                created_at REAL NOT NULL,
                last_active_at REAL NOT NULL
            ) STRICT;
            INSERT INTO nodes_v2 (\(columns)) SELECT \(columns) FROM nodes;
            DROP TABLE nodes;
            ALTER TABLE nodes_v2 RENAME TO nodes;
            CREATE INDEX nodes_by_parent ON nodes (section, owner_id, parent_id, position);
            CREATE TABLE easel_items (
                id TEXT PRIMARY KEY,
                easel_id TEXT NOT NULL REFERENCES nodes(id) DEFERRABLE INITIALLY DEFERRED,
                kind TEXT NOT NULL CHECK (kind IN ('note', 'picture', 'snapshot')),
                position INTEGER NOT NULL,
                x REAL NOT NULL,
                y REAL NOT NULL,
                width REAL NOT NULL,
                height REAL NOT NULL,
                text TEXT NOT NULL,
                source_url TEXT,
                created_at REAL NOT NULL
            ) STRICT;
            CREATE INDEX easel_items_by_easel ON easel_items (easel_id, position);
            """)
        },
        // Site completion's memory: the sites each profile visited. Builds before this version refuse the
        // library as too new (`schemaTooNew`) instead of deleting a profile and leaving its sites behind.
        Migration(version: siteVisitsVersion) { db throws(CoreError) in
            try db.execute("""
            CREATE TABLE site_visits (
                profile_id TEXT NOT NULL REFERENCES profiles(id) DEFERRABLE INITIALLY DEFERRED,
                site TEXT NOT NULL,
                visit_count INTEGER NOT NULL CHECK (visit_count > 0),
                typed_count INTEGER NOT NULL CHECK (typed_count >= 0 AND typed_count <= visit_count),
                last_visit REAL NOT NULL,
                PRIMARY KEY (profile_id, site)
            ) STRICT;
            """)
        },
        // History: the pages each profile visited, for 90 days. Builds before this version refuse the library as
        // too new, as they do site memory's, instead of deleting a profile and leaving its visits behind. The
        // index serves the list (newest first per profile), its search and the pruning of old visits.
        Migration(version: historyVersion) { db throws(CoreError) in
            try db.execute("""
            CREATE TABLE history_visits (
                id INTEGER PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) DEFERRABLE INITIALLY DEFERRED,
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                visited_at REAL NOT NULL,
                search_text TEXT NOT NULL
            ) STRICT;
            CREATE INDEX history_visits_by_time ON history_visits (profile_id, visited_at);
            """)
        },
        // Each profile's browser engine. Every earlier profile ran on WebKit, which the default gives it. A build
        // before this version refuses the library as too new rather than open a Chromium profile as a WebKit one.
        Migration(version: engineVersion) { db throws(CoreError) in
            try db.execute("""
            ALTER TABLE profiles ADD COLUMN engine TEXT NOT NULL DEFAULT 'webkit' CHECK (engine IN ('webkit', 'chromium'));
            """)
        },
    ]
}

enum Persistence {
    // MARK: Opening

    /// Brings the database to the newest schema and runs `open`, the caller's reading of the library. Refuses
    /// foreign or newer databases before writing anything. An existing library that needs a step is first copied to
    /// its `Backups` folder (`LibraryBackup`), and is not upgraded when that copy fails. Every step and `open` run in
    /// one transaction, so a library that a step or `open` refuses is left at its earlier schema with its rows as they
    /// were. A library at the schema just before site memory, history or engines that cannot be written is read at
    /// its own version instead, unchanged, so a file the builds before could open still opens; the next writable open
    /// upgrades it.
    static func migrate(_ db: Database, migrations: [Migration],
                        open: (Database) throws(CoreError) -> Void = { _ throws(CoreError) in }) throws(CoreError) {
        let supported = migrations.last?.version ?? 0
        try refuseForeign(db)
        let version = try db.scalarInt("PRAGMA user_version")
        guard version <= supported else { throw .schemaTooNew(found: version, supported: supported) }

        func check() throws(CoreError) {
            let check = try db.query("PRAGMA quick_check") { s throws(CoreError) in s.text(0) }
            guard check == ["ok"] else { throw .invalidState("integrity check failed: \(check.joined(separator: "; "))") }
            try open(db)
        }
        func checkAsStored() throws(CoreError) {
            try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON;")
            try check()
        }
        let steps = migrations.filter { $0.version > version }
        guard !steps.isEmpty else { return try checkAsStored() }
        // The schema just before site memory and every later one are read as stored: what they lack, site memory,
        // history or the engine column, is off, empty or WebKit. An earlier one lacks tables this build reads.
        let readableAsStored = version >= Schema.siteVisitsVersion - 1
        if readableAsStored, db.isReadOnly { return try checkAsStored() }
        // Before any step: a library this open creates holds nothing to copy, and no step can change a read-only file.
        if version > 0, !db.isReadOnly {
            do {
                try LibraryBackup.copyBeforeUpgrade(db, from: version)
            } catch .backupFailed where readableAsStored && !LibraryBackup.canWriteFolder(of: db) {
                // Its own folder takes no copy, as on a locked folder or a read-only volume, so it opens as a
                // read-only file does: as stored and never upgraded without a copy.
                return try checkAsStored()
            }
        }
        // Foreign keys stay off while the steps run, so a step may rebuild a table others refer to (SQLite's own
        // procedure for changing a table); `foreign_key_check` then refuses a step that left a broken reference.
        // The pragma cannot change inside a transaction, so it is set around it.
        try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = OFF;")
        do {
            try transaction(db) { () throws(CoreError) in
                for migration in steps {
                    try migration.run(db)
                    let broken = try db.query("PRAGMA foreign_key_check") { s throws(CoreError) in s.text(0) }
                    guard broken.isEmpty else { throw .invalidState("schema step \(migration.version) broke references in \(broken)") }
                    try db.execute("PRAGMA user_version = \(migration.version); PRAGMA application_id = \(Schema.applicationID);")
                }
                try check()
            }
        } catch .database(let code, _) where readableAsStored && code & 0xff == SQLITE_READONLY {
            // Writable by its permissions yet refused at the write, as in a folder that cannot be written.
            try? db.execute("PRAGMA foreign_keys = ON;")
            return try checkAsStored()
        } catch {
            try? db.execute("PRAGMA foreign_keys = ON;")
            throw error
        }
        try db.execute("PRAGMA foreign_keys = ON;")
    }

    /// Throws `notALoonDatabase` for a database that is neither empty nor marked as Loon's.
    static func refuseForeign(_ db: Database) throws(CoreError) {
        let appID = try db.scalarInt("PRAGMA application_id")
        let version = try db.scalarInt("PRAGMA user_version")
        let tableCount = try db.scalarInt("SELECT count(*) FROM sqlite_schema")
        if appID != Int(Schema.applicationID) && (appID != 0 || version != 0 || tableCount != 0) {
            throw .notALoonDatabase
        }
    }

    static func transaction(_ db: Database, _ body: () throws(CoreError) -> Void) throws(CoreError) {
        try db.execute("BEGIN IMMEDIATE")
        do {
            try body()
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    // MARK: Reading

    static func load(_ db: Database) throws(CoreError) -> BrowserState {
        // A library read as stored at an earlier schema has no engine column: all its profiles are WebKit's.
        let engine = try db.hasColumn("engine", in: "profiles") ? "engine" : "'webkit'"
        let profiles = try db.query("SELECT id, name, position, last_space_id, \(engine) FROM profiles") { s throws(CoreError) in
            Profile(id: ProfileID(try uuid(s.text(0))), name: s.text(1), position: s.int(2),
                    lastSelectedSpaceID: SpaceID(try uuid(s.text(3))), engine: try enumValue(s.text(4)))
        }
        let spaces = try db.query("""
            SELECT id, profile_id, name, icon, position, accent, tint, sidebar_width, compact_mode, archive_after, selected_node_id
            FROM spaces
            """) { s throws(CoreError) in
            Space(
                id: SpaceID(try uuid(s.text(0))), profileID: ProfileID(try uuid(s.text(1))), name: s.text(2),
                icon: s.optionalText(3), position: s.int(4),
                settings: SpaceSettings(
                    accent: try color(s.text(5)), tint: try color(s.text(6)), sidebarWidth: s.double(7),
                    compactMode: s.bool(8), archiveTemporaryTabsAfter: s.isNull(9) ? nil : s.double(9)),
                selectedNodeID: try s.optionalText(10).map { t throws(CoreError) in NodeID(try uuid(t)) })
        }
        let nodes = try db.query("""
            SELECT id, kind, section, owner_id, parent_id, position, title, custom_title, url, home_url,
                   is_expanded, display_mode, created_at, last_active_at
            FROM nodes
            """) { s throws(CoreError) in
            let owner = try uuid(s.text(3))
            let container: Container = switch s.text(2) {
            case "kept": .kept(SpaceID(owner))
            case "temporary": .temporary(SpaceID(owner))
            default: .favorites(ProfileID(owner))
            }
            return Node(
                id: NodeID(try uuid(s.text(0))), kind: try enumValue(s.text(1)), container: container,
                parentID: try s.optionalText(4).map { t throws(CoreError) in NodeID(try uuid(t)) },
                position: s.int(5), title: s.text(6), customTitle: s.optionalText(7),
                url: try s.optionalText(8).map(url), homeURL: try s.optionalText(9).map(url),
                isExpanded: s.bool(10),
                displayMode: try s.optionalText(11).map { t throws(CoreError) in try enumValue(t) },
                createdAt: Date(timeIntervalSinceReferenceDate: s.double(12)),
                lastActiveAt: Date(timeIntervalSinceReferenceDate: s.double(13)))
        }
        let archive = try db.query("SELECT id, profile_id, space_id, url, title, archived_at, reason FROM archive") { s throws(CoreError) in
            ArchiveEntry(
                id: NodeID(try uuid(s.text(0))), profileID: ProfileID(try uuid(s.text(1))),
                spaceID: try s.optionalText(2).map { t throws(CoreError) in SpaceID(try uuid(t)) },
                url: try s.optionalText(3).map(url), title: s.text(4),
                archivedAt: Date(timeIntervalSinceReferenceDate: s.double(5)), reason: try enumValue(s.text(6)))
        }
        let items = try db.query("""
            SELECT id, easel_id, kind, position, x, y, width, height, text, source_url, created_at FROM easel_items
            """) { s throws(CoreError) in
            EaselItem(
                id: EaselItemID(try uuid(s.text(0))), easelID: NodeID(try uuid(s.text(1))), kind: try enumValue(s.text(2)),
                position: s.int(3), frame: EaselFrame(x: s.double(4), y: s.double(5), width: s.double(6), height: s.double(7)),
                text: s.text(8), sourceURL: try s.optionalText(9).map(url),
                createdAt: Date(timeIntervalSinceReferenceDate: s.double(10)))
        }
        guard let selected = try db.query("SELECT value FROM meta WHERE key = 'selected_space_id'", row: { s throws(CoreError) in s.text(0) }).first
        else { throw .invalidState("selected space missing") }

        var state = BrowserState(
            profiles: try keyed(profiles), spaces: try keyed(spaces), nodes: try keyed(nodes),
            archive: try keyed(archive), selectedSpaceID: SpaceID(try uuid(selected)), easelItems: try keyed(items))
        // A split view row that does not describe a valid split of a present space (an earlier build,
        // which ignores these rows, may have closed one of its pages) is ignored, never a reason to refuse.
        for row in try splitViewRows(db) where state.splitViewProblem(row.split, in: row.space) == nil {
            state.splitViews[row.space] = row.split
        }
        try state.validate()
        return state
    }

    // MARK: Writing

    /// Writes the rows that differ between `old` and `new`. Runs inside the
    /// caller's transaction; `afterEachWrite` lets tests fail it midway. With
    /// `old`, `new` must be the result of applying commands to it, so
    /// `new.touched` names every node and archive entry that can differ: only
    /// those are compared, not every node of the library.
    static func write(from old: BrowserState?, to new: BrowserState, in db: Database,
                      afterEachWrite: (() -> CoreError?)? = nil) throws(CoreError) {
        func run(_ sql: String, _ values: [SQLValue]) throws(CoreError) {
            try db.run(sql, values)
            if let error = afterEachWrite?() { throw error }
        }

        let profiles = diff(old?.profiles ?? [:], new.profiles)
        let spaces = diff(old?.spaces ?? [:], new.spaces)
        let nodes = old.map { diff($0.nodes, new.nodes, keys: new.touched.nodes) } ?? diff([:], new.nodes)
        let archive = old.map { diff($0.archive, new.archive, keys: new.touched.archive) } ?? diff([:], new.archive)
        let items = old.map { diff($0.easelItems, new.easelItems, keys: new.touched.easelItems) } ?? diff([:], new.easelItems)

        for id in items.deleted { try run("DELETE FROM easel_items WHERE id = ?", [.text(id.description)]) }
        // A deleted profile's sites go in the same transaction; the foreign key refuses a commit that keeps them.
        // A library still before site memory (opened read-only, then made writable) has no sites to delete.
        if !profiles.deleted.isEmpty, try db.hasTable("site_visits") {
            for id in profiles.deleted { try run("DELETE FROM site_visits WHERE profile_id = ?", [.text(id.description)]) }
        }
        // Its history likewise; a library still before history has none.
        if !profiles.deleted.isEmpty, try db.hasTable("history_visits") {
            for id in profiles.deleted { try run("DELETE FROM history_visits WHERE profile_id = ?", [.text(id.description)]) }
        }
        for id in nodes.deleted { try run("DELETE FROM nodes WHERE id = ?", [.text(id.description)]) }
        for id in archive.deleted { try run("DELETE FROM archive WHERE id = ?", [.text(id.description)]) }
        for id in spaces.deleted { try run("DELETE FROM spaces WHERE id = ?", [.text(id.description)]) }
        for id in profiles.deleted { try run("DELETE FROM profiles WHERE id = ?", [.text(id.description)]) }

        // A library still before the engine column (opened read-only, then made writable) cannot say a profile is
        // Chromium's; making one there is refused rather than saved as WebKit's.
        let hasEngine = profiles.changed.isEmpty ? true : try db.hasColumn("engine", in: "profiles")
        for p in profiles.changed {
            if hasEngine {
                try run("""
                    INSERT OR REPLACE INTO profiles (id, name, position, last_space_id, engine) VALUES (?, ?, ?, ?, ?)
                    """, [.text(p.id.description), .text(p.name), .int(Int64(p.position)), .text(p.lastSelectedSpaceID.description),
                          .text(p.engine.rawValue)])
            } else {
                guard p.engine == .webkit else { throw .invalidState("this library predates profile engines") }
                try run("""
                    INSERT OR REPLACE INTO profiles (id, name, position, last_space_id) VALUES (?, ?, ?, ?)
                    """, [.text(p.id.description), .text(p.name), .int(Int64(p.position)), .text(p.lastSelectedSpaceID.description)])
            }
        }
        for s in spaces.changed {
            try run("""
                INSERT OR REPLACE INTO spaces (id, profile_id, name, icon, position, accent, tint, sidebar_width,
                                               compact_mode, archive_after, selected_node_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(s.id.description), .text(s.profileID.description), .text(s.name), .text(s.icon),
                    .int(Int64(s.position)), .text(colorText(s.settings.accent)), .text(colorText(s.settings.tint)),
                    .double(s.settings.sidebarWidth), .bool(s.settings.compactMode),
                    s.settings.archiveTemporaryTabsAfter.map(SQLValue.double) ?? .null,
                    .text(s.selectedNodeID?.description),
                ])
        }
        for n in nodes.changed {
            let (section, owner): (String, String) = switch n.container {
            case .kept(let id): ("kept", id.description)
            case .temporary(let id): ("temporary", id.description)
            case .favorites(let id): ("favorites", id.description)
            }
            try run("""
                INSERT OR REPLACE INTO nodes (id, kind, section, owner_id, parent_id, position, title, custom_title, url,
                                              home_url, is_expanded, display_mode, created_at, last_active_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(n.id.description), .text(n.kind.rawValue), .text(section), .text(owner),
                    .text(n.parentID?.description), .int(Int64(n.position)), .text(n.title), .text(n.customTitle),
                    .text(n.url?.absoluteString), .text(n.homeURL?.absoluteString), .bool(n.isExpanded),
                    .text(n.displayMode?.rawValue), .double(n.createdAt.timeIntervalSinceReferenceDate),
                    .double(n.lastActiveAt.timeIntervalSinceReferenceDate),
                ])
        }
        for a in archive.changed {
            try run("""
                INSERT OR REPLACE INTO archive (id, profile_id, space_id, url, title, archived_at, reason)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(a.id.description), .text(a.profileID.description), .text(a.spaceID?.description),
                    .text(a.url?.absoluteString), .text(a.title), .double(a.archivedAt.timeIntervalSinceReferenceDate),
                    .text(a.reason.rawValue),
                ])
        }
        for i in items.changed {
            try run("""
                INSERT OR REPLACE INTO easel_items (id, easel_id, kind, position, x, y, width, height, text, source_url, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [
                    .text(i.id.description), .text(i.easelID.description), .text(i.kind.rawValue), .int(Int64(i.position)),
                    .double(i.frame.x), .double(i.frame.y), .double(i.frame.width), .double(i.frame.height), .text(i.text),
                    .text(i.sourceURL?.absoluteString), .double(i.createdAt.timeIntervalSinceReferenceDate),
                ])
        }
        if old?.selectedSpaceID != new.selectedSpaceID {
            try run("INSERT OR REPLACE INTO meta (key, value) VALUES ('selected_space_id', ?)", [.text(new.selectedSpaceID.description)])
        }
        for space in (old?.splitViews ?? [:]).keys where new.splitViews[space] == nil {
            try run("DELETE FROM meta WHERE key = ?", [.text(splitViewKey(space))])
        }
        for (space, split) in new.splitViews where old?.splitViews[space] != split {
            try run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [.text(splitViewKey(space)), .text(splitViewText(split))])
        }
        if !nodes.deleted.isEmpty || !archive.deleted.isEmpty {
            try run("""
                DELETE FROM tab_sessions WHERE node_id NOT IN (SELECT id FROM nodes) AND node_id NOT IN (SELECT id FROM archive)
                """, [])
        }
    }

    // MARK: Legacy userinfo

    /// Removes the `user:password@` part that builds before userinfo was dropped could store in
    /// `nodes.url`, `nodes.home_url` and `archive.url`. Only a value Foundation parses as having a
    /// user or password changes, and only by those characters; no other column, row or table is
    /// touched. Every rewrite commits together or not at all. Run it only on a library that loaded
    /// cleanly, so a refused library is never written. A failed write (a read-only file, a full
    /// disk) is rolled back and simply tried again at the next open: the loaded state already shows
    /// every URL without its userinfo.
    static func removeLegacyUserInfo(_ db: Database, afterEachWrite: (() -> CoreError?)? = nil) {
        typealias Value = (table: String, column: String, id: String, text: String)
        let columns = [("nodes", "url"), ("nodes", "home_url"), ("archive", "url")]
        func candidates() throws(CoreError) -> [Value] {
            var found: [Value] = []
            for (table, column) in columns {
                found += try db.query("SELECT id, \(column) FROM \(table) WHERE instr(\(column), '@') > 0") { s throws(CoreError) -> Value in
                    (table: table, column: column, id: s.text(0), text: s.text(1))
                }
            }
            return found.filter { value in URL(string: value.text).map { $0.user != nil || $0.password != nil } ?? false }
        }
        guard let pending = try? candidates(), !pending.isEmpty else { return }
        // A failure leaves the file as it was; the next open tries again.
        try? transaction(db) { () throws(CoreError) in
            // Read again under the write lock, so nothing changed in between.
            for row in try candidates() {
                guard let removed = URL.userInfoRemoved(fromURLText: row.text) else { continue }
                try db.run("UPDATE \(row.table) SET \(row.column) = ? WHERE id = ?", [.text(removed), .text(row.id)])
                if let error = afterEachWrite?() { throw error }
            }
        }
    }

    // MARK: Default browser offer

    /// The `meta` row recording that the macOS shell's offer to make Loon the default browser was answered, so it is
    /// made once per library. Like `sidebar_glass` it needs no schema change, and builds that do not know it ignore it.
    static let defaultBrowserOfferKey = "default_browser_offer"

    static func loadDefaultBrowserOfferEnded(_ db: Database) throws(CoreError) -> Bool {
        try !db.query("SELECT value FROM meta WHERE key = ?", [.text(defaultBrowserOfferKey)]) { s throws(CoreError) in
            s.text(0)
        }.isEmpty
    }

    static func writeDefaultBrowserOfferEnded(in db: Database) throws(CoreError) {
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [.text(defaultBrowserOfferKey), .text("ended")])
    }

    // MARK: Pending profile removals

    /// `meta` rows naming deleted profiles whose website and extension data the shell still has
    /// to remove. They live in `meta` so the schema, and the files earlier builds of it read, are unchanged.
    static let pendingRemovalPrefix = "pending_profile_removal:"

    static func pendingRemovalKey(_ id: ProfileID) -> String { pendingRemovalPrefix + id.description }

    static func recordPendingProfileRemoval(_ id: ProfileID, at date: Date, in db: Database) throws(CoreError) {
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
                   [.text(pendingRemovalKey(id)), .text(String(date.timeIntervalSinceReferenceDate))])
    }

    /// The recorded removals. A record naming a profile that still exists breaks the model.
    static func loadPendingProfileRemovals(_ db: Database, state: BrowserState) throws(CoreError) -> Set<ProfileID> {
        let prefix = pendingRemovalPrefix
        let keys = try db.query("SELECT key FROM meta WHERE substr(key, 1, ?) = ?",
                                [.int(Int64(prefix.utf8.count)), .text(prefix)]) { s throws(CoreError) in s.text(0) }
        var ids = Set<ProfileID>()
        for key in keys {
            let id = ProfileID(try uuid(String(key.dropFirst(prefix.count))))
            guard state.profiles[id] == nil else { throw .invalidState("profile \(id) is both present and pending removal") }
            ids.insert(id)
        }
        return ids
    }

    // MARK: Page zoom

    /// `meta` rows holding the zoom a person chose for one site in one profile, keyed
    /// `page_zoom:<profile id>:<site>`. Like pending removals they leave the schema unchanged, so
    /// earlier builds of the same schema still open the file and simply ignore them.
    static let pageZoomPrefix = "page_zoom:"

    static func pageZoomKey(_ site: String, in profile: ProfileID) -> String {
        pageZoomProfilePrefix(profile) + site
    }

    static func pageZoomProfilePrefix(_ profile: ProfileID) -> String { pageZoomPrefix + profile.description + ":" }

    /// The remembered zooms of present profiles. A row that does not name a present profile and a
    /// well-formed site, or whose value is not a zoom in `PageZoom.range`, is left as it is and
    /// ignored, so the page shows at actual size; it never stops the library from opening.
    static func loadPageZooms(_ db: Database, state: BrowserState) throws(CoreError) -> [ProfileID: [String: Double]] {
        let prefix = pageZoomPrefix
        let rows = try db.query("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?",
                                [.int(Int64(prefix.utf8.count)), .text(prefix)]) { s throws(CoreError) in (s.text(0), s.text(1)) }
        var zooms: [ProfileID: [String: Double]] = [:]
        for (key, value) in rows {
            let rest = key.dropFirst(prefix.count)
            guard let separator = rest.firstIndex(of: ":"),
                  let uuid = UUID(uuidString: String(rest[..<separator])), state.profiles[ProfileID(uuid)] != nil,
                  case let site = String(rest[rest.index(after: separator)...]), PageZoom.site(of: URL(string: site)) == site,
                  let zoom = Double(value), PageZoom.range.contains(zoom), zoom != 1
            else { continue }
            zooms[ProfileID(uuid), default: [:]][site] = zoom
        }
        return zooms
    }

    static func deletePageZooms(of profile: ProfileID, in db: Database) throws(CoreError) {
        let prefix = pageZoomProfilePrefix(profile)
        try db.run("DELETE FROM meta WHERE substr(key, 1, ?) = ?", [.int(Int64(prefix.utf8.count)), .text(prefix)])
    }

    // MARK: Ad and tracker blocking

    /// The `meta` row that turns the built-in ad and tracker blocker off for the whole library, valued `off`. A
    /// library without it blocks, so a new library and one from an earlier build start with blocking on. Like page
    /// zooms it leaves the schema unchanged, so earlier builds of the same schema still open the file and ignore it.
    static let contentBlockingKey = "content_blocking"

    /// Whether the library blocks ads and trackers. Any value but `off`, such as a later build's, reads as on.
    static func loadBlocksAdsAndTrackers(_ db: Database) throws(CoreError) -> Bool {
        try db.query("SELECT value FROM meta WHERE key = ?", [.text(contentBlockingKey)]) { s throws(CoreError) in
            s.text(0)
        }.first != "off"
    }

    /// `meta` rows naming a site where a person allowed ads in one profile, keyed
    /// `ads_allowed:<profile id>:<site>` and valued `1`, as page zooms are keyed.
    static let adsAllowedPrefix = "ads_allowed:"

    static func adsAllowedKey(_ site: String, in profile: ProfileID) -> String { adsAllowedProfilePrefix(profile) + site }

    static func adsAllowedProfilePrefix(_ profile: ProfileID) -> String { adsAllowedPrefix + profile.description + ":" }

    /// The allowed sites of present profiles. A row that does not name a present profile and a well-formed site is
    /// left as it is and ignored, so ads stay blocked there; it never stops the library from opening.
    static func loadAdsAllowedSites(_ db: Database, state: BrowserState) throws(CoreError) -> [ProfileID: Set<String>] {
        let prefix = adsAllowedPrefix
        let keys = try db.query("SELECT key FROM meta WHERE substr(key, 1, ?) = ?",
                                [.int(Int64(prefix.utf8.count)), .text(prefix)]) { s throws(CoreError) in s.text(0) }
        var sites: [ProfileID: Set<String>] = [:]
        for key in keys {
            let rest = key.dropFirst(prefix.count)
            guard let separator = rest.firstIndex(of: ":"),
                  let uuid = UUID(uuidString: String(rest[..<separator])), state.profiles[ProfileID(uuid)] != nil,
                  case let site = String(rest[rest.index(after: separator)...]), PageZoom.site(of: URL(string: site)) == site
            else { continue }
            sites[ProfileID(uuid), default: []].insert(site)
        }
        return sites
    }

    static func deleteAdsAllowedSites(of profile: ProfileID, in db: Database) throws(CoreError) {
        let prefix = adsAllowedProfilePrefix(profile)
        try db.run("DELETE FROM meta WHERE substr(key, 1, ?) = ?", [.int(Int64(prefix.utf8.count)), .text(prefix)])
    }

    // MARK: Sidebar glass

    /// The `meta` row holding the library's one `SidebarGlass`, valued by its raw value. Like page zooms it leaves
    /// the schema unchanged, so earlier builds of the same schema still open the file and ignore it. It is never
    /// written without the old default tint being retired first, so a library without it is one no build with the
    /// setting has written.
    static let sidebarGlassKey = "sidebar_glass"

    /// The stored setting, or nil when the library has no row. A value this build does not know, such as a later
    /// build's, reads as Neutral Glass and is left as it is.
    static func loadSidebarGlass(_ db: Database) throws(CoreError) -> SidebarGlass? {
        try db.query("SELECT value FROM meta WHERE key = ?", [.text(sidebarGlassKey)]) { s throws(CoreError) in
            SidebarGlass(rawValue: s.text(0)) ?? .neutral
        }.first
    }

    /// Saves `glass` inside the caller's transaction. In a library without the row, every space whose tint has
    /// exactly `SpaceSettings.oldDefaultTintStrength` first gets strength 0 with its hue kept, in the same
    /// transaction; any other strength stays. Returns the state as the file now holds it.
    static func writeSidebarGlass(_ glass: SidebarGlass, state: BrowserState, in db: Database) throws(CoreError) -> BrowserState {
        var next = state
        if try loadSidebarGlass(db) == nil {
            for (id, space) in state.spaces where space.settings.tint.alpha == SpaceSettings.oldDefaultTintStrength {
                next.spaces[id]?.settings.tint.alpha = 0
            }
            try write(from: state, to: next, in: db)
        }
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [.text(sidebarGlassKey), .text(glass.rawValue)])
        return next
    }

    /// The `meta` row holding the library's one sidebar tint, saved with a new library and changed in the sidebar
    /// look editor, as `colorText`.
    /// Like `sidebarGlassKey` it leaves the schema unchanged. A library without it, or with a value this build
    /// cannot read, draws each space's own stored tint (`SpaceSettings.shownTint(under:shared:)`).
    static let sidebarTintKey = "sidebar_tint"

    static func loadSidebarTint(_ db: Database) throws(CoreError) -> RGBAColor? {
        try db.query("SELECT value FROM meta WHERE key = ?", [.text(sidebarTintKey)]) { s throws(CoreError) in
            try? color(s.text(0))
        }.first.flatMap { $0 }.flatMap { $0.isValid ? $0 : nil }
    }

    static func writeSidebarTint(_ tint: RGBAColor, in db: Database) throws(CoreError) {
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [.text(sidebarTintKey), .text(colorText(tint))])
    }

    /// Gives a library an earlier build saved, which has no row, Neutral Glass, retiring its old default tints.
    /// Run it only on a library that loaded cleanly, so a refused library is never written. Returns the state the
    /// file now holds, or nil when the write failed (a read-only file): nothing changed, the library shows as stored
    /// under Neutral Glass, and the next writable open tries again.
    static func adoptSidebarGlass(_ db: Database, state: BrowserState) -> BrowserState? {
        var adopted = state
        do {
            try transaction(db) { () throws(CoreError) in adopted = try writeSidebarGlass(.neutral, state: state, in: db) }
            return adopted
        } catch {
            return nil
        }
    }

    // MARK: Preference switches

    /// Each `PreferenceSwitch` that was set has a `meta` row under this prefix and its raw value, valued `1` or `0`.
    /// Like the sidebar glass it leaves the schema unchanged.
    static let preferenceSwitchPrefix = "switch."

    /// The switches set in the library. A row this build does not know, or with another value, is left as it is.
    static func loadPreferenceSwitches(_ db: Database) throws(CoreError) -> [PreferenceSwitch: Bool] {
        let rows = try db.query("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?",
                                [.int(Int64(preferenceSwitchPrefix.utf8.count)), .text(preferenceSwitchPrefix)]) {
            s throws(CoreError) in (s.text(0), s.text(1))
        }
        var switches: [PreferenceSwitch: Bool] = [:]
        for (key, value) in rows {
            guard let name = PreferenceSwitch(rawValue: String(key.dropFirst(preferenceSwitchPrefix.count))),
                  value == "1" || value == "0" else { continue }
            switches[name] = value == "1"
        }
        return switches
    }

    static func writePreferenceSwitch(_ name: PreferenceSwitch, on: Bool, in db: Database) throws(CoreError) {
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
                   [.text(preferenceSwitchPrefix + name.rawValue), .text(on ? "1" : "0")])
    }

    // MARK: Site memory

    /// The `site_visits` rows of present profiles. A row whose site is not an HTTP(S) origin in the form
    /// `SiteMemory.site(of:)` gives is ignored and left as it is; it never stops the library from opening.
    static func loadSiteVisits(_ db: Database, state: BrowserState) throws(CoreError) -> [ProfileID: [String: SiteVisit]] {
        let rows = try db.query("SELECT profile_id, site, visit_count, typed_count, last_visit FROM site_visits") {
            s throws(CoreError) in (s.text(0), s.text(1), s.int(2), s.int(3), s.double(4))
        }
        var visits: [ProfileID: [String: SiteVisit]] = [:]
        for (profile, site, count, typed, last) in rows {
            guard let uuid = UUID(uuidString: profile), state.profiles[ProfileID(uuid)] != nil,
                  SiteMemory.site(of: URL(string: site)) == site, last.isFinite else { continue }
            visits[ProfileID(uuid), default: [:]][site] =
                SiteVisit(site: site, visitCount: count, typedCount: typed, lastVisit: Date(timeIntervalSinceReferenceDate: last))
        }
        return visits
    }

    static func writeSiteVisit(_ visit: SiteVisit, in profile: ProfileID, db: Database) throws(CoreError) {
        try db.run("""
            INSERT OR REPLACE INTO site_visits (profile_id, site, visit_count, typed_count, last_visit) VALUES (?, ?, ?, ?, ?)
            """, [.text(profile.description), .text(visit.site), .int(Int64(visit.visitCount)), .int(Int64(visit.typedCount)),
                  .double(visit.lastVisit.timeIntervalSinceReferenceDate)])
    }

    static func deleteSiteVisit(_ site: String, in profile: ProfileID, db: Database) throws(CoreError) {
        try db.run("DELETE FROM site_visits WHERE profile_id = ? AND site = ?", [.text(profile.description), .text(site)])
    }

    static func deleteSiteVisits(of profile: ProfileID, in db: Database) throws(CoreError) {
        try db.run("DELETE FROM site_visits WHERE profile_id = ?", [.text(profile.description)])
    }

    // MARK: History

    /// A profile's visits holding every word of `query` in their folded title and address, newest first. Runs on
    /// the `history_visits_by_time` index: the profile's rows in time order, each word tested with `instr`.
    static func historyVisits(_ db: Database, in profile: ProfileID, matching query: String,
                              limit: Int) throws(CoreError) -> [HistoryVisit] {
        let terms = History.terms(of: query)
        let filter = terms.map { _ in " AND instr(search_text, ?) > 0" }.joined()
        let values: [SQLValue] = [.text(profile.description)] + terms.map(SQLValue.text) + [.int(Int64(clamping: limit))]
        let rows = try db.query("""
            SELECT id, url, title, visited_at FROM history_visits
            WHERE profile_id = ?\(filter) ORDER BY visited_at DESC, id DESC LIMIT ?
            """, values) { s throws(CoreError) in (s.int(0), s.text(1), s.text(2), s.double(3)) }
        // A row whose address does not read as one (written by hand or a later build) is skipped and left as it is.
        return rows.compactMap { id, address, title, time in
            URL(string: address).map {
                HistoryVisit(id: Int64(id), profileID: profile, url: $0, title: title,
                             visitedAt: Date(timeIntervalSinceReferenceDate: time))
            }
        }
    }

    /// Removes visits made before `cutoff`, profile by profile so each delete runs on the time index. Returns how
    /// many it removed.
    static func pruneHistory(_ db: Database, before cutoff: Date, profiles: some Sequence<ProfileID>) throws(CoreError) -> Int {
        var removed = 0
        try transaction(db) { () throws(CoreError) in
            for profile in profiles {
                try db.run("DELETE FROM history_visits WHERE profile_id = ? AND visited_at < ?",
                           [.text(profile.description), .double(cutoff.timeIntervalSinceReferenceDate)])
                removed += db.changes
            }
        }
        return removed
    }

    // MARK: Split views

    /// `meta` rows holding a space's split view, keyed `split_view:<space id>`. A split of two pages has the
    /// value `v1 <leading node id> <trailing node id> <leading share>`, the form earlier builds read, so they
    /// keep showing it; one of three or four pages has `v2 <id>,<id>,... <share>,<share>,... <top share>`
    /// (each page's share of its row's width, and the top row's share of the height), which earlier builds
    /// ignore and leave as it is. Like page zooms they leave the schema unchanged, so earlier builds of the
    /// same schema still open the file. The leading `v1` or `v2` names the value's form, so a later form is
    /// ignored by this build rather than misread.
    static let splitViewPrefix = "split_view:"

    static func splitViewKey(_ space: SpaceID) -> String { splitViewPrefix + space.description }

    /// Shares are written in their shortest round-trip form, independent of any locale.
    static func splitViewText(_ split: SplitView) -> String {
        guard split.members.count > 2 else { return "v1 \(split.leading) \(split.trailing) \(split.leadingFraction)" }
        let ids = split.members.map(\.description).joined(separator: ",")
        let widths = split.widths.map { "\($0)" }.joined(separator: ",")
        return "v2 \(ids) \(widths) \(split.topShare)"
    }

    /// The value forms this build writes; rows in them that do not load are this build's to remove.
    static let splitViewForms = ["v1 ", "v2 "]

    /// Reads a split view row's value in either form, or nil when it is not well formed.
    static func splitView(fromText value: String) -> SplitView? {
        let parts = value.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        switch parts[0] {
        case "v1":
            guard let leading = UUID(uuidString: String(parts[1])), let trailing = UUID(uuidString: String(parts[2])),
                  let share = Double(parts[3]) else { return nil }
            return SplitView(leading: NodeID(leading), trailing: NodeID(trailing), leadingFraction: share)
        case "v2":
            let ids = parts[1].split(separator: ",", omittingEmptySubsequences: false).map { UUID(uuidString: String($0)) }
            let widths = parts[2].split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
            guard (2...SplitView.maximumPages).contains(ids.count), widths.count == ids.count,
                  let top = Double(parts[3]) else { return nil }
            let members = ids.compactMap { $0.map(NodeID.init) }, shares = widths.compactMap { $0 }
            guard members.count == ids.count, shares.count == widths.count else { return nil }
            return SplitView(members: members, widths: shares, topShare: top)
        default:
            return nil
        }
    }

    /// Every split view row with a well-formed key (in the form this build writes) and value, without
    /// checking it against the library.
    static func splitViewRows(_ db: Database) throws(CoreError) -> [(key: String, space: SpaceID, split: SplitView)] {
        let prefix = splitViewPrefix
        let rows = try db.query("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?",
                                [.int(Int64(prefix.utf8.count)), .text(prefix)]) { s throws(CoreError) in (s.text(0), s.text(1)) }
        return rows.compactMap { key, value in
            guard let uuid = UUID(uuidString: String(key.dropFirst(prefix.count))), splitViewKey(SpaceID(uuid)) == key,
                  let split = splitView(fromText: value) else { return nil }
            return (key, SpaceID(uuid), split)
        }
    }

    /// Removes the split view rows in this build's forms that `load` ignored: a `v1` or `v2` row under
    /// this build's key that is malformed, names a space that is gone, or holds pages that no longer fit it
    /// (an earlier build closed, moved or deleted one). A row in any other form, such as a later
    /// build's, is left exactly as it is. Only those rows change, together or not at all. Run it only
    /// on a library that loaded cleanly, so a refused library is never written; a failed write (a
    /// read-only file) is rolled back and simply tried again at the next open, since the loaded state
    /// already leaves those rows out.
    static func removeIgnoredSplitViews(_ db: Database, keeping state: BrowserState) {
        let prefix = splitViewPrefix
        guard let rows = try? db.query("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?",
                                       [.int(Int64(prefix.utf8.count)), .text(prefix)], row: { s throws(CoreError) in (s.text(0), s.text(1)) }),
              let parsed = try? splitViewRows(db) else { return }
        let loaded = Set(parsed.filter { state.splitViews[$0.space] == $0.split }.map(\.key))
        let ignored = rows.filter { key, value in
            guard let uuid = UUID(uuidString: String(key.dropFirst(prefix.count))), splitViewKey(SpaceID(uuid)) == key,
                  splitViewForms.contains(where: value.hasPrefix) else { return false }
            return !loaded.contains(key)
        }.map(\.0)
        guard !ignored.isEmpty else { return }
        try? transaction(db) { () throws(CoreError) in
            for key in ignored { try db.run("DELETE FROM meta WHERE key = ?", [.text(key)]) }
        }
    }

    // MARK: Encoding helpers

    private static func diff<K: Hashable, V: Hashable>(_ old: [K: V], _ new: [K: V]) -> (changed: [V], deleted: [K]) {
        (new.compactMap { old[$0.key] == $0.value ? nil : $0.value }, old.keys.filter { new[$0] == nil })
    }

    /// `diff` limited to `keys`, the only ones whose values may differ.
    private static func diff<K: Hashable, V: Hashable>(_ old: [K: V], _ new: [K: V], keys: Set<K>) -> (changed: [V], deleted: [K]) {
        var changed: [V] = [], deleted: [K] = []
        for key in keys {
            if let value = new[key] {
                if old[key] != value { changed.append(value) }
            } else if old[key] != nil {
                deleted.append(key)
            }
        }
        return (changed, deleted)
    }

    private static func keyed<T: Identifiable>(_ rows: [T]) throws(CoreError) -> [T.ID: T] {
        var result: [T.ID: T] = [:]
        for row in rows {
            guard result.updateValue(row, forKey: row.id) == nil else { throw .invalidState("duplicate id \(row.id)") }
        }
        return result
    }

    private static func uuid(_ text: String) throws(CoreError) -> UUID {
        guard let id = UUID(uuidString: text) else { throw .invalidState("malformed id \(text)") }
        return id
    }

    private static func url(_ text: String) throws(CoreError) -> URL {
        guard let url = URL(string: text) else { throw .invalidState("malformed URL \(text)") }
        // Libraries written before userinfo was dropped may still hold it until `removeLegacyUserInfo`
        // rewrites them; it is never shown or kept in memory.
        return url.removingUserInfo
    }

    private static func enumValue<T: RawRepresentable<String>>(_ text: String) throws(CoreError) -> T {
        guard let value = T(rawValue: text) else { throw .invalidState("unknown value \(text)") }
        return value
    }

    /// Four shortest round-trip decimal components, so colors reload bit-exact.
    static func colorText(_ c: RGBAColor) -> String { "\(c.red) \(c.green) \(c.blue) \(c.alpha)" }

    private static func color(_ text: String) throws(CoreError) -> RGBAColor {
        let parts = text.split(separator: " ").compactMap { Double($0) }
        guard parts.count == 4 else { throw .invalidState("malformed color \(text)") }
        return RGBAColor(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
    }
}
