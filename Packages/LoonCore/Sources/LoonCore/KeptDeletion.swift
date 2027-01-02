// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Deleting a kept tab, a favorite or a folder without losing a tab: the kept tabs go to the archive as closed ones,
/// and `undo(in:)` puts them and their folders back. The archive cannot hold a web app or an easel, so those are
/// deleted for good, with consent.
public struct KeptDeletion: Sendable {
    private let root: Node
    /// The folders and tabs `undo(in:)` puts back, each folder before what it holds.
    private let nodes: [Node]
    /// The one space that showed the deleted folder, when it was kept to one.
    private let space: SpaceID?

    /// The kept tabs that go to the archive, in sidebar order.
    public var tabs: [NodeID] { nodes.filter { $0.kind == .tab }.map(\.id) }

    public init?(of id: NodeID, in state: BrowserState) {
        guard let root = state.nodes[id], root.isKept else { return nil }
        self.root = root
        space = state.folderSpaces[id]
        nodes = state.subtree(of: id).filter { $0.kind == .tab || $0.kind == .folder }
    }

    /// The commands that delete it, as one batch. `homeResets` put tabs on their home pages first, so the archive
    /// holds the page each was kept for. `space` is where a tab restored from the archive opens.
    public func commands(homeResets: [Command], into space: SpaceID, discardKeptItems: Bool) -> [Command] {
        let tabs = tabs
        var commands = homeResets
        // Only a tab outside the kept items is archived when it closes.
        if !tabs.isEmpty { commands.append(.move(tabs, to: Location(.temporary(space), index: 0))) }
        commands += tabs.map { .closeTab($0) }
        if root.kind != .tab { commands.append(.deleteNode(root.id, discardKeptItems: discardKeptItems)) }
        return commands
    }

    /// The commands that put back the folders and every tab still in the archive, as one batch: where they were, or at
    /// the end of the kept items when the folder around them is gone, and in every space when the only space that showed
    /// them is gone. A tab restored since and archived for being idle stays there. Empty when no tab is left to put back.
    public func undo(in state: BrowserState) -> [Command] {
        func isDeleted(_ id: NodeID) -> Bool { state.archive[id]?.reason == .closed }
        guard tabs.contains(where: isDeleted) else { return [] }
        var place = Location(root.container)
        if root.parentID == nil || root.parentID.flatMap({ state.nodes[$0]?.container }) == root.container {
            place.parent = root.parentID
            place.index = min(root.position, state.children(of: root.container, parent: root.parentID).count)
        }
        var commands: [Command] = []
        for node in nodes {
            // Inside a folder made again there is nothing else, so appending keeps the order.
            let location = node.id == root.id ? place : Location(node.container, parent: node.parentID)
            if node.kind == .folder {
                commands.append(.createFolder(id: node.id, title: node.title, at: location))
                if !node.isExpanded { commands.append(.setFolderExpanded(node.id, false)) }
            } else if isDeleted(node.id) {
                commands.append(.restoreArchived(node.id, at: location))
                if let name = node.customTitle { commands.append(.setCustomTitle(node.id, name)) }
            }
        }
        if let space, state.spaces[space] != nil { commands.append(.setFolderSpace(root.id, space)) }
        return commands
    }
}
