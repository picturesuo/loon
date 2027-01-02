// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The complete durable product state. A plain value: commands produce a new
/// state, and the store persists the difference in one transaction.
public struct BrowserState: Hashable, Sendable {
    public internal(set) var boosts: [Boost] = []
    public internal(set) var profiles: [ProfileID: Profile]
    public internal(set) var spaces: [SpaceID: Space]
    /// Changed only through `setNode` and `updateNode`, which record each id in `touched` and keep `siblingGroups`.
    public private(set) var nodes: [NodeID: Node]
    /// The ids of each sibling group of `nodes`, whatever their positions: one group's children are read without going
    /// through every node of the library, which at thousands of items made each move and sidebar list cost as much as
    /// reading all of them. Derived from `nodes`, so equality and hashing leave it out.
    private var siblingGroups: [SiblingKey: Set<NodeID>] = [:]
    /// Changed only through `setArchiveEntry` and `updateArchiveEntry`, which record each id in `touched`.
    public private(set) var archive: [NodeID: ArchiveEntry]
    /// The space the browser shows. Always refers to an existing space.
    public internal(set) var selectedSpaceID: SpaceID
    /// The split view of each space that has one: at most one per space.
    public internal(set) var splitViews: [SpaceID: SplitView]
    /// The space of each one-space folder: a top-level kept folder that shows, with everything in it, only there.
    /// A folder without an entry shows in every space of its profile. Each entry passes `folderSpaceProblem`.
    public internal(set) var folderSpaces: [NodeID: SpaceID] = [:]
    /// The sidebar's width, row height and hidden kept items, the same in every space.
    public internal(set) var sidebar: SidebarLayout
    /// The notes, pictures and snapshots on every easel. Changed only through `setEaselItem` and
    /// `updateEaselItem`, which record each id in `touched`.
    public private(set) var easelItems: [EaselItemID: EaselItem]
    /// The nodes and archive entries written since `applying` began. A record of the last change, not part
    /// of the state: equality and hashing leave it out.
    var touched = Touched()

    /// Ids a change wrote. A commit checks and saves only these rows instead of every node of the library,
    /// which is why `nodes` and `archive` have private setters: a write that skipped `touched` would be
    /// neither checked nor saved. A written row may still hold its earlier value.
    struct Touched: Sendable {
        var nodes = Set<NodeID>()
        var archive = Set<NodeID>()
        var easelItems = Set<EaselItemID>()
    }

    /// Compares every stored property but `touched`.
    public static func == (a: BrowserState, b: BrowserState) -> Bool {
        a.boosts == b.boosts && a.profiles == b.profiles && a.spaces == b.spaces && a.nodes == b.nodes && a.archive == b.archive
            && a.selectedSpaceID == b.selectedSpaceID && a.splitViews == b.splitViews && a.folderSpaces == b.folderSpaces
            && a.sidebar == b.sidebar
            && a.easelItems == b.easelItems
    }

    /// Whether this state differs from `old` when one change made it from `old` with `touched` naming what it wrote:
    /// `!=` without reading every node of the library.
    func differs(fromBeforeChange old: BrowserState) -> Bool {
        if boosts != old.boosts || profiles != old.profiles || spaces != old.spaces || selectedSpaceID != old.selectedSpaceID
            || splitViews != old.splitViews || folderSpaces != old.folderSpaces || sidebar != old.sidebar { return true }
        return touched.nodes.contains { nodes[$0] != old.nodes[$0] } || touched.archive.contains { archive[$0] != old.archive[$0] }
            || touched.easelItems.contains { easelItems[$0] != old.easelItems[$0] }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(boosts)
        hasher.combine(profiles)
        hasher.combine(spaces)
        hasher.combine(nodes)
        hasher.combine(archive)
        hasher.combine(selectedSpaceID)
        hasher.combine(splitViews)
        hasher.combine(folderSpaces)
        hasher.combine(sidebar)
        hasher.combine(easelItems)
    }

    init(
        profiles: [ProfileID: Profile], spaces: [SpaceID: Space], nodes: [NodeID: Node],
        archive: [NodeID: ArchiveEntry], selectedSpaceID: SpaceID, splitViews: [SpaceID: SplitView] = [:],
        sidebar: SidebarLayout = SidebarLayout(), easelItems: [EaselItemID: EaselItem] = [:]
    ) {
        self.profiles = profiles
        self.spaces = spaces
        self.nodes = nodes
        self.siblingGroups = Self.index(nodes)
        self.archive = archive
        self.selectedSpaceID = selectedSpaceID
        self.splitViews = splitViews
        self.sidebar = sidebar
        self.easelItems = easelItems
    }

