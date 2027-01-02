// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore
import LoonRuntime
import Testing

/// Intent: a video that follows the person has at most one small window, always of a live tab that no window shows, in
/// every order of events. Every state three pages can reach is visited; a page's video may come and go at any time.
struct SmallVideoTests {
    struct World: Hashable {
        var loon = SmallVideoState()
        var live: Set<NodeID> = Set(ids)
        /// What the effects so far left in the window.
        var held: [NodeID] = []
    }

    static let ids = [NodeID(), NodeID(), NodeID()]

    @Test func atMostOneSmallWindowOfALivePageOutOfViewInEveryOrder() {
        var seen: Set<World> = [World()]
        var queue = [World()], index = 0
        while index < queue.count {
            let world = queue[index]
            index += 1
            for (action, next) in Self.steps(from: world) {
                if let broken = Self.broken(next) {
                    Issue.record("\(broken) after \(action)\nbefore: \(world)\nafter: \(next)")
                    return
                }
                if seen.insert(next).inserted { queue.append(next) }
            }
        }
        print("SmallVideo: \(seen.count) states")
        #expect(Self.ids.allSatisfy { id in seen.contains { $0.held == [id] } }, "every page's video is out in some order")
    }

    static func broken(_ world: World) -> String? {
        if world.held.count > 1 { return "two pages in the small window" }
        if world.held.first != world.loon.out { return "Loon's state and the window disagree" }
        guard let out = world.held.first else { return nil }
        if !world.live.contains(out) { return "the window holds a closed page" }
        if world.loon.inView.contains(out) { return "the window holds a page a window shows" }
        return nil
    }

    /// Every state one event away.
    static func steps(from world: World) -> [(String, World)] {
        var found: [(String, World)] = []
        func add(_ action: String, _ event: SmallVideoEvent, _ change: (inout World) -> Void = { _ in }) {
            var next = world
            change(&next)
            let (state, effects) = SmallVideo.reduce(next.loon, event)
            next.loon = state
            for effect in effects {
                switch effect {
                case .open(let id): next.held.append(id)
                case .putBack(let id), .end(let id): next.held.removeAll { $0 == id }
                }
            }
            found.append((action, next))
        }
        let live = ids.filter(world.live.contains)
        let choices: [[NodeID]] = live.reduce([[]]) { sets, page in sets + sets.map { $0 + [page] } }
        for shown in choices {
            for playing in choices {
                // With no largest one, the order of a dictionary would decide.
                let videos = Dictionary(uniqueKeysWithValues: playing.enumerated().map { ($1, Double($0)) })
                add("view \(shown), playing \(playing)", .viewChanged(Set(shown), videos: videos))
            }
        }
        for id in live {
            add("\(id) starts", .started(id))
            add("\(id)'s window is closed", .closed(id))
            add("\(id) loses its video", .lost(id))
            add("\(id) closes", .gone(id)) { $0.live.remove(id) }
            add("\(id) crashes and stays", .gone(id))
            for new in ids where !world.live.contains(new) {
                add("\(id) moves to \(new)", .moved(from: id, to: new)) { next in
                    next.live = next.live.subtracting([id]).union([new])
                    next.held = next.held.map { $0 == id ? new : $0 }
                }
            }
        }
        return found
    }

    // MARK: Which video, and when

    private static func run(_ events: SmallVideoEvent...) -> [SmallVideoEffect] { run(events) }

    private static func run(_ events: [SmallVideoEvent]) -> [SmallVideoEffect] {
        var state = SmallVideoState(), effects: [SmallVideoEffect] = []
        for event in events {
            let step = SmallVideo.reduce(state, event)
            state = step.0
            effects += step.1
        }
        return effects
    }

    /// The largest video that plays with sound goes, in the same turn.
    @Test func theLargestVideoOfThePagesThatLeftGoesOutAtOnce() {
        let (small, large) = (Self.ids[0], Self.ids[1])
        #expect(Self.run(.viewChanged([small, large], videos: [:]), .viewChanged([], videos: [small: 90_000, large: 230_400])) == [.open(large)])
    }

    /// The owner's report: sometimes no small window opened, as he came back and left again at once.
    @Test func aPageLeftAgainAtOnceGoesOutAgain() {
        let page = Self.ids[0]
        #expect(Self.run(.viewChanged([page], videos: [:]), .viewChanged([], videos: [page: 1]), .viewChanged([page], videos: [:]),
                         .viewChanged([], videos: [page: 1])) == [.open(page), .putBack(page), .open(page)])
    }

    @Test func theFirstVideoKeepsTheWindowAndASecondGoesOutAsTheFirstIsChosen() {
        let (first, second) = (Self.ids[0], Self.ids[1])
        let start: [SmallVideoEvent] = [.viewChanged([first], videos: [:]), .viewChanged([second], videos: [first: 1])]
        #expect(Self.run(start + [.viewChanged([], videos: [second: 9])]) == [.open(first)])
        #expect(Self.run(start + [.viewChanged([first], videos: [second: 9])]) == [.open(first), .putBack(first), .open(second)])
    }

    /// A kept tab's page moved to a new tab takes its small window with it.
    @Test func aMovedPageKeepsItsWindow() {
        let (old, new) = (Self.ids[0], Self.ids[1])
        #expect(Self.run(.started(old), .moved(from: old, to: new), .viewChanged([new], videos: [:])) == [.open(old), .putBack(new)])
    }
}
