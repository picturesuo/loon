// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

extension NSEvent {
    var isSidebarAlternate: Bool {
        type == .keyDown && keyCode == 49 && modifierFlags.intersection([.command, .control, .shift, .option]) == .control
    }

    /// ⌘Z. With Command held, `characters` is the letter the menu bar matches on any keyboard layout.
    var isUndo: Bool {
        type == .keyDown && modifierFlags.intersection([.command, .control, .shift, .option]) == .command
            && characters?.lowercased() == "z"
    }
}

extension BrowserWindowController {
    @objc func focusSidebar(_ sender: Any?) {
        if sidebar.ring != nil { return sidebar.returnToPage() }
        enterSidebar()
    }

    func enterSidebar() {
        closeOverlays()
        peek.reveal()
        if let id = selectedNodeID {
            reveal(id)
            sidebar.focus(item: sidebar.item(.node(sidebar.rowNode(of: id))))
        } else {
            sidebar.focus(item: sidebar.item(.section(.temporary)))
        }
    }
}

/// Outline rows survive reloads by identity. The grid tracks its own tile while it is first responder.
@MainActor
struct SidebarKeyboard {
    var row: SidebarItem?
    var anchor: NodeID?
    var prefix = ""
    var lastTyped: TimeInterval = 0
}

extension SidebarViewController {
    var hasListKeyboard: Bool {
        let responder = outlineView.window?.firstResponder
        return responder === outlineView || responder === favoritesGrid
    }

    /// Edit › Undo (⌘Z) while the list has the keyboard brings back the closed tab, as Reopen Closed Tab does.
    @objc func undo(_ sender: Any?) { browser?.reopenClosedTab() }