    /// A state with one profile holding one space, Home with its loon icon unless named otherwise.
    public static func initial(
        profileID: ProfileID = ProfileID(), profileName: String = "Personal",
        spaceID: SpaceID = SpaceID(), spaceName: String = Space.homeName
    ) -> BrowserState {
        BrowserState(
            profiles: [profileID: Profile(id: profileID, name: profileName, position: 0, lastSelectedSpaceID: spaceID)],
            spaces: [spaceID: Space(id: spaceID, profileID: profileID, name: spaceName,
                                    icon: spaceName == Space.homeName ? Space.homeIcon : nil, position: 0)],
            nodes: [:],
            archive: [:],
            selectedSpaceID: spaceID
        )
    }

    // MARK: Queries

    public var selectedSpace: Space { spaces[selectedSpaceID]! }
    public var selectedProfile: Profile { profiles[selectedSpace.profileID]! }

    /// Profiles in display order.
    public var orderedProfiles: [Profile] { profiles.values.sorted { $0.position < $1.position } }

    /// A profile's spaces in display order.
    public func spaces(in profileID: ProfileID) -> [Space] {
        spaces.values.filter { $0.profileID == profileID }.sorted { $0.position < $1.position }
    }

    /// Children of a container root (`parent == nil`) or of a folder, in order.
    public func children(of container: Container, parent: NodeID? = nil) -> [Node] {
        (siblingGroups[SiblingKey(container: container, parent: parent)] ?? []).compactMap { nodes[$0] }.sorted(by: Self.isOrderedBefore)
    }

    /// The ids of the children of a container root (`parent == nil`) or of a folder, in no order: for a reader that
    /// orders them itself, or wants only some of them.
    public func childIDs(of container: Container, parent: NodeID? = nil) -> Set<NodeID> {
        siblingGroups[SiblingKey(container: container, parent: parent)] ?? []
    }

    private static func index(_ nodes: [NodeID: Node]) -> [SiblingKey: Set<NodeID>] {
        var index: [SiblingKey: Set<NodeID>] = [:]
        for node in nodes.values { index[node.siblingKey, default: []].insert(node.id) }
        return index
    }

    /// Moves `id` in `siblingGroups` from the group of `before` to that of `after`, either nil when there is none.
    private mutating func reindex(_ id: NodeID, from before: SiblingKey?, to after: SiblingKey?) {
        guard before != after else { return }
        if let before {
            siblingGroups[before]?.remove(id)
            if siblingGroups[before]?.isEmpty == true { siblingGroups[before] = nil }
        }
        if let after { siblingGroups[after, default: []].insert(id) }
    }

    /// The order of siblings: `children(of:parent:)` sorts by it, and so must anything that groups children itself.
    public static func isOrderedBefore(_ a: Node, _ b: Node) -> Bool { a.position < b.position }

    /// Children of a folder, in order.
    public func children(ofFolder folderID: NodeID) -> [Node] {
        guard let folder = nodes[folderID] else { return [] }
        return children(of: folder.container, parent: folderID)
    }

    /// The profile that owns a container.
    public func profileID(of container: Container) -> ProfileID? {
        switch container {
        case .temporary(let id): spaces[id]?.profileID
        case .kept(let id), .favorites(let id): profiles[id] == nil ? nil : id
        }
    }

    /// The profile that owns a node, i.e. the website data store it must load in.
    public func profileID(ofNode id: NodeID) -> ProfileID? {
        nodes[id].flatMap { profileID(of: $0.container) }
    }

    /// The node and all of its descendants, depth first.
    public func subtree(of id: NodeID) -> [Node] {
        guard let node = nodes[id] else { return [] }
        var result = [node]
        if node.kind == .folder {
            for child in children(of: node.container, parent: id) { result += subtree(of: child.id) }
        }
        return result
    }

    /// Whether `ancestor` is `id` or encloses it.
    public func isSelfOrAncestor(_ ancestor: NodeID, of id: NodeID) -> Bool {
        var current: NodeID? = id
        var steps = 0
        while let c = current, steps <= nodes.count {
            if c == ancestor { return true }
            current = nodes[c]?.parentID
            steps += 1
        }
        return false
    }

