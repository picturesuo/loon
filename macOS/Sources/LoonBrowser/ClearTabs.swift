// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Clear: archives the temporary tabs of a window's space that are not in use, as Arc's Clear does, and offers to
/// bring them back.
extension BrowserWindowController {
    /// How long the notice after Clear offers Undo.
    static let clearUndoDuration: TimeInterval = 10

    /// The temporary tabs of this window's space not in use, in list order: what Clear archives. Pages on screen
    /// anywhere stay (each window's shown page, every pane of the split it shows, and web app windows), and so do
    /// pages playing sound, using the camera or microphone, or holding text they took since they loaded
    /// (`BrowserApplication.nodesInUse`).
    var clearableTabs: [Node] {
        let inUse = application.nodesInUse
        return state.children(of: .temporary(spaceID)).filter { !inUse.contains($0.id) }
    }

    /// Tabs › Clear Tabs, the launcher's Clear Tabs and the Clear button on the Tabs line.
    @objc func clearTabs(_ sender: Any?) { clearTabs() }

    /// Archives `clearableTabs` in one commit, each as closing it would (reason closed, its history saved and its
    /// page released), then shows "Archived N tabs" with Undo for `clearUndoDuration`. Returns how many it archived.
    @discardableResult
    func clearTabs() -> Int {
        let space = spaceID
        let cleared = clearableTabs
        guard !cleared.isEmpty else { return 0 }
        let order = state.children(of: .temporary(space)).map(\.id)
        let places = cleared.compactMap { tab in order.firstIndex(of: tab.id).map { (id: tab.id, index: $0) } }
        // A split none of whose pages is on screen ends when they leave; Undo puts it back.
        let split = state.splitViews[space].flatMap { split in cleared.contains { split.contains($0.id) } ? split : nil }
        // Saved before the commit, which removes the nodes the history is saved on.
        application.prepareToClose(cleared.map(\.id))
        guard application.perform(cleared.map { .closeTab($0.id) }, in: self) != nil else { return 0 }
        let text = cleared.count == 1 ? "Archived 1 tab" : "Archived \(cleared.count) tabs"
        sidebar.showNotice(text, style: .info, duration: Self.clearUndoDuration,
                           action: NoticeView.Action(title: "Undo") { [weak self] in
                               self?.undoClear(places, in: space, split: split)
                           })
        return cleared.count
    }

    /// Brings back what one Clear archived, in one commit: each tab still in the archive returns to its place in its
    /// space's Tabs list with its id and saved history, and a split the Clear ended comes back. `places` are the
    /// tabs' indexes in the list before the Clear.
    func undoClear(_ places: [(id: NodeID, index: Int)], in space: SpaceID, split: SplitView?) {
        guard let profile = state.spaces[space]?.profileID else { return }
        // In list order, each at its old index: every tab that was above it is back above it by then, so a list
        // nobody changed meanwhile comes back exactly as it was.
        var count = state.children(of: .temporary(space)).count
        var commands: [Command] = []
        for place in places.sorted(by: { $0.index < $1.index }) where state.archive[place.id]?.profileID == profile {
            commands.append(.restoreArchived(place.id, at: Location(.temporary(space), index: min(place.index, count))))
            count += 1
        }
        guard !commands.isEmpty else { return }
        // The split comes back only as the Clear left it, and only where its pages can form it again.
        if let split, state.splitViews[space] == split.removing(Set(places.map(\.id))) {
            let restoring = commands + [.setSplitView(space, split)]
            if (try? state.applying(restoring, now: Date())) != nil { commands = restoring }
        }
        application.perform(commands, in: self)
    }
}
