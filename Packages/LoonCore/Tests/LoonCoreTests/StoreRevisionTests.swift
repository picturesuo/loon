// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Observation
import os
import Testing
@testable import LoonCore

/// What the store says a commit changed, so the shell reads the library again only for a change that asks for it.
/// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: Loon
/// does each piece of work once and only when something changed.
@MainActor
@Suite struct StoreRevisionTests {
    /// An observed `state` compared the whole library, old against new, at every commit to decide whether to tell
    /// its observers. Nothing observes it, so a commit tells none.
    @Test func aCommitTellsNoObserverOfTheState() throws {
        let store = try LoonStore.inMemory()
        let told = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = store.state } onChange: { told.withLock { $0 += 1 } }
        try store.openTab("mail")
        #expect(told.withLock { $0 } == 0)
        store.close()
    }

    /// Choosing a tab, a page's new title, a name given to it and a wider sidebar leave every row where it was. A tab
    /// opened, moved, kept in a folder or closed, a folder shut, the kept items hidden and a split do not.
    @Test func theStructureRevisionMovesOnlyWithTheRows() throws {
        let store = try LoonStore.inMemory()
        let mail = try store.openTab("mail"), docs = try store.openTab("docs")
        let news = NodeID(), work = NodeID()
        try store.perform(.createFolder(id: work, title: "Work", at: Location(.kept(store.profile))))
        /// How far the command moved the structure revision and the state revision.
        func moved(by command: Command) throws -> [Int] {
            let before = [store.structureRevision, store.stateRevision]
            try store.perform(command)
            return [store.structureRevision - before[0], store.stateRevision - before[1]]
        }
        #expect(try moved(by: .activate(mail)) == [0, 1])
        #expect(try moved(by: .updatePage(docs, url: page("docs/plan"), title: "Plan")) == [0, 1])
        #expect(try moved(by: .setCustomTitle(docs, "Planning")) == [0, 1])
        #expect(try moved(by: .setSidebarWidth(300)) == [0, 1])

        #expect(try moved(by: .openTab(id: news, url: page("news"), title: "News", at: Location(.temporary(store.space)))) == [1, 1])
        #expect(try moved(by: .move([docs], to: Location(.temporary(store.space), index: 0))) == [1, 1])
        #expect(try moved(by: .setSplitView(store.space, SplitView(leading: docs, trailing: news))) == [1, 1])
        #expect(try moved(by: .keepTab(mail, at: Location(.kept(store.profile), parent: work))) == [1, 1])
        #expect(try moved(by: .setFolderExpanded(work, false)) == [1, 1])
        #expect(try moved(by: .setFolderSpace(work, store.space)) == [1, 1])
        #expect(try moved(by: .setFolderSpace(work, store.space)) == [0, 1])
        #expect(try moved(by: .setHidesKeptItems(true)) == [1, 1])
        #expect(try moved(by: .closeTab(docs)) == [1, 1])
        store.close()
    }

    /// Whatever the commit, the structure revision moves exactly when the library's rows differ: each node's place,
    /// kind and open folder, the hidden kept items and the split views, read here from the whole library before and
    /// after. The store answers from the rows the commit wrote alone.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func theStructureRevisionMovesExactlyWhenTheRowsDiffer(seed: UInt64) throws {
        struct Row: Equatable {
            var container: Container
            var parent: NodeID?
            var position: Int
            var kind: NodeKind
            var isExpanded: Bool
        }
        func rows(_ state: BrowserState) -> [NodeID: Row] {
            state.nodes.mapValues {
                Row(container: $0.container, parent: $0.parentID, position: $0.position, kind: $0.kind, isExpanded: $0.isExpanded)
            }
        }
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var moved = 0, stayed = 0
        for _ in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state, revision = store.structureRevision
            let command = randomCommand(in: before, using: &rng)
            guard (try? store.perform(command)) != nil else { continue }
            let after = store.state
            let differs = rows(before) != rows(after) || before.splitViews != after.splitViews
                || before.sidebar.hidesKeptItems != after.sidebar.hidesKeptItems
            #expect(store.structureRevision - revision == (differs ? 1 : 0), "\(command)")
            if differs { moved += 1 } else { stayed += 1 }
        }
        #expect(moved > 0 && stayed > 0, "commits of both kinds were tried: \(moved) moved rows, \(stayed) did not")
        store.close()
    }

    /// A window on a space draws again only for what it shows: the space's tabs and split view, its profile's kept
    /// items, and the names, looks and sizes every window draws. A closed kept tab keeps its row, which reads as closed.
    @Test func aSpacesRevisionMovesOnlyWithWhatAWindowOnItDraws() throws {
        let store = try LoonStore.inMemory()
        let home = store.space, side = SpaceID(), away = SpaceID(), other = ProfileID()
        try store.perform([
            .createSpace(id: side, profileID: store.profile, name: "Side"),
            .createProfile(id: other, name: "Work", firstSpaceID: away, firstSpaceName: "Away"),
        ])
        let mail = try store.openTab("mail"), docs = try store.openTab("docs"), news = try store.openTab("news")
        /// The spaces whose revision the command moved.
        func moved(by command: Command) throws -> Set<SpaceID> {
            let spaces = [home, side, away], before = spaces.map(store.revision(ofSpace:))
            try store.perform(command)
            return Set(zip(spaces, before).filter { store.revision(ofSpace: $0) != $1 }.map { $0.0 })
        }
        #expect(try moved(by: .activate(mail)) == [])
        #expect(try moved(by: .selectSpace(side)) == [])
        #expect(try moved(by: .updatePage(docs, url: page("docs/plan"), title: "Plan")) == [home])
        #expect(try moved(by: .setSplitView(home, SplitView(leading: docs, trailing: news))) == [home])
        #expect(try moved(by: .closeTab(news)) == [home])
        #expect(try moved(by: .move([docs], to: Location(.temporary(side)))) == [home, side])
        #expect(try moved(by: .keepTab(mail)) == [home, side])
        #expect(try moved(by: .closeTab(mail)) == [home, side])
        let folder = NodeID()
        #expect(try moved(by: .createFolder(id: folder, title: "Trip", at: Location(.kept(store.profile)))) == [home, side])
        #expect(try moved(by: .setFolderSpace(folder, side)) == [home, side])
        #expect(try moved(by: .setFolderSpace(folder, nil)) == [home, side])
        #expect(try moved(by: .renameSpace(away, name: "Far")) == [home, side, away])
        #expect(try moved(by: .setSidebarWidth(300)) == [home, side, away])
        store.close()
    }

    /// Whatever the commit, the revision of each space moves when a window on it would draw something else, read here
    /// from the whole library before and after: a window that skipped that redraw would show an old row.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func aSpacesRevisionMovesWheneverAWindowOnItWouldDrawSomethingElse(seed: UInt64) throws {
        struct Drawn: Equatable {
            var profiles: [ProfileID: Profile]
            var spaces: [SpaceID: Space]
            var sidebar: SidebarLayout
            var split: SplitView?
            var nodes: [NodeID: Node]
        }
        func drawn(_ space: SpaceID, in state: BrowserState) -> Drawn? {
            guard let profile = state.spaces[space]?.profileID else { return nil }
            var drawn = Drawn(profiles: state.profiles, spaces: state.spaces, sidebar: state.sidebar, split: state.splitViews[space],
                              nodes: state.nodes.filter { [.temporary(space), .kept(profile), .favorites(profile)].contains($0.value.container) })
            // No window draws which space or page is remembered, or when a page was last shown.
            for id in drawn.profiles.keys { drawn.profiles[id]!.lastSelectedSpaceID = space }
            for id in drawn.spaces.keys { drawn.spaces[id]!.selectedNodeID = nil }
            for id in drawn.nodes.keys { drawn.nodes[id]!.lastActiveAt = .distantPast }
            return drawn
        }
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var moved = 0, stayed = 0
        for _ in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state
            let revisions = Dictionary(uniqueKeysWithValues: before.spaces.keys.map { ($0, store.revision(ofSpace: $0)) })
            let command = randomCommand(in: before, using: &rng)
            guard (try? store.perform(command)) != nil else { continue }
            for (space, revision) in revisions {
                let isRedrawn = store.revision(ofSpace: space) != revision
                if drawn(space, in: before) != drawn(space, in: store.state) { #expect(isRedrawn, "\(command)") }
                if isRedrawn { moved += 1 } else { stayed += 1 }
            }
        }
        #expect(moved > 0 && stayed > 0, "commits of both kinds were tried: \(moved) reached a space, \(stayed) did not")
        store.close()
    }
}
