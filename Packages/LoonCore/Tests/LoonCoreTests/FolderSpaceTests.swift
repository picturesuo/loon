// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import SQLite3
import Testing
@testable import LoonCore

/// A folder can be made to show only in one space: the request for folders specific to a space, on top of the kept
/// folders every space shares.
@MainActor
@Suite struct FolderSpaceTests {
    let dir: TempDirectory
    let store: LoonStore
    let home: SpaceID, trip = SpaceID(), office = SpaceID(), work = ProfileID()
    let recipes: NodeID, soup: NodeID, essays: NodeID

    init() throws {
        dir = try TempDirectory()
        store = try LoonStore(url: dir.database)
        home = store.space
        try store.perform([.createSpace(id: trip, profileID: store.profile, name: "Trip"),
                           .createProfile(id: work, name: "Work", firstSpaceID: office)])
        recipes = try store.folder("Recipes")
        soup = try store.openTab("soup", in: .kept(store.profile), parent: recipes)
        essays = try store.folder("Essays")
    }

    /// The titles of the nodes `space` shows, in a set order.
    func shown(_ space: SpaceID) -> [String] {
        let state = store.state
        return state.nodes.values.filter { state.isVisible($0, in: state.spaces[space]!) }.map(\.displayTitle).sorted()
    }

    func rows() throws -> [String] {
        try logicalDump(dir.database).split(separator: "\n").map(String.init).filter { $0.contains("folder_space:") }
    }

    @Test func aFolderAndWhatItHoldsShowOnlyInItsSpaceAndComeBackToTheirPlace() throws {
        let before = store.state, file = try logicalDump(dir.database)
        try store.perform(.setFolderSpace(recipes, trip))
        #expect(shown(home) == ["Essays"] && shown(trip) == ["Essays", "Recipes", "soup"])
        #expect(try rows() == ["INSERT INTO meta VALUES('folder_space:\(recipes)','\(trip)');"], "one row, and no other row is rewritten")
        #expect(store.state.nodes == before.nodes)
        try store.perform(.setFolderSpace(recipes, nil))
        #expect(store.state == before)
        #expect(try logicalDump(dir.database) == file)
        store.close()
    }

    @Test func onlyATopLevelKeptFolderAndASpaceOfItsProfileAreTaken() throws {
        let inside = try store.folder("Soups", parent: recipes)
        let before = store.state
        for command in [Command.setFolderSpace(soup, trip), .setFolderSpace(inside, trip), .setFolderSpace(recipes, office),
                        .setFolderSpace(recipes, SpaceID()), .setFolderSpace(NodeID(), trip)] {
            #expect(throws: CoreError.self) { try store.perform(command) }
        }
        #expect(store.state == before)
        store.close()
    }

    /// The approved plan: deleting the space, or putting the folder inside another folder, never hides or loses anything.
    @Test func whateverEndsTheChoiceShowsTheFolderAgain() throws {
        let all = ["Essays", "Recipes", "soup"]
        try store.perform(.setFolderSpace(recipes, trip))
        try store.perform(.move([recipes], to: Location(.kept(store.profile), parent: essays)))
        #expect(shown(home) == all && shown(trip) == all, "in a shared folder it shows where that one does")
        try store.perform(.move([recipes], to: Location(.kept(store.profile))))
        #expect(shown(home) == all, "and the ended choice does not come back")

        try store.perform([.setFolderSpace(recipes, trip), .deleteSpace(trip)])
        #expect(shown(home) == all)

        try store.perform(.setFolderSpace(recipes, home))
        try store.perform([.move([recipes], to: Location(.kept(work)), crossProfile: .confirmed), .setFolderSpace(recipes, office)])
        #expect(shown(office) == ["Recipes", "soup"] && store.state.folderSpaces == [recipes: office])
        try store.perform(.ungroupFolder(recipes))
        #expect(shown(office) == ["soup"] && store.state.folderSpaces.isEmpty)
        #expect(try rows().isEmpty)
        store.close()
    }

    @Test func aSharedItemPutInsideShowsOnlyThereAndTakenOutShowsEverywhere() throws {
        try store.perform([.setFolderSpace(recipes, trip), .move([essays], to: Location(.kept(store.profile), parent: recipes))])
        #expect(shown(home) == [] && shown(trip) == ["Essays", "Recipes", "soup"])
        try store.perform(.move([soup], to: Location(.kept(store.profile))))
        #expect(shown(home) == ["soup"])
        store.close()
    }

