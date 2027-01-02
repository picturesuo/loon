// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Joins several lists of kept items into the one list a profile's spaces share: the lists each space had before
/// schema 7, and the pinned tabs of each Arc space an import brings. Folders of the same name in the same place join.
/// A tab pinned at the same address in the same place as one from an earlier list is a repeat: the earlier one stays
/// and the repeat is handed back in `repeats` for the archive. Two tabs of one list are never repeats of each other,
/// since the person put both there. Nothing joins a one-space folder, which would hide it in the other spaces.
struct KeptJoin {
    /// The joined list: the items of the root (nil) and of each folder, in order, with their new parents and positions.
    private(set) var children: [NodeID?: [Node]] = [:]
    /// Each joined folder and each repeat, and the item that stays in its place.
    private(set) var standsFor: [NodeID: NodeID] = [:]
    private(set) var repeats: [Node] = []
    private var index: [Key: [NodeID]] = [:]

    private struct Key: Hashable {
        enum Content: Hashable {
            case folder(String)
            case page(URL)
        }
        var parent: NodeID?
        var content: Content
    }

    /// Joins one more list, whose folders must come before what they hold and siblings in their order. Later lists'
    /// folders never join those in `apart`.
    mutating func add(_ list: [Node], apart: Set<NodeID> = []) {
        // This list's own items and the earlier ones already matched: none of them can match again.
        var taken = Set<NodeID>()
        for node in list {
            let parent = node.parentID.map(stays)
            let key = Self.content(of: node).map { Key(parent: parent, content: $0) }
            let candidates = key.flatMap { index[$0] } ?? []
            if let match = candidates.first(where: { !taken.contains($0) && canStand($0, under: parent, for: node) }) {
                taken.insert(match)
                standsFor[node.id] = match
                let i = children[parent]!.firstIndex { $0.id == match }!
                if node.kind == .folder {
                    if node.isExpanded { children[parent]![i].isExpanded = true }
                } else {
                    if children[parent]![i].customTitle == nil { children[parent]![i].customTitle = node.customTitle }
                    repeats.append(node)
                }
            } else {
                var added = node
                added.parentID = parent
                added.position = children[parent, default: []].count
                children[parent, default: []].append(added)
                if let key, !apart.contains(node.id) { index[key, default: []].append(node.id) }
                taken.insert(node.id)
            }
        }
    }

    /// The item now in `id`'s place: itself unless it joined another.
    func stays(_ id: NodeID) -> NodeID { standsFor[id] ?? id }

    /// The top-level item holding `id`, or `id` itself at the top level.
    func top(of id: NodeID) -> NodeID {
        let parents = Dictionary(children.flatMap { parent, nodes in nodes.map { ($0.id, parent) } }, uniquingKeysWith: { first, _ in first })
        var top = id
        while let parent = parents[top] ?? nil { top = parent }
        return top
    }

    /// `split` with each repeat replaced by the tab that stays. A split that would show one tab twice loses the
    /// second pane, and is nil when one page is left.
    func repointed(_ split: SplitView) -> SplitView? {
        var seen = Set<NodeID>()
        let doubled = Set(split.members.filter { !seen.insert(stays($0)).inserted })
        guard var rest = split.removing(doubled) else { return nil }
        rest.members = rest.members.map(stays)
        return rest
    }

    /// Only folders and plain tabs can join; web apps and easels always stay as they are.
    private static func content(of node: Node) -> Key.Content? {
        switch node.kind {
        case .folder: .folder(node.displayTitle)
        case .tab: (node.homeURL ?? node.url).map(Key.Content.page)
        case .webApp, .easel: nil
        }
    }

    /// Two tabs the person gave different names are two pins, whatever their address.
    private func canStand(_ id: NodeID, under parent: NodeID?, for node: Node) -> Bool {
        guard node.kind == .tab, let name = node.customTitle,
              let other = children[parent]?.first(where: { $0.id == id })?.customTitle else { return true }
        return name == other
    }
}

extension BrowserState {
    /// Gives each profile one kept list, joined from `lists`, the kept items each of its spaces had, in the order of
    /// the space buttons. Every item keeps its id. A repeat goes to the archive, and selections and splits that named
    /// it name the tab that stays. A list that breaks the model is refused, so no item is dropped in silence.
    mutating func joinKeptLists(_ lists: [SpaceID: [Node]], now: Date) throws(CoreError) {
        for space in lists.keys where spaces[space] == nil { throw .invalidState("kept items of missing space \(space)") }
        for profile in orderedProfiles {
            var join = KeptJoin()
            let own = spaces(in: profile.id)
            for space in own {
                join.add(try Self.parentsFirst(lists[space.id] ?? []).map { node in
                    var node = node
                    node.container = .kept(profile.id)
                    return node
                })
            }
            for node in join.children.values.joined() { setNode(node, for: node.id) }
            for node in join.repeats {
                let from = own.first { lists[$0.id]?.contains { $0.id == node.id } == true }
                setArchiveEntry(ArchiveEntry(id: node.id, profileID: profile.id, spaceID: from?.id, url: node.url ?? node.homeURL,
                                             title: node.displayTitle, archivedAt: now, reason: .closed), for: node.id)
            }
            for space in own {
                if let selected = space.selectedNodeID { spaces[space.id]!.selectedNodeID = join.stays(selected) }
                if let split = splitViews[space.id] { splitViews[space.id] = join.repointed(split) }
            }
        }
    }

    /// One list's items, each folder before what it holds and siblings in order. Refuses a list with an item that is
    /// in no folder of the list, or with positions that have gaps.
    static func parentsFirst(_ list: [Node]) throws(CoreError) -> [Node] {
        let groups = Dictionary(grouping: list, by: \.parentID).mapValues { $0.sorted(by: isOrderedBefore) }
        var result: [Node] = [], gap = false
        func walk(_ parent: NodeID?) {
            for (i, node) in (groups[parent] ?? []).enumerated() {
                gap = gap || node.position != i
                result.append(node)
                if node.kind == .folder { walk(node.id) }
            }
        }
        walk(nil)
        guard !gap, result.count == list.count else { throw .invalidState("kept items are not dense, or lack their folder") }
        return result
    }
}
