// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// The library answers which nodes a container or folder holds, and whether a commit changed anything, without
/// reading every node, so moving a tab or listing a folder costs the same in a library of ten thousand items as in a
/// small one. Intent: "Make a 10,000-item library as quick as a small one", fix 4 of the owner's smoothness review.
@MainActor
@Suite struct ChildrenIndexTests {
    /// Whatever the commits, refused ones and a reopened file included, the children listed for every container root
    /// and folder are exactly the nodes with that container and parent, in position order.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func theChildrenListedAreTheNodesWithThatParent(seed: UInt64) throws {
        let dir = try TempDirectory()
        let clock = TestClock()
        var store = try LoonStore(url: dir.database, clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var groupsChecked = 0
        func check(_ state: BrowserState, after step: String) {
            var expected: [SiblingKey: [Node]] = [:]
            for node in state.nodes.values { expected[node.siblingKey, default: []].append(node) }
            // Every container root and folder, an empty one included, and one no node has.
            var keys = Set(expected.keys)
            for profile in state.profiles.keys { keys.formUnion([.init(container: .kept(profile)), .init(container: .favorites(profile))]) }
            for space in state.spaces.keys { keys.insert(.init(container: .temporary(space))) }
            for folder in state.nodes.values where folder.kind == .folder {
                keys.insert(.init(container: folder.container, parent: folder.id))
                keys.insert(.init(container: .favorites(ProfileID()), parent: folder.id))
            }
            for key in keys {
                let nodes = (expected[key] ?? []).sorted { $0.position < $1.position }
                #expect(state.children(of: key.container, parent: key.parent).map(\.id) == nodes.map(\.id), "\(key) \(step)")
                #expect(state.childIDs(of: key.container, parent: key.parent) == Set(nodes.map(\.id)), "\(key) \(step)")
                groupsChecked += 1
            }
        }
        for step in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let command = randomCommand(in: store.state, using: &rng)
            _ = try? store.perform(command)
            check(store.state, after: "\(command)")
            if step % 300 == 299 {
                store.close()
                store = try LoonStore(url: dir.database, clock: { clock.now })
                check(store.state, after: "reopening after step \(step)")
            }
        }
        store.close()
        #expect(groupsChecked > 10_000)
    }

    /// Whatever the commit, the store says it changed the library exactly when the library after it differs from the
    /// library before it, compared in full.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func aCommitIsSaidToChangeTheLibraryExactlyWhenItDiffers(seed: UInt64) throws {
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var changed = 0, unchanged = 0
        for _ in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state
            let command = randomCommand(in: before, using: &rng)
            guard (try? store.perform(command)) != nil else { continue }
            let differs = store.state != before
            #expect(store.lastCommitChanged == differs, "\(command)")
            if differs { changed += 1 } else { unchanged += 1 }
        }
        #expect(changed > 0 && unchanged > 0, "commits of both kinds were tried: \(changed) changed, \(unchanged) did not")
        store.close()
    }

    /// Whatever the commits since a list was drawn, the store names every node placed otherwise since then, and says it
    /// cannot exactly when a commit since changed which folders show in one space or hid the kept items, or the list is
    /// more commits behind than it remembers (64).
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func theNodesPlacedOtherwiseSinceAListWasDrawnAreAllNamed(seed: UInt64) throws {
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        struct Place: Equatable { var container: Container; var parent: NodeID?; var position: Int; var kind: NodeKind; var isExpanded: Bool }
        func places(_ state: BrowserState) -> [NodeID: Place] {
            state.nodes.mapValues { Place(container: $0.container, parent: $0.parentID, position: $0.position, kind: $0.kind, isExpanded: $0.isExpanded) }
        }
        // The library at each structure revision, and whether the commit that made it changed what places every row.
        var drawn: [Int: [NodeID: Place]] = [store.structureRevision: places(store.state)]
        var placesEveryRow: [Int: Bool] = [:]
        var named = 0, refused = 0
        for _ in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state, revision = store.structureRevision
            _ = try? store.perform(randomCommand(in: before, using: &rng))
            if store.structureRevision != revision {
                drawn[store.structureRevision] = places(store.state)
                placesEveryRow[store.structureRevision] = store.state.folderSpaces != before.folderSpaces
                    || store.state.sidebar.hidesKeptItems != before.sidebar.hidesKeptItems
            }
            let now = places(store.state)
            for earlier in max(0, store.structureRevision - 70)...store.structureRevision {
                guard let then = drawn[earlier] else { continue }
                let answer = store.nodesPlacedOtherwise(sinceStructure: earlier)
                let remembered = store.structureRevision - earlier <= 64
                    && !(earlier + 1..<store.structureRevision + 1).contains { placesEveryRow[$0] == true }
                #expect((answer != nil) == remembered, "since \(earlier), now \(store.structureRevision)")
                guard let answer else { refused += 1; continue }
                let moved = Set(now.keys).union(then.keys).filter { now[$0] != then[$0] }
                #expect(moved.isSubset(of: answer), "since \(earlier): \(moved.subtracting(answer))")
                named += 1
            }
        }
        #expect(named > 10_000 && refused > 100, "\(named) answers, \(refused) refusals")
        store.close()
    }
}