    /// Undo is the window's, which undoes typing. The sidebar answers it first only while its list has the keyboard,
    /// with a closed tab to bring back or a change to say no for (`changedSinceClose`): the address field and a rename
    /// send their actions up through the sidebar too.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) {
            return MainActor.assumeIsolated {
                guard hasListKeyboard, let browser else { return false }
                return browser.changedSinceClose || browser.hasClosedTabs
            }
        }
        return super.responds(to: selector)
    }

    /// ⌘Z before the views and the menu get it: `pressedLast` when it comes right after a press in the sidebar that
    /// left the keyboard elsewhere. With the list's keyboard, the menu's Undo gets the key and brings the tab back;
    /// only a dim Undo is answered here, as the list would sound an alert for the key. A launcher the person opened
    /// keeps ⌘Z for its text; the one an empty window opens by itself goes when the tab is back. Returns whether it
    /// took the key.
    func takeUndo(pressedLast: Bool) -> Bool {
        guard let browser, pressedLast || hasListKeyboard,
              browser.commandBar?.isOpen != true || browser.offeredLauncherWhileEmpty else { return false }
        if browser.changedSinceClose { return true }
        guard !hasListKeyboard, browser.hasClosedTabs else { return false }
        browser.reopenClosedTab()
        return true
    }

    /// Whether a press landed in the sidebar, outside the address field and a rename, where it is for typing.
    func isPressOutsideText(_ event: NSEvent) -> Bool {
        guard let window = view.window, event.window === window,
              let hit = window.contentView?.superview?.hitTest(event.locationInWindow) else { return false }
        return hit.isDescendant(of: view) && !hit.isDescendant(of: addressField) && !(hit is NSText)
    }

    var ring: SidebarItem? {
        if favoritesGrid.hasKeyboard, favoritesGrid.tiles.indices.contains(favoritesGrid.focusedIndex) {
            return item(.node(favoritesGrid.tiles[favoritesGrid.focusedIndex].nodeID))
        }
        return keyboard.row
    }

    var ringTarget: NodeID? {
        guard let id = ring?.nodeID else { return nil }
        if let splitRow, splitRow.lead == id { return splitMember(chosenIn: splitRow, at: nil) }
        return id
    }

    func returnToPage() {
        guard let browser else { return }
        browser.focusShownPage()
        if hasListKeyboard { browser.window?.makeFirstResponder(nil) }
    }

    private func rowView(_ item: SidebarItem) -> TabRowView? {
        let index = outlineView.row(forItem: item)
        guard index >= 0 else { return nil }
        return outlineView.rowView(atRow: index, makeIfNecessary: false) as? TabRowView
    }

    func clearRing() {
        if let row = keyboard.row { rowView(row)?.hasKeyboardFocus = false }
        if keyboard.anchor != nil { endChoosing() }
        keyboard = SidebarKeyboard()
    }

    func beginListFocus() {
        let shown = browser?.selectedNodeID.map { item(.node(rowNode(of: $0))) }
        let start = shown.flatMap { outlineView.row(forItem: $0) >= 0 ? $0 : nil }
        setRow(start ?? item(.section(.temporary)))
    }

    /// The rows to try, nearest first, when `state` no longer has the ringed item: those after it, then those before.
    /// Read while the outline still has its old rows.
    func ringSuccessors(in state: BrowserState) -> [SidebarItem] {
        guard let row = keyboard.row, let id = row.nodeID, state.nodes[id] == nil else { return [] }
        let index = outlineView.row(forItem: row)
        guard index >= 0 else { return [] }
        return ((index + 1)..<outlineView.numberOfRows).compactMap(outlineItem(at:))
            + (0..<index).reversed().compactMap(outlineItem(at:))
    }

    func reconcileRing(successors: [SidebarItem] = []) {
        guard let row = keyboard.row else { return }
        if outlineView.row(forItem: row) < 0 {
            if let id = row.nodeID, favoritesGrid.tiles.contains(where: { $0.nodeID == id }) {
                focus(item: row)
            } else if let next = successors.first(where: { outlineView.row(forItem: $0) >= 0 }) {
                // Not the shown page's row: a second ⌘W would close the page being read.
                focus(item: next)
            } else {
                beginListFocus()
            }
        } else {
            setRow(row)
        }
    }

    private func setRow(_ next: SidebarItem) {
        let index = outlineView.row(forItem: next)
        guard index >= 0 else { return }
        if let previous = keyboard.row, previous !== next { rowView(previous)?.hasKeyboardFocus = false }
        keyboard.row = next
        outlineView.scrollRowToVisible(index)
        rowView(next)?.hasKeyboardFocus = true
    }

    private func title(_ row: SidebarItem) -> String {
        guard let id = row.nodeID else { return "New Tab" }
        guard let browser, let node = browser.state.nodes[id] else { return "" }
        // Stored titles can be empty: the same fallback as the row makes a blank tab and a host findable.
        return NodeCellView.title(of: node, tab: browser.application.liveTabs[id]).text
    }

    func focus(item next: SidebarItem) {
        guard let window = outlineView.window else { return }
        if let id = next.nodeID, let index = favoritesGrid.tiles.firstIndex(where: { $0.nodeID == id }) {
            guard window.makeFirstResponder(favoritesGrid) else { return }
            favoritesGrid.moveFocus(by: index - favoritesGrid.focusedIndex)
        } else {
            guard window.makeFirstResponder(outlineView) else { return }
            setRow(next)
        }
        if let splitRow, next.nodeID == splitRow.lead {
            let names = splitRow.members.map { title(item(.node($0))) }
            announce("Split view: " + names.joined(separator: ", "))
        } else {
            announce(title(next))
        }
    }

    private func outlineItem(at index: Int) -> SidebarItem? {
        guard index >= 0, index < outlineView.numberOfRows,
              let row = outlineView.item(atRow: index) as? SidebarItem, row.section != .kept else { return nil }
        return row
    }

    private func step(_ delta: Int) {
        let tiles = favoritesGrid.tiles
        if favoritesGrid.hasKeyboard {
            let index = favoritesGrid.focusedIndex + delta * FavoritesGridView.columns
            guard index >= 0 else { return }
            let lastRow = (tiles.count - 1) / FavoritesGridView.columns
            if index / FavoritesGridView.columns <= lastRow { focus(item: item(.node(tiles[min(index, tiles.count - 1)].nodeID))) }
            else if let first = outlineItem(at: 1) { focus(item: first) }
            return
        }
        guard let row = keyboard.row else { return }
        let index = outlineView.row(forItem: row) + delta
        if let next = outlineItem(at: index) { focus(item: next) }
        else if index == 0, let last = tiles.last { focus(item: item(.node(last.nodeID))) }
    }

    private func horizontal(_ delta: Int) {
        if favoritesGrid.hasKeyboard {
            let index = favoritesGrid.focusedIndex + delta
            if favoritesGrid.tiles.indices.contains(index) { focus(item: item(.node(favoritesGrid.tiles[index].nodeID))) }
            return
        }
        guard let browser, let row = keyboard.row, let id = row.nodeID, let node = browser.state.nodes[id] else { return }
        if node.kind == .folder, node.isExpanded != (delta > 0) {
            browser.setFolder(id, expanded: delta > 0)
        } else if delta > 0, node.kind == .folder, let child = children(of: row).first {
            focus(item: child)
        } else if delta < 0, let parent = node.parentID {
            focus(item: item(.node(parent)))
        }
    }

    private func activateRing(stay: Bool) {
        guard let browser, let row = ring else { return }
        if row.section == .temporary { return newTab() }
        guard let id = ringTarget, let node = browser.state.nodes[id] else { return }
        if node.kind == .folder { return browser.setFolder(id, expanded: !node.isExpanded) }
        endChoosing()
        browser.select(node: id)
        if stay { focus(item: row) } else { returnToPage() }
    }

    private func typeAhead(_ letters: String, time: TimeInterval) {
        let rows = favoritesGrid.tiles.map { item(.node($0.nodeID)) } + (0..<outlineView.numberOfRows).compactMap(outlineItem(at:))
        guard let current = ring, let index = rows.firstIndex(of: current) else { return }
        let prefix = time - keyboard.lastTyped < NSEvent.doubleClickInterval ? keyboard.prefix : ""
        let query = prefix + letters
        let following = rows[(index + 1)...] + rows[...index]
        func match(_ row: SidebarItem, _ text: String) -> Bool {
            title(row).range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        if !prefix.isEmpty, match(current, query) {
            keyboard.prefix = query
        } else if let next = following.first(where: { match($0, query) }) {
            focus(item: next)
            keyboard.prefix = query
        } else if let next = following.first(where: { match($0, letters) }) {
            focus(item: next)
            keyboard.prefix = letters
        }
        keyboard.lastTyped = time
    }

    private func showRingMenu() {
        if favoritesGrid.hasKeyboard {
            guard favoritesGrid.tiles.indices.contains(favoritesGrid.focusedIndex) else { return }
            let tile = favoritesGrid.tiles[favoritesGrid.focusedIndex]
            if let menu = favoritesGrid.menu(for: tile) { presentKeyboardMenu(menu, tile) }
        } else if let row = keyboard.row {
            let menu = NSMenu()
            populate(menu, for: row, at: nil)
            let index = outlineView.row(forItem: row)
            if index >= 0, let anchor = outlineView.rowView(atRow: index, makeIfNecessary: true) {
                presentKeyboardMenu(menu, anchor)
            }
        }
    }

    private func vertical(_ delta: Int, extend: Bool) {
        guard extend, let id = ring?.nodeID, isChoosable(id) else {
            endChoosing()
            return step(delta)
        }
        var index = row(of: id) + delta
        while index >= 0, index < outlineView.numberOfRows {
            if let target = outlineItem(at: index), let reached = target.nodeID, isChoosable(reached) {
                extendRange(from: id, to: reached)
                focus(item: target)
                return
            }
            index += delta
        }
    }

    private enum ListKey: UInt16 {
        case down = 125, up = 126, left = 123, right = 124, home = 115, end = 119
        case carriageReturn = 36, enter = 76, space = 49, escape = 53
    }

    func handleListKey(_ event: NSEvent) -> Bool {
        guard hasListKeyboard else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = ListKey(rawValue: event.keyCode)
        let menu = flags == .control && key == .carriageReturn
        guard flags.isEmpty || flags == .shift || menu else { return false }
        if let letters = event.charactersIgnoringModifiers, !letters.isEmpty, letters.allSatisfy(\.isLetter) {
            if ring == nil { beginListFocus() }
            endChoosing()
            typeAhead(letters, time: event.timestamp)
            return true
        }
        guard let key else { return false }
        if ring == nil { beginListFocus() }
        keyboard.prefix = ""
        switch key {
        case .up, .down: vertical(key == .down ? 1 : -1, extend: flags == .shift)
        case .left, .right:
            endChoosing()
            horizontal(key == .right ? 1 : -1)
        case .home:
            endChoosing()
            if let first = favoritesGrid.tiles.first { focus(item: item(.node(first.nodeID))) }
            else if let first = outlineItem(at: 1) { focus(item: first) }
        case .end:
            endChoosing()
            if let last = outlineItem(at: outlineView.numberOfRows - 1) { focus(item: last) }
        case .carriageReturn where menu: showRingMenu()
        case .carriageReturn, .enter: activateRing(stay: false)
        case .space: activateRing(stay: true)
        case .escape:
            returnToPage()
            browser?.fullScreenPage?.leaveFullScreen()
        }
        return true
    }
}

extension SidebarViewController: NSMenuItemValidation {
    /// The window names Undo after the typing it would take back and leaves that name on the item, so the sidebar
    /// names its own.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(undo(_:)) else { return true }
        let canUndo = browser?.changedSinceClose != true
        item.title = canUndo ? "Undo Close Tab" : "Undo"
        return canUndo
    }
}
