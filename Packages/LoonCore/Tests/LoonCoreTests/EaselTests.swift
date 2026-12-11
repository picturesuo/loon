// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// Easels, from the approved sidebar plan's piece 8: New Easel adds an Easel row under kept items, holding
/// notes, pictures and tab snapshots you can arrange; its pictures are files removed with the easel or profile.
@MainActor
@Suite struct EaselTests {
    let dir: TempDirectory
    let clock = TestClock()
    let store: LoonStore

    init() throws {
        dir = try TempDirectory()
        let clock = clock
        store = try LoonStore(url: dir.database, clock: { clock.now })
    }

    func reopened() throws -> BrowserState {
        let expected = store.state
        store.close()
        let fresh = try LoonStore(url: dir.database)
        defer { fresh.close() }
        #expect(fresh.state == expected)
        return fresh.state
    }

    @discardableResult
    func easel(in container: Container? = nil, parent: NodeID? = nil) throws -> NodeID {
        let id = NodeID()
        try store.perform(.createEasel(id: id, at: Location(container ?? .kept(store.space), parent: parent)))
        return id
    }

    func frame(_ x: Double, _ y: Double, _ w: Double = 200, _ h: Double = 120) -> EaselFrame {
        EaselFrame(x: x, y: y, width: w, height: h)
    }

    @Test func anEaselLivesOnlyInAKeptTree() throws {
        let folder = try store.folder("Trips")
        let top = try easel()
        let inside = try easel(parent: folder)
        #expect(store.state.nodes[top]?.kind == .easel)
        #expect(store.state.nodes[top]?.title == "Easel")
        #expect(store.state.nodes[inside]?.parentID == folder)

        expectError(.invalidLocation("temporary tabs are tabs only")) { () throws(CoreError) in
            try store.perform(.createEasel(at: Location(.temporary(store.space))))
        }
        expectError(.invalidLocation("favorites hold tabs and apps only")) { () throws(CoreError) in
            try store.perform(.move([top], to: Location(.favorites(store.profile))))
        }
        expectError(.invalidLocation("temporary tabs are tabs only")) { () throws(CoreError) in
            try store.perform(.move([top], to: Location(.temporary(store.space))))
        }
        let tab = try store.openTab("page")
        expectError(.invalidOperation("an easel can’t be in a split view")) { () throws(CoreError) in
            try store.perform(.setSplitView(store.space, SplitView(leading: tab, trailing: top)))
        }
        expectError(.invalidOperation("only tabs and apps can be closed")) { () throws(CoreError) in
            try store.perform(.closeTab(top))
        }

        // Selecting it makes it the space's remembered item; a custom name replaces "Easel".
        try store.perform([.activate(top), .setCustomTitle(top, "Packing")])
        #expect(store.state.selectedSpace.selectedNodeID == top)
        #expect(store.state.nodes[top]?.displayTitle == "Packing")
        _ = try reopened()
    }

    @Test func itemsAreAddedArrangedAndKeptAcrossReopening() throws {
        let board = try easel()
        let note = EaselItemID(), picture = EaselItemID(), snap = EaselItemID()
        try store.perform([
            .addEaselItem(id: note, easel: board, content: .note(text: "Trip ideas"), frame: frame(30, 70)),
            .addEaselItem(id: picture, easel: board, content: .picture, frame: frame(260, 40, 320, 240)),
            .addEaselItem(id: snap, easel: board,
                          content: .snapshot(url: URL(string: "https://ann:secret@example.test/hotel?room=2")!, title: "Hotel"),
                          frame: frame(120, 300, 400, 260)),
        ])
        #expect(store.state.items(onEasel: board).map(\.id) == [note, picture, snap], "each new item goes on top")
        #expect(store.state.easelItems[snap]?.sourceURL?.absoluteString == "https://example.test/hotel?room=2")
        #expect(store.state.easelItems[snap]?.text == "Hotel")
        #expect(store.state.easelItems[note]?.fileName == nil)
        #expect(store.state.easelItems[picture]?.fileName == "\(picture.rawValue.uuidString).png")

        try store.perform([
            .setEaselItemFrame(note, frame(500, 410, 260, 180)),
            .setEaselNoteText(note, "Trip ideas: compare these two hotels"),
            .raiseEaselItem(picture),
        ])
        #expect(store.state.items(onEasel: board).map(\.id) == [note, snap, picture])
        #expect(store.state.easelItems[note]?.frame == frame(500, 410, 260, 180))

        // An item can't be made smaller than it can be grabbed, or pushed past the canvas's top left.
        expectError(.invalidSettings("easel item frame out of range")) { () throws(CoreError) in
            try store.perform(.setEaselItemFrame(note, frame(0, 0, 20, 120)))
        }
        expectError(.invalidSettings("easel item frame out of range")) { () throws(CoreError) in
            try store.perform(.setEaselItemFrame(note, frame(-5, 0)))
        }
        #expect(EaselFrame(x: -5, y: 10, width: 20, height: .nan).clamped == EaselFrame(x: 0, y: 10, width: 48, height: 48))
        expectError(.invalidOperation("only notes have text to edit")) { () throws(CoreError) in
            try store.perform(.setEaselNoteText(picture, "words"))
        }

        let reloaded = try reopened()
        #expect(reloaded.easelItems[note]?.text == "Trip ideas: compare these two hotels")
        #expect(reloaded.items(onEasel: board).map(\.id) == [note, snap, picture])
        #expect(try RawDatabase(dir.database).scalar("SELECT count(*) FROM easel_items WHERE easel_id = '\(board)'") == 3)
    }