    /// The only space that shows a node: its own for a temporary tab, its top-level folder's for a node of a one-space
    /// folder. Nil when every space of its profile shows it.
    public func onlySpace(of node: Node) -> SpaceID? {
        if let space = node.container.spaceID { return space }
        guard !folderSpaces.isEmpty, case .kept = node.container else { return nil }
        var top = node, steps = 0
        // Bounded, since a library is asked before its folders are known to hold no cycle.
        while let parent = top.parentID.flatMap({ nodes[$0] }), steps < nodes.count {
            top = parent
            steps += 1
        }
        return folderSpaces[top.id]
    }

    /// Whether `space` shows `node`: the one answer every list, window and check follows. A profile's kept items and
    /// favorites show in each of its spaces, except what a one-space folder holds.
    public func isVisible(_ node: Node, in space: Space) -> Bool {
        guard profileID(of: node.container) == space.profileID else { return false }
        return onlySpace(of: node).map { $0 == space.id } ?? true
    }

    /// Why the folder `id` cannot show only in the space `spaceID`, or nil when it can: only a top-level kept folder
    /// has a choice of its own, among its profile's spaces.
    public func folderSpaceProblem(_ id: NodeID, in spaceID: SpaceID) -> CoreError? {
        guard let folder = nodes[id] else { return .notFound("node \(id)") }
        guard let space = spaces[spaceID] else { return .notFound("space \(spaceID)") }
        guard folder.kind == .folder, folder.parentID == nil, case .kept(let profile) = folder.container else {
            return .invalidOperation("only a kept folder outside other folders can show in one space")
        }
        guard space.profileID == profile else { return .invalidLocation("a folder’s space must be in its profile") }
        return nil
    }

    /// Why `split` cannot be the split view of the space `spaceID`, or nil when it can: two to four
    /// different tabs or web apps the space shows (its temporary tabs and its profile's kept items and
    /// favorites), no web app that opens in its own window, and shares in range (`sharesAreValid`).
    public func splitViewProblem(_ split: SplitView, in spaceID: SpaceID) -> CoreError? {
        guard spaces[spaceID] != nil else { return .notFound("space \(spaceID)") }
        guard split.members.count >= 2, Set(split.members).count == split.members.count else {
            return .invalidOperation("a split view needs two different pages")
        }
        guard split.members.count <= SplitView.maximumPages else {
            return .invalidOperation("a split view shows at most \(SplitView.maximumPages) pages")
        }
        for id in split.members {
            if let problem = splitViewMemberProblem(id, in: spaceID) { return problem }
        }
        guard split.sharesAreValid else {
            return split.members.count == 2
                ? .invalidSettings("split view share must be in \(SplitView.leadingFractionRange)")
                : .invalidSettings("split view shares must be in range and fill each row")
        }
        return nil
    }

    /// Why the node `id` cannot be a page of a split view of the space `spaceID`, or nil when it can.
    public func splitViewMemberProblem(_ id: NodeID, in spaceID: SpaceID) -> CoreError? {
        guard let space = spaces[spaceID] else { return .notFound("space \(spaceID)") }
        guard let node = nodes[id] else { return .notFound("node \(id)") }
        guard node.kind != .folder else { return .invalidOperation("a folder can’t be in a split view") }
        guard node.kind != .easel else { return .invalidOperation("an easel can’t be in a split view") }
        guard isVisible(node, in: space) else { return .invalidOperation("a split view’s pages must be in its space") }
        guard !(node.kind == .webApp && node.displayMode == .window) else {
            return .invalidOperation("a web app that opens in its own window can’t be in a split view")
        }
        return nil
    }

    /// An easel's items, back to front.
    public func items(onEasel id: NodeID) -> [EaselItem] {
        easelItems.values.filter { $0.easelID == id }.sorted { $0.position < $1.position }
    }

    /// Archive entries, newest first.
    public func archiveEntries(in profileID: ProfileID) -> [ArchiveEntry] {
        archive.values.filter { $0.profileID == profileID }.sorted {
            $0.archivedAt != $1.archivedAt ? $0.archivedAt > $1.archivedAt : $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
        }
    }

    // MARK: Writing nodes and archive entries

    mutating func setNode(_ node: Node?, for id: NodeID) {
        let before = nodes[id]?.siblingKey
        nodes[id] = node
        reindex(id, from: before, to: node?.siblingKey)
        touched.nodes.insert(id)
    }

