// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The rows a chosen row's menu item acts on, in sidebar order.
struct ChosenRows {
    var ids: [NodeID]
}

/// Where a chosen row's Move to Space or Move to Folder item moves the chosen rows.
struct ChosenMoveTarget {
    var ids: [NodeID]
    var space: SpaceID? = nil
    var folder: NodeID? = nil
}

/// Commands on several sidebar rows chosen together with ⌘-click and ⇧-click, as in Arc: close, keep or unkeep, move
/// to a space or a folder, a new folder with them, a split view of them, and copying their links. Each is one store
/// commit. From the menu bar they act on the chosen rows while several are chosen; a chosen row's menu offers them
/// with the count.
extension BrowserWindowController {
    /// The pages of the rows chosen together, in sidebar order; empty while one row is selected.
    var chosenNodes: [NodeID] { sidebar.chosenNodes }

    /// The rows a command acts on together: a chosen row's menu item's, else, for an item of the menu bar or the
    /// launcher, the chosen rows while there are several. Nil when the command acts on one node.
    func chosenTargets(_ sender: Any?) -> [NodeID]? {
        let represented = (sender as? NSMenuItem)?.representedObject
        if let chosen = represented as? ChosenRows { return chosen.ids }
        guard represented == nil else { return nil }
        let chosen = chosenNodes
        return chosen.count > 1 ? chosen : nil
    }

    private func pages(_ ids: [NodeID]) -> [Node] {
        ids.compactMap { state.nodes[$0] }.filter { $0.kind.isPage }
    }

    // MARK: Close

    /// ⌘W on chosen rows: in one commit, temporary tabs are archived as Close Tab archives them (an untouched blank
    /// one is removed) and kept tabs and apps are closed, keeping their rows and going back to their home pages.
    /// Archived tabs get Clear's "Archived N tabs" notice, whose Undo puts them back in their places. When the
    /// shown page closes, the next page not closed is shown. Returns how many tabs it archived.
    @discardableResult
    func closeChosen(_ ids: [NodeID]) -> Int {
        let space = spaceID
        let closing = pages(ids)
        guard !closing.isEmpty else { return 0 }
        let closingIDs = Set(closing.map(\.id))
        let order = state.children(of: .temporary(space)).map(\.id)
        let archived = closing.filter { $0.container == .temporary(space) && !BrowserTab.isBlankURL($0.url) }
        let places = archived.compactMap { tab in order.firstIndex(of: tab.id).map { (id: tab.id, index: $0) } }
        let split = state.splitViews[space].flatMap { split in closing.contains { split.contains($0.id) } ? split : nil }
        let next = selectedNodeID.map(closingIDs.contains) == true ? pageAfterClosing(closingIDs) : nil
        var commands: [Command] = []
        for node in closing {
            if node.container == .temporary(space), BrowserTab.isBlankURL(node.url) {
                commands.append(.deleteNode(node.id))
            } else {
                // Read before the page closes: the home page's title may be in its history.
                if let reset = homeReset(of: node.id) { commands.append(reset) }
                commands.append(.closeTab(node.id))
            }
        }
        // The page shown next is activated in the same commit, so closing them all stays one change.
        if let next { commands.append(.activate(next)) }
        // Saved before the commit, which removes the nodes the history is saved on.
        application.prepareToClose(closing.map(\.id))
        guard application.perform(commands, in: self) != nil else { return 0 }
        sidebar.endChoosing()
        if let next, state.nodes[next] != nil { select(node: next, activate: false, staged: application.holdsRestore) }
        guard !places.isEmpty else { return 0 }
        let text = places.count == 1 ? "Archived 1 tab" : "Archived \(places.count) tabs"
        sidebar.showNotice(text, style: .info, duration: Self.clearUndoDuration,
                           action: NoticeView.Action(title: "Undo") { [weak self] in
                               self?.undoClear(places, in: space, split: split)
                           })
        return places.count
    }

    /// The page to show once the shown one closes with others: the next one in sidebar order that stays, else the
    /// one before.
    private func pageAfterClosing(_ closing: Set<NodeID>) -> NodeID? {
        let order = leafOrder
        guard let selectedNodeID, let index = order.firstIndex(of: selectedNodeID) else { return nil }
        return order[index...].first { !closing.contains($0) } ?? order[..<index].last { !closing.contains($0) }
    }

