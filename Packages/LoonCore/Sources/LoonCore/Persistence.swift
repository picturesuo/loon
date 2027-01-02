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
    /// The version whose migration gives each profile one kept list and the library one sidebar layout.
    static let sharedKeptVersion = 7
    /// The version whose migration takes form text out of the saved page histories.
    static let noFormTextVersion = 8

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
            try Persistence.write(from: nil, to: .initial(), in: db, schema: StoredSchema(reading: db))
            // A new library starts with the accepted strength saved with its first space. Only a new library runs this
            // migration; an earlier one keeps drawing each space at its own strength until one is chosen.
            try Persistence.setMeta(Persistence.sidebarGlassKey, to: SidebarGlass.neutral.rawValue, in: db)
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
        Migration(version: 6) { db throws(CoreError) in
            try db.execute("""
            CREATE TABLE boosts (
                id TEXT PRIMARY KEY, position INTEGER NOT NULL, name TEXT NOT NULL, site TEXT NOT NULL,
                enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)), selectors BLOB NOT NULL, look BLOB NOT NULL,
                css TEXT NOT NULL, script_text TEXT NOT NULL, source TEXT NOT NULL, changed REAL NOT NULL
            ) STRICT;
            """)
        },
        // Kept items belong to their profile instead of one space: `load` joins the lists the spaces had
        // (`joinKeptLists`) and reads the sidebar's layout from the selected space, and this saves the result. The
        // kept rows are written afresh, since a joined folder or a repeat has none any more. A build before this
        // version refuses the library, whose kept rows would name no space it knows.
        Migration(version: sharedKeptVersion) { db throws(CoreError) in
            var schema = try StoredSchema(reading: db)
            let joined = try Persistence.load(db, schema: schema)
            schema.sharedKept = true
            try db.run("DELETE FROM nodes WHERE section = 'kept'", [])
            try Persistence.write(from: nil, to: joined, in: db, schema: schema)
            try Persistence.deleteMetaRows(prefix: Persistence.keptCollapsedPrefix, in: db)
        },
        // Earlier builds saved each page's history with what was typed and sent in its forms, passwords included
        // (`SavedPageHistory`). A build before this version refuses the library rather than write such text again.
        Migration(version: noFormTextVersion) { db throws(CoreError) in
            let ids = try db.query("SELECT node_id FROM tab_sessions") { s throws(CoreError) in s.text(0) }
            for id in ids {
                let saved = try db.query("SELECT data FROM tab_sessions WHERE node_id = ?", [.text(id)]) { s throws(CoreError) in s.blob(0) }
                if let clean = saved.first.flatMap { SavedPageHistory.withoutFormText($0) } {
                    try db.run("UPDATE tab_sessions SET data = ? WHERE node_id = ?", [.blob(clean), .text(id)])
                } else {
                    try db.run("DELETE FROM tab_sessions WHERE node_id = ?", [.text(id)])
                }
            }
        },
    ]
}

/// The tables and columns a library opened as stored at an earlier schema may lack: one read-only at the schema just
/// before site memory or later (`Persistence.migrate`) keeps lacking them until a writable open upgrades it, so they
/// are read once when it opens.
struct StoredSchema: Sendable {
    /// `profiles.engine`, from `Schema.engineVersion`.
    let profileEngines: Bool
    let boosts: Bool
    /// `site_visits`, from `Schema.siteVisitsVersion`.
    let siteVisits: Bool
    /// `history_visits`, from `Schema.historyVersion`.
    let history: Bool
    /// Whether kept rows name their profile, from `Schema.sharedKeptVersion`; before it they name a space.
    var sharedKept: Bool

    init(reading db: Database) throws(CoreError) {
        boosts = try db.hasTable("boosts")
        profileEngines = try db.hasColumn("engine", in: "profiles")
        siteVisits = try db.hasTable("site_visits")
        history = try db.hasTable("history_visits")
        sharedKept = try db.scalarInt("PRAGMA user_version") >= Schema.sharedKeptVersion
    }
}

enum Persistence {
    // MARK: Opening

    /// Brings the database to the newest schema and runs `open`, the caller's reading of the library. Refuses
    /// foreign or newer databases before writing anything. An existing library that needs a step is first copied to
    /// its `Backups` folder (`LibraryBackup`), and is not upgraded when that copy fails. Every step and `open` run in
    /// one transaction, so a library that a step or `open` refuses is left at its earlier schema with its rows as they
    /// were, and the copy made for it is removed. A library at the schema just before site memory, history or engines
    /// that cannot be written is read at its own version instead, unchanged, so a file the builds before could open
    /// still opens; the next writable open upgrades it.
    static func migrate(_ db: Database, migrations: [Migration],
                        open: (Database) throws(CoreError) -> Void = { _ throws(CoreError) in }) throws(CoreError) {
        let supported = migrations.last?.version ?? 0
        try refuseForeign(db)
        let version = try db.scalarInt("PRAGMA user_version")
        guard version <= supported else { throw .schemaTooNew(found: version, supported: supported) }

        func check() throws(CoreError) {
            let check = try db.query("PRAGMA quick_check") { s throws(CoreError) in s.text(0) }
            guard check == ["ok"] else {
                throw .database(code: SQLITE_CORRUPT, message: "integrity check failed: \(check.joined(separator: "; "))")
            }
            try open(db)
        }
        func checkAsStored() throws(CoreError) {
            try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON;")
            try check()
        }
        let steps = migrations.filter { $0.version > version }
        let removesFormText = version > 0 && steps.contains { $0.version == Schema.noFormTextVersion }
        guard !steps.isEmpty else { return try checkAsStored() }
        // The schema just before site memory and every later one are read as stored: what they lack, site memory,
        // history or the engine column, is off, empty or WebKit. An earlier one lacks tables this build reads.
        let readableAsStored = version >= Schema.siteVisitsVersion - 1
        if readableAsStored, db.isReadOnly { return try checkAsStored() }
        // Before any step: a library this open creates holds nothing to copy, and no step can change a read-only file.
        var copy: URL?
        if version > 0, !db.isReadOnly {
            do {
                copy = try LibraryBackup.copyBeforeUpgrade(db, from: version)
            } catch .backupFailed where readableAsStored && !LibraryBackup.canWriteFolder(of: db) {
                // Its own folder takes no copy, as on a locked folder or a read-only volume, so it opens as a
                // read-only file does: as stored and never upgraded without a copy.
                return try checkAsStored()
            }
        }
        // Runs on every way out, returned or thrown, so that only an upgrade that committed keeps its copy and prunes
        // the earlier ones (`LibraryBackup.discardBeforeUpgrade` says why).
        var committed = false
        defer {
            if let copy {
                if committed {
                    LibraryBackup.keepBeforeUpgrade(of: db)
                } else {
                    LibraryBackup.discardBeforeUpgrade(copy)
                }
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
                if removesFormText { try setMeta(freedPagesHoldFormTextKey, to: "1", in: db) }
                // In the transaction that makes the library, so only a library this build creates is ever offered the set.
                if version == 0 { try setMeta(starterSetKey, to: starterSetDue, in: db) }
                try check()
            }
        } catch .database(let code, _) where readableAsStored && code & 0xff == SQLITE_READONLY {
            // Writable by its permissions yet refused at the write, as in a folder that cannot be written.
            try? db.execute("PRAGMA foreign_keys = ON;")
            return try checkAsStored()
        } catch {
            try? db.execute("PRAGMA foreign_keys = ON;")
            throw version > 0 ? upgradeFailure(error) : error
        }
        committed = true
        try db.execute("PRAGMA foreign_keys = ON;")
    }