    /// Changes the node `id`, which must exist.
    mutating func updateNode(_ id: NodeID, _ change: (inout Node) -> Void) {
        let before = nodes[id]!.siblingKey
        change(&nodes[id]!)
        reindex(id, from: before, to: nodes[id]!.siblingKey)
        touched.nodes.insert(id)
    }

    mutating func setArchiveEntry(_ entry: ArchiveEntry?, for id: NodeID) {
        archive[id] = entry
        touched.archive.insert(id)
    }

    /// Changes the archive entry `id`, which must exist.
    mutating func updateArchiveEntry(_ id: NodeID, _ change: (inout ArchiveEntry) -> Void) {
        change(&archive[id]!)
        touched.archive.insert(id)
    }

    mutating func setEaselItem(_ item: EaselItem?, for id: EaselItemID) {
        easelItems[id] = item
        touched.easelItems.insert(id)
    }

    /// Changes the easel item `id`, which must exist.
    mutating func updateEaselItem(_ id: EaselItemID, _ change: (inout EaselItem) -> Void) {
        change(&easelItems[id]!)
        touched.easelItems.insert(id)
    }

    /// Whether this state, which one commit made from `old` with `touched` naming what it wrote, has other rows
    /// than `old`: other nodes, a node in another place or of another kind, a folder opened or closed, the kept items
    /// hidden or shown, a folder in other spaces, or other split views. The cost follows the commit, not the library's size.
    func hasOtherRows(than old: BrowserState) -> Bool {
        splitViews != old.splitViews || nodesPlacedOtherwise(than: old).map { !$0.isEmpty } ?? true
    }

    /// The nodes this state, made by one commit from `old` with `touched` naming what it wrote, places otherwise: added,
    /// removed, or of another container, parent, position, kind or openness. Nil when it changed what places every
    /// row: which folders show in one space only, or whether the kept items are hidden.
    func nodesPlacedOtherwise(than old: BrowserState) -> Set<NodeID>? {
        if folderSpaces != old.folderSpaces || sidebar.hidesKeptItems != old.sidebar.hidesKeptItems { return nil }
        return touched.nodes.filter { id in
            let before = old.nodes[id], after = nodes[id]
            return before?.container != after?.container || before?.parentID != after?.parentID
                || before?.position != after?.position || before?.kind != after?.kind
                || before?.isExpanded != after?.isExpanded
        }
    }

    /// The spaces that a window showing them draws otherwise than in `old`, when one commit made this state from `old`
    /// with `touched` naming what it wrote, and closed the pages of `unloaded`, whose nodes it left alone. A node
    /// reaches the space listing it or, kept or a favorite, every space of its profile, as a folder shown in other
    /// spaces does; a profile, a space, a Boost,
    /// an easel's item and the sidebar's layout reach every space. When a node was last shown and which page a space
    /// remembers are drawn by no window. The cost follows the commit, not the library's size.
    func spacesDrawnOtherwise(than old: BrowserState, unloaded: Set<NodeID>) -> Set<SpaceID> {
        func remembersNothing(_ profile: Profile) -> Profile {
            var profile = profile
            profile.lastSelectedSpaceID = selectedSpaceID
            return profile
        }
        func remembersNothing(_ space: Space) -> Space {
            var space = space
            space.selectedNodeID = nil
            return space
        }
        if boosts != old.boosts || sidebar != old.sidebar || !touched.easelItems.isEmpty
            || profiles.mapValues(remembersNothing) != old.profiles.mapValues(remembersNothing)
            || spaces.mapValues(remembersNothing) != old.spaces.mapValues(remembersNothing) {
            return Set(spaces.keys).union(old.spaces.keys)
        }
        var changed = Set(spaces.keys.filter { splitViews[$0] != old.splitViews[$0] })
        var containers = Set<Container>()
        for id in touched.nodes.union(unloaded) {
            let before = old.nodes[id], after = nodes[id]
            if !unloaded.contains(id), var before, let after {
                before.lastActiveAt = after.lastActiveAt
                if before == after { continue }
            }
            containers.formUnion([before, after].compactMap { $0?.container })
        }
        if folderSpaces != old.folderSpaces {
            for id in Set(folderSpaces.keys).union(old.folderSpaces.keys) where folderSpaces[id] != old.folderSpaces[id] {
                containers.formUnion([old.nodes[id], nodes[id]].compactMap { $0?.container })
            }
        }
        for container in containers {
            if let space = container.spaceID {
                changed.insert(space)
            } else if let profile = profileID(of: container) {
                changed.formUnion(spaces(in: profile).map(\.id))
            }
        }
        return changed
    }

