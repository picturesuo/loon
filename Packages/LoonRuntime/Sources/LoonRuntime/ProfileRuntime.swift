// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

// The profile runtime core: machine 3 of docs/state-machines.md, hosted by BrowserApplication, which
// keeps the BrowserContext objects and the removal Tasks. The core keeps only each profile's phase, and
// so decides when a runtime may be created (only for a dormant profile: never for one that is gone or
// being removed, D06) and when a removal attempt may run.

public struct ProfileRuntime: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        case dormant
        case live(restored: Bool)
        case removing(attempt: Int)
        case removalDeferred(reason: String)
    }
    public var phases: [ProfileID: Phase]   // absent means gone

    public init(phases: [ProfileID: Phase] = [:]) { self.phases = phases }
}

public enum ProfileEvent: Hashable, Sendable {
    case known(Set<ProfileID>, pendingRemoval: Set<ProfileID>)   // at launch and after each store commit
    case requested(ProfileID)
    case restoreFinished(ProfileID)
    case deleted(ProfileID)
    case attemptFinished(ProfileID, succeeded: Bool, reason: String?, attemptsLeft: Int)
    case shutdown
}

public enum ProfileEffect: Hashable, Sendable {
    case createContext(ProfileID), refuse(ProfileID), releaseContext(ProfileID)
    case startRemoval(ProfileID), scheduleAttempt(ProfileID, afterAttempt: Int), retireRecord(ProfileID)
    case notice(String), settingsLeave(ProfileID)
}

public enum ProfileRuntimeCore {
    public static func reduce(_ state: ProfileRuntime, _ event: ProfileEvent) -> (ProfileRuntime, [ProfileEffect]) {
        var next = state
        switch event {
        case let .known(profiles, pending):
            var effects: [ProfileEffect] = []
            for id in profiles where next.phases[id] == nil { next.phases[id] = .dormant }
            // A record of a removal not running yet (at launch): start it once.
            for id in pending.sorted(by: { $0.rawValue.uuidString < $1.rawValue.uuidString }) {
                switch next.phases[id] {
                case .removing, .removalDeferred: continue
                case .live:
                    next.phases[id] = .removing(attempt: 0)
                    effects += [.releaseContext(id), .settingsLeave(id), .startRemoval(id)]
                case .dormant, nil:
                    next.phases[id] = .removing(attempt: 0)
                    effects.append(.startRemoval(id))
                }
            }
            // A profile neither known nor pending is gone; a removal in hand stays until it finishes.
            for (id, phase) in state.phases where !profiles.contains(id) && !pending.contains(id) {
                switch phase {
                case .dormant: next.phases[id] = nil
                case .live:
                    next.phases[id] = nil
                    effects += [.releaseContext(id), .settingsLeave(id)]
                case .removing, .removalDeferred: break
                }
            }
            return (next, effects)

        case .requested(let id):
            switch state.phases[id] {
            case .dormant:
                next.phases[id] = .live(restored: false)
                return (next, [.createContext(id)])
            case .live:
                return (state, [])
            case .removing, .removalDeferred, nil:
                return (state, [.refuse(id)])  // D06: never for a profile gone or going
            }

        case .restoreFinished(let id):
            guard case .live(restored: false) = state.phases[id] else { return (state, []) }
            next.phases[id] = .live(restored: true)
            return (next, [])

        case .deleted(let id):
            switch state.phases[id] {
            case .removing, .removalDeferred:
                return (state, [])  // one removal per profile
            case .live:
                next.phases[id] = .removing(attempt: 0)
                return (next, [.releaseContext(id), .settingsLeave(id), .startRemoval(id)])
            case .dormant, nil:
                next.phases[id] = .removing(attempt: 0)
                return (next, [.settingsLeave(id), .startRemoval(id)])
            }

        case let .attemptFinished(id, succeeded, reason, attemptsLeft):
            guard case .removing(let attempt) = state.phases[id] else { return (state, []) }
            if succeeded {
                next.phases[id] = nil
                return (next, [.retireRecord(id)])
            }
            guard attemptsLeft > 0 else {
                next.phases[id] = .removalDeferred(reason: reason ?? "")
                return (next, [.notice(reason ?? "")])
            }
            next.phases[id] = .removing(attempt: attempt + 1)
            return (next, [.scheduleAttempt(id, afterAttempt: attempt + 1)])

        case .shutdown:
            // The host releases every runtime and cancels removals itself; their records stay for the next launch.
            for (id, phase) in state.phases {
                switch phase {
                case .live: next.phases[id] = .dormant
                case .removing, .removalDeferred: next.phases[id] = nil
                case .dormant: break
                }
            }
            return (next, [])
        }
    }
}
