// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Organization commands. Every drag in the sidebar has a menu and keyboard twin here, and
/// all of them go through the same validated core commands.
extension BrowserWindowController {
    // MARK: Moves

    /// The moves that take the easels out of the folders among `ids` before those folders are deleted, or moved
    /// to another profile (`destination`), where an easel cannot follow: each goes to where its folder was. A
    /// folder shows no row for an easel it holds, so nothing done to the folder may delete one unseen.
    func commandsLeavingEaselsBehind(_ ids: [NodeID], movingTo destination: Location? = nil) -> [Command] {
        let target = destination.flatMap { state.profileID(of: $0.container) }
        return ids.compactMap { id -> Command? in
            guard let root = state.nodes[id], root.kind == .folder,
                  !ids.contains(where: { $0 != id && state.isSelfOrAncestor($0, of: id) }) else { return nil }
            if destination != nil, target == state.profileID(of: root.container) { return nil }
            let easels = state.subtree(of: id).filter { hidesEasel($0) }.map(\.id)
            guard !easels.isEmpty else { return nil }
            return .move(easels, to: Location(root.container, parent: root.parentID, index: root.position))
        }
    }

    /// The commands that move `ids` to `location`. A one-space folder that ends at the top level shows only in `sent`,
    /// the space whose button or name it was sent to, or in this window's space, whose list took it. One sent to another
    /// space of its own profile keeps its place, for when it shows in every space again.
    private func moveCommands(_ ids: [NodeID], to location: Location, sent: SpaceID?, consent: CrossProfileConsent) -> [Command] {
        var folders: [NodeID] = []
        if case .kept = location.container, location.parent == nil { folders = ids.filter { state.folderSpaces[$0] != nil } }
        let moved = sent == nil ? ids : ids.filter { !folders.contains($0) || state.nodes[$0]?.container != location.container }
        return commandsLeavingEaselsBehind(ids, movingTo: location)
            + (moved.isEmpty ? [] : [.move(moved, to: location, crossProfile: consent)])
            + folders.map { .setFolderSpace($0, sent ?? spaceID) }
    }

    /// Dry-runs a move against the current state: the cross-profile notice it would need, or
    /// why it is refused. Used for live drag feedback; nothing changes.
    func validateMove(_ ids: [NodeID], to location: Location, sent: SpaceID? = nil) -> Result<CrossProfileNotice?, CoreError> {
        do {
            let notice = try state.crossProfileNotice(moving: ids, to: location)
            _ = try state.applying(moveCommands(ids, to: location, sent: sent, consent: .confirmed), now: Date())
            return .success(notice)
        } catch {
            return .failure(error)
        }
    }

    /// Moves nodes, asking first when they would change profile. A page moved within its
    /// profile keeps its live web view; `takeSelection` shows the moved tab in this window. `sent` is the space they
    /// were sent to by its button or name.
    @discardableResult
    func moveNodes(_ ids: [NodeID], to location: Location, takeSelection: Bool, sent: SpaceID? = nil) -> Bool {
        let wasSelectedHere = ids.contains { $0 == selectedNodeID }
        guard application.performWithConsent(in: self, { _, consent in
            moveCommands(ids, to: location, sent: sent, consent: consent)
        }) != nil else { return false }
        // Rows moved together keep the page shown among them; a drag from another window shows the first.
        let shown = wasSelectedHere && !takeSelection ? selectedNodeID : ids.first(where: { state.nodes[$0]?.kind != .folder })
        if takeSelection || wasSelectedHere, let shown, let node = state.nodes[shown], isVisible(node) {
            select(node: shown)
        }
        if case .favorites = location.container {
            for id in ids { if let tab = application.liveTabs[id] { application.discoverFavoriteIcon(of: tab) } }
        }
        announceMoveAway(ids, to: location)
        return true
    }

