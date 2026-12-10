// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCoreTestSupport
import Foundation
import Testing
@testable import LoonCore

@MainActor
@Suite struct RandomizedTests {
    /// Thousands of random commands through a real store. After every command:
    /// a refused command changed nothing; kept tabs and apps only vanish through
    /// an explicitly confirmed delete; temporary tabs only vanish into the
    /// archive or through a delete; moves keep identities. The file is reopened
    /// in a fresh store periodically and must match.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func randomCommandSequencesKeepInvariants(seed: UInt64) throws {
        let dir = try TempDirectory()
        let clock = TestClock()
        var store = try LoonStore(url: dir.database, clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var accepted: [String: Int] = [:]
        var refused: [String: Int] = [:]

        for step in 0..<2500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state
            let command = randomCommand(in: before, using: &rng)
            let name = String(describing: command).prefix { $0 != "(" }.description

            do {
                let effects = try store.perform(command)
                accepted[name, default: 0] += 1
                try store.state.validate()
                check(command, effects: effects, before: before, after: store.state)
            } catch {
                refused[name, default: 0] += 1
                #expect(store.state == before, "refused \(command) changed state")
                if case .invalidState = error { Issue.record("invariant broken by \(command): \(error)") }
                if case .database = error { Issue.record("storage failed on \(command): \(error)") }
            }

            if step % 250 == 249 {
                let expected = store.state
                store.close()
                store = try LoonStore(url: dir.database, clock: { clock.now })
                #expect(store.state == expected, "reload after step \(step)")
            }
        }
        store.close()

        // The generator must actually exercise the interface, including refusals.
        for kind in ["openTab", "createFolder", "keepTab", "unkeepTab", "move", "closeTab", "restoreArchived", "createSpace", "deleteSpace"] {
            #expect(accepted[kind, default: 0] > 5, "\(kind) accepted only \(accepted[kind, default: 0]) times")
        }
        for kind in ["move", "deleteNode", "keepTab"] {
            #expect(refused[kind, default: 0] > 5, "\(kind) refused only \(refused[kind, default: 0]) times")
        }
    }

    private func check(_ command: Command, effects: CommandEffects, before: BrowserState, after: BrowserState) {
        let discardConfirmed: Bool = switch command {
        case .deleteNode(_, true), .deleteSpace(_, true), .deleteProfile(_, true): true
        default: false
        }
        let isDelete: Bool = switch command {
        case .deleteNode, .deleteSpace, .deleteProfile: true
        default: false
        }

        for node in before.nodes.values where node.kind != .folder && after.nodes[node.id] == nil {
            if node.isKept {
                #expect(discardConfirmed, "kept \(node.kind) \(node.id) vanished through \(command)")
            } else {
                #expect(after.archive[node.id] != nil || isDelete, "temporary tab \(node.id) vanished through \(command)")
            }
            #expect(effects.closedTabs.contains(node.id), "shell not told to close \(node.id)")
        }

        switch command {
        case .move(let ids, let location, _):
            #expect(Set(after.nodes.keys) == Set(before.nodes.keys), "a move changed which nodes exist")
            for id in ids {
                // Every moved node ends up in the destination container, inside or under the destination.
                #expect(after.nodes[id]?.container == location.container)
                #expect(after.subtree(of: id).count == before.subtree(of: id).count)
            }
            let changed = Set(ids.flatMap { after.subtree(of: $0) }.filter {
                $0.kind != .folder && before.profileID(ofNode: $0.id) != after.profileID(ofNode: $0.id)
            }.map(\.id))
            #expect(effects.profileChanged == changed)
        case .keepTab(let id, _):
            #expect(after.nodes[id]?.isKept == true)
            #expect(after.nodes[id]?.homeURL == before.nodes[id]?.url)
        case .unkeepTab(let id, _):
            #expect(after.nodes[id]?.isKept == false)
            #expect(after.nodes[id]?.position == 0)
        default:
            break
        }
    }
}
