// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore
import Foundation

/// SplitMix64: a small seeded generator so a command sequence can be replayed exactly.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func uuid() -> UUID {
        let a = next(), b = next()
        return UUID(uuid: (
            UInt8(truncatingIfNeeded: a), UInt8(truncatingIfNeeded: a >> 8), UInt8(truncatingIfNeeded: a >> 16),
            UInt8(truncatingIfNeeded: a >> 24), UInt8(truncatingIfNeeded: a >> 32), UInt8(truncatingIfNeeded: a >> 40),
            UInt8(truncatingIfNeeded: a >> 48), UInt8(truncatingIfNeeded: a >> 56), UInt8(truncatingIfNeeded: b),
            UInt8(truncatingIfNeeded: b >> 8), UInt8(truncatingIfNeeded: b >> 16), UInt8(truncatingIfNeeded: b >> 24),
            UInt8(truncatingIfNeeded: b >> 32), UInt8(truncatingIfNeeded: b >> 40), UInt8(truncatingIfNeeded: b >> 48),
            UInt8(truncatingIfNeeded: b >> 56)))
    }
}

/// Deterministic clock for replayable runs: one minute per step.
public func replayDate(step: Int) -> Date {
    Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(step) * 60)
}

/// Draws a random command from the current state: mostly valid structural
/// edits, plus deliberately invalid ones (cycles, bogus ids, bad indexes,
/// unconfirmed cross-profile moves, kept-item discards) that must be refused.
public func randomCommand(in state: BrowserState, using rng: inout SeededGenerator) -> Command {
    let profiles = state.orderedProfiles.map(\.id)
    // In display order, never by id: the store's first space has a random id, and a seed must choose the same
    // space every run.
    let spaces = state.orderedProfiles.flatMap { state.spaces(in: $0.id) }.map(\.id)
    let nodes = state.nodes.values.sorted { $0.id.description < $1.id.description }
    let folders = nodes.filter { $0.kind == .folder }
    let tabs = nodes.filter { $0.kind == .tab }
    let archived = state.archive.keys.sorted { $0.description < $1.description }
    let bogus = NodeID(rng.uuid())

    func pick<T>(_ items: [T]) -> T? { items.isEmpty ? nil : items[Int.random(in: 0..<items.count, using: &rng)] }
    func anyNode() -> NodeID { (Int.random(in: 0..<20, using: &rng) == 0 ? nil : pick(nodes)?.id) ?? bogus }
    func url() -> URL { URL(string: "https://example.test/\(Int.random(in: 0..<1000, using: &rng))")! }
    func name() -> String { pick(["Work", "Read", "  ", "Ideas", "Mail", "Docs", ""])! }
    func location() -> Location {
        let space = pick(spaces)!
        let container: Container = switch Int.random(in: 0..<10, using: &rng) {
        case 0..<5: .kept(space)
        case 5..<8: .temporary(space)
        default: .favorites(pick(profiles)!)
        }
        var parent: NodeID?
        if case .kept = container, Bool.random(using: &rng) {
            parent = pick(folders.filter { $0.container == container })?.id
            if Int.random(in: 0..<10, using: &rng) == 0 { parent = pick(folders)?.id }
        }
        let count = state.children(of: container, parent: parent).count
        let index: Int? = Int.random(in: 0..<4, using: &rng) == 0 ? nil : Int.random(in: 0...(count + 1), using: &rng)
        return Location(container, parent: parent, index: index)
    }

    switch Int.random(in: 0..<100, using: &rng) {
    case 0..<3: return .createProfile(id: ProfileID(rng.uuid()), name: name(), firstSpaceID: SpaceID(rng.uuid()), firstSpaceName: "Home")
    case 3..<4: return .renameProfile(pick(profiles)!, name: name())
    case 4..<6: return .moveProfile(pick(profiles)!, toIndex: Int.random(in: 0...profiles.count, using: &rng))
    case 6..<7: return .deleteProfile(pick(profiles)!, discardKeptItems: Bool.random(using: &rng))
    case 7..<9: return .selectProfile(pick(profiles)!)
    case 9..<13: return .createSpace(id: SpaceID(rng.uuid()), profileID: pick(profiles)!, name: name(),
                                     icon: pick(["🌙", nil, "star"])!, index: nil)
    case 13..<15: return .moveSpace(pick(spaces)!, toIndex: Int.random(in: 0...3, using: &rng))
    case 15..<17: return .deleteSpace(pick(spaces)!, discardKeptItems: Bool.random(using: &rng))
    case 17..<20: return .selectSpace(pick(spaces)!)
    case 20..<22:
        var settings = SpaceSettings()
        settings.sidebarWidth = Double(Int.random(in: 100...700, using: &rng))
        settings.compactMode = Bool.random(using: &rng)
        settings.accent = RGBAColor(red: Double.random(in: 0...1, using: &rng), green: 0.5, blue: 0.25)
        return .updateSpaceSettings(pick(spaces)!, settings)
    case 22..<34: return .openTab(id: NodeID(rng.uuid()), url: url(), title: "Page", at: location())
    case 34..<40: return .createFolder(id: NodeID(rng.uuid()), title: name(), at: location())
    case 40..<43: return .addWebApp(id: NodeID(rng.uuid()), url: url(), title: "App", at: location())
    case 43..<49:
        let candidates = Int.random(in: 0..<4, using: &rng) == 0 ? tabs : tabs.filter { !$0.isKept }
        return .keepTab(pick(candidates)?.id ?? bogus, at: Bool.random(using: &rng) ? nil : location())
    case 49..<53:
        let candidates = Int.random(in: 0..<4, using: &rng) == 0 ? tabs : tabs.filter(\.isKept)
        return .unkeepTab(pick(candidates)?.id ?? bogus, into: Bool.random(using: &rng) ? nil : pick(spaces))
    case 53..<68:
        let ids = (0..<Int.random(in: 1...3, using: &rng)).map { _ in anyNode() }
        return .move(ids, to: location(), crossProfile: Bool.random(using: &rng) ? .confirmed : .reject)
    case 68..<70: return .renameFolder(anyNode(), title: name())
    case 70..<72: return .setCustomTitle(anyNode(), Bool.random(using: &rng) ? nil : "Custom")
    case 72..<74: return .setFolderExpanded(anyNode(), Bool.random(using: &rng))
    case 74..<78: return .updatePage(anyNode(), url: url(), title: "Moved on")
    case 78..<83: return .activate(anyNode())
    case 83..<88: return .closeTab(anyNode())
    case 88..<91: return .deleteNode(anyNode(), discardKeptItems: Bool.random(using: &rng))
    case 91..<93: return .ungroupFolder(anyNode())
    case 93..<96: return .restoreArchived(pick(archived) ?? bogus, at: Bool.random(using: &rng) ? nil : location())
    case 96..<97: return .deleteArchived([pick(archived) ?? bogus])
    default:
        let kept = tabs.filter { _ in Int.random(in: 0..<3, using: &rng) == 0 }.map(\.id)
        return .archiveIdleTabs(keeping: Set(kept))
    }
}
