// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// What one close took away since Loon was opened, for Reopen Closed Tab. Never saved.
struct SessionClose {
    struct Peek {
        var url: URL
        var title: String
        var sessionState: Data?
    }

    enum What {
        /// A kept tab, web app or favorite as it was before the close sent it home: on the page it was left on.
        case kept(Node)
        /// The tabs one commit archived, in list order and at their old places, and the split they made up.
        case tabs([Node], split: SplitView?)
        /// A kept item deleted with the tabs that went to the archive.
        case deleted(KeptDeletion)
        case peek(Peek)
    }

    let profileID: ProfileID
    let what: What
}

extension BrowserApplication {
    /// What `commands` will close, read before they run. The tabs archived together come last, so they come back first.
    func closes(by commands: [Command]) -> [SessionClose] {
        let closing = commands.compactMap { if case .closeTab(let id) = $0 { state.nodes[id] } else { nil } }
        guard let first = closing.first, let profile = state.profileID(of: first.container) else { return [] }
        var closes = closing.filter { $0.isKept && liveTabs[$0.id] != nil }.map { SessionClose(profileID: profile, what: .kept($0)) }
        let tabs = closing.filter { !$0.isKept }.sorted { $0.position < $1.position }
        if let space = tabs.first?.container.spaceID {
            let split = state.splitViews[space].flatMap { split in tabs.contains { split.contains($0.id) } ? split : nil }
            closes.append(SessionClose(profileID: profile, what: .tabs(tabs, split: split)))
        }
        return closes
    }

    /// Read before the item is deleted; nothing for one that holds no tab to bring back.
    func closes(byDeleting deletion: KeptDeletion) -> [SessionClose] {
        guard let profile = deletion.tabs.first.flatMap(state.profileID(ofNode:)) else { return [] }
        return [SessionClose(profileID: profile, what: .deleted(deletion))]
    }

    func remember(_ closes: [SessionClose]) {
        guard !closes.isEmpty else { return }
        sessionCloses = sessionCloses.filter(isStillClosed) + closes
    }

    /// Only the last Peek comes back, so the pages of the ones before it are let go.
    func remember(_ peek: SessionClose.Peek, in profile: ProfileID) {
        forgetPeek()
        remember([SessionClose(profileID: profile, what: .peek(peek))])
    }

    func forgetPeek() {
        sessionCloses.removeAll { if case .peek = $0.what { true } else { false } }
    }

    /// What Reopen Closed Tab brings back next in `profile`; a Peek only where there is a page to show it over.
    func lastClose(in profile: ProfileID, overPage: Bool = true) -> SessionClose.What? {
        sessionCloses.last { close in
            if !overPage, case .peek = close.what { return false }
            return close.profileID == profile && isStillClosed(close)
        }?.what
    }

    private func isStillClosed(_ close: SessionClose) -> Bool {
        switch close.what {
        case .kept(let node): state.nodes[node.id] != nil && liveTabs[node.id] == nil
        case .tabs(let tabs, _): tabs.contains(where: isClosed)
        case .deleted(let deletion): !deletion.undo(in: state).isEmpty
        case .peek: true
        }
    }

    /// Whether the person closed `tab` and it is still in the archive: a tab brought back since may have gone idle there.
    func isClosed(_ tab: Node) -> Bool { state.archive[tab.id]?.reason == .closed }
}

/// Reopen Closed Tab (⇧⌘T, the launcher, and ⌘Z in the sidebar): each press brings back what was closed last.
extension BrowserWindowController {
    private var lastClose: SessionClose.What? { application.lastClose(in: profileID, overPage: selectedTab != nil) }

    var hasClosedTabs: Bool { lastClose != nil }

    public func reopenClosedTab() {
        switch lastClose {
        case .peek(let peek):
            linkPeek?.reopen(peek)
        case .kept(let node):
            // Its saved history ends on this page, so it opens in one load.
            guard let url = node.url,
                  application.perform([.updatePage(node.id, url: url, title: node.title)], in: self) != nil else { return }
            showFound(node: node.id)
        case .tabs(let closed, let split):
            // Its Undo has nothing left to bring back.
            if sidebar.noticeView.text == Self.archivedNotice(closed.count) { sidebar.noticeView.hide() }
            let tabs = closed.filter(application.isClosed)
            if tabs.count > 1 {
                if let space = closed[0].container.spaceID, state.spaces[space] != nil, space != spaceID { show(space: space) }
                undoClear(tabs, split: split)
                if selectedNodeID == nil { select(node: tabs[0].id) }
            } else if application.perform([.restoreArchived(tabs[0].id, at: Location(.temporary(spaceID), index: 0))], in: self) != nil {
                select(node: tabs[0].id)
            }
        case .deleted(let deletion):
            if sidebar.noticeView.text == Self.archivedNotice(deletion.tabs.count) { sidebar.noticeView.hide() }
            undoDelete(deletion)
            if deletion.tabs.count == 1 { showFound(node: deletion.tabs[0]) }
        case nil:
            break
        }
    }

    /// Puts a deleted kept item back with every tab of it still in the archive.
    func undoDelete(_ deletion: KeptDeletion) { application.perform(deletion.undo(in: state), in: self) }

    /// Loon cannot take back a drop, a rename or a keep, so ⌘Z does nothing after one, until a tab closes in this window.
    func noteChangeWithoutUndo() {
        changedSinceClose = true
        // A press that ends a rename has already said whether it was in the sidebar.
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window { return }
        // Else a page with the keyboard would take ⌘Z and undo older typing of its own.
        (window as? BrowserWindow)?.sidebarPressedLast = true
    }
}

extension Command {
    /// A drop, a rename or a keep, which Loon cannot take back.
    var hasNoUndo: Bool {
        switch self {
        case .move, .keepTab, .unkeepTab, .renameFolder, .setCustomTitle, .renameSpace, .renameProfile: true
        default: false
        }
    }

    /// Undoing a delete also names its tabs again, which is no change of the person's own.
    var bringsBack: Bool { if case .restoreArchived = self { true } else { false } }
}
