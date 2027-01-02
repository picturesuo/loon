// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension BrowserState {
    /// Applies commands in order and returns the resulting state, or throws and
    /// leaves `self` untouched. Pure apart from `now`; the store persists the result.
    public func applying(_ commands: [Command], now: Date) throws(CoreError) -> (BrowserState, CommandEffects) {
        let (next, effects) = try reduced(commands, now: now)
        try next.validate()
        return (next, effects)
    }

    /// `applying` for a state that holds every invariant, such as the store's: the result is checked only where
    /// the commands wrote (`validate(changesFrom:)`), so the cost follows the change, not the library's size.
    func applyingToValidState(_ commands: [Command], now: Date) throws(CoreError) -> (BrowserState, CommandEffects) {
        let (next, effects) = try reduced(commands, now: now)
        try next.validate(changesFrom: self)
        return (next, effects)
    }

    /// The commands' result, unchecked, with `touched` naming what they wrote.
    private func reduced(_ commands: [Command], now: Date) throws(CoreError) -> (BrowserState, CommandEffects) {
        var next = self
        next.touched = Touched()
        var effects = CommandEffects()
        for command in commands {
            var step = CommandEffects()
            try next.apply(command, now: now, effects: &step)
            // At once, so the next command sees the folder where it now shows: one deleted, put in another folder or moved
            // to another profile, or whose space is gone, shows wherever a folder without a choice does.
            next.endBrokenFolderSpaces()
            // Closing a kept page keeps its node, so only the command that closed it can end its split.
            next.endSplitViews(holdingAny: step.closedTabs.union(step.unloadedTabs).union(step.profileChanged))
            effects.merge(step)
        }
        next.clearStaleSelections()
        next.endBrokenSplitViews()
        next.showKeptItemsThatGainedNodes(since: self)
        return (next, effects)
    }

    /// Shows hidden kept items again when a node entered them (kept, dropped, made, moved there or
    /// restored), so what the person just put there does not vanish from the sidebar.
    private mutating func showKeptItemsThatGainedNodes(since old: BrowserState) {
        guard sidebar.hidesKeptItems else { return }
        let gained = touched.nodes.contains { id in
            guard let node = nodes[id], case .kept = node.container else { return false }
            return old.nodes[id]?.container != node.container
        }
        if gained { sidebar.hidesKeptItems = false }
    }

    /// Describes the cross-profile part of a move without performing it; nil
    /// when the move stays within one profile. For drag feedback.
    public func crossProfileNotice(moving ids: [NodeID], to destination: Location) throws(CoreError) -> CrossProfileNotice? {
        let roots = try moveRoots(ids)
        guard let target = profileID(of: destination.container) else { throw .notFound("container \(destination.container)") }
        let sources = Set(roots.compactMap { profileID(ofNode: $0) })
        guard sources.contains(where: { $0 != target }) else { return nil }
        let affected = roots.filter { profileID(ofNode: $0) != target }
            .flatMap { subtree(of: $0) }.filter(\.kind.isPage).map(\.id)
        return CrossProfileNotice(
            sourceProfileIDs: sources.filter { $0 != target }.sorted { $0.description < $1.description },
            targetProfileID: target,
            affectedNodeIDs: affected
        )
    }

    // MARK: Dispatch

    private mutating func apply(_ command: Command, now: Date, effects: inout CommandEffects) throws(CoreError) {
        switch command {
        case .addBoost(var boost):
            guard !boosts.contains(where: { $0.id == boost.id }) else { throw .duplicateID("boost") }
            boost.name = try Self.cleanName(boost.name)
            boost.changed = now
            boosts.append(boost)
        case .changeBoost(var boost):
            guard let index = boosts.firstIndex(where: { $0.id == boost.id }) else { throw .notFound("boost") }
            boost.name = try Self.cleanName(boost.name)
            boost.changed = now
            boosts[index] = boost
        case let .switchBoost(id, enabled):
            guard let index = boosts.firstIndex(where: { $0.id == id }) else { throw .notFound("boost") }
            boosts[index].enabled = enabled
            boosts[index].changed = now
        case .deleteBoost(let id):
            guard let index = boosts.firstIndex(where: { $0.id == id }) else { throw .notFound("boost") }
            boosts.remove(at: index)

        case let .createProfile(id, name, firstSpaceID, firstSpaceName, engine):
            guard profiles[id] == nil else { throw .duplicateID("profile \(id)") }
            guard spaces[firstSpaceID] == nil else { throw .duplicateID("space \(firstSpaceID)") }
            let profileName = try Self.cleanName(name)
            let spaceName = try Self.cleanName(firstSpaceName)
            profiles[id] = Profile(id: id, name: profileName, position: profiles.count, lastSelectedSpaceID: firstSpaceID,
                                   engine: engine)
            spaces[firstSpaceID] = Space(id: firstSpaceID, profileID: id, name: spaceName, position: 0)

        case let .renameProfile(id, name):
            try profile(id)
            profiles[id]!.name = try Self.cleanName(name)

        case let .moveProfile(id, index):
            try profile(id)
            var order = orderedProfiles.map(\.id).filter { $0 != id }
            guard (0...order.count).contains(index) else { throw .invalidLocation("profile index \(index)") }
            order.insert(id, at: index)
            for (i, pid) in order.enumerated() { profiles[pid]!.position = i }

        case let .deleteProfile(id, discard):
            try profile(id)
            guard profiles.count > 1 else { throw .cannotDeleteLast("profile") }
            let containers = spaces(in: id).map { Container.temporary($0.id) } + [.kept(id), .favorites(id)]
            let owned = nodes.values.filter { containers.contains($0.container) }
            try checkDiscard(owned.filter(\.isKept), allowed: discard)
            for node in owned { remove(node, effects: &effects) }
            for entry in archive.values where entry.profileID == id { setArchiveEntry(nil, for: entry.id) }
            for space in spaces(in: id) { spaces[space.id] = nil }
            profiles[id] = nil
            for (i, profile) in orderedProfiles.enumerated() { profiles[profile.id]!.position = i }
            if spaces[selectedSpaceID] == nil { selectedSpaceID = orderedProfiles[0].lastSelectedSpaceID }
            effects.deletedProfiles.insert(id)

        case let .selectProfile(id):
            selectedSpaceID = try profile(id).lastSelectedSpaceID

        case let .createSpace(id, profileID, name, icon, settings, index):
            try profile(profileID)
            guard spaces[id] == nil else { throw .duplicateID("space \(id)") }
            try Self.check(settings)
            var order = spaces(in: profileID).map(\.id)
            let index = index ?? order.count
            guard (0...order.count).contains(index) else { throw .invalidLocation("space index \(index)") }
            spaces[id] = Space(id: id, profileID: profileID, name: try Self.cleanName(name), icon: Self.cleanIcon(icon), position: 0, settings: settings)
            order.insert(id, at: index)
            for (i, sid) in order.enumerated() { spaces[sid]!.position = i }

        case let .renameSpace(id, name):
            try space(id)
            spaces[id]!.name = try Self.cleanName(name)

        case let .setSpaceIcon(id, icon):
            try space(id)
            spaces[id]!.icon = Self.cleanIcon(icon)

        case let .moveSpace(id, index):
            let profileID = try space(id).profileID
            var order = spaces(in: profileID).map(\.id).filter { $0 != id }
            guard (0...order.count).contains(index) else { throw .invalidLocation("space index \(index)") }
            order.insert(id, at: index)
            for (i, sid) in order.enumerated() { spaces[sid]!.position = i }

        case let .updateSpaceSettings(id, settings):
            try space(id)
            try Self.check(settings)
            spaces[id]!.settings = settings

        case let .setSidebarWidth(width):
            guard SidebarLayout.widthRange.contains(width) else {
                throw .invalidSettings("sidebar width must be in \(SidebarLayout.widthRange)")
            }
            sidebar.width = width

        case let .setCompactSidebar(compact):
            sidebar.isCompact = compact

        case let .setHidesKeptItems(hides):
            sidebar.hidesKeptItems = hides

        case let .deleteSpace(id):
            let profileID = try space(id).profileID
            guard spaces(in: profileID).count > 1 else { throw .cannotDeleteLast("space in profile") }
            for tab in children(of: .temporary(id)) { archiveTab(tab.id, reason: .spaceDeleted, now: now, effects: &effects) }
            for entry in archive.values where entry.spaceID == id { updateArchiveEntry(entry.id) { $0.spaceID = nil } }
            spaces[id] = nil
            for (i, space) in spaces(in: profileID).enumerated() { spaces[space.id]!.position = i }
            if profiles[profileID]!.lastSelectedSpaceID == id {
                profiles[profileID]!.lastSelectedSpaceID = spaces(in: profileID)[0].id
            }
            if selectedSpaceID == id { selectedSpaceID = profiles[profileID]!.lastSelectedSpaceID }

        case let .selectSpace(id):
            let profileID = try space(id).profileID
            selectedSpaceID = id
            profiles[profileID]!.lastSelectedSpaceID = id

        case let .openTab(id, url, title, location):
            try insertNew(Node(id: id, kind: .tab, container: location.container, position: 0, title: title, url: url.removingUserInfo,
                               homeURL: location.container.isKept ? url.removingUserInfo : nil, createdAt: now, lastActiveAt: now),
                          at: location)

        case let .createFolder(id, title, location):
            try insertNew(Node(id: id, kind: .folder, container: location.container, position: 0,
                               title: try Self.cleanName(title), createdAt: now, lastActiveAt: now),
                          at: location)

        case let .appendNodes(items):
            try append(items, now: now)

        case let .addWebApp(id, url, title, mode, location):
            try insertNew(Node(id: id, kind: .webApp, container: location.container, position: 0, title: title, url: url.removingUserInfo,
                               homeURL: url.removingUserInfo, displayMode: mode, createdAt: now, lastActiveAt: now),
                          at: location)

        case let .keepTab(id, location):
            let tab = try node(id)
            guard tab.kind == .tab, case .temporary(let spaceID) = tab.container else {
                throw .invalidOperation("only temporary tabs can be kept")
            }
            let profileID = try space(spaceID).profileID
            let destination = location ?? Location(.kept(profileID))
            guard destination.container.isKept else { throw .invalidLocation("keep destination must be kept") }
            try move([id], to: destination, consent: .reject, effects: &effects)

        case let .unkeepTab(id, spaceID):
            let tab = try node(id)
            guard tab.kind == .tab, tab.isKept else { throw .invalidOperation("only kept tabs can be unkept") }
            let profileID = profileID(of: tab.container)!
            let target = spaceID ?? onlySpace(of: tab) ?? profiles[profileID]!.lastSelectedSpaceID
            try space(target)
            try move([id], to: Location(.temporary(target), index: 0), consent: .reject, effects: &effects)

        case let .move(ids, location, consent):
            try move(ids, to: location, consent: consent, effects: &effects)

        case let .renameFolder(id, title):
            guard try node(id).kind == .folder else { throw .invalidOperation("not a folder") }
            let name = try Self.cleanName(title)
            updateNode(id) { $0.title = name }

        case let .setCustomTitle(id, title):
            guard try node(id).kind != .folder else { throw .invalidOperation("folders are renamed with renameFolder") }
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            updateNode(id) { $0.customTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed }

        case let .setFolderExpanded(id, expanded):
            guard try node(id).kind == .folder else { throw .invalidOperation("not a folder") }
            updateNode(id) { $0.isExpanded = expanded }

        case let .updatePage(id, url, title):
            guard try node(id).kind.isPage else { throw .invalidOperation("only tabs and apps have a page") }
            updateNode(id) {
                $0.url = url.removingUserInfo
                $0.title = title
            }

        case let .setHomeURL(id, url):
            let n = try node(id)
            guard n.kind.isPage, n.isKept else { throw .invalidOperation("only kept tabs and apps have a home URL") }
            updateNode(id) { $0.homeURL = url.removingUserInfo }

        case let .setDisplayMode(id, mode):
            guard try node(id).kind == .webApp else { throw .invalidOperation("not a web app") }
            updateNode(id) { $0.displayMode = mode }

        case let .activate(id):
            let n = try node(id)
            guard n.kind != .folder else { throw .invalidOperation("folders cannot be activated") }
            let profileID = profileID(of: n.container)!
            let spaceID = onlySpace(of: n)
                ?? (selectedSpace.profileID == profileID ? selectedSpaceID : profiles[profileID]!.lastSelectedSpaceID)
            updateNode(id) { $0.lastActiveAt = now }
            spaces[spaceID]!.selectedNodeID = id
            selectedSpaceID = spaceID
            profiles[profileID]!.lastSelectedSpaceID = spaceID

        case let .closeTab(id):
            let n = try node(id)
            guard n.kind.isPage else { throw .invalidOperation("only tabs and apps can be closed") }
            if n.isKept {
                effects.unloadedTabs.insert(id)
            } else {
                archiveTab(id, reason: .closed, now: now, effects: &effects)
            }

        case let .deleteNode(id, discard):
            let n = try node(id)
            let removed = subtree(of: id)
            if n.isKept { try checkDiscard(removed, allowed: discard) }
            for r in removed { remove(r, effects: &effects) }
            renumber(SiblingKey(container: n.container, parent: n.parentID))

        case let .ungroupFolder(id):
            let folder = try node(id)
            guard folder.kind == .folder else { throw .invalidOperation("not a folder") }
            let key = SiblingKey(container: folder.container, parent: folder.parentID)
            var order = siblings(key).filter { $0 != id }
            order.insert(contentsOf: children(of: folder.container, parent: id).map(\.id), at: folder.position)
            setNode(nil, for: id)
            place(order, in: key)

        case let .restoreArchived(id, location):
            guard let entry = archive[id] else { throw .notFound("archive entry \(id)") }
            let spaceID = entry.spaceID ?? profiles[entry.profileID]!.lastSelectedSpaceID
            let destination = location ?? Location(.temporary(spaceID), index: 0)
            guard profileID(of: destination.container) == entry.profileID else {
                throw .invalidLocation("an archived tab restores into its own profile")
            }
            setArchiveEntry(nil, for: id)
            try insertNew(Node(id: id, kind: .tab, container: destination.container, position: 0, title: entry.title,
                               url: entry.url, homeURL: destination.container.isKept ? entry.url : nil,
                               createdAt: now, lastActiveAt: now),
                          at: destination)

        case let .deleteArchived(ids):
            for id in ids {
                guard archive[id] != nil else { throw .notFound("archive entry \(id)") }
                setArchiveEntry(nil, for: id)
            }

        case let .addArchiveEntries(entries):
            for entry in entries {
                guard nodes[entry.id] == nil, archive[entry.id] == nil else { throw .duplicateID("archive entry \(entry.id)") }
                try profile(entry.profileID)
                if let spaceID = entry.spaceID, try space(spaceID).profileID != entry.profileID {
                    throw .invalidLocation("an archive entry's space must be in its profile")
                }
                guard let url = entry.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                    throw .invalidOperation("only web pages are archived")
                }
                guard entry.archivedAt.timeIntervalSinceReferenceDate.isFinite else { throw .invalidOperation("archive date") }
                var added = entry
                added.url = url.removingUserInfo
                setArchiveEntry(added, for: entry.id)
            }

        case let .archiveIdleTabs(keeping):
            for id in keeping where nodes[id]?.kind.isPage == true { updateNode(id) { $0.lastActiveAt = now } }
            for space in spaces.values {
                guard let interval = space.settings.archiveTemporaryTabsAfter else { continue }
                // A split view's other page is on screen whenever the split is, though it was not the last one focused.
                let split = splitViews[space.id]
                for tab in children(of: .temporary(space.id))
                where tab.id != space.selectedNodeID && split?.contains(tab.id) != true && !keeping.contains(tab.id)
                    && now.timeIntervalSince(tab.lastActiveAt) >= interval {
                    archiveTab(tab.id, reason: .idle, now: now, effects: &effects)
                }
            }

        case let .setSplitView(spaceID, split):
            try space(spaceID)
            if let split, let problem = splitViewProblem(split, in: spaceID) { throw problem }
            splitViews[spaceID] = split

        case let .setFolderSpace(id, spaceID):
            guard try node(id).kind == .folder else { throw .invalidOperation("not a folder") }
            if let spaceID, let problem = folderSpaceProblem(id, in: spaceID) { throw problem }
            folderSpaces[id] = spaceID

        case let .createEasel(id, title, location):
            try insertNew(Node(id: id, kind: .easel, container: location.container, position: 0,
                               title: try Self.cleanName(title), createdAt: now, lastActiveAt: now),
                          at: location)

        case let .addEaselItem(id, easelID, content, frame):
            guard try node(easelID).kind == .easel else { throw .invalidOperation("not an easel") }
            guard easelItems[id] == nil else { throw .duplicateID("easel item \(id)") }
            guard frame.isValid else { throw .invalidSettings("easel item frame out of range") }
            let kind: EaselItemKind, text: String, source: URL?
            switch content {
            case .note(let note): (kind, text, source) = (.note, note, nil)
            case .picture: (kind, text, source) = (.picture, "", nil)
            case let .snapshot(url, title): (kind, text, source) = (.snapshot, title, url?.removingUserInfo)
            }
            let count = easelItems.values.count { $0.easelID == easelID }
            setEaselItem(EaselItem(id: id, easelID: easelID, kind: kind, position: count, frame: frame, text: text,
                                   sourceURL: source, createdAt: now), for: id)

        case let .setEaselItemFrame(id, frame):
            try easelItem(id)
            guard frame.isValid else { throw .invalidSettings("easel item frame out of range") }
            updateEaselItem(id) { $0.frame = frame }

        case let .setEaselNoteText(id, text):
            guard try easelItem(id).kind == .note else { throw .invalidOperation("only notes have text to edit") }
            updateEaselItem(id) { $0.text = text }

        case let .raiseEaselItem(id):
            let item = try easelItem(id)
            var order = items(onEasel: item.easelID).map(\.id).filter { $0 != id }
            order.append(id)
            restack(order)

        case let .removeEaselItems(ids):
            var easels = Set<NodeID>()
            for id in ids {
                let item = try easelItem(id)
                setEaselItem(nil, for: id)
                easels.insert(item.easelID)
                if item.kind.hasFile, let profile = profileID(ofNode: item.easelID) {
                    effects.removedEaselFiles.insert(EaselFiles(profileID: profile, easelID: item.easelID, itemID: id))
                }
            }
            for easel in easels { restack(items(onEasel: easel).map(\.id)) }
        }
    }

    /// Removes one node (not its children), with an easel's items. Live pages close; an easel's pictures go.
    private mutating func remove(_ node: Node, effects: inout CommandEffects) {
        if node.kind == .easel {
            if let profile = profileID(of: node.container) {
                effects.removedEaselFiles.insert(EaselFiles(profileID: profile, easelID: node.id))
            }
            for item in items(onEasel: node.id) { setEaselItem(nil, for: item.id) }
        }
        setNode(nil, for: node.id)
        if node.kind.isPage { effects.closedTabs.insert(node.id) }
    }

    /// Gives the easel items `order`'s stacking positions, back to front.
    private mutating func restack(_ order: [EaselItemID]) {
        for (i, id) in order.enumerated() where easelItems[id]!.position != i { updateEaselItem(id) { $0.position = i } }
    }

    // MARK: Moves

    /// The distinct ids to move, without ones already carried by a moved ancestor.
    private func moveRoots(_ ids: [NodeID]) throws(CoreError) -> [NodeID] {
        var seen = Set<NodeID>()
        var unique: [NodeID] = []
        for id in ids where seen.insert(id).inserted {
            guard nodes[id] != nil else { throw .notFound("node \(id)") }
            unique.append(id)
        }
        return unique.filter { id in !unique.contains { $0 != id && isSelfOrAncestor($0, of: id) } }
    }

    private mutating func move(_ ids: [NodeID], to destination: Location, consent: CrossProfileConsent,
                               effects: inout CommandEffects) throws(CoreError) {
        let roots = try moveRoots(ids)
        guard !roots.isEmpty else { throw .invalidOperation("nothing to move") }
        try checkDestination(destination, kinds: roots.map { nodes[$0]!.kind })
        if let parent = destination.parent, roots.contains(where: { isSelfOrAncestor($0, of: parent) }) {
            throw .wouldCreateCycle
        }
        if let notice = try crossProfileNotice(moving: roots, to: destination) {
            // An easel's pictures live in its profile's folder.
            if roots.contains(where: { root in profileID(ofNode: root) != notice.targetProfileID && subtree(of: root).contains { $0.kind == .easel } }) {
                throw .invalidOperation("an easel can’t move to another profile")
            }
            guard consent == .confirmed else { throw .crossProfileMoveNeedsConfirmation(notice) }
            effects.profileChanged.formUnion(notice.affectedNodeIDs)
        }

        let key = SiblingKey(container: destination.container, parent: destination.parent)
        let current = siblings(key)
        guard (0...current.count).contains(destination.index ?? current.count) else {
            throw .invalidLocation("index \(destination.index!) of \(current.count)")
        }
        let moving = Set(roots)
        let anchor = current[(destination.index ?? current.count)...].first { !moving.contains($0) }
        var order = current.filter { !moving.contains($0) }
        order.insert(contentsOf: roots, at: anchor.flatMap { order.firstIndex(of: $0) } ?? order.count)

        let sourceKeys = Set(roots.map { SiblingKey(container: nodes[$0]!.container, parent: nodes[$0]!.parentID) })
        for id in roots {
            let wasKept = nodes[id]!.isKept
            for descendant in subtree(of: id) { updateNode(descendant.id) { $0.container = destination.container } }
            updateNode(id) { node in
                node.parentID = destination.parent
                if node.kind == .tab {
                    if !destination.container.isKept { node.homeURL = nil }
                    else if !wasKept { node.homeURL = node.url }
                }
            }
        }
        place(order, in: key)
        for source in sourceKeys where source != key { renumber(source) }
    }

    private func checkDestination(_ destination: Location, kinds: [NodeKind]) throws(CoreError) {
        guard profileID(of: destination.container) != nil else { throw .notFound("container \(destination.container)") }
        switch destination.container {
        case .kept: break
        case .temporary:
            guard kinds.allSatisfy({ $0 == .tab }) else { throw .invalidLocation("temporary tabs are tabs only") }
        case .favorites:
            guard kinds.allSatisfy(\.isPage) else { throw .invalidLocation("favorites hold tabs and apps only") }
        }
        if let parentID = destination.parent {
            guard let parent = nodes[parentID] else { throw .notFound("folder \(parentID)") }
            guard parent.kind == .folder, parent.container == destination.container else {
                throw .invalidLocation("parent must be a folder in the destination")
            }
        }
    }

    private mutating func insertNew(_ node: Node, at location: Location) throws(CoreError) {
        guard nodes[node.id] == nil, archive[node.id] == nil else { throw .duplicateID("node \(node.id)") }
        try checkDestination(location, kinds: [node.kind])
        let key = SiblingKey(container: location.container, parent: location.parent)
        var order = siblings(key)
        let index = location.index ?? order.count
        guard (0...order.count).contains(index) else { throw .invalidLocation("index \(index) of \(order.count)") }
        var node = node
        node.parentID = location.parent
        setNode(node, for: node.id)
        order.insert(node.id, at: index)
        place(order, in: key)
    }

    /// `insertNew` at the end of each location for many nodes: the destinations' current child
    /// counts are found in one pass over the nodes instead of one pass per insertion.
    private mutating func append(_ items: [NewNode], now: Date) throws(CoreError) {
        let keys = Set(items.map { SiblingKey(container: $0.location.container, parent: $0.location.parent) })
        var counts: [SiblingKey: Int] = [:]
        for node in nodes.values {
            let key = SiblingKey(container: node.container, parent: node.parentID)
            if keys.contains(key) { counts[key, default: 0] += 1 }
        }
        for item in items {
            let location = item.location
            guard location.index == nil else { throw .invalidLocation("appended nodes go at the end") }
            guard nodes[item.id] == nil, archive[item.id] == nil else { throw .duplicateID("node \(item.id)") }
            var node: Node
            switch item.content {
            case let .folder(title):
                node = Node(id: item.id, kind: .folder, container: location.container, parentID: location.parent, position: 0,
                            title: try Self.cleanName(title), createdAt: now, lastActiveAt: now)
            case let .tab(url, title):
                node = Node(id: item.id, kind: .tab, container: location.container, parentID: location.parent, position: 0,
                            title: title, url: url.removingUserInfo,
                            homeURL: location.container.isKept ? url.removingUserInfo : nil, createdAt: now, lastActiveAt: now)
            }
            try checkDestination(location, kinds: [node.kind])
            let key = SiblingKey(container: location.container, parent: location.parent)
            node.position = counts[key, default: 0]
            setNode(node, for: item.id)
            counts[key, default: 0] += 1
        }
    }

    // MARK: Helpers

    private func siblings(_ key: SiblingKey) -> [NodeID] {
        children(of: key.container, parent: key.parent).map(\.id)
    }

    private mutating func place(_ order: [NodeID], in key: SiblingKey) {
        for (i, id) in order.enumerated() {
            updateNode(id) { node in
                node.container = key.container
                node.parentID = key.parent
                node.position = i
            }
        }
    }

    private mutating func renumber(_ key: SiblingKey) { place(siblings(key), in: key) }

    private mutating func archiveTab(_ id: NodeID, reason: ArchiveReason, now: Date, effects: inout CommandEffects) {
        let tab = nodes[id]!
        setArchiveEntry(ArchiveEntry(id: id, profileID: profileID(of: tab.container)!, spaceID: tab.container.spaceID,
                                     url: tab.url, title: tab.title, archivedAt: now, reason: reason), for: id)
        setNode(nil, for: id)
        renumber(SiblingKey(container: tab.container, parent: tab.parentID))
        effects.closedTabs.insert(id)
    }

    private func checkDiscard(_ nodes: [Node], allowed: Bool) throws(CoreError) {
        let summary = DiscardSummary(
            keptTabs: nodes.count { $0.kind == .tab && $0.isKept },
            webApps: nodes.count { $0.kind == .webApp },
            folders: nodes.count { $0.kind == .folder },
            easels: nodes.count { $0.kind == .easel }
        )
        if !allowed, summary.keptTabs + summary.webApps + summary.easels > 0 { throw .wouldDiscardKeptItems(summary) }
    }

    /// Drops a space's selection when that node left the space or was removed.
    mutating func clearStaleSelections() {
        for space in spaces.values {
            guard let id = space.selectedNodeID else { continue }
            if let node = nodes[id], isVisible(node, in: space) { continue }
            spaces[space.id]!.selectedNodeID = nil
        }
    }

    /// Shows in every space again each folder whose choice no longer fits it.
    mutating func endBrokenFolderSpaces() {
        for (folder, space) in folderSpaces where folderSpaceProblem(folder, in: space) != nil { folderSpaces[folder] = nil }
    }

    /// Takes `ids` out of the split views holding them: pages a command just closed, archived, deleted or
    /// moved to another profile. A split left with one page ends.
    mutating func endSplitViews(holdingAny ids: Set<NodeID>) {
        guard !ids.isEmpty, !splitViews.isEmpty else { return }
        for (space, split) in splitViews where split.members.contains(where: ids.contains) {
            splitViews[space] = split.removing(ids)
        }
    }

    /// Takes out of each split view the pages that no longer fit its space (one left it or became a window
    /// app), and ends the splits left with one page or whose space is gone.
    mutating func endBrokenSplitViews() {
        guard !splitViews.isEmpty else { return }
        for (space, split) in splitViews where splitViewProblem(split, in: space) != nil {
            guard spaces[space] != nil else {
                splitViews[space] = nil
                continue
            }
            let misfits = Set(split.members.filter { splitViewMemberProblem($0, in: space) != nil })
            let rest = split.removing(misfits)
            splitViews[space] = rest.flatMap { splitViewProblem($0, in: space) == nil ? $0 : nil }
        }
    }

    @discardableResult
    private func profile(_ id: ProfileID) throws(CoreError) -> Profile {
        guard let p = profiles[id] else { throw .notFound("profile \(id)") }
        return p
    }

    @discardableResult
    private func space(_ id: SpaceID) throws(CoreError) -> Space {
        guard let s = spaces[id] else { throw .notFound("space \(id)") }
        return s
    }

    @discardableResult
    private func node(_ id: NodeID) throws(CoreError) -> Node {
        guard let n = nodes[id] else { throw .notFound("node \(id)") }
        return n
    }

    @discardableResult
    private func easelItem(_ id: EaselItemID) throws(CoreError) -> EaselItem {
        guard let item = easelItems[id] else { throw .notFound("easel item \(id)") }
        return item
    }

    private static func cleanName(_ name: String) throws(CoreError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .invalidName }
        return trimmed
    }

    private static func cleanIcon(_ icon: String?) -> String? {
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    private static func check(_ settings: SpaceSettings) throws(CoreError) {
        guard settings.accent.isValid, settings.tint.isValid else { throw .invalidSettings("color components must be in 0...1") }
        if let interval = settings.archiveTemporaryTabsAfter, !(interval.isFinite && interval > 0) {
            throw .invalidSettings("archive interval must be positive")
        }
    }
}
