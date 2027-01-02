// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a library this build creates starts with when its welcome's first step ends with no import: six favorites,
/// Home with an empty Read later folder, and Work with an empty Projects folder, each folder shown only in its space.
/// `LoonStore.endStarterSetOffer(workSettings:)` adds it once and keeps a `Record` of it, so an import can take away
/// the starter items the person never opened, moved or renamed (`removal(of:from:)`), and the import's Undo can put
/// them back (`Removal.restoreCommands`). See docs/macos.md, Welcome.
public enum StarterSet {
    public struct Favorite: Hashable, Sendable {
        public var title: String
        public var url: URL
        /// An icon on the favorite's own site, for a site that gives a request without cookies no icon from its home
        /// page or `/favicon.ico`.
        public var icon: URL?
    }

    /// In the order the favorites grid shows them.
    public static let favorites: [Favorite] = [
        Favorite(title: "Gmail", url: URL(string: "https://mail.google.com/")!),
        // Without cookies calendar.google.com sends its home page on to the sign-in site and answers /favicon.ico
        // with a web page.
        Favorite(title: "Google Calendar", url: URL(string: "https://calendar.google.com/")!,
                 icon: URL(string: "https://calendar.google.com/googlecalendar/images/favicons_2020q4/calendar_31.ico")!),
        Favorite(title: "Google Drive", url: URL(string: "https://drive.google.com/")!),
        Favorite(title: "YouTube", url: URL(string: "https://www.youtube.com/")!),
        Favorite(title: "Spotify", url: URL(string: "https://open.spotify.com/")!),
        Favorite(title: "Wikipedia", url: URL(string: "https://www.wikipedia.org/")!),
    ]
    public static let homeFolder = "Read later"
    public static let workSpace = "Work"
    public static let workIcon = "briefcase"
    public static let workFolder = "Projects"

    /// Whether `state` may take the starter set: one profile with one space, and nothing kept or in favorites. Temporary
    /// tabs do not count, so a first launch that opened a link from another app still gets it.
    public static func fits(_ state: BrowserState) -> Bool {
        state.profiles.count == 1 && state.spaces.count == 1 && !state.nodes.values.contains { $0.container.isKept }
    }

    /// The commands that add the set to `state`, which must `fit`. `workSettings` is the next accent the shell gives a
    /// new space. The ids are the caller's, so the record can name them.
    public static func commands(for state: BrowserState, workSettings: SpaceSettings, work: SpaceID,
                                folders: (home: NodeID, work: NodeID), favorites ids: [NodeID]) -> [Command] {
        let home = state.selectedSpace
        let profile = home.profileID
        var commands: [Command] = [
            .createSpace(id: work, profileID: profile, name: workSpace, icon: workIcon, settings: workSettings, index: 1),
            .createFolder(id: folders.home, title: homeFolder, at: Location(.kept(profile))),
            .setFolderSpace(folders.home, home.id),
            .createFolder(id: folders.work, title: workFolder, at: Location(.kept(profile))),
            .setFolderSpace(folders.work, work),
        ]
        for (id, favorite) in zip(ids, favorites) {
            commands.append(.openTab(id: id, url: favorite.url, title: favorite.title, at: Location(.favorites(profile))))
        }
        return commands
    }

    // MARK: What was added

    /// The starter items as they were added: what an untouched one still is. Saved as JSON in the `meta` row
    /// `starter_set`.
    public struct Record: Codable, Hashable, Sendable {
        public struct Item: Codable, Hashable, Sendable {
            public var id: UUID
            public var isFolder: Bool
            public var title: String
            /// A favorite's address; nil for a folder.
            public var url: URL?
            public var position: Int
            /// The one space a folder shows in.
            public var space: UUID?
        }

        public struct SpaceItem: Codable, Hashable, Sendable {
            public var id: UUID
            public var name: String
            public var icon: String?
            public var position: Int
            public var settings: SpaceSettings
        }