    @Test func otherSpacesLetGoOfItsPagesAndOpeningOneGoesToItsSpace() throws {
        let mail = try store.openTab("mail"), docs = try store.openTab("docs")
        try store.perform([.activate(soup), .setSplitView(home, SplitView(members: [soup, mail, docs]))])
        try store.perform(.setFolderSpace(recipes, trip))
        #expect(store.state.spaces[home]?.selectedNodeID == nil)
        #expect(store.state.splitViews[home]?.members == [mail, docs])
        #expect(store.state.selectedSpaceID == home)
        #expect(throws: CoreError.self) { try store.perform(.setSplitView(home, SplitView(leading: soup, trailing: mail))) }
        try store.perform(.activate(soup))
        #expect(store.state.selectedSpaceID == trip && store.state.spaces[trip]?.selectedNodeID == soup)
        try store.perform([.selectSpace(home), .unkeepTab(soup)])
        #expect(store.state.nodes[soup]?.container == .temporary(trip), "a tab no longer kept goes below the line where it showed")
        store.close()
    }

    /// A Loon without this choice ignores its row, so it can leave another space on a page in the folder. Loading that as
    /// it is would refuse the whole library.
    @Test func aLibraryAnOlderLoonEditedOpensWithEverythingKept() throws {
        let mail = try store.openTab("mail")
        try store.perform([.activate(mail), .setFolderSpace(recipes, trip)])
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("""
            UPDATE spaces SET selected_node_id = '\(soup)' WHERE id = '\(home)';
            INSERT INTO meta VALUES ('split_view:\(home)', 'v1 \(soup) \(mail) 0.5');
            """) == SQLITE_OK)
        let opened = try LoonStore(url: dir.database)
        #expect(opened.state.folderSpaces == [recipes: trip])
        #expect(opened.state.spaces[home]?.selectedNodeID == nil && opened.state.splitViews.isEmpty)
        #expect(Set(opened.state.nodes.keys) == [recipes, soup, essays, mail])