    // MARK: Invariants

    /// Checks every structural invariant. The store runs this on load and
    /// refuses a database that fails it instead of repairing it silently.
    public func validate() throws(CoreError) {
        try validateProfilesAndSpaces()
        var siblingPositions: [SiblingKey: [Int]] = [:]
        for node in nodes.values {
            try validate(node)
            siblingPositions[node.siblingKey, default: []].append(node.position)
        }
        for (key, positions) in siblingPositions { try checkDense(positions, "children of \(key)") }
        for entry in archive.values { try validate(entry) }
        try validateFolderSpaces()
        try validateSplitViews()
        var stacks: [NodeID: [Int]] = [:]
        for item in easelItems.values {
            try validate(item)
            stacks[item.easelID, default: []].append(item.position)
        }
        for (easel, positions) in stacks { try checkDense(positions, "items of easel \(easel)") }
    }

    /// Checks the same invariants as `validate()` where they can have broken since `old`, which must have held
    /// them all, when `touched` names every node and archive entry that differs from `old`. An untouched node
    /// or entry keeps its own fields, its place and its id's absence from the other table; it can only be
    /// broken through what it refers to. So this checks the profiles, spaces and split views (a few rows),
    /// each touched node and entry, and the sibling groups a touched node entered or left. It falls back to
    /// `validate()` when a profile or space is gone or a space changed profile, which untouched nodes and
    /// entries may name, and when a folder is gone or changed kind or container, which untouched children may
    /// name. A cycle needs a node whose parent changed, which is touched, so checking touched nodes finds it.
    func validate(changesFrom old: BrowserState) throws(CoreError) {
        let ownersKept = old.profiles.keys.allSatisfy { profiles[$0] != nil }
            && old.spaces.values.allSatisfy { spaces[$0.id]?.profileID == $0.profileID }
        guard ownersKept else { return try validate() }
        try validateProfilesAndSpaces()
        var changedGroups = Set<SiblingKey>()
        for id in touched.nodes {
            let before = old.nodes[id], after = nodes[id]
            if let before, before.kind == .folder, after?.kind != .folder || after?.container != before.container {
                return try validate()
            }
            // Its items name it, untouched or not.
            if let before, before.kind == .easel, after?.kind != .easel { return try validate() }
            if let after { try validate(after) }
            if before?.siblingKey != after?.siblingKey || before?.position != after?.position {
                if let before { changedGroups.insert(before.siblingKey) }
                if let after { changedGroups.insert(after.siblingKey) }
            }
        }
        if !changedGroups.isEmpty {
            for key in changedGroups {
                try checkDense((siblingGroups[key] ?? []).compactMap { nodes[$0]?.position }, "children of \(key)")
            }
        }
        for id in touched.archive {
            guard let entry = archive[id] else { continue }
            guard nodes[id] == nil else { throw .invalidState("node \(id) is also archived") }
            try validate(entry)
        }
        try validateFolderSpaces()
        try validateSplitViews()
        var changedStacks = Set<NodeID>()
        for id in touched.easelItems {
            if let item = easelItems[id] {
                try validate(item)
                changedStacks.insert(item.easelID)
            }
            if let item = old.easelItems[id] { changedStacks.insert(item.easelID) }
        }
        if !changedStacks.isEmpty {
            var stacks: [NodeID: [Int]] = [:]
            for item in easelItems.values where changedStacks.contains(item.easelID) {
                stacks[item.easelID, default: []].append(item.position)
            }
            for easel in changedStacks { try checkDense(stacks[easel] ?? [], "items of easel \(easel)") }
        }
    }