    // MARK: Keep

    /// Whether ⌘D on these rows keeps them (any is a temporary tab) or unkeeps them (all are kept tabs), and the
    /// tabs it acts on.
    private func keepChoice(_ ids: [NodeID]) -> (keeps: Bool, tabs: [Node]) {
        let tabs = ids.compactMap { state.nodes[$0] }.filter { $0.kind == .tab }
        let temporary = tabs.filter { !$0.isKept }
        return temporary.isEmpty ? (false, tabs) : (true, temporary)
    }

    /// ⌘D on chosen rows, in one commit: with any temporary tab among them, every temporary one is kept, at the end
    /// of the kept items in their order; otherwise every kept one goes to the top of the Tabs list, in their order.
    func keepChosen(_ ids: [NodeID]) {
        let (keeps, tabs) = keepChoice(ids)
        guard !tabs.isEmpty else { return }
        // Each unkept tab goes to the top of the list, so the last goes first.
        let commands: [Command] = keeps ? tabs.map { .keepTab($0.id) } : tabs.reversed().map { .unkeepTab($0.id, into: spaceID) }
        application.perform(commands, in: self)
        sidebar.selectCurrentRow()
    }

    // MARK: Moves

    /// Move to Space on chosen rows: kept items go to the end of its profile's kept items and tabs to the top of its
    /// Tabs list, each group in its order, in one commit (asking first when that is another profile).
    func moveChosen(_ ids: [NodeID], toSpace space: SpaceID) {
        guard let profile = state.spaces[space]?.profileID else { return }
        let nodes = ids.compactMap { state.nodes[$0] }
        let kept = nodes.filter(\.container.isKept).map(\.id), temporary = nodes.filter { !$0.container.isKept }.map(\.id)
        guard application.performWithConsent(in: self, { _, consent in
            (kept.isEmpty ? [] : [.move(kept, to: Location(.kept(profile)), crossProfile: consent)])
                + (temporary.isEmpty ? [] : [.move(temporary, to: Location(.temporary(space), index: 0), crossProfile: consent)])
        }) != nil else { return }
        announceMoveAway(ids, to: Location(kept.isEmpty ? .temporary(space) : .kept(profile)))
    }

    /// Move to Folder on chosen rows: all of them, in their order, to the end of a kept folder (or of the kept
    /// items), in one commit. Temporary tabs become kept there.
    func moveChosen(_ ids: [NodeID], toFolder folder: NodeID?) {
        moveNodes(ids, to: Location(.kept(profileID), parent: folder), takeSelection: false)
        if let folder, state.nodes[folder]?.isExpanded == false { setFolder(folder, expanded: true) }
    }

    /// New Folder with Selection (⌥⌘G): a new folder at the first chosen kept item's place (or at the end of the kept
    /// items) holding all the chosen rows in their order, in one commit, then named in its row.
    func groupChosen(_ ids: [NodeID]) {
        let nodes = ids.compactMap { state.nodes[$0] }
        guard !nodes.isEmpty else { return }
        let folder = NodeID()
        let location = nodes.first { $0.container == .kept(profileID) }
            .map { Location($0.container, parent: $0.parentID, index: $0.position) } ?? Location(.kept(profileID))
        guard application.perform([.createFolder(id: folder, title: "New Folder", at: location),
                                   .move(nodes.map(\.id), to: Location(.kept(profileID), parent: folder))], in: self) != nil else { return }
        reveal(folder)
        sidebar.beginRename(folder)
    }

    // MARK: Split view

    /// The split view Open in Split View makes of chosen rows: their pages in sidebar order, when there are two to
    /// four and the space can show them together.
    func chosenSplit(_ ids: [NodeID]) -> SplitView? {
        let members = pages(ids).filter { !($0.kind == .webApp && $0.displayMode == .window) }.map(\.id)
        guard members.count == ids.count, (2...SplitView.maximumPages).contains(members.count) else { return nil }
        let split = SplitView(members: members)
        return state.splitViewProblem(split, in: spaceID) == nil ? split : nil
    }

