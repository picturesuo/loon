// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Clear: archives the temporary tabs of a window's space that are not in use, as Arc's Clear does, and offers to
/// bring them back.
extension BrowserWindowController {
    /// How long the notice after tabs are archived together, or a kept one is deleted, offers Undo.
    static let undoDuration: TimeInterval = 10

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
    /// page released), then shows "Archived N tabs" with Undo (`offerUndoOfLastClose`). Returns how many it archived.
    @discardableResult
    func clearTabs() -> Int {
        let cleared = clearableTabs
        guard !cleared.isEmpty else { return 0 }
        // Saved before the commit, which removes the nodes the history is saved on.
        application.prepareToClose(cleared.map(\.id))
        guard application.perform(cleared.map { .closeTab($0.id) }, in: self) != nil else { return 0 }
        offerUndoOfLastClose()
        return cleared.count
    }

    static func archivedNotice(_ count: Int) -> String { count == 1 ? "Archived 1 tab" : "Archived \(count) tabs" }

    /// Says how many tabs the commit just made archived together, or with a deleted kept item, with Undo for
    /// `undoDuration`.
    func offerUndoOfLastClose() {
        let count: Int, undo: (BrowserWindowController) -> Void
        switch application.sessionCloses.last?.what {
        case .tabs(let tabs, let split): (count, undo) = (tabs.count, { $0.undoClear(tabs, split: split) })
        case .deleted(let deletion): (count, undo) = (deletion.tabs.count, { $0.undoDelete(deletion) })
        case .kept, .peek, nil: return
        }
        sidebar.showNotice(Self.archivedNotice(count), style: .info, duration: Self.undoDuration,
                           action: NoticeView.Action(title: "Undo") { [weak self] in if let self { undo(self) } })
    }

    /// Brings back what one Clear archived, in one commit: each tab still in the archive returns to its place in its
    /// space's Tabs list, or this window's when that space is gone, with its id and saved history, and a split the
    /// Clear ended comes back. `tabs` are as they were before the Clear.
    func undoClear(_ tabs: [Node], split: SplitView?) {
        let space = tabs.first?.container.spaceID.flatMap { state.spaces[$0]?.id } ?? spaceID
        guard let profile = state.spaces[space]?.profileID else { return }
        // In list order, each at its old index: every tab that was above it is back above it by then, so a list
        // nobody changed meanwhile comes back exactly as it was.
        var count = state.children(of: .temporary(space)).count
        var commands: [Command] = []
        for tab in tabs where application.isClosed(tab) && state.archive[tab.id]?.profileID == profile {
            commands.append(.restoreArchived(tab.id, at: Location(.temporary(space), index: min(tab.position, count))))
            count += 1
        }
        guard !commands.isEmpty else { return }
        // The split comes back only as the Clear left it, and only where its pages can form it again.
        if let split, state.splitViews[space] == split.removing(Set(tabs.map(\.id))) {
            let restoring = commands + [.setSplitView(space, split)]
            if (try? state.applying(restoring, now: Date())) != nil { commands = restoring }
        }
        application.perform(commands, in: self)
    }
}