        public var profile: UUID
        public var space: SpaceItem?
        /// Folders, then favorites, each in their order.
        public var items: [Item]

        /// The record of `added`, the starter set's ids, as `state` holds them right after they were added.
        static func of(work: SpaceID, items added: [NodeID], in state: BrowserState) -> Record? {
            guard let space = state.spaces[work] else { return nil }
            var items: [Item] = []
            for id in added {
                guard let node = state.nodes[id] else { return nil }
                items.append(Item(id: id.rawValue, isFolder: node.kind == .folder, title: node.title,
                                  url: node.kind == .folder ? nil : node.url, position: node.position,
                                  space: state.folderSpaces[id]?.rawValue))
            }
            return Record(profile: space.profileID.rawValue,
                          space: SpaceItem(id: work.rawValue, name: space.name, icon: space.icon, position: space.position,
                                           settings: space.settings),
                          items: items)
        }
    }

    /// Whether `item` is as it was added, but for its place: never opened (its activity time is still its creation time,
    /// and its address and title the ones it was given), still at the top level of its container, never renamed, and for
    /// a folder still empty, open as it was and in its one space. `inOrder` decides whether it was moved.
    static func isUnopened(_ item: Record.Item, profile: ProfileID, in state: BrowserState) -> Bool {
        let id = NodeID(item.id)
        guard let node = state.nodes[id], node.parentID == nil, node.title == item.title, node.customTitle == nil,
              node.lastActiveAt == node.createdAt else { return false }
        if item.isFolder {
            return node.kind == .folder && node.container == .kept(profile) && node.isExpanded
                && state.folderSpaces[id]?.rawValue == item.space && !state.nodes.values.contains { $0.parentID == id }
        }
        return node.kind == .tab && node.container == .favorites(profile) && node.url == item.url && node.homeURL == item.url
    }

    /// The items of `items` still in their recorded order: those in every longest run of them whose places now rise as
    /// their recorded places do. So moving one favorite to the front or the end moves only it, while two swapped
    /// favorites both count as moved, either being the one the person dragged. At most six items, so every run is tried.
    static func inOrder(_ items: [Record.Item], in state: BrowserState) -> Set<UUID> {
        let placed = items.compactMap { item in state.nodes[NodeID(item.id)].map { (item, $0.position) } }
            .sorted { $0.0.position < $1.0.position }
        var longest = 0
        var kept: Set<UUID> = []
        for mask in 0..<(1 << placed.count) {
            let run = placed.indices.filter { mask & (1 << $0) != 0 }
            guard zip(run, run.dropFirst()).allSatisfy({ placed[$0].1 < placed[$1].1 }) else { continue }
            let ids = Set(run.map { placed[$0].0.id })
            if run.count > longest {
                longest = run.count
                kept = ids
            } else if run.count == longest {
                kept.formIntersection(ids)
            }
        }
        return kept
    }

    /// The items of `record` as they are now: unopened and in order (`isUnopened`, `inOrder`), each with the place it has
    /// now, which Undo puts it back at.
    static func untouchedItems(of record: Record, profile: ProfileID, in state: BrowserState) -> [Record.Item] {
        let unopened = record.items.filter { isUnopened($0, profile: profile, in: state) }
        let ordered = inOrder(unopened.filter(\.isFolder), in: state).union(inOrder(unopened.filter { !$0.isFolder }, in: state))
        return unopened.filter { ordered.contains($0.id) }.map { item in
            var now = item
            now.position = state.nodes[NodeID(item.id)]?.position ?? item.position
            return now
        }
    }