    /// Items moved to another space or profile leave this window's sidebar without a trace, so a short
    /// notice (also read by VoiceOver) says where they went. Moves the sidebar shows need no words.
    func announceMoveAway(_ ids: [NodeID], to location: Location) {
        let moved = ids.compactMap { state.nodes[$0] }
        guard !moved.isEmpty, !moved.contains(where: isVisible) else { return }
        let destination: String
        switch location.container {
        case .temporary(let space): destination = state.spaces[space]?.name ?? "another space"
        case .kept where state.onlySpace(of: moved[0]) != nil:
            destination = state.onlySpace(of: moved[0]).flatMap { state.spaces[$0]?.name } ?? "another space"
        case .kept(let profile): destination = "the kept tabs of “\(state.profiles[profile]?.name ?? "another profile")”"
        case .favorites(let profile): destination = "the Favorites of “\(state.profiles[profile]?.name ?? "another profile")”"
        }
        let text = moved.count == 1 ? "“\(moved[0].displayTitle)” moved to \(destination)." : "\(moved.count) items moved to \(destination)."
        sidebar.showNotice(text, style: .info, duration: 3)
        NSAccessibility.post(element: sidebar.noticeView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func openDroppedURL(_ url: URL, at location: Location) -> Bool {
        let id = NodeID()
        application.noteRequestedURL(url, for: id)
        guard application.perform([.openTab(id: id, url: url, title: "", at: location)], in: self) != nil else { return false }
        noteChangeWithoutUndo()
        select(node: id)
        return true
    }

    func setFolder(_ id: NodeID, expanded: Bool) {
        application.perform([.setFolderExpanded(id, expanded)], in: self)
    }

    func rename(_ id: NodeID, to text: String) {
        // A rename ended as it began, as a double click and a click away leave one, would pin the page's title, and
        // count as a change ⌘Z cannot take back.
        guard let node = state.nodes[id], text != node.displayTitle else { return }
        let command: Command = node.kind == .folder ? .renameFolder(id, title: text) : .setCustomTitle(id, text)
        if application.perform([command], in: self) == nil { sidebar.reload() }
    }

    // MARK: Targets

    /// Only organization commands follow keyboard navigation. In particular, a nil ring target
    /// on New Tab is not permission to act on the shown page.
    private static let ringActions: Set<Selector> = [
        #selector(closeTab(_:)), #selector(toggleKeepAction(_:)), #selector(toggleFavoriteAction(_:)),
        #selector(renameAction(_:)), #selector(groupAction(_:)), #selector(copyLink(_:)),
        #selector(moveTabUp(_:)), #selector(moveTabDown(_:)), #selector(indentNodeAction(_:)), #selector(outdentNodeAction(_:)),
    ]

    /// Explicit context menu targets take precedence over the ring and the shown page.
    func targetNode(_ sender: Any?) -> NodeID? {
        if let id = (sender as? NSMenuItem)?.representedObject as? NodeID { return id }
        if let action = (sender as? NSMenuItem)?.action, Self.ringActions.contains(action), sidebar.ring != nil {
            return sidebar.ringTarget
        }
        return selectedNodeID
    }

    /// Kept siblings as this window's rows show them: without another space's folders, and this space's own last.
    func inRowOrder(_ siblings: [Node]) -> [Node] {
        siblings.filter { state.folderSpaces[$0.id].map { $0 == spaceID } ?? true }
            .sorted { SidebarViewController.rowPosition(of: $0, in: state) < SidebarViewController.rowPosition(of: $1, in: state) }
    }

    /// The rows beside a node's own in order, with its index among them.
    private func siblings(of id: NodeID) -> (nodes: [Node], index: Int)? {
        guard let node = state.nodes[id] else { return nil }
        let nodes = inRowOrder(state.children(of: node.container, parent: node.parentID)).filter { !hidesEasel($0) }
        return nodes.firstIndex { $0.id == id }.map { (nodes, $0) }
    }

    // MARK: Keyboard twins of drag and drop

    /// Moves the node one place up or down among its siblings. One-space folders stay below the shared rows.
    func moveNode(_ id: NodeID, by offset: Int) {
        guard let node = state.nodes[id], let (nodes, index) = siblings(of: id) else { return }
        let target = index + offset
        guard target >= 0, target < nodes.count, state.folderSpaces[nodes[target].id] == state.folderSpaces[id] else { return }
        // Indexes count the moved node, as an outline drop does. The place is the row's own, not its index among
        // the rows: an easel, which has no row, may sit between the two.
        moveNodes([id], to: Location(node.container, parent: node.parentID, index: nodes[target].position + (offset > 0 ? 1 : 0)),
                  takeSelection: false)
        // Moved past the list's edge from the keyboard, the shown page's row stays in sight.
        if id == selectedNodeID { sidebar.selectCurrentRow(revealing: true) }
    }

    /// Moves the node into the folder just above it.
    func indentNode(_ id: NodeID) {
        guard let (nodes, index) = siblings(of: id), index > 0, nodes[index - 1].kind == .folder else {
            sidebar.showNotice("Put a folder above this item to move it in.", style: .info)
            return
        }
        let folder = nodes[index - 1]
        let follows = sidebar.ringTarget == id
        moveNodes([id], to: Location(folder.container, parent: folder.id), takeSelection: false)
        if !folder.isExpanded { setFolder(folder.id, expanded: true) }
        if follows { sidebar.focus(item: sidebar.item(.node(id))) }
    }

    /// Moves the node out of its folder, just below that folder, or out of a one-space folder to the end of the shared
    /// rows above it.
    func outdentNode(_ id: NodeID) {
        guard let node = state.nodes[id], let parentID = node.parentID, let parent = state.nodes[parentID] else { return }
        let index = state.folderSpaces[parentID] == nil ? parent.position + 1 : nil
        moveNodes([id], to: Location(parent.container, parent: parent.parentID, index: index), takeSelection: false)
    }

    func toggleKeep(_ id: NodeID) {
        guard let node = state.nodes[id], node.kind == .tab else { return }
        if node.isKept {
            application.perform([.unkeepTab(id, into: spaceID)], in: self)
        } else {
            application.perform([.keepTab(id)], in: self)
        }
        if id == selectedNodeID { sidebar.selectCurrentRow() }
    }

    func toggleFavorite(_ id: NodeID) {
        guard let node = state.nodes[id], node.kind.isPage else { return }
        if case .favorites = node.container {
            moveNodes([id], to: Location(.kept(profileID)), takeSelection: false)
        } else {
            moveNodes([id], to: Location(.favorites(profileID)), takeSelection: false)
        }
    }

    /// Puts a node into a new folder at its place (kept items) or at the end of the kept items. A new folder around a
    /// one-space folder shows only there too.
    func groupInNewFolder(_ id: NodeID) {
        guard let node = state.nodes[id] else { return }
        let folder = NodeID()
        let location = node.container == .kept(profileID)
            ? Location(node.container, parent: node.parentID, index: node.position)
            : Location(.kept(profileID))
        guard application.perform([.createFolder(id: folder, title: "New Folder", at: location),
                                   .move([id], to: Location(location.container, parent: folder)),
                                   .setFolderSpace(folder, state.folderSpaces[id])], in: self) != nil else { return }
        reveal(folder)
        sidebar.beginRename(folder)
    }

    /// Whether deleting a kept item asks first: only when it would lose a web app or an easel for good.
    private func deletingAsks(_ id: NodeID) -> Bool {
        state.subtree(of: id).contains { $0.kind == .webApp || ($0.kind == .easel && !hidesEasel($0)) }
    }

    /// Deletes a kept tab, a favorite or a folder. Its kept tabs go to the archive, each at its home page, and a notice
    /// offers Undo (`KeptDeletion`).
    func deleteNode(_ id: NodeID) {
        guard let node = state.nodes[id], let deletion = KeptDeletion(of: id, in: state) else { return }
        let tabs = deletion.tabs, asks = deletingAsks(id)
        let left = commandsLeavingEaselsBehind([id])
        // Read before the pages close: a home page's title may be in its page's history.
        let resets = tabs.compactMap { homeReset(of: $0) }
        guard application.performWithConsent(in: self, discarding: node.displayTitle, deleting: deletion, { discard, _ in
            // Only once nothing is left to ask, so Cancel leaves a playing page playing.
            if discard || !asks { application.prepareToClose(tabs) }
            return left + deletion.commands(homeResets: resets, into: spaceID, discardKeptItems: discard)
        }) != nil, !tabs.isEmpty else { return }
        offerUndoOfLastClose()
    }

    /// Whether the × on a row deletes it (`deleteNode`): a kept tab whose page is closed has nothing left to close, unless
    /// it is in the split view shown as one row, which the × takes it out of.
    func closeButtonDeletes(_ node: Node) -> Bool {
        node.kind == .tab && node.isKept && application.liveTabs[node.id] == nil && splitPosition(of: node.id) == nil
    }

    // MARK: Spaces and profiles

    func createSpace(in profile: ProfileID, name: String? = nil) -> SpaceID? {
        let spaces = state.spaces(in: profile)
        let id = SpaceID()
        let settings = Theme.newSpaceSettings(at: spaces.count)
        // The loon stays Home's: a new space starts with one of the other pictures.
        let symbols = Theme.spaceSymbols.filter { $0 != Space.homeIcon }
        let icon = symbols[(spaces.count + 1) % symbols.count]
        let name = name ?? "Space \(spaces.count + 1)"
        guard application.perform([.createSpace(id: id, profileID: profile, name: name, icon: icon, settings: settings)],
                                  in: self) != nil else { return nil }
        return id
    }

    func deleteSpace(_ id: SpaceID) {
        guard state.spaces[id] != nil else { return }
        application.perform([.deleteSpace(id)], in: self)
    }

    func moveSpace(_ id: SpaceID, by offset: Int) {
        guard let space = state.spaces[id] else { return }
        let count = state.spaces(in: space.profileID).count
        let target = space.position + offset
        guard target >= 0, target < count else { return }
        application.perform([.moveSpace(id, toIndex: target)], in: self)
    }

    /// `engine` draws every page of the profile for its whole life.
    func createProfile(engine: BrowserEngine = .webkit) -> ProfileID? {
        let id = ProfileID()
        let first = SpaceID()
        let name = "Profile \(state.profiles.count + 1)"
        guard application.perform([.createProfile(id: id, name: name, firstSpaceID: first, firstSpaceName: Space.homeName,
                                                  engine: engine),
                                   .setSpaceIcon(first, icon: Space.homeIcon),
                                   .selectProfile(id)], in: self) != nil else { return nil }
        show(space: first)
        return id
    }

    func deleteProfile(_ id: ProfileID) {
        guard let profile = state.profiles[id] else { return }
        guard state.profiles.count > 1 else {
            sidebar.showNotice("The last profile can’t be deleted.")
            return
        }
        let confirmation = Confirmation(
            kind: .deleteProfile, title: "Delete the “\(profile.name)” profile?",
            message: "Its spaces, kept tabs, web apps and extensions will be removed from this Mac, along with site data (cookies and sign-ins), passkeys, saved passwords and the website storage its extensions kept. Some system records of its extensions, such as remembered permissions, may remain. A download that is already running may still finish saving to your download folder. This can’t be undone.",
            confirmTitle: "Delete Profile", isDestructive: true)
        guard application.confirm(confirmation, in: self) else { return }
        application.perform([.deleteProfile(id, discardKeptItems: true)], in: self)
    }

    func moveProfile(_ id: ProfileID, by offset: Int) {
        guard let profile = state.profiles[id] else { return }
        let target = profile.position + offset
        guard target >= 0, target < state.profiles.count else { return }
        application.perform([.moveProfile(id, toIndex: target)], in: self)
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector, _ object: Any? = nil, key: String = "",
                      modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        item.target = self
        item.representedObject = object
        return item
    }

    /// What a private window does not offer, in menus and context menus alike: everything that would keep a page or
    /// reach the library (keep, favorites, folders, web apps, easels, spaces, profiles, the archive, Arc import).
    static let refusedInPrivateWindow: Set<Selector> = [
        #selector(toggleKeepAction(_:)), #selector(toggleFavoriteAction(_:)), #selector(addAsWebAppAction(_:)),
        #selector(newWebApp(_:)), #selector(toggleDisplayModeAction(_:)), #selector(newFolder(_:)),
        #selector(groupAction(_:)), #selector(newSubfolderAction(_:)), #selector(ungroupAction(_:)),
        #selector(indentNodeAction(_:)), #selector(outdentNodeAction(_:)), #selector(deleteNodeAction(_:)),
        #selector(moveToSpaceAction(_:)), #selector(moveToFolderAction(_:)), #selector(toggleOnlyInThisSpaceAction(_:)),
        #selector(moveChosenToSpaceAction(_:)), #selector(moveChosenToFolderAction(_:)), #selector(goHomeAction(_:)), #selector(setHomeAction(_:)),
        #selector(newSpace(_:)), #selector(customizeSpace(_:)), #selector(customizeSpaceAction(_:)),
        #selector(selectNextSpace(_:)), #selector(selectPreviousSpace(_:)), #selector(selectSpaceByNumber(_:)),
        #selector(selectProfileAction(_:)), #selector(newProfile(_:)), #selector(renameProfileAction(_:)),
        #selector(importFromArc(_:)), #selector(importArcFolder(_:)), #selector(importBookmarks(_:)), #selector(showLibrary(_:)),
        #selector(showHistory(_:)), #selector(clearBrowsingData(_:)),
    ]

    /// `items` without what a private window does not offer, and without separators doubled or at an end: a group
    /// with nothing in it, such as a favorite's empty Move to Space group, leaves two in a row.
    func offeredHere(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var kept: [NSMenuItem] = []
        for item in items {
            if application.isPrivate {
                // Move to Space and Move to Folder are submenus of refused actions.
                if let action = item.action, Self.refusedInPrivateWindow.contains(action) { continue }
                if let submenu = item.submenu, submenu.items.contains(where: {
                    $0.action.map(Self.refusedInPrivateWindow.contains) ?? false }) { continue }
            }
            if item.isSeparatorItem, kept.last?.isSeparatorItem ?? true { continue }
            kept.append(item)
        }
        while kept.last?.isSeparatorItem == true { kept.removeLast() }
        return kept
    }

    func contextMenuItems(for id: NodeID) -> [NSMenuItem] {
        offeredHere(allContextMenuItems(for: id))
    }

    private func allContextMenuItems(for id: NodeID) -> [NSMenuItem] {
        guard let node = state.nodes[id] else { return [] }
        var items: [NSMenuItem] = []
        switch node.kind {
        case .folder:
            items.append(item(node.isExpanded ? "Collapse Folder" : "Expand Folder", #selector(toggleFolderAction(_:)), id))
            items.append(item("Rename Folder…", #selector(renameAction(_:)), id))
            items.append(item("New Folder Inside", #selector(newSubfolderAction(_:)), id))
            items.append(item("Ungroup", #selector(ungroupAction(_:)), id))
        case .easel:
            guard application.showsEasels else { return [] }
            items.append(item("Open", #selector(openNodeAction(_:)), id))
            items.append(item("Rename…", #selector(renameAction(_:)), id))
        case .tab, .webApp:
            if node.kind == .webApp {
                items.append(item("Open", #selector(openNodeAction(_:)), id))
                items.append(item(node.displayMode == .window ? "Open as Tab" : "Open in App Window",
                                  #selector(toggleDisplayModeAction(_:)), id))
            }
            if case .favorites = node.container {
                // Unkeep would be a second way out of the favorites, beside this one and Move to Space.
                items.append(item("Remove from Favorites", #selector(toggleFavoriteAction(_:)), id))
            } else {
                if node.kind == .tab {
                    items.append(item(node.isKept ? "Unkeep Tab" : "Keep Tab", #selector(toggleKeepAction(_:)), id))
                }
                items.append(item("Add to Favorites", #selector(toggleFavoriteAction(_:)), id))
            }
            items.append(item("Rename…", #selector(renameAction(_:)), id))
            if let tab = application.liveTabs[id], tab.hasPageView {
                items.append(item(tab.isMuted ? "Unmute Tab" : "Mute Tab", #selector(toggleMuteAction(_:)), id))
            }
            // At home both would do nothing.
            if node.isAwayFromHome {
                items.append(item("Go to Home Page", #selector(goHomeAction(_:)), id))
                items.append(item("Make This Page Its Home", #selector(setHomeAction(_:)), id))
            }
            if node.kind == .tab {
                items.append(item("Add Page as Web App", #selector(addAsWebAppAction(_:)), id))
            }
            items += pageCommandItems(for: id)
            if !(node.kind == .webApp && node.displayMode == .window) {
                items.append(.separator())
                if id == selectedNodeID {
                    // The empty-pane split, as Tabs > Open in Split View, and the chooser that names a tab at once; a split on
                    // screen holds the selected page, whose row has Close Split View below.
                    items.append(item(shownSplit == nil ? "Open in Split View" : "Add Pane to Split View", #selector(openInSplitView(_:)), id))
                    let picker = sidebarSplitMenu()
                    if let chooser = picker.items.first(where: { $0.identifier?.rawValue == "split.chooseTab" }) {
                        picker.removeItem(chooser)
                        items.append(chooser)
                    }
                }
                if let split = state.splitViews[spaceID], let index = split.position(of: id) {
                    items.append(item("Remove from Split View", #selector(removeFromSplitViewAction(_:)), id))
                    if split.members.count == 2 {
                        items.append(item("Swap Split Sides", #selector(swapSplitSides(_:)), id))
                    } else {
                        if index > 0 { items.append(item("Move Left in Split View", #selector(movePaneEarlier(_:)), id)) }
                        if index < split.members.count - 1 { items.append(item("Move Right in Split View", #selector(movePaneLater(_:)), id)) }
                    }
                    // The split shown as one row is separated into a row for each page; the pages stay open either way.
                    let isRow = sidebar.splitRow?.members.contains(id) == true
                    items.append(item(isRow ? "Separate Split" : "Close Split View", #selector(closeSplitView(_:)), id))
                } else if id != selectedNodeID {
                    // With a split on screen the page joins it; otherwise it opens one beside the selected page.
                    let joins = shownSplit.map { $0.members.count < SplitView.maximumPages } ?? false
                    items.append(item(joins ? "Add to Split View" : "Open in Split View", #selector(openInSplitView(_:)), id))
                }
            }
            if let tab = application.liveTabs[id], let extensionTab = tab.extensionTab,
               let extensionItems = tab.context.profile.extensions?.menuItems(for: extensionTab), !extensionItems.isEmpty {
                items.append(.separator())
                items += extensionItems
            }
        }
        items.append(.separator())
        if let toSpace = moveToSpaceMenu(for: id) { items.append(toSpace) }
        if node.container == .kept(profileID) {
            if let toFolder = moveToFolderMenu(for: id) { items.append(toFolder) }
            let own = state.folderSpaces[id] != nil
            if node.kind == .folder, node.parentID == nil, own || state.spaces(in: profileID).count > 1 {
                let only = item("Only in This Space", #selector(toggleOnlyInThisSpaceAction(_:)), id)
                only.state = own ? .on : .off
                items.append(only)
            }
            items.append(item("New Folder with Item", #selector(groupAction(_:)), id))
        }
        items.append(.separator())
        if node.kind.isPage {
            items.append(item(node.isKept ? "Close (Keeps Row)" : "Close Tab", #selector(closeNodeAction(_:)), id))
        }
        if node.isKept || node.kind == .folder {
            items.append(item(deletingAsks(id) ? "Delete…" : "Delete", #selector(deleteNodeAction(_:)), id))
        }
        return items
    }

    /// The menu of a section's place in the sidebar, or (nil) of the space below its rows.
    func contextMenuItems(for section: SidebarItem.Section?) -> [NSMenuItem] {
        offeredHere(allContextMenuItems(for: section))
    }

    private func allContextMenuItems(for section: SidebarItem.Section?) -> [NSMenuItem] {
        let own: [NSMenuItem] = switch section {
        case .favorites?: []
        case .kept?: [item("New Folder", #selector(newFolder(_:))), item("New Web App…", #selector(newWebApp(_:)))]
        case .temporary?: [item("New Tab", #selector(newTab(_:))), item("Clear Tabs", #selector(clearTabs(_:)))]
        case nil: [item("New Tab", #selector(newTab(_:))), item("New Folder", #selector(newFolder(_:))),
                   item("New Web App…", #selector(newWebApp(_:)))]
        }
        // A right-click on the sidebar is where people look for a way to edit the space, so every empty part offers it.
        let edit = item("Edit Space…", #selector(customizeSpace(_:)))
        return own.isEmpty ? [edit] : own + [.separator(), edit]
    }

    /// Every space of every profile; another profile's spaces need the cross-profile confirmation. A kept item or a
    /// favorite is in every space of its own profile already, so it lists the other profiles' alone, nil with none. A
    /// one-space folder and what it holds list their profile's other spaces too.
    private func moveToSpaceMenu(for id: NodeID) -> NSMenuItem? {
        // An easel's pictures live in its profile's folder, and in that profile it shows wherever the folder it is in does.
        guard let node = state.nodes[id], node.kind != .easel else { return nil }
        let menu = NSMenu()
        let only = node.isKept ? state.onlySpace(of: node) : nil
        let own = node.isKept && only == nil ? state.profileID(ofNode: id) : nil
        for profile in state.orderedProfiles where profile.id != own {
            if state.profiles.count > 1 {
                let header = NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            for space in state.spaces(in: profile.id) where space.id != only {
                let entry = item(space.name, #selector(moveToSpaceAction(_:)), MoveTarget(node: id, space: space.id))
                entry.image = Theme.spaceIcon(space.icon, name: space.name, size: 12, color: NSColor(space.settings.accent))
                entry.state = node.container.spaceID == space.id ? .on : .off
                entry.indentationLevel = state.profiles.count > 1 ? 1 : 0
                menu.addItem(entry)
            }
        }
        guard menu.numberOfItems > 0 else { return nil }
        let parent = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    /// Nil when the only place it could list is where the item already is.
    private func moveToFolderMenu(for id: NodeID) -> NSMenuItem? {
        let menu = NSMenu()
        let top = item("Kept (top level)", #selector(moveToFolderAction(_:)), MoveTarget(node: id, folder: nil))
        top.state = state.nodes[id]?.parentID == nil ? .on : .off
        menu.addItem(top)
        // Grouped in one pass: asking the store for each folder's children reads the whole library every time.
        let kept = Container.kept(profileID)
        let folders = Dictionary(grouping: state.nodes.values.filter { $0.kind == .folder && $0.container == kept }, by: \.parentID)
            .mapValues(inRowOrder)
        func add(_ parent: NodeID?, depth: Int) {
            // The item's own folders are skipped with everything in them: it cannot move into itself.
            for node in folders[parent] ?? [] where node.id != id {
                let entry = item(node.title, #selector(moveToFolderAction(_:)), MoveTarget(node: id, folder: node.id))
                entry.indentationLevel = depth + 1
                entry.state = state.nodes[id]?.parentID == node.id ? .on : .off
                menu.addItem(entry)
                add(node.id, depth: depth + 1)
            }
        }
        add(nil, depth: 0)
        guard menu.items.contains(where: { $0.state == .off }) else { return nil }
        let parent = NSMenuItem(title: "Move to Folder", action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    func profileMenuItems() -> [NSMenuItem] {
        // A private window's one profile is its own and has no name to show.
        guard !application.isPrivate else { return [] }
        var items: [NSMenuItem] = []
        for profile in state.orderedProfiles {
            let entry = item(profile.name, #selector(selectProfileAction(_:)), profile.id)
            entry.image = Theme.profileAvatar(profile, size: 14)
            entry.state = profile.id == profileID ? .on : .off
            items.append(entry)
        }
        items.append(.separator())
        items.append(item("New Profile", #selector(newProfile(_:))))
        items.append(item("Rename Profile…", #selector(renameProfileAction(_:))))
        items.append(item("Move Profile Up", #selector(moveProfileUpAction(_:)), profileID))
        items.append(item("Move Profile Down", #selector(moveProfileDownAction(_:)), profileID))
        items.append(item("Delete Profile…", #selector(deleteProfileAction(_:)), profileID))
        return items
    }

    func spaceMenu(for id: SpaceID) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Edit Space…", #selector(customizeSpaceAction(_:)), id))
        menu.addItem(item("Rename", #selector(renameSpaceAction(_:)), id))
        menu.addItem(.separator())
        menu.addItem(item("New Space", #selector(newSpace(_:))))
        menu.addItem(item("Move Left", #selector(moveSpaceLeftAction(_:)), id))
        menu.addItem(item("Move Right", #selector(moveSpaceRightAction(_:)), id))
        menu.addItem(.separator())
        menu.addItem(item("Delete Space", #selector(deleteSpaceAction(_:)), id))
        return menu
    }

    // MARK: Menu actions (also reached from the menu bar for the selected node)

    @objc func toggleKeepAction(_ sender: Any?) {
        if !performOnChosen(#selector(toggleKeepAction(_:)), sender) { targetNode(sender).map(toggleKeep) }
    }
    @objc func toggleFavoriteAction(_ sender: Any?) { targetNode(sender).map(toggleFavorite) }
    @objc func renameAction(_ sender: Any?) { targetNode(sender).map(sidebar.beginRename) }
    @objc func groupAction(_ sender: Any?) {
        if !performOnChosen(#selector(groupAction(_:)), sender) { targetNode(sender).map(groupInNewFolder) }
    }
    @objc func deleteNodeAction(_ sender: Any?) { targetNode(sender).map(deleteNode) }
    @objc func closeNodeAction(_ sender: Any?) {
        if !performOnChosen(#selector(closeNodeAction(_:)), sender) { targetNode(sender).map(closeNode) }
    }
    @objc func toggleMuteAction(_ sender: Any?) {
        guard let id = targetNode(sender), let tab = application.liveTabs[id] else { return }
        tab.setMuted(!tab.isMuted)
    }

    @objc func openNodeAction(_ sender: Any?) { targetNode(sender).map { select(node: $0) } }
    @objc func moveNodeUpAction(_ sender: Any?) { targetNode(sender).map { moveNode($0, by: -1) } }
    @objc func moveNodeDownAction(_ sender: Any?) { targetNode(sender).map { moveNode($0, by: 1) } }
    @objc func indentNodeAction(_ sender: Any?) { targetNode(sender).map(indentNode) }
    @objc func outdentNodeAction(_ sender: Any?) { targetNode(sender).map(outdentNode) }

    @objc func toggleFolderAction(_ sender: Any?) {
        guard let id = targetNode(sender), let node = state.nodes[id] else { return }
        setFolder(id, expanded: !node.isExpanded)
    }

    @objc func ungroupAction(_ sender: Any?) {
        guard let id = targetNode(sender) else { return }
        application.perform([.ungroupFolder(id)], in: self)
    }

    @objc func newSubfolderAction(_ sender: Any?) {
        guard let id = targetNode(sender), let folder = state.nodes[id], folder.kind == .folder else { return }
        let new = NodeID()
        guard application.perform([.createFolder(id: new, title: "New Folder", at: Location(folder.container, parent: id)),
                                   .setFolderExpanded(id, true)], in: self) != nil else { return }
        sidebar.beginRename(new)
    }

    /// A new folder, named inline, at the selection (`newFolderLocation`).
    @objc func newFolder(_ sender: Any?) {
        let id = NodeID()
        guard application.perform([.createFolder(id: id, title: "New Folder", at: newFolderLocation)], in: self) != nil
        else { return }
        // Its place may be inside a closed folder, where it has no row to be named in.
        reveal(id)
        sidebar.beginRename(id)
    }

    /// A new easel at the end of the kept items, shown at once.
    func newEasel(_ sender: Any?) {
        guard application.showsEasels else { return }
        let id = NodeID()
        guard application.perform([.createEasel(id: id, at: Location(.kept(profileID)))], in: self) != nil else { return }
        select(node: id)
    }

    /// Just after the selected kept item, in its folder; with no kept item selected, the end of the kept items.
    var newFolderLocation: Location {
        if let id = selectedNodeID, let node = state.nodes[id], node.container == .kept(profileID) {
            return Location(node.container, parent: node.parentID, index: node.position + 1)
        }
        return Location(.kept(profileID))
    }

    /// The space button menu's Rename: shows that space and names it in its heading.
    @objc func renameSpaceAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? SpaceID, state.spaces[id] != nil else { return }
        if id != spaceID { show(space: id) }
        guard spaceID == id else { return }
        closeLibrary()
        peek.reveal()
        sidebar.spaceHeading.beginRename()
    }

    @objc func goHomeAction(_ sender: Any?) { targetNode(sender).map(goHome) }

    /// Shows a kept tab, favorite or web app and loads its home page there; the page it left is one Back away.
    func goHome(_ id: NodeID) {
        guard let home = state.nodes[id]?.homeURL else { return }
        select(node: id)
        application.liveTabs[id]?.load(home)
    }

    /// The command that puts a kept tab or favorite back on its home page, as closing it does: nil for a web app, a
    /// temporary tab, a kept tab with no home page (from an older library) or one already there. The title is the
    /// home page's from the page's history when it holds it, else the site.
    func homeReset(of id: NodeID) -> Command? {
        guard let node = state.nodes[id], node.kind == .tab, node.isKept, let home = node.homeURL else { return nil }
        let live = application.liveTabs[id]
        guard (live?.url ?? node.url) != home || node.url != home else { return nil }
        let history = live?.historyItems ?? []
        let title = history.last { $0.url == home && $0.title?.isEmpty == false }?.title
            ?? (node.url == home ? node.title : home.host() ?? home.absoluteString)
        return .updatePage(id, url: home, title: title)
    }

    /// ⌘-click on a kept tab's or favorite's icon, as in Arc: the page it shows moves, with its history, to a new
    /// temporary tab at the top of the Tabs list, which is selected, and the kept one goes back to its home page,
    /// closed and with no history. A live page keeps its web view, so nothing reloads. Returns false, doing
    /// nothing, when the tab is at its home page, has none, or is in a split view.
    @discardableResult
    func openAwayPageAndSendHome(_ id: NodeID) -> Bool {
        guard let reset = homeReset(of: id), let node = state.nodes[id],
              !state.splitViews.values.contains(where: { $0.members.contains(id) }) else { return false }
        let live = application.liveTabs[id]
        guard let away = live?.url ?? node.url, !BrowserTab.isBlankURL(away) else { return false }
        let new = NodeID()
        let open = Command.openTab(id: new, url: away, title: live?.displayTitle ?? node.title,
                                   at: Location(.temporary(spaceID), index: 0))
        if live != nil { application.saveSessionNow(id) }
        guard application.perform([open, reset], in: self, refresh: false) != nil else { return false }
        application.moveSessionState(from: id, to: new)
        if live != nil { application.moveLiveTab(from: id, to: new) }
        select(node: new)
        application.refreshWindows()
        return true
    }

    @objc func setHomeAction(_ sender: Any?) {
        guard let id = targetNode(sender), let url = application.liveTabs[id]?.url ?? state.nodes[id]?.url else { return }
        application.perform([.setHomeURL(id, url)], in: self)
    }

    @objc func moveToSpaceAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? MoveTarget, let id = target.space, let space = state.spaces[id],
              let node = state.nodes[target.node] else { return }
        let location = node.isKept ? Location(.kept(space.profileID)) : Location(.temporary(id), index: 0)
        moveNodes([target.node], to: location, takeSelection: false, sent: id)
    }

    /// Shows a top-level kept folder only in this window's space, or in every space again.
    @objc func toggleOnlyInThisSpaceAction(_ sender: Any?) {
        guard let id = targetNode(sender) else { return }
        application.perform([.setFolderSpace(id, state.folderSpaces[id] == nil ? spaceID : nil)], in: self)
    }

    @objc func moveToFolderAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? MoveTarget else { return }
        moveNodes([target.node], to: Location(.kept(profileID), parent: target.folder), takeSelection: false)
    }

    @objc func selectProfileAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? ProfileID, let profile = state.profiles[id] else { return }
        show(space: profile.lastSelectedSpaceID)
    }

    /// New Profile: asks which engine the profile's pages run on, WebKit chosen to start, then makes it.
    @objc func newProfile(_ sender: Any?) {
        guard let engine = application.chooseNewProfileEngine() else { return }
        if createProfile(engine: engine) != nil { renameProfileAction(nil) }
    }

    @objc func renameProfileAction(_ sender: Any?) { presentCustomization(for: spaceID, editsProfile: true) }

    @objc func deleteProfileAction(_ sender: NSMenuItem) {
        (sender.representedObject as? ProfileID).map(deleteProfile)
    }

    @objc func moveProfileUpAction(_ sender: NSMenuItem) { (sender.representedObject as? ProfileID).map { moveProfile($0, by: -1) } }
    @objc func moveProfileDownAction(_ sender: NSMenuItem) { (sender.representedObject as? ProfileID).map { moveProfile($0, by: 1) } }

    @objc func newSpace(_ sender: Any?) {
        guard let id = createSpace(in: profileID) else { return }
        show(space: id)
        customizeSpace(nil)
    }

    @objc func customizeSpace(_ sender: Any?) {
        presentCustomization(for: spaceID)
    }

    /// The space button menu's Edit Space…: shows that space, as Rename does, so the panel opens above its own button
    /// and the sidebar shows each change as it is made.
    @objc func customizeSpaceAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? SpaceID, state.spaces[id] != nil else { return }
        if id != spaceID { show(space: id) }
        presentCustomization(for: id)
    }

    @objc func moveSpaceLeftAction(_ sender: NSMenuItem) { (sender.representedObject as? SpaceID).map { moveSpace($0, by: -1) } }
    @objc func moveSpaceRightAction(_ sender: NSMenuItem) { (sender.representedObject as? SpaceID).map { moveSpace($0, by: 1) } }
    @objc func deleteSpaceAction(_ sender: NSMenuItem) { (sender.representedObject as? SpaceID).map(deleteSpace) }

    /// ⌃1 to ⌃9 show the profile's Nth space.
    @objc func selectSpaceByNumber(_ sender: NSMenuItem) {
        let spaces = state.spaces(in: profileID)
        let index = sender.tag - 1
        if index < spaces.count { show(space: spaces[index].id) }
    }

    @objc func selectNextSpace(_ sender: Any?) { selectSpace(offset: 1) }
    @objc func selectPreviousSpace(_ sender: Any?) { selectSpace(offset: -1) }

    func selectSpace(offset: Int) {
        let spaces = state.spaces(in: profileID)
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        show(space: spaces[(index + offset + spaces.count) % spaces.count].id, step: offset)
    }

    @objc func showAbout(_ sender: Any?) { application.showAboutPanel() }

    /// Loon > Settings… (⌘,) with a browser window in front: Settings with its Privacy and Extensions panes on this
    /// window's profile. A private window's are those of the profile it was opened from, in the library that opened it.
    @objc func showSettings(_ sender: Any?) { showSettings(pane: nil) }

    func showSettings(pane: SettingsPane?) {
        SettingsWindowController.show(for: application, pane: pane, profile: application.privateExtensionsProfile ?? profileID)
    }

    @objc func showExtensions(_ sender: Any?) { showSettings(pane: .extensions) }
}

/// What a "Move to" menu item moves, and where.
struct MoveTarget {
    var node: NodeID
    var space: SpaceID? = nil
    var folder: NodeID? = nil
}

// MARK: - Menu bar commands (first responder chain)

extension BrowserWindowController: MenuDeciding {
    /// New Tab (⌘T) opens the launcher: typing an address or a search there opens it in a new tab, and
    /// Return with nothing typed gives a blank tab with the address field ready.
    @objc func newTab(_ sender: Any?) {
        if commandBar == nil { commandBar = CommandBarController(browser: self) }
        if commandBar?.isOpen == true { commandBar?.close(restoringFocus: true) } else { commandBar?.show() }
    }
    /// In the page, ⌘W closes its Peek first. In the sidebar, chosen rows take precedence over the ring.
    @objc func closeTab(_ sender: Any?) {
        if sidebar.ring == nil, let linkPeek, linkPeek.isOpen { return linkPeek.close() }
        if !performOnChosen(#selector(closeTab(_:)), sender), let id = targetNode(sender) { closeNode(id) }
    }
    @objc func openPeekAsTab(_ sender: Any?) { linkPeek?.openAsTab() }
    @objc func openPeekInSplitView(_ sender: Any?) { linkPeek?.openInSplitView() }
    /// File › New Private Window (⇧⌘N), with this window's profile's extensions that are opted into private windows.
    @objc func newPrivateWindow(_ sender: Any?) { application.openPrivateWindow(extensionsOf: profileID) }
    @objc func reopenClosedTab(_ sender: Any?) { reopenClosedTab() }
    @objc func openLocation(_ sender: Any?) { afterFullScreen { $0.focusAddressField(revealingSidebar: true) } }
    /// Copies the ringed or shown page’s address without its tracking parameters (`CleanLink`),
    /// also while the sidebar is hidden. While several rows are chosen, it copies their links, one per line.
    @objc func copyLink(_ sender: Any?) {
        if performOnChosen(#selector(copyLink(_:)), sender) { return }
        if sidebar.ring == nil, let linkPeek, linkPeek.isOpen { return linkPeek.copyLink() }
        if sidebar.ring != nil {
            if let id = sidebar.ringTarget, let page = commandedPage(row: id) { sidebar.addressField.copyLink(page.link) }
        } else {
            sidebar.addressField.copyLink()
        }
    }
    /// Edit › Paste as New Tab (⌥⌘V, as in Arc): a copied web address opens as it is in a new tab, and other
    /// copied text is searched, the way the launcher resolves typed text. Nothing copied, or a copied address
    /// that is not a web page, opens nothing.
    @objc func pasteAsNewTab(_ sender: Any?) {
        guard let text = pastedText(), let destination = context.addressInput.resolve(text),
              AddressInput.isWebAddress(destination.url) else {
            NSSound.beep()
            return
        }
        if let message = AddressInput.blockedPortMessage(for: destination.url) {
            sidebar.showNotice(message)
            return
        }
        let typed = if case .url = destination { true } else { false }
        guard newTab(url: destination.url, typed: typed) != nil else { return }
        focusShownPage()
    }

    /// The text on the window's pasteboard: a copied URL first, as a link copied from a page carries one.
    private func pastedText() -> String? {
        let board = sidebar.addressField.pasteboard
        let text = board.string(forType: .URL) ?? board.string(forType: .string)
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    /// The page Back, Forward, Reload, Stop and zoom act on: an open Peek's, as it has the keyboard, else the selected one.
    /// The page dimmed under a Peek is never changed out of sight.
    var tabWithKeyboard: BrowserTab? { linkPeek?.tab ?? selectedTab }
    @objc func reloadPage(_ sender: Any?) { tabWithKeyboard?.reload() }
    @objc func stopLoading(_ sender: Any?) { tabWithKeyboard?.stopLoading() }
    @objc func goBack(_ sender: Any?) { tabWithKeyboard?.goBack() }
    @objc func goForward(_ sender: Any?) { tabWithKeyboard?.goForward() }
    @objc func selectNextTab(_ sender: Any?) { selectTab(offset: 1) }
    @objc func selectPreviousTab(_ sender: Any?) { selectTab(offset: -1) }
    /// Tabs › Recent Tabs Forward and Backward: a tap of `RecentTabsSwitcher`, showing the tab shown before. Their keys
    /// never get here, as the window takes them first (`BrowserWindow`), so the items act only when chosen, with no ⌃
    /// held to let go of; `NSApp.currentEvent` cannot tell, as it may be an earlier key press still.
    @objc func showRecentTabForward(_ sender: Any?) { recentTabs.begin(step: 1, holding: false) }
    @objc func showRecentTabBackward(_ sender: Any?) { recentTabs.begin(step: -1, holding: false) }
    @objc func moveTabUp(_ sender: Any?) { moveNodeUpAction(sender) }
    @objc func moveTabDown(_ sender: Any?) { moveNodeDownAction(sender) }
    @objc func zoomInPage(_ sender: Any?) { application.zoom(tabWithKeyboard, steps: 1) }
    @objc func zoomOutPage(_ sender: Any?) { application.zoom(tabWithKeyboard, steps: -1) }
    @objc func actualSizePage(_ sender: Any?) { application.zoom(tabWithKeyboard, steps: 0) }
    @objc func toggleContentBlocking(_ sender: Any?) { application.setBlocksAdsAndTrackers(!application.blocksAdsAndTrackers) }
    /// The Peek has no find bar, and the page under it is out of sight, so Find waits until the Peek closes.
    @objc func findInPage(_ sender: Any?) {
        guard linkPeek?.isOpen != true else { return }
        if commandBar?.isOpen == true { commandBar?.close(restoringFocus: false) }
        afterFullScreen { $0.focusedPane.showFind() }
    }
    @objc func findNextMatch(_ sender: Any?) { if linkPeek?.isOpen != true { focusedPane.findNext() } }
    @objc func findPreviousMatch(_ sender: Any?) { if linkPeek?.isOpen != true { focusedPane.findPrevious() } }

    /// ⌘1 to ⌘8 pick that tab in sidebar order; ⌘9 picks the last one.
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        let order = tabOrder
        guard !order.isEmpty else { return }
        let index = sender.tag >= 9 ? order.count - 1 : sender.tag - 1
        if index < order.count { select(node: order[index]) }
    }

    func selectTab(offset: Int) {
        let order = tabOrder
        guard order.count > 1 else { return }
        guard let selectedNodeID, let index = order.firstIndex(of: selectedNodeID) else {
            select(node: order[offset > 0 ? 0 : order.count - 1])
            return
        }
        select(node: order[(index + offset + order.count) % order.count])
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuDecision(menuItem) ?? false }

    func menuDecision(_ menuItem: NSMenuItem) -> Bool? {
        if application.isPrivate, let action = menuItem.action, Self.refusedInPrivateWindow.contains(action) { return false }
        if let chosen = validateChosenCommand(menuItem) { return chosen }
        if let split = validateSplitCommand(menuItem) { return split }
        if let page = validatePageCommand(menuItem) { return page }
        let tab = tabWithKeyboard
        let node = targetNode(menuItem).flatMap { state.nodes[$0] }
        // Finding a node's siblings goes through every node, so only the three items that need them do it.
        let place = { node.flatMap { self.siblings(of: $0.id) } }
        switch menuItem.action {
        case #selector(goBack(_:)): return tab?.canGoBack ?? false
        case #selector(goForward(_:)): return tab?.canGoForward ?? false
        case #selector(reloadPage(_:)): return tab.map { !$0.isBlank } ?? false
        case #selector(copyLink(_:)):
            if sidebar.ring != nil { return sidebar.ringTarget.flatMap { commandedPage(row: $0) } != nil }
            if let peek = linkPeek?.tab { return !peek.addressDisplay.link.isEmpty }
            return !sidebar.addressField.display.link.isEmpty
        // Validation only asks whether text is there: reading it at each menu check would read the pasteboard
        // before the person chose the command, and macOS's paste notice would show for that read.
        case #selector(pasteAsNewTab(_:)):
            return sidebar.addressField.pasteboard.availableType(from: [.URL, .string]) != nil
        case #selector(stopLoading(_:)): return tab?.isLoading ?? false
        case #selector(reopenClosedTab(_:)): return hasClosedTabs
        case #selector(clearTabs(_:)): return !clearableTabs.isEmpty
        case #selector(closeTab(_:)):
            if sidebar.ring != nil { return node.map { $0.kind != .folder } ?? false }
            return selectedNodeID != nil || linkPeek?.isOpen == true
        case #selector(openPeekAsTab(_:)), #selector(openPeekInSplitView(_:)): return linkPeek?.isOpen == true
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return hasLeaves(atLeast: 2, tabsOnly: true)
        case #selector(showRecentTabForward(_:)), #selector(showRecentTabBackward(_:)): return hasLeaves(atLeast: 2, tabsOnly: true)
        case #selector(moveTabUp(_:)), #selector(moveNodeUpAction(_:)): return place().map { $0.index > 0 } ?? false
        case #selector(moveTabDown(_:)), #selector(moveNodeDownAction(_:)): return place().map { $0.index < $0.nodes.count - 1 } ?? false
        case #selector(indentNodeAction(_:)):
            guard let (nodes, index) = place(), index > 0 else { return false }
            return nodes[index - 1].kind == .folder
        case #selector(outdentNodeAction(_:)): return node?.parentID != nil
        case #selector(toggleKeepAction(_:)):
            guard let node, node.kind == .tab else { return false }
            menuItem.title = node.isKept ? "Unkeep Tab" : "Keep Tab"
            return true
        case #selector(toggleFavoriteAction(_:)):
            guard let node, node.kind.isPage else { return false }
            if case .favorites = node.container { menuItem.title = "Remove from Favorites" } else { menuItem.title = "Add to Favorites" }
            return true
        case #selector(groupAction(_:)), #selector(renameAction(_:)), #selector(closeNodeAction(_:)): return node != nil
        case #selector(addAsWebAppAction(_:)): return node?.kind == .tab && (application.liveTabs[node!.id]?.url ?? node?.url).map(AddressInput.isWebAddress) == true
        case #selector(zoomInPage(_:)): return application.canZoom(tab, steps: 1)
        case #selector(zoomOutPage(_:)): return application.canZoom(tab, steps: -1)
        case #selector(actualSizePage(_:)): return application.canZoom(tab, steps: 0)
        case #selector(toggleContentBlocking(_:)): return application.validateBlockingItem(menuItem)
        case #selector(findInPage(_:)): return linkPeek?.isOpen != true && focusedPane.canFind
        case #selector(capturePage(_:)): return canCapturePage
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return linkPeek?.isOpen != true && focusedPane.canFindAgain
        case #selector(selectTabByNumber(_:)): return hasLeaves(atLeast: 1, tabsOnly: true)
        case #selector(selectNextSpace(_:)), #selector(selectPreviousSpace(_:)): return state.spaces(in: profileID).count > 1
        case #selector(selectSpaceByNumber(_:)): return menuItem.tag <= state.spaces(in: profileID).count
        case #selector(moveSpaceLeftAction(_:)), #selector(moveSpaceRightAction(_:)), #selector(deleteSpaceAction(_:)):
            guard let id = menuItem.representedObject as? SpaceID, let space = state.spaces[id] else { return false }
            let count = state.spaces(in: space.profileID).count
            switch menuItem.action {
            case #selector(moveSpaceLeftAction(_:)): return space.position > 0
            case #selector(moveSpaceRightAction(_:)): return space.position < count - 1
            default: return count > 1
            }
        case #selector(moveProfileUpAction(_:)), #selector(moveProfileDownAction(_:)), #selector(deleteProfileAction(_:)):
            guard let id = menuItem.representedObject as? ProfileID, let profile = state.profiles[id] else { return false }
            switch menuItem.action {
            case #selector(moveProfileUpAction(_:)): return profile.position > 0
            case #selector(moveProfileDownAction(_:)): return profile.position < state.profiles.count - 1
            default: return state.profiles.count > 1
            }
        // Always available in a browser window, except where `refusedInPrivateWindow` says otherwise above.
        case #selector(newTab(_:)), #selector(newPrivateWindow(_:)), #selector(newFolder(_:)), #selector(newWebApp(_:)),
             #selector(newSpace(_:)), #selector(newProfile(_:)), #selector(newSubfolderAction(_:)), #selector(openLocation(_:)),
             #selector(showCommandBar(_:)), #selector(importArcFolder(_:)), #selector(importFromArc(_:)),
             #selector(importBookmarks(_:)), #selector(showDownloads(_:)), #selector(toggleLibrary(_:)),
             #selector(showHistory(_:)), #selector(showLibrary(_:)), #selector(clearBrowsingData(_:)),
             #selector(focusSidebar(_:)), #selector(customizeSpace(_:)), #selector(customizeSpaceAction(_:)),
             #selector(showSettings(_:)), #selector(showExtensions(_:)), #selector(showAbout(_:)),
             #selector(deleteNodeAction(_:)), #selector(goHomeAction(_:)), #selector(setHomeAction(_:)),
             #selector(moveChosenToFolderAction(_:)), #selector(moveChosenToSpaceAction(_:)), #selector(moveToFolderAction(_:)),
             #selector(moveToSpaceAction(_:)), #selector(openNodeAction(_:)), #selector(renameProfileAction(_:)),
             #selector(renameSpaceAction(_:)), #selector(selectProfileAction(_:)), #selector(toggleDisplayModeAction(_:)),
             #selector(toggleFolderAction(_:)), #selector(toggleMuteAction(_:)), #selector(toggleOnlyInThisSpaceAction(_:)),
             #selector(ungroupAction(_:)):
            return true
        default: return nil
        }
    }
}
