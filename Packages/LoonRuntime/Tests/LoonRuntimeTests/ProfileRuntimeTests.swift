// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonRuntime
import Testing

/// Machine 3's transition table (docs/state-machines.md), one test per row, and a seeded property test.
@Suite struct ProfileRuntimeTableTests {
    let p = ProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    let q = ProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)

    private func check(_ from: ProfileRuntime, _ event: ProfileEvent, _ expected: ProfileRuntime, _ effects: [ProfileEffect],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let (next, emitted) = ProfileRuntimeCore.reduce(from, event)
        #expect(next == expected, sourceLocation: sourceLocation)
        #expect(emitted == effects, sourceLocation: sourceLocation)
    }

    @Test("launch: known profiles are dormant; a pending removal starts once") func launch() {
        check(ProfileRuntime(), .known([p], pendingRemoval: [q]),
              ProfileRuntime(phases: [p: .dormant, q: .removing(attempt: 0)]), [.startRemoval(q)])
        let removing = ProfileRuntime(phases: [q: .removing(attempt: 1)])
        check(removing, .known([], pendingRemoval: [q]), removing, [])
    }

    @Test("dormant, runtime requested: created") func firstUse() {
        check(ProfileRuntime(phases: [p: .dormant]), .requested(p), ProfileRuntime(phases: [p: .live(restored: false)]),
              [.createContext(p)])
        let live = ProfileRuntime(phases: [p: .live(restored: true)])
        check(live, .requested(p), live, [])
    }

    @Test("live, profile deleted: released, settings leave, one removal starts") func deleteLive() {
        check(ProfileRuntime(phases: [p: .live(restored: true)]), .deleted(p), ProfileRuntime(phases: [p: .removing(attempt: 0)]),
              [.releaseContext(p), .settingsLeave(p), .startRemoval(p)])
        check(ProfileRuntime(phases: [p: .dormant]), .deleted(p), ProfileRuntime(phases: [p: .removing(attempt: 0)]),
              [.settingsLeave(p), .startRemoval(p)])
        let removing = ProfileRuntime(phases: [p: .removing(attempt: 0)])
        check(removing, .deleted(p), removing, [])
    }

    @Test("pendingRemoval, runtime requested: refused") func requestWhileRemoving() {
        let removing = ProfileRuntime(phases: [p: .removing(attempt: 2)])
        check(removing, .requested(p), removing, [.refuse(p)])
        let deferred = ProfileRuntime(phases: [p: .removalDeferred(reason: "busy")])
        check(deferred, .requested(p), deferred, [.refuse(p)])
    }

    @Test("removed, runtime requested: refused (D06)") func requestWhenGone() {
        check(ProfileRuntime(), .requested(p), ProfileRuntime(), [.refuse(p)])
    }

    @Test("pendingRemoval, attempt fails: the next is scheduled") func attemptFails() {
        check(ProfileRuntime(phases: [p: .removing(attempt: 0)]),
              .attemptFinished(p, succeeded: false, reason: "busy", attemptsLeft: 3),
              ProfileRuntime(phases: [p: .removing(attempt: 1)]), [.scheduleAttempt(p, afterAttempt: 1)])
    }

    @Test("pendingRemoval, attempts used up: notice, record stays") func attemptsUsedUp() {
        check(ProfileRuntime(phases: [p: .removing(attempt: 8)]),
              .attemptFinished(p, succeeded: false, reason: "busy", attemptsLeft: 0),
              ProfileRuntime(phases: [p: .removalDeferred(reason: "busy")]), [.notice("busy")])
    }

    @Test("pendingRemoval, attempt succeeds: record retired") func attemptSucceeds() {
        check(ProfileRuntime(phases: [p: .removing(attempt: 1)]),
              .attemptFinished(p, succeeded: true, reason: nil, attemptsLeft: 5), ProfileRuntime(), [.retireRecord(p)])
    }

    @Test("live(restoring), restore finishes") func restoreFinished() {
        check(ProfileRuntime(phases: [p: .live(restored: false)]), .restoreFinished(p),
              ProfileRuntime(phases: [p: .live(restored: true)]), [])
        // A restore that ends after its profile was deleted changes nothing.
        let removing = ProfileRuntime(phases: [p: .removing(attempt: 0)])
        check(removing, .restoreFinished(p), removing, [])
    }

    @Test("any, shutdown: runtimes dormant, removals left for the next launch") func shutdown() {
        check(ProfileRuntime(phases: [p: .live(restored: true), q: .removing(attempt: 1)]), .shutdown,
              ProfileRuntime(phases: [p: .dormant]), [])
    }

    /// 500 seeded random sequences over four profiles, checking invariants 1, 3 and 4 as predicates:
    /// `createContext` only for a dormant profile; at most one `startRemoval` per id until its
    /// `retireRecord`; no `scheduleAttempt` while the profile is live.
    @Test func propertiesHoldOverRandomSequences() {
        let ids = (1...4).map { ProfileID(UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")!) }
        for seed in UInt64(1)...500 {
            var random = SeededRandom(seed: seed)
            var state = ProfileRuntime()
            var removalsStarted: [ProfileID: Int] = [:]
            var known = Set(ids.prefix(2)), pending = Set<ProfileID>()
            for step in 0..<80 {
                func pick() -> ProfileID { ids[Int.random(in: 0..<ids.count, using: &random)] }
                let event: ProfileEvent
                switch Int.random(in: 0..<8, using: &random) {
                case 0:
                    if Bool.random(using: &random) { known.insert(pick()) }
                    event = .known(known, pendingRemoval: pending)
                case 1, 2: event = .requested(pick())
                case 3: event = .restoreFinished(pick())
                case 4:
                    let id = pick()
                    known.remove(id)
                    pending.insert(id)
                    event = .deleted(id)
                case 5, 6:
                    event = .attemptFinished(pick(), succeeded: Bool.random(using: &random), reason: "busy",
                                             attemptsLeft: Int.random(in: 0...3, using: &random))
                default: event = Int.random(in: 0..<10, using: &random) == 0 ? .shutdown : .known(known, pendingRemoval: pending)
                }
                let (next, effects) = ProfileRuntimeCore.reduce(state, event)
                for effect in effects {
                    switch effect {
                    case .createContext(let id):
                        #expect(state.phases[id] == .dormant, "seed \(seed) step \(step): a runtime for a profile not dormant")
                    case .startRemoval(let id):
                        removalsStarted[id, default: 0] += 1
                        #expect(removalsStarted[id]! <= 1, "seed \(seed) step \(step): a second removal of \(id)")
                    case .retireRecord(let id):
                        removalsStarted[id] = 0
                        pending.remove(id)
                    case .scheduleAttempt(let id, _):
                        if case .live = state.phases[id] {
                            Issue.record("seed \(seed) step \(step): an attempt scheduled while \(id) is live")
                        }
                    default: break
                    }
                }
                if case .shutdown = event { removalsStarted = [:] }  // the next launch starts them again
                state = next
            }
        }
    }
}
