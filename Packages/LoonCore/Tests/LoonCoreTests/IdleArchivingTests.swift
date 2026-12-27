// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// What the idle sweep archives. Each space's temporary tabs idle past its interval go, except the
/// space's selected tab and the pages of its split view.
@MainActor
@Suite struct IdleArchivingTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func theSweepArchivesIdleTemporaryTabsExceptTheSelectedOneAndTheSplit() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let space = store.space
        let stale = try store.openTab("stale")
        let focused = try store.openTab("focused")
        let beside = try store.openTab("beside")
        let kept = try store.openTab("kept", in: .kept(store.profile))
        try store.perform(.setSplitView(space, SplitView(leading: focused, trailing: beside)))
        try store.perform(.activate(focused))
        clock.advance(SpaceSettings.defaultArchiveAfter + 1)
        let fresh = try store.openTab("fresh")
        let effects = try store.perform(.archiveIdleTabs(keeping: []))
        #expect(effects.closedTabs == [stale])
        #expect(store.state.archive[stale]?.reason == .idle)
        for id in [focused, beside, kept, fresh] { #expect(store.state.nodes[id] != nil) }
        store.close()
    }

    /// A tab a window shows is in use: the sweep that spares it counts it as active then, so a page read for longer
    /// than the interval is archived only once it has been off screen for the interval, not at the next sweep.
    @Test func aTabTheSweepKeepsCountsAsActiveFromThatSweep() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let read = try store.openTab("read")
        let other = try store.openTab("other")
        try store.perform(.activate(read))
        try store.perform(.activate(other))
        clock.advance(SpaceSettings.defaultArchiveAfter + 1)
        // A second window has shown `read` all along.
        #expect(try store.perform(.archiveIdleTabs(keeping: [read])).closedTabs.isEmpty)
        #expect(store.state.nodes[read]?.lastActiveAt == clock.now)
        // That window moves on; the next sweep finds it idle for minutes, not hours.
        clock.advance(10 * 60)
        #expect(try store.perform(.archiveIdleTabs(keeping: [])).closedTabs.isEmpty)
        clock.advance(SpaceSettings.defaultArchiveAfter)
        #expect(try store.perform(.archiveIdleTabs(keeping: [])).closedTabs == [read])
        store.close()
    }

    /// Random libraries and random `keeping` sets: nothing kept is archived, and every other node is
    /// archived (with the same entry) or stays exactly when the sweep with nothing kept does.
    @Test func keepingSparesExactlyTheKeptNodes() throws {
        var archivedSomewhere = 0, sparedSomewhere = 0
        for seed in UInt64(1)...200 {
            var rng = SeededGenerator(seed: seed)
            var state = BrowserState.initial()
            var step = 0
            for _ in 0..<Int.random(in: 20...120, using: &rng) {
                let command = randomCommand(in: state, using: &rng)
                if case .archiveIdleTabs = command { continue }
                if let result = try? state.applying([command], now: replayDate(step: step)) { state = result.0 }
                step += 1
            }
            let tabs = state.nodes.values.filter { $0.kind == .tab }.map(\.id)
            var keeping = Set(tabs.filter { _ in Bool.random(using: &rng) })
            if Bool.random(using: &rng) { keeping.insert(NodeID(rng.uuid())) }  // an id that is not there
            let now = replayDate(step: step).addingTimeInterval(
                Double(Int.random(in: 0...2, using: &rng)) * SpaceSettings.defaultArchiveAfter)
            let (all, allEffects) = try state.applying([.archiveIdleTabs(keeping: [])], now: now)
            let (spared, sparedEffects) = try state.applying([.archiveIdleTabs(keeping: keeping)], now: now)
            for id in state.nodes.keys {
                if keeping.contains(id) {
                    #expect(spared.nodes[id] != nil, "seed \(seed): kept \(id) was archived")
                    if all.nodes[id] == nil { sparedSomewhere += 1 }
                } else {
                    // Positions among siblings may differ (a kept tab still holds its place); what is archived may not.
                    #expect((spared.nodes[id] == nil) == (all.nodes[id] == nil),
                            "seed \(seed): \(id) is archived by one sweep and not the other")
                    #expect(spared.nodes[id]?.container == all.nodes[id]?.container, "seed \(seed): \(id) moved")
                    #expect(spared.archive[id] == all.archive[id], "seed \(seed): \(id)'s archive entry differs")
                    if all.nodes[id] == nil { archivedSomewhere += 1 }
                }
            }
            #expect(Set(sparedEffects.closedTabs) == Set(allEffects.closedTabs).subtracting(keeping),
                    "seed \(seed): the closed tabs are the sweep's minus the kept ones")
        }
        #expect(archivedSomewhere > 20 && sparedSomewhere > 20, "the cases archive and spare tabs")
    }
}