    @Test func removingItemsAndEaselsNamesTheirFiles() throws {
        let board = try easel()
        let other = try easel()
        let note = EaselItemID(), picture = EaselItemID(), kept = EaselItemID()
        try store.perform([
            .addEaselItem(id: note, easel: board, content: .note(text: ""), frame: frame(0, 0)),
            .addEaselItem(id: picture, easel: board, content: .picture, frame: frame(10, 10)),
            .addEaselItem(id: kept, easel: other, content: .picture, frame: frame(10, 10)),
        ])
        let profile = store.profile

        let removed = try store.perform(.removeEaselItems([note, picture]))
        #expect(removed.removedEaselFiles == [EaselFiles(profileID: profile, easelID: board, itemID: picture)],
                "a note has no file")
        #expect(store.state.items(onEasel: board).isEmpty)

        // An easel is kept work: deleting it asks first, then names its whole folder.
        expectError(.wouldDiscardKeptItems(DiscardSummary(keptTabs: 0, webApps: 0, folders: 0, easels: 1))) { () throws(CoreError) in
            try store.perform(.deleteNode(other))
        }
        let deleted = try store.perform(.deleteNode(other, discardKeptItems: true))
        #expect(deleted.removedEaselFiles == [EaselFiles(profileID: profile, easelID: other)])
        #expect(deleted.closedTabs.isEmpty)
        #expect(store.state.easelItems[kept] == nil)
        #expect(try RawDatabase(dir.database).scalar("SELECT count(*) FROM easel_items") == 0)