    /// Whether the Work space is as it was added: same name, icon, place and look, nothing ever selected in it, no tab
    /// or split in it now or archived from it.
    static func isUntouched(_ item: Record.SpaceItem, profile: ProfileID, in state: BrowserState) -> Bool {
        let id = SpaceID(item.id)
        guard let space = state.spaces[id], space.profileID == profile, space.name == item.name, space.icon == item.icon,
              space.position == item.position, space.settings == item.settings, space.selectedNodeID == nil,
              state.splitViews[id] == nil else { return false }
        return !state.nodes.values.contains { $0.container == .temporary(id) }
            && !state.archive.values.contains { $0.spaceID == id }
    }

    // MARK: Taking it away for an import

    /// The untouched starter items an import takes away first, and how its Undo puts them back.
    public struct Removal: Hashable, Sendable {
        public var profile: ProfileID
        /// Folders, then favorites, each with the place it had when it was taken away.
        public var items: [Record.Item] = []
        public var space: Record.SpaceItem?

        public var isEmpty: Bool { items.isEmpty && space == nil }

        /// One batch: the folders and favorites, then the space, whose folders went with them.
        public var commands: [Command] {
            items.map { .deleteNode(NodeID($0.id), discardKeptItems: true) } + (space.map { [.deleteSpace(SpaceID($0.id))] } ?? [])
        }

        /// The commands that put the removed items back into `state` with their ids, names and addresses, once `leaving`
        /// (the nodes and spaces the same batch removes first) are gone: each at the place it had when taken away,
        /// inserted from the first place up, so the items left between them keep their order. An item whose id is in use
        /// again stays out.
        public func restoreCommands(for state: BrowserState, leaving nodes: Set<NodeID>,
                                    spaces leavingSpaces: Set<SpaceID>) -> [Command] {
            guard state.profiles[profile] != nil else { return [] }
            var commands: [Command] = []
            var restoredSpace: SpaceID?
            if let space, state.spaces[SpaceID(space.id)] == nil {
                let count = state.spaces(in: profile).filter { !leavingSpaces.contains($0.id) }.count
                commands.append(.createSpace(id: SpaceID(space.id), profileID: profile, name: space.name, icon: space.icon,
                                             settings: space.settings, index: min(space.position, count)))
                restoredSpace = SpaceID(space.id)
            }
            for container in [Container.kept(profile), .favorites(profile)] {
                var count = state.children(of: container).filter { !nodes.contains($0.id) }.count
                let wanted = items.filter { ($0.isFolder ? Container.kept(profile) : .favorites(profile)) == container }
                for item in wanted.sorted(by: { $0.position < $1.position }) {
                    let id = NodeID(item.id)
                    guard state.nodes[id] == nil, state.archive[id] == nil else { continue }
                    let at = Location(container, index: min(item.position, count))
                    if item.isFolder {
                        commands.append(.createFolder(id: id, title: item.title, at: at))
                        if let space = item.space.map(SpaceID.init),
                           space == restoredSpace || (state.spaces[space] != nil && !leavingSpaces.contains(space)) {
                            commands.append(.setFolderSpace(id, space))
                        }
                    } else if let url = item.url {
                        commands.append(.openTab(id: id, url: url, title: item.title, at: at))
                    }
                    count += 1
                }
            }
            return commands
        }
    }

    /// The starter items of `record` still untouched in `state`, which an import takes away before adding what it
    /// brings. The Work space goes only when it is untouched too, every folder kept to it goes with this removal, and
    /// it is not its profile's last space.
    public static func removal(of record: Record?, from state: BrowserState) -> Removal? {
        guard let record else { return nil }
        let profile = ProfileID(record.profile)
        guard state.profiles[profile] != nil else { return nil }
        var removal = Removal(profile: profile)
        removal.items = untouchedItems(of: record, profile: profile, in: state)
        let removed = Set(removal.items.map(\.id))
        if let space = record.space, isUntouched(space, profile: profile, in: state), state.spaces(in: profile).count > 1,
           !state.folderSpaces.contains(where: { $0.value.rawValue == space.id && !removed.contains($0.key.rawValue) }) {
            removal.space = space
        }
        return removal.isEmpty ? nil : removal
    }
}