    private func validateProfilesAndSpaces() throws(CoreError) {
        func fail(_ reason: String) -> CoreError { .invalidState(reason) }

        guard !profiles.isEmpty else { throw fail("no profiles") }
        guard SidebarLayout.widthRange.contains(sidebar.width) else { throw fail("sidebar width out of range") }
        guard spaces[selectedSpaceID] != nil else { throw fail("selected space \(selectedSpaceID) missing") }
        try checkDense(profiles.values.map(\.position), "profiles")

        for profile in profiles.values {
            let own = spaces(in: profile.id)
            guard !own.isEmpty else { throw fail("profile \(profile.id) has no spaces") }
            try checkDense(own.map(\.position), "spaces of profile \(profile.id)")
            guard spaces[profile.lastSelectedSpaceID]?.profileID == profile.id else {
                throw fail("profile \(profile.id) last space is not its own")
            }
        }
        for space in spaces.values {
            guard profiles[space.profileID] != nil else { throw fail("space \(space.id) has no profile") }
            guard space.settings.accent.isValid, space.settings.tint.isValid,
                  space.settings.archiveTemporaryTabsAfter.map({ $0.isFinite && $0 > 0 }) ?? true
            else { throw fail("space \(space.id) settings out of range") }
            if let selected = space.selectedNodeID {
                guard let node = nodes[selected], node.kind != .folder, isVisible(node, in: space)
                else { throw fail("space \(space.id) selection invalid") }
            }
        }
    }

    /// The invariants of one node apart from its siblings' positions.
    private func validate(_ node: Node) throws(CoreError) {
        func fail(_ reason: String) -> CoreError { .invalidState(reason) }

        guard profileID(of: node.container) != nil else { throw fail("node \(node.id) container missing") }
        switch node.container {
        case .kept: break
        case .temporary:
            guard node.kind == .tab, node.parentID == nil else { throw fail("temporary node \(node.id) must be a root tab") }
        case .favorites:
            guard node.kind.isPage, node.parentID == nil else { throw fail("favorite \(node.id) must be a root tab or app") }
        }
        switch node.kind {
        case .folder:
            guard node.url == nil, node.homeURL == nil, node.displayMode == nil else { throw fail("folder \(node.id) has URLs") }
        case .tab:
            guard node.displayMode == nil else { throw fail("tab \(node.id) has a display mode") }
        case .webApp:
            guard node.homeURL != nil, node.displayMode != nil, node.container.isKept else {
                throw fail("web app \(node.id) incomplete")
            }
        case .easel:
            guard node.url == nil, node.homeURL == nil, node.displayMode == nil else { throw fail("easel \(node.id) has URLs") }
        }
        if let parentID = node.parentID {
            guard let parent = nodes[parentID], parent.kind == .folder, parent.container == node.container else {
                throw fail("node \(node.id) parent invalid")
            }
            guard !isSelfOrAncestor(node.id, of: parentID) else { throw fail("node \(node.id) is in a cycle") }
        }
        guard archive[node.id] == nil else { throw fail("node \(node.id) is also archived") }
    }

    private func validate(_ item: EaselItem) throws(CoreError) {
        guard nodes[item.easelID]?.kind == .easel else { throw .invalidState("easel item \(item.id) is on no easel") }
        guard item.frame.isValid else { throw .invalidState("easel item \(item.id) frame out of range") }
        guard item.kind == .snapshot || item.sourceURL == nil else { throw .invalidState("easel item \(item.id) has an address") }
    }

    private func validate(_ entry: ArchiveEntry) throws(CoreError) {
        guard profiles[entry.profileID] != nil else { throw .invalidState("archive entry \(entry.id) has no profile") }
        if let spaceID = entry.spaceID {
            guard spaces[spaceID]?.profileID == entry.profileID else { throw .invalidState("archive entry \(entry.id) space invalid") }
        }
    }

    private func validateFolderSpaces() throws(CoreError) {
        for (folder, space) in folderSpaces {
            if let problem = folderSpaceProblem(folder, in: space) {
                throw .invalidState("space of folder \(folder) invalid: \(problem)")
            }
        }
    }

    private func validateSplitViews() throws(CoreError) {
        for (spaceID, split) in splitViews {
            if let problem = splitViewProblem(split, in: spaceID) {
                throw .invalidState("split view of space \(spaceID) invalid: \(problem)")
            }
        }
    }

    private func checkDense(_ positions: [Int], _ what: String) throws(CoreError) {
        guard positions.sorted() == Array(0..<positions.count) else {
            throw .invalidState("positions of \(what) are not dense: \(positions.sorted())")
        }
    }
}

struct SiblingKey: Hashable, CustomStringConvertible {
    var container: Container
    var parent: NodeID?
    var description: String { "\(container)/\(parent?.description ?? "root")" }
}

extension Node {
    var siblingKey: SiblingKey { SiblingKey(container: container, parent: parentID) }
}