        // A space or a profile that holds an easel asks first too, and names it when it goes.
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: profile, name: "Second"))
        let inSecond = try easel(in: .kept(second))
        expectError(.wouldDiscardKeptItems(DiscardSummary(keptTabs: 0, webApps: 0, folders: 0, easels: 1))) { () throws(CoreError) in
            try store.perform(.deleteSpace(second))
        }
        #expect(try store.perform(.deleteSpace(second, discardKeptItems: true)).removedEaselFiles
                == [EaselFiles(profileID: profile, easelID: inSecond)])

        try store.perform(.createProfile(name: "Spare"))
        let byProfile = try store.perform(.deleteProfile(profile, discardKeptItems: true))
        #expect(byProfile.removedEaselFiles == [EaselFiles(profileID: profile, easelID: board)])
        #expect(byProfile.deletedProfiles == [profile])
        _ = try reopened()
    }

    @Test func anEaselMovesBetweenSpacesButNotProfiles() throws {
        let board = try easel()
        let item = EaselItemID()
        try store.perform(.addEaselItem(id: item, easel: board, content: .note(text: "keep"), frame: frame(5, 5)))
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Second"))
        try store.perform(.move([board], to: Location(.kept(second))))
        #expect(store.state.nodes[board]?.container == .kept(second))
        #expect(store.state.easelItems[item]?.easelID == board)

        let work = ProfileID(), workSpace = SpaceID()
        try store.perform(.createProfile(id: work, name: "Work", firstSpaceID: workSpace))
        let folder = try store.folder("Holder", in: .kept(second))
        try store.perform(.move([board], to: Location(.kept(second), parent: folder)))
        for moving in [board, folder] {
            expectError(.invalidOperation("an easel can’t move to another profile")) { () throws(CoreError) in
                try store.perform(.move([moving], to: Location(.kept(workSpace)), crossProfile: .confirmed))
            }
        }
        _ = try reopened()
    }

    /// Replaces the store's file with `state` written as the build before easels wrote it: schema 1 only.
    func writeFirstSchemaLibrary(_ state: BrowserState, then damage: String? = nil) throws {
        store.close()
        try FileManager.default.removeItem(at: dir.database)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dir.database.path + suffix) }
        let db = try Database(path: dir.database.path, busyTimeoutMilliseconds: 100)
        try Persistence.migrate(db, migrations: [Schema.migrations[0]])
        try Persistence.transaction(db) { () throws(CoreError) in
            try Persistence.write(from: nil, to: state, in: db, schema: StoredSchema(reading: db))
            try db.execute("DELETE FROM profiles WHERE id NOT IN (\(state.profiles.keys.map { "'\($0)'" }.joined(separator: ",")))")
            try db.execute("DELETE FROM spaces WHERE id NOT IN (\(state.spaces.keys.map { "'\($0)'" }.joined(separator: ",")))")
            if let damage { try db.execute(damage) }
        }
        db.close()
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 1)
    }

    @Test func aDamagedLibraryFromTheFirstSchemaIsRefusedAndLeftAtThatSchema() throws {
        // The core rules: a library whose rows break the model is refused without changing its contents. Its
        // upgrade to the easel schema must not commit before that refusal.
        let missing = SpaceID()
        try writeFirstSchemaLibrary(.initial(), then: "UPDATE meta SET value = '\(missing)' WHERE key = 'selected_space_id'")
        let before = try logicalDump(dir.database)
        expectError(.invalidState("selected space \(missing) missing")) { () throws(CoreError) in
            try LoonStore(url: dir.database)
        }
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 1)
        #expect(try logicalDump(dir.database) == before)
    }

    @Test func aLibraryFromTheFirstSchemaOpensWithEveryRowAndTakesEasels() throws {
        // A library as the build before easels wrote it: schema 1 only, holding folders, tabs, an archive entry,
        // a split view row and Tinted Glass chosen with a space at 0.12, a strength the open retires only from a
        // library saved before the setting.
        var earlier = BrowserState.initial()
        let space = earlier.selectedSpaceID
        let folder = NodeID(), kept = NodeID(), loose = NodeID(), other = NodeID()
        (earlier, _) = try earlier.applying([
            .createFolder(id: folder, title: "Reading", at: Location(.kept(space))),
            .openTab(id: kept, url: page("article"), title: "Article", at: Location(.kept(space), parent: folder)),
            .openTab(id: loose, url: page("news"), title: "News", at: Location(.temporary(space))),
            .openTab(id: other, url: page("chat"), title: "Chat", at: Location(.temporary(space))),
            .setSplitView(space, SplitView(leading: loose, trailing: other)),
            .openTab(url: page("gone"), title: "Gone", at: Location(.temporary(space))),
            .updateSpaceSettings(space, SpaceSettings(tint: RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0.12))),
        ], now: clock.now)
        let gone = earlier.children(of: .temporary(space)).first { $0.title == "Gone" }!.id
        (earlier, _) = try earlier.applying([.closeTab(gone)], now: clock.now)
        try writeFirstSchemaLibrary(earlier, then: "INSERT OR REPLACE INTO meta (key, value) VALUES ('sidebar_glass', 'tinted')")

        let upgraded = try LoonStore(url: dir.database)
        #expect(upgraded.state == earlier)
        #expect(upgraded.sidebarGlass == .tinted)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)
        let board = NodeID()
        try upgraded.perform(.createEasel(id: board, at: Location(.kept(space), parent: folder)))
        try upgraded.perform(.addEaselItem(easel: board, content: .note(text: "new"), frame: frame(0, 0)))
        let after = upgraded.state
        upgraded.close()

        // The build before easels refuses the upgraded file as from a newer Loon, and leaves it as it is.
        let before = try logicalDump(dir.database)
        expectError(.schemaTooNew(found: currentSchemaVersion, supported: 1)) { () throws(CoreError) in
            try LoonStore(url: dir.database, clock: Date.init, migrations: [Schema.migrations[0]], busyTimeoutMilliseconds: 100)
        }
        #expect(try logicalDump(dir.database) == before)
        let again = try LoonStore(url: dir.database)
        #expect(again.state == after)
        again.close()
    }
}
