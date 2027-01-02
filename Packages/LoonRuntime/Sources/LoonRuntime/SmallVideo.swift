// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore

/// Which page is in the small video window, and when one goes there or comes back. The window holds at most one page,
/// always a live one that no window shows.
public struct SmallVideoState: Hashable, Sendable {
    public var out: NodeID?
    /// Pages some window shows on the desktop in use.
    public var inView: Set<NodeID> = []

    public init() {}
}

public enum SmallVideoEvent: Hashable, Sendable {
    /// `videos` holds the pages that just left view with a video that may go out, by its area on the page.
    case viewChanged(Set<NodeID>, videos: [NodeID: Double])
    /// A page that left view a moment ago started a video that may go out.
    case started(NodeID)
    /// The small window's close button.
    case closed(NodeID)
    /// The page is live but its video is no more: it went on to another document, or took the video away.
    case lost(NodeID)
    /// The page is closing, was released or crashed.
    case gone(NodeID)
    /// The live page went to another node.
    case moved(from: NodeID, to: NodeID)
}

public enum SmallVideoEffect: Hashable, Sendable {
    case open(NodeID)
    /// The video goes on in its page.
    case putBack(NodeID)
    /// As `putBack`, paused.
    case end(NodeID)
}

public enum SmallVideo {
    public static func reduce(_ state: SmallVideoState, _ event: SmallVideoEvent) -> (SmallVideoState, [SmallVideoEffect]) {
        var next = state
        var effects: [SmallVideoEffect] = []
        func open(_ id: NodeID) {
            next.out = id
            effects.append(.open(id))
        }
        func take(_ id: NodeID, _ effect: SmallVideoEffect) {
            guard next.out == id else { return }
            next.out = nil
            effects.append(effect)
        }
        switch event {
        case .viewChanged(let inView, let videos):
            next.inView = inView
            if let out = next.out, inView.contains(out) { take(out, .putBack(out)) }
            let left = videos.filter { state.inView.contains($0.key) && !inView.contains($0.key) }
            if next.out == nil, let largest = left.max(by: { $0.value < $1.value })?.key { open(largest) }
        case .started(let id):
            if next.out == nil, !next.inView.contains(id) { open(id) }
        case .closed(let id): take(id, .end(id))
        case .lost(let id): take(id, .putBack(id))
        case .gone(let id):
            take(id, .end(id))
            next.inView.remove(id)
        case .moved(let old, let new):
            if next.out == old { next.out = new }
            if next.inView.remove(old) != nil { next.inView.insert(new) }
        }
        return (next, effects)
    }
}