    /// `error` as `upgradeFailed`, unless it is about reading or writing the file, whatever its rows.
    private static func upgradeFailure(_ error: CoreError) -> CoreError {
        switch error {
        case .database(let code, let message):
            [SQLITE_ERROR, SQLITE_CONSTRAINT, SQLITE_MISMATCH, SQLITE_TOOBIG, SQLITE_RANGE].contains(code & 0xff)
                ? .upgradeFailed(message) : error
        case .invalidState(let reason): .upgradeFailed(reason)
        default: .upgradeFailed("\(error)")
        }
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

    static func load(_ db: Database, schema: StoredSchema) throws(CoreError) -> BrowserState {
        // A library read as stored at an earlier schema has no engine column: all its profiles are WebKit's.
        let engine = schema.profileEngines ? "engine" : "'webkit'"
        let profiles = try db.query("SELECT id, name, position, last_space_id, \(engine) FROM profiles") { s throws(CoreError) in
            Profile(id: ProfileID(try uuid(s.text(0))), name: s.text(1), position: s.int(2),
                    lastSelectedSpaceID: SpaceID(try uuid(s.text(3))), engine: try enumValue(s.text(4)))
        }
        let spaces = try db.query("""
            SELECT id, profile_id, name, icon, position, accent, tint, archive_after, selected_node_id
            FROM spaces
            """) { s throws(CoreError) in
            Space(
                id: SpaceID(try uuid(s.text(0))), profileID: ProfileID(try uuid(s.text(1))), name: s.text(2),
                icon: s.optionalText(3), position: s.int(4),
                settings: SpaceSettings(
                    accent: try color(s.text(5)), tint: try color(s.text(6)),
                    archiveTemporaryTabsAfter: s.isNull(7) ? nil : s.double(7)),
                selectedNodeID: try s.optionalText(8).map { t throws(CoreError) in NodeID(try uuid(t)) })
        }
        var nodes = try db.query("""
            SELECT id, kind, section, owner_id, parent_id, position, title, custom_title, url, home_url,
                   is_expanded, display_mode, created_at, last_active_at
            FROM nodes
            """) { s throws(CoreError) in
            let owner = try uuid(s.text(3))
            let container: Container = switch s.text(2) {
            case "kept": .kept(ProfileID(owner))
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
        guard let selected = try metaValue(selectedSpaceKey, in: db) else { throw .invalidState("selected space missing") }
        let selectedSpaceID = SpaceID(try uuid(selected))
        // Before schema 7 the owner of a kept row is a space, so each space's list is taken out here and joined below.
        var keptLists: [SpaceID: [Node]] = [:]
        if !schema.sharedKept {
            for node in nodes {
                if case .kept(let owner) = node.container { keptLists[SpaceID(owner.rawValue), default: []].append(node) }
            }
            nodes.removeAll { if case .kept = $0.container { true } else { false } }
        }

        var state = BrowserState(
            profiles: try keyed(profiles), spaces: try keyed(spaces), nodes: try keyed(nodes),
            archive: try keyed(archive), selectedSpaceID: selectedSpaceID,
            sidebar: try loadSidebarLayout(db, schema: schema, selectedSpace: selectedSpaceID), easelItems: try keyed(items))
        if schema.boosts {
            state.boosts = try db.query("""
                SELECT id, name, site, enabled, selectors, look, css, script_text, source, changed FROM boosts ORDER BY position
                """) { s throws(CoreError) in
                var boost = Boost(id: try uuid(s.text(0)), name: s.text(1), site: s.text(2))
                boost.enabled = s.int(3) == 1
                do {
                    boost.selectors = try JSONDecoder().decode([String].self, from: s.blob(4))
                    boost.look = try JSONDecoder().decode(Boost.Look.self, from: s.blob(5))
                } catch { throw .invalidState("invalid Boost settings") }
                boost.css = s.text(6)
                boost.scriptText = s.text(7)
                boost.source = try enumValue(s.text(8))
                boost.changed = Date(timeIntervalSinceReferenceDate: s.double(9))
                return boost
            }
        }
        let splits = try splitViewRows(db)
        if !schema.sharedKept {
            // Unchecked until joined: a split may hold a repeat, whose place the tab that stays takes.
            for row in splits where state.spaces[row.space] != nil { state.splitViews[row.space] = row.split }
            try state.joinKeptLists(keptLists, now: Date())
            state.splitViews = state.splitViews.filter { state.splitViewProblem($0.value, in: $0.key) == nil }
            try state.validate()
            return state
        }
        // A folder's space that no longer fits it is ignored, so the folder shows everywhere. An earlier build ignores
        // every one, and may have left another space's selection or split on a page in the folder: those go before the
        // check below, which would refuse the library for them.
        for row in try folderSpaceRows(db) where state.folderSpaceProblem(row.folder, in: row.space) == nil {
            state.folderSpaces[row.folder] = row.space
        }
        for space in state.spaces.values {
            guard let node = space.selectedNodeID.flatMap({ state.nodes[$0] }), node.kind != .folder,
                  node.container == .kept(space.profileID), !state.isVisible(node, in: space) else { continue }
            state.spaces[space.id]!.selectedNodeID = nil
        }
        // A split view row that does not describe a valid split of a present space (an earlier build,
        // which ignores these rows, may have closed one of its pages) is ignored, never a reason to refuse.
        for row in splits where state.splitViewProblem(row.split, in: row.space) == nil {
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
    static func write(from old: BrowserState?, to new: BrowserState, in db: Database, schema: StoredSchema,
                      afterEachWrite: (() -> CoreError?)? = nil) throws(CoreError) {
        // Opened as stored before schema 7 and written to since: its kept rows still name spaces, so rows naming a
        // profile among them would break it. The next open brings it up to date and takes changes again.
        if old != nil, !schema.sharedKept {
            throw .libraryNotUpgraded
        }
        func written() throws(CoreError) {
            if let error = afterEachWrite?() { throw error }
        }
        /// Runs `sql` once for each row, preparing it once.
        func run<Row>(_ sql: String, for rows: [Row], _ values: (Row) -> [SQLValue]) throws(CoreError) {
            guard !rows.isEmpty else { return }
            let statement = try db.prepare(sql)
            for row in rows {
                try statement.run(values(row))
                try written()
            }
        }
        func ids<ID: CustomStringConvertible>(_ id: ID) -> [SQLValue] { [.text(id.description)] }

        let previous = old?.boosts ?? []
        if previous != new.boosts {
            guard schema.boosts else { throw .invalidState("this library predates Boosts") }
            let kept = Set(new.boosts.map(\.id))
            try run("DELETE FROM boosts WHERE id = ?", for: previous.map(\.id).filter { !kept.contains($0) }, ids)
            let sql = Rows.save("boosts", ["position", "name", "site", "enabled", "selectors", "look", "css", "script_text", "source", "changed"])
            for (index, b) in new.boosts.enumerated() where !previous.indices.contains(index) || previous[index] != b {
                let selectors: Data, look: Data
                do {
                    selectors = try JSONEncoder().encode(b.selectors)
                    look = try JSONEncoder().encode(b.look)
                } catch { throw .invalidState("invalid Boost settings") }
                try db.run(sql, [.text(b.id.uuidString), .int(Int64(index)), .text(b.name), .text(b.site), .bool(b.enabled),
                                 .blob(selectors), .blob(look), .text(b.css), .text(b.scriptText), .text(b.source.rawValue),
                                 .double(b.changed.timeIntervalSinceReferenceDate)])
                try written()
            }
        }
        let profiles = diff(old?.profiles ?? [:], new.profiles)
        let spaces = diff(old?.spaces ?? [:], new.spaces)
        let nodes = old.map { diff($0.nodes, new.nodes, keys: new.touched.nodes) } ?? diff([:], new.nodes)
        let archive = old.map { diff($0.archive, new.archive, keys: new.touched.archive) } ?? diff([:], new.archive)
        let items = old.map { diff($0.easelItems, new.easelItems, keys: new.touched.easelItems) } ?? diff([:], new.easelItems)
        // A library still before the engine column (opened read-only, then made writable) cannot say a profile is
        // Chromium's; making one there is refused rather than saved as WebKit's.
        if !schema.profileEngines, profiles.changed.contains(where: { $0.engine != .webkit }) {
            throw .invalidState("this library predates profile engines")
        }

        try run("DELETE FROM easel_items WHERE id = ?", for: items.deleted, ids)
        // A deleted profile's sites and history go in the same transaction; the foreign key refuses a commit that
        // keeps them. A library still before site memory or history (opened read-only, then made writable) has none.
        if schema.siteVisits { try run("DELETE FROM site_visits WHERE profile_id = ?", for: profiles.deleted, ids) }
        if schema.history { try run("DELETE FROM history_visits WHERE profile_id = ?", for: profiles.deleted, ids) }
        try run("DELETE FROM nodes WHERE id = ?", for: nodes.deleted, ids)
        try run("DELETE FROM archive WHERE id = ?", for: archive.deleted, ids)
        try run("DELETE FROM spaces WHERE id = ?", for: spaces.deleted, ids)
        try run("DELETE FROM profiles WHERE id = ?", for: profiles.deleted, ids)

        try run(schema.profileEngines ? Rows.profiles : Rows.profilesBeforeEngines, for: profiles.changed) { p in
            let values: [SQLValue] = [.text(p.id.description), .text(p.name), .int(Int64(p.position)),
                                      .text(p.lastSelectedSpaceID.description)]
            return schema.profileEngines ? values + [.text(p.engine.rawValue)] : values
        }
        // `sidebar_width` and `compact_mode` hold no setting since schema 7 but take no null, so they get the defaults.
        let layout = SidebarLayout()
        try run(Rows.spaces, for: spaces.changed) { s in
            [.text(s.id.description), .text(s.profileID.description), .text(s.name), .text(s.icon),
             .int(Int64(s.position)), .text(colorText(s.settings.accent)), .text(colorText(s.settings.tint)),
             .double(layout.width), .bool(layout.isCompact),
             s.settings.archiveTemporaryTabsAfter.map(SQLValue.double) ?? .null, .text(s.selectedNodeID?.description)]
        }
        try run(Rows.nodes, for: nodes.changed) { n in
            let (section, owner): (String, String) = switch n.container {
            case .kept(let id): ("kept", id.description)
            case .temporary(let id): ("temporary", id.description)
            case .favorites(let id): ("favorites", id.description)
            }
            return [.text(n.id.description), .text(n.kind.rawValue), .text(section), .text(owner),
                    .text(n.parentID?.description), .int(Int64(n.position)), .text(n.title), .text(n.customTitle),
                    .text(n.url?.absoluteString), .text(n.homeURL?.absoluteString), .bool(n.isExpanded),
                    .text(n.displayMode?.rawValue), .double(n.createdAt.timeIntervalSinceReferenceDate),
                    .double(n.lastActiveAt.timeIntervalSinceReferenceDate)]
        }
        try run(Rows.archive, for: archive.changed) { a in
            [.text(a.id.description), .text(a.profileID.description), .text(a.spaceID?.description),
             .text(a.url?.absoluteString), .text(a.title), .double(a.archivedAt.timeIntervalSinceReferenceDate),
             .text(a.reason.rawValue)]
        }
        try run(Rows.easelItems, for: items.changed) { i in
            [.text(i.id.description), .text(i.easelID.description), .text(i.kind.rawValue), .int(Int64(i.position)),
             .double(i.frame.x), .double(i.frame.y), .double(i.frame.width), .double(i.frame.height), .text(i.text),
             .text(i.sourceURL?.absoluteString), .double(i.createdAt.timeIntervalSinceReferenceDate)]
        }

        if old?.selectedSpaceID != new.selectedSpaceID {
            try setMeta(selectedSpaceKey, to: new.selectedSpaceID.description, in: db)
            try written()
        }
        for space in (old?.splitViews ?? [:]).keys where new.splitViews[space] == nil {
            try deleteMeta(splitViewKey(space), in: db)
            try written()
        }
        for (space, split) in new.splitViews where old?.splitViews[space] != split {
            try setMeta(splitViewKey(space), to: splitViewText(split), in: db)
            try written()
        }
        for folder in (old?.folderSpaces ?? [:]).keys where new.folderSpaces[folder] == nil {
            try deleteMeta(folderSpaceKey(folder), in: db)
            try written()
        }
        for (folder, space) in new.folderSpaces where old?.folderSpaces[folder] != space {
            try setMeta(folderSpaceKey(folder), to: space.description, in: db)
            try written()
        }
        if old?.sidebar != new.sidebar {
            try setMeta(sidebarLayoutKey, to: sidebarLayoutText(new.sidebar), in: db)
            try written()
        }
        if !nodes.deleted.isEmpty || !archive.deleted.isEmpty {
            try db.run("""
                DELETE FROM tab_sessions WHERE node_id NOT IN (SELECT id FROM nodes) AND node_id NOT IN (SELECT id FROM archive)
                """)
            try written()
        }
    }

    /// The statements that save one row of each table by its id, its values in column order with `id` first.
    ///
    /// A row that exists is updated in place, every column but `id`. `INSERT OR REPLACE` would delete it and
    /// insert it again, and that delete makes SQLite check every table whose foreign key names it. Most of those
    /// keys have no index (`spaces.profile_id`, `archive.profile_id`, `archive.space_id`, `nodes.parent_id`), so each
    /// saved profile, space or node read a whole table, the archive included, however large the library. An update
    /// that leaves `id` as it is checks only the keys it writes, each by its parent's primary key.
    enum Rows {
        static let profiles = save("profiles", ["name", "position", "last_space_id", "engine"])
        static let profilesBeforeEngines = save("profiles", ["name", "position", "last_space_id"])
        static let spaces = save("spaces", ["profile_id", "name", "icon", "position", "accent", "tint", "sidebar_width",
                                            "compact_mode", "archive_after", "selected_node_id"])
        static let nodes = save("nodes", ["kind", "section", "owner_id", "parent_id", "position", "title", "custom_title",
                                          "url", "home_url", "is_expanded", "display_mode", "created_at", "last_active_at"])
        static let archive = save("archive", ["profile_id", "space_id", "url", "title", "archived_at", "reason"])
        static let easelItems = save("easel_items", ["easel_id", "kind", "position", "x", "y", "width", "height", "text",
                                                     "source_url", "created_at"])

        /// Inserts `id` and `columns`, or updates `columns` of the row with that id.
        static func save(_ table: String, _ columns: [String]) -> String {
            let updates = columns.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
            return """
                INSERT INTO \(table) (id, \(columns.joined(separator: ", "))) \
                VALUES (?\(String(repeating: ", ?", count: columns.count))) \
                ON CONFLICT(id) DO UPDATE SET \(updates)
                """
        }
    }

    // MARK: Settings rows

    /// The `meta` row naming the selected space.
    static let selectedSpaceKey = "selected_space_id"

    /// The value of the `meta` row `key`, or nil when there is none.
    static func metaValue(_ key: String, in db: Database) throws(CoreError) -> String? {
        try db.query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { s throws(CoreError) in s.text(0) }.first
    }

    static func setMeta(_ key: String, to value: String, in db: Database) throws(CoreError) {
        try db.run("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                   [.text(key), .text(value)])
    }

    static func deleteMeta(_ key: String, in db: Database) throws(CoreError) {
        try db.run("DELETE FROM meta WHERE key = ?", [.text(key)])
    }

    /// The `meta` rows whose key starts with `prefix`, keys whole.
    static func metaRows(prefix: String, in db: Database) throws(CoreError) -> [(key: String, value: String)] {
        try db.query("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?",
                     [.int(Int64(prefix.utf8.count)), .text(prefix)]) { s throws(CoreError) in (s.text(0), s.text(1)) }
    }

    static func deleteMetaRows(prefix: String, in db: Database) throws(CoreError) {
        try db.run("DELETE FROM meta WHERE substr(key, 1, ?) = ?", [.int(Int64(prefix.utf8.count)), .text(prefix)])
    }

    // MARK: Library id

    /// The `meta` row holding a random id for the library, which its copies carry, so `LibraryBackup` counts only one
    /// library's copies against its limit. A library made before the row existed gets one when it next opens; like
    /// `default_browser_offer` it needs no schema change, and builds that do not know it ignore it.
    static let libraryIDKey = "library_id"

    /// Gives the library its id if it has none. A library that cannot take the write gets it at a later open.
    static func giveLibraryID(_ db: Database) {
        try? db.run("INSERT OR IGNORE INTO meta (key, value) VALUES (?, ?)", [.text(libraryIDKey), .text(UUID().uuidString)])
    }

    // MARK: Removed form text

    /// The `meta` row an upgrade leaves until `eraseFreedPages` has run, so a crash or a full disk in between only
    /// puts that off to the next open.
    static let freedPagesHoldFormTextKey = "freed_pages_hold_form_text"

    /// Rewrites the file without its free space and empties the write-ahead log, once after the upgrade that took form
    /// text out of the saved histories: SQLite leaves the bytes of a replaced row in both until it reuses them.
    static func eraseFreedPages(_ db: Database) {
        guard (try? metaValue(freedPagesHoldFormTextKey, in: db)) != nil else { return }
        do throws(CoreError) {
            try db.execute("VACUUM")
            // The first column is 1 when another connection kept the log from being emptied.
            let blocked = try db.query("PRAGMA wal_checkpoint(TRUNCATE)") { s throws(CoreError) in s.bool(0) }
            if blocked == [false] { try deleteMeta(freedPagesHoldFormTextKey, in: db) }
        } catch {
            // The row stays, so the next open tries again; the library itself is whole either way.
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
        try metaValue(defaultBrowserOfferKey, in: db) != nil
    }

    static func writeDefaultBrowserOfferEnded(in db: Database) throws(CoreError) {
        try setMeta(defaultBrowserOfferKey, to: "ended", in: db)
    }

    // MARK: Home space icon

    /// The `meta` row recording that Home spaces from builds without the loon icon were given it
    /// (`LoonStore.giveHomeSpacesTheirIcon`). Like `default_browser_offer` it needs no schema change.
    static let homeSpaceIconKey = "home_space_icon"

    // MARK: Starter set

    /// The `meta` row of the starter set (`StarterSet`): `due` from the library's creation until its welcome's first
    /// step ends, then the JSON of `StarterSet.Record` when it was added, or `skipped`. A library without the row, any
    /// made by an earlier build, is never offered it.
    static let starterSetKey = "starter_set"
    static let starterSetDue = "due"
    static let starterSetSkipped = "skipped"

    // MARK: Open windows

    /// The `meta` row holding the browser windows open when the shell last recorded them, front to back, as `v1`
    /// followed by one `<space id>,<selected node id or nothing>,<x>,<y>,<width>,<height>` per window, each after a
    /// space, with numbers in their shortest round-trip form. No row means none were recorded, or none were open.
    /// Like `sidebar_glass` it leaves the schema unchanged, so earlier builds of the same schema open the file and
    /// ignore it. The leading `v1` names the value's form: one in another form, such as a later build's, reads as no
    /// windows and is left as it is.
    static let openWindowsKey = "open_windows"

    /// The recorded windows, leaving out any entry that is not well formed. Their spaces are not checked: one deleted
    /// since is the shell's to skip.
    static func loadOpenWindows(_ db: Database) throws(CoreError) -> [WindowPlacement] {
        guard let value = try metaValue(openWindowsKey, in: db) else { return [] }
        let parts = value.split(separator: " ")
        guard parts.first == "v1" else { return [] }
        return parts.dropFirst().compactMap { entry in
            let fields = entry.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 6, let space = UUID(uuidString: String(fields[0])) else { return nil }
            let selected: NodeID?
            if fields[1].isEmpty {
                selected = nil
            } else if let node = UUID(uuidString: String(fields[1])) {
                selected = NodeID(node)
            } else {
                return nil
            }
            let numbers = fields[2...].compactMap { Double($0) }
            guard numbers.count == 4 else { return nil }
            let placement = WindowPlacement(spaceID: SpaceID(space), selectedNodeID: selected,
                                            x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            return placement.isValid ? placement : nil
        }
    }

    /// Saves `windows` as the row, or deletes it when there are none.
    static func writeOpenWindows(_ windows: [WindowPlacement], in db: Database) throws(CoreError) {
        guard !windows.isEmpty else {
            try deleteMeta(openWindowsKey, in: db)
            return
        }
        let entries = windows.map { window in
            [window.spaceID.description, window.selectedNodeID?.description ?? "",
             "\(window.x)", "\(window.y)", "\(window.width)", "\(window.height)"].joined(separator: ",")
        }
        try setMeta(openWindowsKey, to: (["v1"] + entries).joined(separator: " "), in: db)
    }

    // MARK: Pending profile removals

    /// `meta` rows naming deleted profiles whose website and extension data the shell still has
    /// to remove. They live in `meta` so the schema, and the files earlier builds of it read, are unchanged.
    static let pendingRemovalPrefix = "pending_profile_removal:"

    static func pendingRemovalKey(_ id: ProfileID) -> String { pendingRemovalPrefix + id.description }

    static func recordPendingProfileRemoval(_ id: ProfileID, at date: Date, in db: Database) throws(CoreError) {
        try setMeta(pendingRemovalKey(id), to: String(date.timeIntervalSinceReferenceDate), in: db)
    }

    /// The recorded removals. A record naming a profile that still exists breaks the model.
    static func loadPendingProfileRemovals(_ db: Database, state: BrowserState) throws(CoreError) -> Set<ProfileID> {
        var ids = Set<ProfileID>()
        for (key, _) in try metaRows(prefix: pendingRemovalPrefix, in: db) {
            let id = ProfileID(try uuid(String(key.dropFirst(pendingRemovalPrefix.count))))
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
        var zooms: [ProfileID: [String: Double]] = [:]
        for (key, value) in try metaRows(prefix: pageZoomPrefix, in: db) {
            let rest = key.dropFirst(pageZoomPrefix.count)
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
        try deleteMetaRows(prefix: pageZoomProfilePrefix(profile), in: db)
    }

    // MARK: Ad and tracker blocking

    /// The `meta` row that turns the built-in ad and tracker blocker off for the whole library, valued `off`. A
    /// library without it blocks, so a new library and one from an earlier build start with blocking on. Like page
    /// zooms it leaves the schema unchanged, so earlier builds of the same schema still open the file and ignore it.
    static let contentBlockingKey = "content_blocking"

    /// Whether the library blocks ads and trackers. Any value but `off`, such as a later build's, reads as on.
    static func loadBlocksAdsAndTrackers(_ db: Database) throws(CoreError) -> Bool {
        try metaValue(contentBlockingKey, in: db) != "off"
    }

    /// `meta` rows naming a site where a person allowed ads in one profile, keyed
    /// `ads_allowed:<profile id>:<site>` and valued `1`, as page zooms are keyed.
    static let adsAllowedPrefix = "ads_allowed:"

    static func adsAllowedKey(_ site: String, in profile: ProfileID) -> String { adsAllowedProfilePrefix(profile) + site }

    static func adsAllowedProfilePrefix(_ profile: ProfileID) -> String { adsAllowedPrefix + profile.description + ":" }

    /// The allowed sites of present profiles. A row that does not name a present profile and a well-formed site is
    /// left as it is and ignored, so ads stay blocked there; it never stops the library from opening.
    static func loadAdsAllowedSites(_ db: Database, state: BrowserState) throws(CoreError) -> [ProfileID: Set<String>] {
        var sites: [ProfileID: Set<String>] = [:]
        for (key, _) in try metaRows(prefix: adsAllowedPrefix, in: db) {
            let rest = key.dropFirst(adsAllowedPrefix.count)
            guard let separator = rest.firstIndex(of: ":"),
                  let uuid = UUID(uuidString: String(rest[..<separator])), state.profiles[ProfileID(uuid)] != nil,
                  case let site = String(rest[rest.index(after: separator)...]), PageZoom.site(of: URL(string: site)) == site
            else { continue }
            sites[ProfileID(uuid), default: []].insert(site)
        }
        return sites
    }

    static func deleteAdsAllowedSites(of profile: ProfileID, in db: Database) throws(CoreError) {
        try deleteMetaRows(prefix: adsAllowedProfilePrefix(profile), in: db)
    }

    // MARK: Site permissions

    /// `meta` rows holding a person's remembered answer for one capability on one site in one profile, keyed
    /// `site_permission:<profile id>:<capability>:<site>` and valued `allow` or `block`. Ask, the default, is the
    /// absence of the row. Like page zooms they leave the schema unchanged, so earlier builds still open the file.
    static let sitePermissionPrefix = "site_permission:"

    static func sitePermissionKey(_ capability: SiteCapability, _ site: String, in profile: ProfileID) -> String {
        sitePermissionProfilePrefix(profile) + capability.rawValue + ":" + site
    }

    static func sitePermissionProfilePrefix(_ profile: ProfileID) -> String { sitePermissionPrefix + profile.description + ":" }

    /// The remembered answers of present profiles. A row that does not name a present profile, a capability and a
    /// well-formed site, or whose value is neither `allow` nor `block` (such as a later build's), is left as it is
    /// and ignored, so that site asks; it never stops the library from opening.
    static func loadSitePermissions(_ db: Database, state: BrowserState)
        throws(CoreError) -> [ProfileID: [String: [SiteCapability: SitePermission]]] {
        var permissions: [ProfileID: [String: [SiteCapability: SitePermission]]] = [:]
        for (key, value) in try metaRows(prefix: sitePermissionPrefix, in: db) {
            let rest = key.dropFirst(sitePermissionPrefix.count)
            guard let profileEnd = rest.firstIndex(of: ":"),
                  let uuid = UUID(uuidString: String(rest[..<profileEnd])), state.profiles[ProfileID(uuid)] != nil,
                  case let afterProfile = rest[rest.index(after: profileEnd)...],
                  let capabilityEnd = afterProfile.firstIndex(of: ":"),
                  let capability = SiteCapability(rawValue: String(afterProfile[..<capabilityEnd])),
                  case let site = String(afterProfile[afterProfile.index(after: capabilityEnd)...]),
                  PageZoom.site(of: URL(string: site)) == site,
                  let permission = SitePermission(rawValue: value), permission != .ask
            else { continue }
            permissions[ProfileID(uuid), default: [:]][site, default: [:]][capability] = permission
        }
        return permissions
    }

    static func deleteSitePermissions(of profile: ProfileID, in db: Database) throws(CoreError) {
        try deleteMetaRows(prefix: sitePermissionProfilePrefix(profile), in: db)
    }

    // MARK: Search engine

    /// `meta` rows holding the engine one profile chose for its typed searches, keyed `search_engine:<profile id>`
    /// and valued by `SearchEngine.storedValue`: a named engine's id, or `custom:` and the address. Like page zooms
    /// they leave the schema unchanged, so earlier builds of the same schema still open the file and ignore them.
    static let searchEnginePrefix = "search_engine:"

    static func searchEngineKey(_ profile: ProfileID) -> String { searchEnginePrefix + profile.description }

    /// The engines of present profiles. A row that does not name a present profile, or whose value this build cannot
    /// read, such as a later build's engine, is left as it is and ignored, so that profile searches with the
    /// default engine; it never stops the library from opening.
    static func loadSearchEngines(_ db: Database, state: BrowserState) throws(CoreError) -> [ProfileID: SearchEngine] {
        var engines: [ProfileID: SearchEngine] = [:]
        for (key, value) in try metaRows(prefix: searchEnginePrefix, in: db) {
            guard let uuid = UUID(uuidString: String(key.dropFirst(searchEnginePrefix.count))),
                  state.profiles[ProfileID(uuid)] != nil, let engine = SearchEngine(storedValue: value)
            else { continue }
            engines[ProfileID(uuid)] = engine
        }
        return engines
    }

    static func writeSearchEngine(_ engine: SearchEngine, of profile: ProfileID, in db: Database) throws(CoreError) {
        try setMeta(searchEngineKey(profile), to: engine.storedValue, in: db)
    }

    static func deleteSearchEngine(of profile: ProfileID, in db: Database) throws(CoreError) {
        try deleteMeta(searchEngineKey(profile), in: db)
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
        try metaValue(sidebarGlassKey, in: db).map { SidebarGlass(rawValue: $0) ?? .neutral }
    }

    /// Saves `glass` inside the caller's transaction. In a library without the row, every space whose tint has
    /// exactly `SpaceSettings.oldDefaultTintStrength` first gets strength 0 with its hue kept, in the same
    /// transaction; any other strength stays. Returns the state as the file now holds it.
    static func writeSidebarGlass(_ glass: SidebarGlass, state: BrowserState, in db: Database,
                                  schema: StoredSchema) throws(CoreError) -> BrowserState {
        var next = state
        if try loadSidebarGlass(db) == nil {
            for (id, space) in state.spaces where space.settings.tint.alpha == SpaceSettings.oldDefaultTintStrength {
                next.spaces[id]?.settings.tint.alpha = 0
            }
            try write(from: state, to: next, in: db, schema: schema)
        }
        try setMeta(sidebarGlassKey, to: glass.rawValue, in: db)
        return next
    }

    /// The `meta` row whose alpha is the library's one sidebar strength, saved with a new library and changed in the
    /// sidebar look editor, as `colorText`; its color is the one earlier builds drew in every space.
    /// Like `sidebarGlassKey` it leaves the schema unchanged. A library without it, or with a value this build
    /// cannot read, draws each space at its own strength (`SpaceSettings.shownTint(under:strength:)`).
    static let sidebarTintKey = "sidebar_tint"

    static func loadSidebarTint(_ db: Database) throws(CoreError) -> RGBAColor? {
        try metaValue(sidebarTintKey, in: db).flatMap { try? color($0) }.flatMap { $0.isValid ? $0 : nil }
    }

    static func writeSidebarTint(_ tint: RGBAColor, in db: Database) throws(CoreError) {
        try setMeta(sidebarTintKey, to: colorText(tint), in: db)
    }

    /// The `meta` row holding the color the launcher fills its chosen row with, as `colorText`. Without it, or with a
    /// value this build cannot read, the launcher uses each space's accent. Like `sidebarTintKey` it leaves the schema
    /// unchanged.
    static let launcherHighlightKey = "launcher_highlight"

    static func loadLauncherHighlight(_ db: Database) throws(CoreError) -> RGBAColor? {
        try metaValue(launcherHighlightKey, in: db).flatMap { try? color($0) }.flatMap { $0.isValid ? $0 : nil }
    }

    static func writeLauncherHighlight(_ color: RGBAColor?, in db: Database) throws(CoreError) {
        if let color {
            try setMeta(launcherHighlightKey, to: colorText(color), in: db)
        } else {
            try deleteMeta(launcherHighlightKey, in: db)
        }
    }

    /// Gives a library an earlier build saved, which has no row, Neutral Glass, retiring its old default tints.
    /// Run it only on a library that loaded cleanly, so a refused library is never written. Returns the state the
    /// file now holds, or nil when the write failed (a read-only file): nothing changed, the library shows as stored
    /// under Neutral Glass, and the next writable open tries again.
    static func adoptSidebarGlass(_ db: Database, state: BrowserState, schema: StoredSchema) -> BrowserState? {
        var adopted = state
        do {
            try transaction(db) { () throws(CoreError) in
                adopted = try writeSidebarGlass(.neutral, state: state, in: db, schema: schema)
            }
            return adopted
        } catch {
            return nil
        }
    }

    // MARK: Sidebar layout

    /// The `meta` row holding the library's one `SidebarLayout`, as `<width> <compact> <hides kept items>` with the
    /// last two `1` or `0`.
    static let sidebarLayoutKey = "sidebar_layout"

    static func sidebarLayoutText(_ layout: SidebarLayout) -> String {
        "\(layout.width) \(layout.isCompact ? 1 : 0) \(layout.hidesKeptItems ? 1 : 0)"
    }

    /// The saved layout, or the default when the row is missing or not one this build can read. Before schema 7 each
    /// space had its own, and the library takes the selected space's.
    static func loadSidebarLayout(_ db: Database, schema: StoredSchema, selectedSpace: SpaceID) throws(CoreError) -> SidebarLayout {
        var layout = SidebarLayout()
        let stored: (width: Double, compact: Bool, hides: Bool)?
        if schema.sharedKept {
            let parts = try metaValue(sidebarLayoutKey, in: db)?.split(separator: " ") ?? []
            stored = parts.count == 3 ? Double(parts[0]).map { ($0, parts[1] == "1", parts[2] == "1") } : nil
        } else {
            let hides = try metaValue(keptCollapsedPrefix + selectedSpace.description, in: db) != nil
            stored = try db.query("SELECT sidebar_width, compact_mode FROM spaces WHERE id = ?", [.text(selectedSpace.description)]) {
                s throws(CoreError) in (s.double(0), s.bool(1), hides)
            }.first
        }
        guard let stored, SidebarLayout.widthRange.contains(stored.width) else { return layout }
        layout.width = stored.width
        layout.isCompact = stored.compact
        layout.hidesKeptItems = stored.hides
        return layout
    }

    // MARK: Preference switches

    /// Each `PreferenceSwitch` that was set has a `meta` row under this prefix and its raw value, valued `1` or `0`.
    /// Like the sidebar glass it leaves the schema unchanged.
    static let preferenceSwitchPrefix = "switch."

    /// The switches set in the library. A row this build does not know, or with another value, is left as it is.
    static func loadPreferenceSwitches(_ db: Database) throws(CoreError) -> [PreferenceSwitch: Bool] {
        var switches: [PreferenceSwitch: Bool] = [:]
        for (key, value) in try metaRows(prefix: preferenceSwitchPrefix, in: db) {
            guard let name = PreferenceSwitch(rawValue: String(key.dropFirst(preferenceSwitchPrefix.count))),
                  value == "1" || value == "0" else { continue }
            switches[name] = value == "1"
        }
        return switches
    }

    static func writePreferenceSwitch(_ name: PreferenceSwitch, on: Bool, in db: Database) throws(CoreError) {
        try setMeta(preferenceSwitchPrefix + name.rawValue, to: on ? "1" : "0", in: db)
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

    /// Forgets the sites `profile` last visited at or after `start`, or all of them when `start` is nil; earlier ones
    /// stay.
    static func deleteSiteVisits(of profile: ProfileID, since start: Date?, in db: Database) throws(CoreError) {
        guard let start else {
            try deleteSiteVisits(of: profile, in: db)
            return
        }
        try db.run("DELETE FROM site_visits WHERE profile_id = ? AND last_visit >= ?",
                   [.text(profile.description), .double(start.timeIntervalSinceReferenceDate)])
    }

    /// Forgets `profile`'s History from `start` on, or all of it when `start` is nil; other profiles keep theirs.
    static func deleteHistoryVisits(of profile: ProfileID, since start: Date?, in db: Database) throws(CoreError) {
        guard let start else {
            try db.run("DELETE FROM history_visits WHERE profile_id = ?", [.text(profile.description)])
            return
        }
        try db.run("DELETE FROM history_visits WHERE profile_id = ? AND visited_at >= ?",
                   [.text(profile.description), .double(start.timeIntervalSinceReferenceDate)])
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

    /// `meta` rows holding when a profile last cleared its site suggestions, keyed `site_suggestions_cleared:<profile id>`
    /// and valued in seconds since the reference date. Pages visited before it are not suggested (`OftenPages.start`).
    static let siteSuggestionsClearedPrefix = "site_suggestions_cleared:"

    static func siteSuggestionsClearedKey(_ profile: ProfileID) -> String { siteSuggestionsClearedPrefix + profile.description }

    static func writeSiteSuggestionsCleared(_ date: Date, of profile: ProfileID, in db: Database) throws(CoreError) {
        try setMeta(siteSuggestionsClearedKey(profile), to: String(date.timeIntervalSinceReferenceDate), in: db)
    }

    static func deleteSiteSuggestionsCleared(of profile: ProfileID, in db: Database) throws(CoreError) {
        try deleteMeta(siteSuggestionsClearedKey(profile), in: db)
    }

    /// The profile's pages visited at least `OftenPages.minimumVisits` times since `OftenPages.start`, each with the
    /// title of its latest visit, before `OftenPages.suggested` leaves out what is never suggested. Runs on the
    /// `history_visits_by_time` index.
    static func oftenPages(_ db: Database, in profile: ProfileID, now: Date) throws(CoreError) -> [OftenPage] {
        let cleared = try metaValue(siteSuggestionsClearedKey(profile), in: db).flatMap(TimeInterval.init)
            .map(Date.init(timeIntervalSinceReferenceDate:))
        let start = OftenPages.start(now: now, clearedAt: cleared)
        // SQLite gives a bare column beside MAX() the value of the row holding the maximum: the latest visit's title.
        let rows = try db.query("""
            SELECT url, title, COUNT(*), MAX(visited_at) FROM history_visits
            WHERE profile_id = ? AND visited_at >= ? GROUP BY url HAVING COUNT(*) >= ?
            """, [.text(profile.description), .double(start.timeIntervalSinceReferenceDate),
                  .int(Int64(OftenPages.minimumVisits))]) { s throws(CoreError) in (s.text(0), s.text(1), s.int(2), s.double(3)) }
        return rows.compactMap { address, title, count, time in
            URL(string: address).map {
                OftenPage(url: $0, title: title, visitCount: count, lastVisit: Date(timeIntervalSinceReferenceDate: time))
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

    /// The `meta` rows that named each space hiding its kept items before schema 7, valued `1`. Its step reads the
    /// selected space's and removes them all.
    static let keptCollapsedPrefix = "kept_collapsed:"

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
        try metaRows(prefix: splitViewPrefix, in: db).compactMap { key, value in
            guard let uuid = UUID(uuidString: String(key.dropFirst(splitViewPrefix.count))), splitViewKey(SpaceID(uuid)) == key,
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
        guard let rows = try? metaRows(prefix: splitViewPrefix, in: db), let parsed = try? splitViewRows(db) else { return }
        let loaded = Set(parsed.filter { state.splitViews[$0.space] == $0.split }.map(\.key))
        let ignored = rows.filter { key, value in
            guard let uuid = UUID(uuidString: String(key.dropFirst(splitViewPrefix.count))), splitViewKey(SpaceID(uuid)) == key,
                  splitViewForms.contains(where: value.hasPrefix) else { return false }
            return !loaded.contains(key)
        }.map(\.key)
        guard !ignored.isEmpty else { return }
        try? transaction(db) { () throws(CoreError) in
            for key in ignored { try deleteMeta(key, in: db) }
        }
    }

    // MARK: One-space folders

    /// `meta` rows naming the one space a top-level kept folder shows in, keyed `folder_space:<folder id>` with the
    /// space's id as the value. Like split views they leave the schema unchanged, so earlier builds of the same schema
    /// still open the file: they ignore the rows and show the folders in every space.
    static let folderSpacePrefix = "folder_space:"

    static func folderSpaceKey(_ folder: NodeID) -> String { folderSpacePrefix + folder.description }

    /// Every folder space row whose key and value are in the form this build writes, without checking it against the
    /// library.
    static func folderSpaceRows(_ db: Database) throws(CoreError) -> [(key: String, folder: NodeID, space: SpaceID)] {
        try metaRows(prefix: folderSpacePrefix, in: db).compactMap { key, value in
            guard let folder = UUID(uuidString: String(key.dropFirst(folderSpacePrefix.count))), folderSpaceKey(NodeID(folder)) == key,
                  let space = UUID(uuidString: value) else { return nil }
            return (key, NodeID(folder), SpaceID(space))
        }
    }

    /// The selections the file names that `load` cleared, by space.
    static func clearedSelections(_ db: Database, state: BrowserState) throws(CoreError) -> [SpaceID: NodeID] {
        guard !state.folderSpaces.isEmpty else { return [:] }
        let saved = try db.query("SELECT id, selected_node_id FROM spaces WHERE selected_node_id IS NOT NULL") { s throws(CoreError) in
            (SpaceID(try uuid(s.text(0))), NodeID(try uuid(s.text(1))))
        }
        return Dictionary(uniqueKeysWithValues: saved.filter { state.spaces[$0.0]?.selectedNodeID == nil })
    }

    /// Removes the folder space rows that `load` ignored because an earlier build deleted or moved the folder or its
    /// space, so they cannot count again later. A row in any other form, such as a later build's, is left as it is.
    /// Run it as `removeIgnoredSplitViews`: only on a library that loaded cleanly.
    static func removeIgnoredFolderSpaces(_ db: Database, keeping state: BrowserState) {
        guard let rows = try? folderSpaceRows(db) else { return }
        let ignored = rows.filter { state.folderSpaces[$0.folder] != $0.space }.map(\.key)
        guard !ignored.isEmpty else { return }
        try? transaction(db) { () throws(CoreError) in
            for key in ignored { try deleteMeta(key, in: db) }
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