    /// Open in Split View on two to four chosen rows: they become the space's split, in one commit, with the shown
    /// page keeping the keyboard.
    func splitChosen(_ ids: [NodeID]) {
        guard let split = chosenSplit(ids) else { return }
        if pendingPane != nil { cancelPendingPane() }
        let focus = selectedNodeID.flatMap { split.contains($0) ? $0 : nil } ?? split.members[0]
        sidebar.endChoosing()
        _ = addPane(focus, to: split)
    }

    // MARK: Links

    /// Copy Links: the chosen pages' addresses without tracking parameters (`CleanLink`), one per line, or their
    /// Markdown links with `markdown`. Pages with no address, such as a blank tab, are left out. Returns the text copied.
    @discardableResult
    func copyChosenLinks(_ ids: [NodeID], markdown: Bool) -> String? {
        let links = ids.compactMap { commandedPage(row: $0) }.map { markdown ? $0.markdown : CleanLink.cleaned($0.link) }
        guard !links.isEmpty else { return nil }
        let text = links.joined(separator: "\n")
        application.pasteboard.declareTypes([.string], owner: nil)
        application.pasteboard.setString(text, forType: .string)
        return text
    }

    // MARK: Menus

    private func chosenItem(_ title: String, _ action: Selector, _ object: Any) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = object
        return item
    }

    private static func tabs(_ count: Int) -> String { count == 1 ? "1 Tab" : "\(count) Tabs" }

    /// The menu of a chosen row: every item acts on all the chosen rows and says how many.
    func contextMenuItems(forChosen ids: [NodeID]) -> [NSMenuItem] {
        guard ids.count > 1 else { return ids.first.map(contextMenuItems(for:)) ?? [] }
        let chosen = ChosenRows(ids: ids)
        let count = Self.tabs(ids.count)
        var items: [NSMenuItem] = []
        let (keeps, tabs) = keepChoice(ids)
        if !tabs.isEmpty {
            items.append(chosenItem("\(keeps ? "Keep" : "Unkeep") \(Self.tabs(tabs.count))", #selector(toggleKeepAction(_:)), chosen))
        }
        if chosenSplit(ids) != nil {
            items.append(chosenItem("Open \(count) in Split View", #selector(openInSplitView(_:)), chosen))
        }
        let links = ids.filter { commandedPage(row: $0) != nil }.count
        if links > 0 {
            let title = links == 1 ? "Copy Link" : "Copy \(links) Links"
            items.append(chosenItem(title, #selector(copyLink(_:)), chosen))
            let markdown = chosenItem(title + " as Markdown", #selector(copyLinkAsMarkdown(_:)), chosen)
            markdown.isAlternate = true
            markdown.keyEquivalentModifierMask = [.option]
            items.append(markdown)
        }
        items.append(.separator())
        // Sometimes there is nowhere to move them, and an empty submenu would slip past a private window's filter. An
        // easel's pictures live in its profile's folder, and every space of that profile shows it already.
        let toSpace = moveChosenToSpaceMenu(ids, title: "Move \(count) to Space")
        if !ids.contains(where: { state.nodes[$0]?.kind == .easel }),
           toSpace.submenu?.items.contains(where: { $0.action != nil }) == true { items.append(toSpace) }
        items.append(moveChosenToFolderMenu(ids, title: "Move \(count) to Folder"))
        items.append(chosenItem("New Folder with \(count)", #selector(groupAction(_:)), chosen))
        items.append(.separator())
        items.append(chosenItem("Close \(count)", #selector(closeNodeAction(_:)), chosen))
        return offeredHere(items)
    }

    private func moveChosenToSpaceMenu(_ ids: [NodeID], title: String) -> NSMenuItem {
        let menu = NSMenu()
        // Kept items and favorites are in every space of this profile already.
        let hasKept = ids.contains { state.nodes[$0]?.isKept == true }
        for profile in state.orderedProfiles where !(hasKept && profile.id == profileID) {
            if state.profiles.count > 1 {
                let header = NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            for space in state.spaces(in: profile.id) where space.id != spaceID {
                let entry = chosenItem(space.name, #selector(moveChosenToSpaceAction(_:)), ChosenMoveTarget(ids: ids, space: space.id))
                entry.image = Theme.spaceIcon(space.icon, name: space.name, size: 12, color: NSColor(space.settings.accent))
                entry.indentationLevel = state.profiles.count > 1 ? 1 : 0
                menu.addItem(entry)
            }
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    private func moveChosenToFolderMenu(_ ids: [NodeID], title: String) -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(chosenItem("Kept (top level)", #selector(moveChosenToFolderAction(_:)), ChosenMoveTarget(ids: ids)))
        func add(_ nodes: [Node], depth: Int) {
            for node in nodes where node.kind == .folder {
                let entry = chosenItem(node.title, #selector(moveChosenToFolderAction(_:)), ChosenMoveTarget(ids: ids, folder: node.id))
                entry.indentationLevel = depth + 1
                menu.addItem(entry)
                add(state.children(ofFolder: node.id), depth: depth + 1)
            }
        }
        add(state.children(of: .kept(profileID)), depth: 0)
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    @objc func moveChosenToSpaceAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ChosenMoveTarget, let space = target.space else { return }
        moveChosen(target.ids, toSpace: space)
    }

    @objc func moveChosenToFolderAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ChosenMoveTarget else { return }
        moveChosen(target.ids, toFolder: target.folder)
    }

    /// Runs a command on chosen rows, for the menu actions they share with one row. True when it did.
    func performOnChosen(_ action: Selector, _ sender: Any?) -> Bool {
        guard let ids = chosenTargets(sender) else { return false }
        switch action {
        case #selector(closeTab(_:)), #selector(closeNodeAction(_:)): closeChosen(ids)
        case #selector(toggleKeepAction(_:)): keepChosen(ids)
        case #selector(groupAction(_:)): groupChosen(ids)
        case #selector(openInSplitView(_:)): splitChosen(ids)
        case #selector(copyLink(_:)): copyChosenLinks(ids, markdown: false)
        case #selector(copyLinkAsMarkdown(_:)): copyChosenLinks(ids, markdown: true)
        default: return false
        }
        return true
    }

    /// Whether a command on chosen rows can run now, retitling the menu bar's item with the count; nil when the item
    /// acts on one node. The menu bar's items get their own titles back once one row is selected.
    func validateChosenCommand(_ item: NSMenuItem) -> Bool? {
        guard let action = item.action else { return nil }
        let ids = chosenTargets(item)
        let isMenuBar = item.representedObject == nil && !SpaceBar.isCreationEntry(item)
        let count = ids.map { Self.tabs($0.count) }
        func title(_ several: String, _ one: String) { if isMenuBar { item.title = ids == nil ? one : several } }
        switch action {
        case #selector(closeTab(_:)):
            // ⌘W closes an open Peek first, and the menu bar's item says so.
            if linkPeek?.isOpen == true, sidebar.ring == nil {
                if isMenuBar { item.title = "Close Peek" }
                return true
            }
            title("Close \(count ?? "")", "Close Tab")
            return ids.map { !pages($0).isEmpty }
        case #selector(closeNodeAction(_:)):
            return ids.map { !pages($0).isEmpty }
        case #selector(toggleKeepAction(_:)):
            guard let ids else { return nil }
            let (keeps, tabs) = keepChoice(ids)
            if isMenuBar { item.title = "\(keeps ? "Keep" : "Unkeep") \(Self.tabs(tabs.count))" }
            return !tabs.isEmpty
        case #selector(groupAction(_:)):
            title("New Folder with Selection", "New Folder with Item")
            return ids.map { !$0.isEmpty }
        case #selector(openInSplitView(_:)):
            title("Open \(count ?? "") in Split View", "Open in Split View")
            return ids.map { chosenSplit($0) != nil }
        case #selector(copyLink(_:)), #selector(copyLinkAsMarkdown(_:)):
            let markdown = action == #selector(copyLinkAsMarkdown(_:))
            let links = ids?.filter { commandedPage(row: $0) != nil }.count ?? 0
            let several = links == 1 ? "Copy Link" : "Copy \(links) Links"
            title(several + (markdown ? " as Markdown" : ""), markdown ? "Copy Link as Markdown" : "Copy Link")
            return ids.map { _ in links > 0 }
        default:
            return nil
        }
    }
}