        // The cleared selection is saved with the next change: left in the file, it would name a page that is gone.
        try opened.perform(.deleteNode(soup, discardKeptItems: true))
        let expected = opened.state
        opened.close()
        let again = try LoonStore(url: dir.database)
        #expect(again.state == expected)
        again.close()
    }

    @Test func aRowTheLibraryNoLongerFitsIsRemovedAndOneInAnotherFormIsLeft() throws {
        try store.perform(.setFolderSpace(recipes, trip))
        store.close()
        let raw = try RawDatabase(dir.database), later = "v2 \(home) \(trip)"
        #expect(raw.execute("""
            UPDATE meta SET value = '\(office)' WHERE key = 'folder_space:\(recipes)';
            INSERT INTO meta VALUES ('folder_space:\(essays)', '\(later)');
            """) == SQLITE_OK)
        let opened = try LoonStore(url: dir.database)
        #expect(opened.state.folderSpaces.isEmpty)
        opened.close()
        #expect(try rows() == ["INSERT INTO meta VALUES('folder_space:\(essays)','\(later)');"])
    }

    /// A broken library is still refused, never repaired in silence.
    @Test func aSelectionBrokenInAnotherWayIsStillRefused() throws {
        try store.perform(.setFolderSpace(recipes, trip))
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("UPDATE spaces SET selected_node_id = '\(recipes)' WHERE id = '\(home)'") == SQLITE_OK)
        #expect(throws: CoreError.self) { try LoonStore(url: dir.database) }
    }
}

/// The four rules of the approved plan, over random libraries and commands from fixed seeds: a kept item always shows in
/// at least one space of its profile; choosing one space and then every space again gives back the same library; what is
/// written reads back the same; and a library an older Loon edited always opens and loses no kept item.
@MainActor
@Suite struct FolderSpaceRuleTests {
    /// Where the rule says `node` shows, read from its top-level folder's saved choice alone.
    private func spaces(showing node: Node, in state: BrowserState) -> Set<SpaceID> {
        if case .temporary(let space) = node.container { return [space] }
        var top = node
        while let parent = top.parentID { top = state.nodes[parent]! }
        let all = Set(state.spaces.values.filter { node.container == .kept($0.profileID) || node.container == .favorites($0.profileID) }.map(\.id))
        return state.folderSpaces[top.id].map { all.intersection([$0]) } ?? all
    }

    private func checkEverythingShows(_ state: BrowserState, after what: String) {
        for node in state.nodes.values {
            let expected = spaces(showing: node, in: state)
            if node.isKept { #expect(!expected.isEmpty, "kept \(node.kind) hidden everywhere after \(what)") }
            #expect(Set(state.spaces.values.filter { state.isVisible(node, in: $0) }.map(\.id)) == expected, "after \(what)")
        }
    }

    /// `state` without the pages of `folder` that spaces had chosen or in a split: hiding the folder lets go of them.
    private func lettingGo(of folder: NodeID, _ state: BrowserState) -> BrowserState {
        var state = state
        let pages = Set(state.subtree(of: folder).map(\.id))
        for space in state.spaces.values where space.selectedNodeID.map(pages.contains) == true { state.spaces[space.id]!.selectedNodeID = nil }
        state.splitViews = state.splitViews.filter { !$0.value.members.contains(where: pages.contains) }
        return state
    }

    private func command(in state: BrowserState, using rng: inout SeededGenerator) -> Command {
        let spaces = state.orderedProfiles.flatMap { state.spaces(in: $0.id) }
        let space = spaces.randomElement(using: &rng)!
        let nodes = state.nodes.values.sorted { $0.id.description < $1.id.description }
        switch Int.random(in: 0..<100, using: &rng) {
        case 0..<14:
            // Mostly a choice that is allowed, sometimes any node and any space.
            guard Int.random(in: 0..<6, using: &rng) > 0, let folder = nodes.filter({ folder in
                spaces.contains { state.folderSpaceProblem(folder.id, in: $0.id) == nil }
            }).randomElement(using: &rng) else { return .setFolderSpace(nodes.randomElement(using: &rng)?.id ?? NodeID(rng.uuid()), space.id) }
            let own = spaces.filter { folder.container == .kept($0.profileID) }.randomElement(using: &rng)!
            return .setFolderSpace(folder.id, Int.random(in: 0..<5, using: &rng) == 0 ? nil : own.id)
        case 14..<20:
            let pages = nodes.filter { $0.kind != .folder && state.isVisible($0, in: space) }.shuffled(using: &rng).prefix(2).map(\.id)
            return .setSplitView(space.id, pages.count == 2 ? SplitView(members: pages) : nil)
        default:
            return randomCommand(in: state, using: &rng)
        }
    }

    @Test(arguments: [21, 22, 23, 24] as [UInt64])
    func theRulesHoldAfterEveryCommand(seed: UInt64) throws {
        let dir = try TempDirectory(), clock = TestClock()
        var store = try LoonStore(url: dir.database, clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var chosen = 0, refused = 0, ended = 0, olderRuns = 0, olderLetGo = 0

        func reopen(_ what: String) throws {
            let expected = store.state
            store.close()
            store = try LoonStore(url: dir.database, clock: { clock.now })
            #expect(store.state == expected, "reload after \(what)")
        }

        for step in 0..<1200 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state, command = command(in: before, using: &rng)
            do {
                try store.perform(command)
                try store.state.validate()
                checkEverythingShows(store.state, after: "\(command)")
                if case let .setFolderSpace(folder, space?) = command, before.folderSpaces[folder] == nil {
                    chosen += 1
                    let (off, _) = try store.state.applying([.setFolderSpace(folder, nil)], now: clock.now)
                    #expect(off.nodes == before.nodes && off.folderSpaces == before.folderSpaces)
                    #expect(lettingGo(of: folder, off) == lettingGo(of: folder, before), "on in \(space), then off")
                } else if before.folderSpaces.contains(where: { store.state.folderSpaces[$0.key] == nil }) {
                    ended += 1
                }
            } catch {
                if case .setFolderSpace = command { refused += 1 }
                #expect(store.state == before, "refused \(command) changed state")
                if case .invalidState = error { Issue.record("invariant broken by \(command): \(error)") }
                if case .database = error { Issue.record("storage failed on \(command): \(error)") }
            }
            guard step % 40 == 39 else { continue }
            try reopen("step \(step)")

            // An older Loon: the same library with the choice's rows out of its sight.
            store.close()
            let raw = try RawDatabase(dir.database)
            #expect(raw.execute("UPDATE meta SET key = 'unseen_' || key WHERE key LIKE 'folder_space:%'") == SQLITE_OK)
            store = try LoonStore(url: dir.database, clock: { clock.now })
            #expect(store.state.folderSpaces.isEmpty)
            for _ in 0..<12 {
                let pages = store.state.nodes.values.filter { $0.kind != .folder && $0.parentID != nil }.sorted { $0.id.description < $1.id.description }
                let next: Command = Bool.random(using: &rng) ? pages.randomElement(using: &rng).map { .activate($0.id) } ?? .setHidesKeptItems(false)
                    : randomCommand(in: store.state, using: &rng)
                _ = try? store.perform(next)
            }
            let edited = store.state
            store.close()
            #expect(raw.execute("UPDATE meta SET key = substr(key, 8) WHERE key LIKE 'unseen_%'") == SQLITE_OK)
            store = try LoonStore(url: dir.database, clock: { clock.now })
            olderRuns += 1
            #expect(store.state.nodes == edited.nodes, "an older Loon's edit lost or changed an item, step \(step)")
            #expect(store.state.archive == edited.archive && store.state.profiles == edited.profiles)
            if store.state.spaces != edited.spaces { olderLetGo += 1 }
            checkEverythingShows(store.state, after: "an older Loon's edit, step \(step)")
            if Bool.random(using: &rng) { try reopen("an older Loon's edit, step \(step)") }
        }
        store.close()
        // The generator must reach what the rules are about.
        #expect(chosen > 15 && refused > 5 && ended > 10 && olderRuns == 30 && olderLetGo > 0,
                "chosen \(chosen), refused \(refused), ended \(ended), older runs \(olderRuns), let go \(olderLetGo)")
    }
}
