// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import SQLite3
import Testing
@testable import LoonCore

/// Pinned tabs and folders are the same in every space of a profile (asked for as "folders should go across spaces" and
/// "every space shows the same ones"). A library from before that, where each space had its own, is brought up to date
/// when it opens: the approved plan joins the lists in the order of the space buttons and loses no pin.
@MainActor
@Suite struct SharedKeptTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// One kept row as schema 6 stored it, in a space.
    struct Pin {
        var id = NodeID()
        var kind = NodeKind.tab
        var title: String
        var name: String?
        /// The page's path; nil for a folder.
        var path: String?
        var parent: NodeID?
        var isExpanded = false
    }

    func tab(_ path: String, name: String? = nil, in parent: NodeID? = nil) -> Pin {
        Pin(title: path, name: name, path: path, parent: parent)
    }

    func folder(_ title: String, open: Bool = false, in parent: NodeID? = nil) -> Pin {
        Pin(kind: .folder, title: title, parent: parent, isExpanded: open)
    }

    /// The library before the update: a Personal profile with the spaces Home, Research and Empty in that order, and a
    /// Work profile with one space.
    struct Old {
        let personal: ProfileID, work: ProfileID
        let home: SpaceID, research: SpaceID, empty: SpaceID, office: SpaceID
        /// A page open below the line in Research.
        let open: NodeID
    }

    /// Writes a schema 6 library holding `pins`, by the space's name. Schema 7 changed no table, so today's library
    /// with its kept rows naming spaces, at version 6, is that file.
    func writeOldLibrary(_ pins: [String: [Pin]], then change: (RawDatabase, Old) -> Void = { _, _ in }) throws -> Old {
        let store = try LoonStore(url: dir.database)
        let work = ProfileID(), research = SpaceID(), empty = SpaceID(), office = SpaceID()
        try store.perform([.createSpace(id: research, profileID: store.profile, name: "Research"),
                           .createSpace(id: empty, profileID: store.profile, name: "Empty"),
                           .createProfile(id: work, name: "Work", firstSpaceID: office)])
        let old = Old(personal: store.profile, work: work, home: store.space, research: research, empty: empty, office: office,
                      open: try store.openTab("open", in: .temporary(research)))
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute(RawDatabase.keptPerSpace) == SQLITE_OK)
        func text(_ value: String?) -> String { value.map { "'\($0)'" } ?? "NULL" }
        for (name, space) in ["Home": old.home, "Research": old.research, "Empty": old.empty, "Office": old.office] {
            var counts: [NodeID?: Int] = [:]
            for pin in pins[name] ?? [] {
                let url = pin.path.map { page($0).absoluteString }
                #expect(raw.execute("""
                    INSERT INTO nodes (id, kind, section, owner_id, parent_id, position, title, custom_title, url, home_url,
                                       is_expanded, display_mode, created_at, last_active_at)
                    VALUES ('\(pin.id)', '\(pin.kind.rawValue)', 'kept', '\(space)', \(text(pin.parent?.description)),
                            \(counts[pin.parent, default: 0]), '\(pin.title)', \(text(pin.name)), \(text(url)), \(text(url)),
                            \(pin.isExpanded ? 1 : 0), \(pin.kind == .webApp ? "'tab'" : "NULL"), 0, 0)
                    """) == SQLITE_OK)
                counts[pin.parent, default: 0] += 1
            }
        }
        change(raw, old)
        #expect(raw.execute("PRAGMA user_version = 6") == SQLITE_OK)
        return old
    }

    /// A list's rows, depth first, as `depth title`; a folder ends in `/`, or `/+` when open.
    func outline(_ state: BrowserState, _ profile: ProfileID, parent: NodeID? = nil, depth: Int = 0) -> [String] {
        state.children(of: .kept(profile), parent: parent).flatMap { node -> [String] in
            let mark = node.kind == .folder ? (node.isExpanded ? "/+" : "/") : ""
            return ["\(depth) \(node.displayTitle)\(mark)"] + outline(state, profile, parent: node.id, depth: depth + 1)
        }
    }

    // MARK: The update

    @Test func everySpacesPinsBecomeOneListInTheOrderOfTheSpaceButtons() throws {
        let chats = folder("Coffee chats"), sameChats = folder("Coffee chats", open: true), officeChats = folder("Coffee chats")
        let ana = tab("ana", in: chats.id), anaAgain = tab("ana", in: sameChats.id), ben = tab("ben", in: sameChats.id)
        let mail = tab("mail"), namedMail = tab("mail", name: "Inbox")
        let twice = [tab("notes"), tab("notes")]
        let officeAna = tab("ana", in: officeChats.id)
        let old = try writeOldLibrary(["Home": [chats, ana, mail], "Research": [sameChats, anaAgain, ben, namedMail] + twice,
                                       "Office": [officeChats, officeAna]])
        let before = try logicalDump(dir.database)

        let store = try LoonStore(url: dir.database)
        #expect(outline(store.state, old.personal) ==
                ["0 Coffee chats/+", "1 ana", "1 ben", "0 Inbox", "0 notes", "0 notes"],
                "same-name folders join; a pin in two spaces is one, with the name it was given; two in one space stay two")
        #expect(outline(store.state, old.work) == ["0 Coffee chats/", "1 ana"], "another profile's pins are its own")
        #expect(store.state.nodes[ana.id]?.parentID == chats.id && store.state.nodes[ben.id]?.parentID == chats.id)
        #expect(Set(store.state.archive.keys) == [anaAgain.id, namedMail.id], "the second of a pair is in Archived tabs")
        #expect(store.state.archive[namedMail.id]?.url == page("mail") && store.state.archive[namedMail.id]?.title == "Inbox")
        #expect(store.state.archive[anaAgain.id]?.spaceID == old.research)
        store.close()

        let after = try logicalDump(dir.database)
        try LoonStore(url: dir.database).close()
        #expect(try logicalDump(dir.database) == after, "opening it again joins nothing more")

        // Going back is opening the copy made first, which is the library as it was.
        let backups = dir.url.appendingPathComponent("Backups")
        let copies = try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix("loon-v6-") }
        #expect(copies.count == 1)
        #expect(try logicalDump(backups.appendingPathComponent(try #require(copies.first))) == before)
    }

    /// The library error window offers a copy from before the update only once its lists join in a duplicate.
    @Test func aFormat6CopyIsTestedAndPutBackThroughTheJoin() throws {
        let old = try writeOldLibrary(["Home": [tab("mail")], "Research": [tab("mail"), tab("news")]])
        let file = dir.url.appendingPathComponent("Backups/loon-v6-20261201T000000Z.sqlite")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(try RawDatabase(dir.database).execute("PRAGMA journal_mode = DELETE") == SQLITE_OK)
        try FileManager.default.moveItem(at: dir.database, to: file)
        let bytes = try Data(contentsOf: file)
        let copy = try #require(LibraryBackup.copies(of: dir.database).first)
        #expect(try LibraryBackup.test(copy) == LibraryBackup.Contents(spaces: 4, tabs: 3))
        #expect(try Data(contentsOf: file) == bytes)
        try LibraryBackup.putBack(copy, to: dir.database, settingAsideAs: .damaged, on: Date())
        let store = try LoonStore(url: dir.database)
        #expect(outline(store.state, old.personal) == ["0 mail", "0 news"])
        store.close()
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == currentSchemaVersion)
    }

    @Test func pinsThatOnlyLookAlikeAllStay() throws {
        let reading = folder("Reading")
        let app = Pin(kind: .webApp, title: "board", path: "board"), sameApp = Pin(kind: .webApp, title: "board", path: "board")
        let old = try writeOldLibrary([
            "Home": [tab("mail", name: "Work mail"), tab("news"), app],
            "Research": [tab("mail", name: "Home mail"), reading, tab("news", in: reading.id), sameApp],
        ])
        let store = try LoonStore(url: dir.database)
        #expect(outline(store.state, old.personal) ==
                ["0 Work mail", "0 news", "0 board", "0 Home mail", "0 Reading/", "1 news", "0 board"],
                "two chosen names, another folder and web apps each keep both")
        #expect(store.state.archive.isEmpty)
        store.close()
    }

    @Test func aSelectionOrSplitOfARepeatShowsTheTabThatStays() throws {
        let mail = tab("mail"), again = tab("mail"), news = tab("news"), homeNews = tab("news")
        let old = try writeOldLibrary(["Home": [mail, homeNews], "Research": [again, news]]) { raw, old in
            #expect(raw.execute("""
                UPDATE spaces SET selected_node_id = '\(again.id)' WHERE id = '\(old.research)';
                """) == SQLITE_OK)
        }
        let store = try LoonStore(url: dir.database)
        #expect(store.state.spaces[old.research]?.selectedNodeID == mail.id)
        store.close()

        var state = store.state
        var lists: [SpaceID: [Node]] = [:]
        for (space, pins) in [(old.home, [mail]), (old.research, [again, news])] {
            lists[space] = pins.enumerated().map { index, pin in
                Node(id: pin.id, kind: .tab, container: .kept(old.personal), position: index, title: pin.title,
                     url: page(pin.path!), homeURL: page(pin.path!), createdAt: .distantPast, lastActiveAt: .distantPast)
            }
        }
        state = BrowserState(profiles: state.profiles, spaces: state.spaces, nodes: [old.open: state.nodes[old.open]!], archive: [:],
                             selectedSpaceID: old.home)
        for id in state.spaces.keys { state.spaces[id]!.selectedNodeID = nil }
        state.splitViews = [old.research: SplitView(members: [again.id, news.id, old.open])]
        try state.joinKeptLists(lists, now: .distantPast)
        #expect(state.splitViews[old.research]?.members == [mail.id, news.id, old.open], "the pane shows the tab that stays")
        try state.validate()
    }

    @Test func aSplitThatWouldShowOneTabTwiceLosesTheSecondPane() {
        let mail = NodeID(), again = NodeID(), news = NodeID(), profile = ProfileID()
        func node(_ id: NodeID, _ path: String, at position: Int) -> Node {
            Node(id: id, kind: .tab, container: .kept(profile), position: position, title: path, url: page(path), homeURL: page(path),
                 createdAt: .distantPast, lastActiveAt: .distantPast)
        }
        var join = KeptJoin()
        join.add([node(mail, "mail", at: 0)])
        join.add([node(again, "mail", at: 0), node(news, "news", at: 1)])
        #expect(join.repointed(SplitView(members: [mail, news, again]))?.members == [mail, news])
        #expect(join.repointed(SplitView(leading: mail, trailing: again)) == nil, "one page left is no split")
    }

    @Test func theSidebarKeepsTheLayoutOfTheSpaceOnScreen() throws {
        _ = try writeOldLibrary(["Home": [tab("mail")]]) { raw, old in
            #expect(raw.execute("""
                UPDATE spaces SET sidebar_width = 400, compact_mode = 0 WHERE id = '\(old.home)';
                UPDATE spaces SET sidebar_width = 222.5, compact_mode = 1 WHERE id = '\(old.research)';
                INSERT INTO meta (key, value) VALUES ('kept_collapsed:\(old.research)', '1');
                UPDATE meta SET value = '\(old.research)' WHERE key = 'selected_space_id';
                """) == SQLITE_OK)
        }
        let layout = SidebarLayout(width: 222.5, isCompact: true, hidesKeptItems: true)
        for _ in 0..<2 {
            let store = try LoonStore(url: dir.database)
            #expect(store.state.sidebar == layout, "read from the space, then as saved")
            store.close()
        }
    }

    /// A library on a locked disk cannot be updated: it shows the joined list and its file stays as it was.
    @Test func aLibraryThatCannotBeWrittenShowsTheJoinedListAndIsLeftAsItWas() throws {
        let old = try writeOldLibrary(["Home": [tab("mail")], "Research": [tab("mail"), tab("news")]])
        let before = try logicalDump(dir.database)
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        let store = try LoonStore(url: dir.database)
        #expect(outline(store.state, old.personal) == ["0 mail", "0 news"])
        #expect(throws: CoreError.self) { try store.perform(.renameSpace(old.home, name: "Changed")) }
        store.close()
        setPermissions(0o644)
        #expect(try logicalDump(dir.database) == before)
        #expect(try RawDatabase(dir.database).scalar("PRAGMA user_version") == 6)
    }

    /// A locked folder takes no copy, so the library is not updated though its own file takes writes. The approved plan
    /// shows its joined list and leaves the file as it was, split and all, until the folder can be written.
    @Test func aLibraryInALockedFolderShowsTheJoinedListAndTakesNoChange() throws {
        let mail = tab("mail"), again = tab("mail"), news = tab("news")
        let old = try writeOldLibrary(["Home": [mail], "Research": [again, news]]) { raw, old in
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('split_view:\(old.research)', 'v1 \(again.id) \(news.id) 0.5')")
                    == SQLITE_OK)
        }
        let before = try logicalDump(dir.database)
        try #require(["-wal", "-shm"].allSatisfy { FileManager.default.fileExists(atPath: dir.database.path + $0) },
                     "the library's WAL files are there, so its file takes writes in a locked folder")
        func setPermissions(_ mode: Int) {
            try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.url.path)
        }
        setPermissions(0o555)
        defer { setPermissions(0o755) }

        let store = try LoonStore(url: dir.database)
        #expect(outline(store.state, old.personal) == ["0 mail", "0 news"])
        #expect(store.state.splitViews[old.research]?.members == [mail.id, news.id])
        #expect(throws: CoreError.libraryNotUpgraded) { try store.perform(.renameSpace(old.home, name: "Changed")) }
        store.close()
        #expect(try logicalDump(dir.database) == before)

        setPermissions(0o755)
        let updated = try LoonStore(url: dir.database)
        #expect(outline(updated.state, old.personal) == ["0 mail", "0 news"])
        #expect(updated.state.splitViews[old.research]?.members == [mail.id, news.id])
        try updated.perform(.renameSpace(old.home, name: "Changed"))
        updated.close()
    }

    /// The rule the update must never break, over made-up lists: every pinned page is still pinned in its profile, every
    /// tab is in the list or in Archived tabs, once, and only a repeat is archived.
    @Test("No pin is lost or doubled", arguments: UInt64(1)...300)
    func noPinIsLost(seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        var state = BrowserState.initial()
        let profile = state.selectedProfile.id
        for i in 1...3 { (state, _) = try state.applying([.createSpace(profileID: profile, name: "Space \(i)")], now: .distantPast) }
        var lists: [SpaceID: [Node]] = [:]
        for space in state.spaces(in: profile) {
            var nodes: [Node] = [], counts: [NodeID?: Int] = [:], folders: [NodeID?] = [nil]
            for _ in 0..<Int.random(in: 0...12, using: &random) {
                let parent = folders.randomElement(using: &random)!
                let isFolder = Int.random(in: 0..<3, using: &random) == 0
                let word = ["a", "b", "c"].randomElement(using: &random)!
                let node = Node(id: NodeID(), kind: isFolder ? .folder : .tab, container: .kept(profile), parentID: parent,
                                position: counts[parent, default: 0], title: word,
                                customTitle: Int.random(in: 0..<4, using: &random) == 0 ? "Mine \(Int.random(in: 0..<2, using: &random))" : nil,
                                url: isFolder ? nil : page(word), homeURL: isFolder ? nil : page(word),
                                createdAt: .distantPast, lastActiveAt: .distantPast)
                counts[parent, default: 0] += 1
                nodes.append(node)
                if isFolder { folders.append(node.id) }
            }
            lists[space.id] = nodes
        }
        try state.joinKeptLists(lists, now: .distantPast)
        try state.validate()

        /// The folder names above a tab, so a page is looked for where it was pinned.
        func place(_ node: Node, in all: [NodeID: Node]) -> String {
            var path = "", parent = node.parentID
            while let id = parent, let folder = all[id] { path = "\(folder.displayTitle)/\(path)"; parent = folder.parentID }
            return "\(path)\(node.homeURL!.absoluteString)"
        }
        let earlier = lists.values.joined(), all = Dictionary(uniqueKeysWithValues: earlier.map { ($0.id, $0) })
        let tabsNow = state.nodes.values.filter { $0.kind == .tab }
        let placesNow = Set(tabsNow.map { place($0, in: state.nodes) })
        for node in earlier where node.kind == .tab {
            #expect((state.nodes[node.id] != nil) != (state.archive[node.id] != nil), "seed \(seed): \(node.title) is in one place")
            #expect(placesNow.contains(place(node, in: all)), "seed \(seed): \(node.title) is still pinned in its folder")
        }
        for (space, nodes) in lists {
            let most = Dictionary(grouping: nodes.filter { $0.kind == .tab }, by: { place($0, in: all) }).mapValues(\.count)
            for (path, count) in most {
                #expect(tabsNow.filter { place($0, in: state.nodes) == path }.count >= count, "seed \(seed): \(space) had \(count) of \(path)")
            }
        }
        for repeated in state.archive.values {
            #expect(all[repeated.id].map { $0.kind == .tab && $0.homeURL == repeated.url } == true, "seed \(seed)")
        }
    }
}
