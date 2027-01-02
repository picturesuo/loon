// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the files Arc keeps in its own folder (`~/Library/Application Support/Arc`) and plans bringing its
/// profiles, spaces, favorites, pinned tabs, folders, Today tabs, split views, archived tabs and visited sites into
/// Loon in one change. Arc publishes none of these formats; the keys read here are the ones public parsers of
/// Arc's sidebar file read (see docs/import.md), and anything else in the files is skipped and counted, never a
/// failure. Nothing here reads cookies, saved passwords or anything else that needs the Keychain.
public enum ArcSidebarImport {
    /// A sidebar or archive file larger than this is refused before it is decoded.
    public static let maximumFileSize = 32 * 1024 * 1024
    /// A sidebar with more items than this is refused.
    public static let maximumItems = 50_000
    /// The newest archive entries brought over; older ones are left in Arc.
    public static let maximumArchiveEntries = 2_000
    /// The busiest sites of each profile's history brought into site completion.
    public static let maximumSites = SiteMemory.capacity

    /// The files read, relative to Arc's folder.
    public static let sidebarFile = "StorableSidebar.json"
    public static let archiveFile = "StorableArchiveItems.json"
    public static let localStateFile = "User Data/Local State"

    /// One of Arc's profiles: its default one, or another by the name of its folder under `User Data`.
    public enum ArcProfile: Hashable, Sendable {
        case `default`
        case custom(directory: String)

        /// The profile's folder under `User Data`.
        public var directory: String {
            switch self {
            case .default: "Default"
            case .custom(let directory): directory
            }
        }
    }

    public struct Space: Hashable, Sendable {
        public var id: String
        public var title: String
        public var profile: ArcProfile
        /// The item holding the space's pinned tree, and the one holding its Today tabs.
        public var pinnedContainerID: String?
        public var unpinnedContainerID: String?
        /// Its emoji, or the match for its symbol (`symbolIcons`); nil for neither, for which `plan`'s `spaceIcon`
        /// gives one.
        public var icon: String?
        /// The theme's first color, opaque.
        public var color: RGBAColor?
    }

    public struct Item: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            /// `savedURL` as written, `savedTitle`, and when the tab was last active.
            case tab(url: String?, title: String, lastActiveAt: Date?)
            /// A space's pinned or Today list, or a profile's favorites.
            case container
            case folder
            /// Two or more tabs side by side, its members its children, with each one's share of the width when
            /// Arc saved one per member.
            case split(widths: [Double]?)
            /// Anything else, such as an easel or a note, by the key Arc saves it under.
            case other(String)
        }

        public var id: String
        /// A name the person gave it, or nil.
        public var title: String?
        public var childIDs: [String]
        public var kind: Kind
    }

    /// The favorites of one Arc profile: the children of `containerID`.
    public struct Favorites: Hashable, Sendable {
        public var profile: ArcProfile
        public var containerID: String
    }

    public struct Sidebar: Hashable, Sendable {
        /// In Arc's order.
        public var spaces: [Space]
        public var items: [String: Item]
        public var favorites: [Favorites]

        /// The Arc profiles it holds a space or favorites of.
        public var profiles: [ArcProfile] {
            Set(spaces.map(\.profile)).union(favorites.map(\.profile)).sorted { $0.directory < $1.directory }
        }
    }

    /// A tab Arc archived.
    public struct ArchivedTab: Hashable, Sendable {
        public var id: String
        public var url: String?
        public var title: String
        public var archivedAt: Date
        /// The space it was archived from.
        public var spaceID: String?
        /// Arc's `manual` (closed by the person) or `auto` (archived after a while).
        public var closedByPerson: Bool
    }

    /// Everything read from one Arc folder.
    public struct Library: Hashable, Sendable {
        public var sidebar: Sidebar
        /// The Arc profiles the sidebar holds a space or favorites of, the ones `plan` brings over.
        public var profiles: [ArcProfile] { sidebar.profiles }
        public var archive: [ArchivedTab] = []
        /// Arc's name for each profile, by its folder.
        public var profileNames: [String: String] = [:]
        /// Each profile's visited sites, busiest first, at most `maximumSites`.
        public var sites: [ArcProfile: [SiteVisit]] = [:]
        /// Optional files that were there but could not be read, such as a history Arc holds locked.
        public var unreadableFiles: [String] = []
    }

    /// Why nothing could be read. Nothing is written for any of these.
    public enum Rejection: Error, Hashable, Sendable {
        /// Arc's sidebar file is not there.
        case noSidebar
        /// macOS refused to let Loon read Arc's folder.
        case accessDenied
        /// The sidebar file is not complete JSON, as while Arc is saving it.
        case notReadable
        /// The file is JSON but holds no sidebar Loon recognizes.
        case notASidebar
        case tooLarge
        case tooManyItems
    }

    /// How the reader reaches files, so tests can confine it to a folder they made.
    public struct FileAccess: Sendable {
        /// One name in a folder, by what it is. A link is never followed, so it is `other` whatever it points at.
        public struct Entry: Hashable, Sendable {
            public enum Kind: Hashable, Sendable { case file, directory, other }
            public var name: String
            public var kind: Kind
            public var size: Int

            public init(name: String, kind: Kind, size: Int = 0) {
                self.name = name
                self.kind = kind
                self.size = size
            }
        }

        /// The file's size, or nil when there is none.
        public var size: @Sendable (URL) throws -> Int?
        public var contents: @Sendable (URL) throws -> Data
        public var copy: @Sendable (_ from: URL, _ to: URL) throws -> Void
        /// A folder's entries, or nil when there is no folder there.
        public var list: @Sendable (URL) throws -> [Entry]?

        public init(size: @escaping @Sendable (URL) throws -> Int?, contents: @escaping @Sendable (URL) throws -> Data,
                    copy: @escaping @Sendable (URL, URL) throws -> Void,
                    list: @escaping @Sendable (URL) throws -> [Entry]? = { _ in nil }) {
            self.size = size
            self.contents = contents
            self.copy = copy
            self.list = list
        }

        public static let disk = FileAccess(
            size: { url in
                do {
                    return try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    return nil
                }
            },
            contents: { try Data(contentsOf: $0) },
            copy: { try FileManager.default.copyItem(at: $0, to: $1) },
            list: { url in
                let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
                let children: [URL]
                do {
                    children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    return nil
                }
                return try children.map { child in
                    let values = try child.resourceValues(forKeys: Set(keys))
                    let kind: Entry.Kind = values.isSymbolicLink == true ? .other
                        : values.isDirectory == true ? .directory : values.isRegularFile == true ? .file : .other
                    return Entry(name: child.lastPathComponent, kind: kind, size: values.fileSize ?? 0)
                }
            })
    }
}

// MARK: - Reading

extension ArcSidebarImport {
    /// Reads Arc's folder `root`. The sidebar file must be there; the archive, the profiles' names and their
    /// histories are read when present, and one that cannot be read is named in `unreadableFiles`. Each
    /// history is copied into `scratch` and read from the copy, which is then deleted, because Arc may hold
    /// the original open.
    public static func read(folder root: URL, scratch: URL, access: FileAccess = .disk) throws(Rejection) -> Library {
        var library = Library(sidebar: try readSidebar(folder: root, access: access))

        func optional(_ path: String) -> Data? {
            let url = root.appending(path: path)
            do {
                guard let size = try access.size(url) else { return nil }
                guard size <= maximumFileSize else {
                    library.unreadableFiles.append(path)
                    return nil
                }
                return try access.contents(url)
            } catch {
                library.unreadableFiles.append(path)
                return nil
            }
        }
        if let archive = optional(archiveFile) {
            if let entries = decodeArchive(archive) { library.archive = entries } else { library.unreadableFiles.append(archiveFile) }
        }
        if let state = optional(localStateFile) {
            if let names = decodeProfileNames(state) { library.profileNames = names } else { library.unreadableFiles.append(localStateFile) }
        }
        for profile in library.profiles where isPlainFolderName(profile.directory) {
            let path = "User Data/\(profile.directory)/History"
            do {
                if let sites = try readHistory(root.appending(path: path), scratch: scratch, access: access) {
                    library.sites[profile] = sites
                }
            } catch {
                library.unreadableFiles.append(path)
            }
        }
        return library
    }

    /// Whether Arc's folder `root` has a sidebar file to read. A folder macOS refuses to show Loon counts as having one:
    /// it is not known to be missing, and reading it is what asks for leave.
    public static func hasSidebar(folder root: URL, access: FileAccess = .disk) -> Bool {
        do { return try access.size(root.appending(path: sidebarFile)) != nil } catch { return isPermissionError(error) }
    }

    /// Reads only the sidebar file in Arc's folder `root`.
    public static func readSidebar(folder root: URL, access: FileAccess = .disk) throws(Rejection) -> Sidebar {
        let sidebarURL = root.appending(path: sidebarFile)
        let data: Data
        do {
            guard let size = try access.size(sidebarURL) else { throw Rejection.noSidebar }
            guard size <= maximumFileSize else { throw Rejection.tooLarge }
            data = try access.contents(sidebarURL)
        } catch let rejection as Rejection {
            throw rejection
        } catch {
            throw isPermissionError(error) ? .accessDenied : .notReadable
        }
        return try decodeSidebar(data)
    }

    /// A profile folder named in the sidebar file is used in a path only when it is one plain folder name.
    static func isPlainFolderName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoPermission { return true }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [error as NSError, underlying].compactMap({ $0 }) where candidate.domain == NSPOSIXErrorDomain {
            if candidate.code == Int(EPERM) || candidate.code == Int(EACCES) { return true }
        }
        return false
    }

    /// The history's sites, busiest first: its `urls` rows grouped by site, visit and typed counts summed and
    /// the latest visit kept. Nil when the profile has no history file.
    static func readHistory(_ url: URL, scratch: URL, access: FileAccess) throws -> [SiteVisit]? {
        let read = try ArcSignIns.readCopy(of: url, prefix: "arc-history-", scratch: scratch, access: access) { database in
            try database.query("SELECT url, visit_count, typed_count, last_visit_time FROM urls") { s throws(CoreError) in
                (s.text(0), s.int(1), s.int(2), s.int(3))
            }
        }
        guard let rows = read else { return nil }
        var sites: [String: SiteVisit] = [:]
        for (address, visits, typed, lastVisit) in rows {
            guard let site = SiteMemory.site(of: URL(string: address)) else { continue }
            let date = chromiumDate(microseconds: lastVisit)
            var visit = sites[site] ?? SiteVisit(site: site, visitCount: 0, typedCount: 0, lastVisit: date)
            visit.visitCount = SiteMemory.saturatingSum(visit.visitCount, max(visits, 0))
            visit.typedCount = SiteMemory.saturatingSum(visit.typedCount, max(typed, 0))
            visit.lastVisit = max(visit.lastVisit, date)
            sites[site] = visit
        }
        let busiest = sites.values.filter { $0.visitCount > 0 }.sorted { a, b in
            if a.visitCount != b.visitCount { return a.visitCount > b.visitCount }
            if a.lastVisit != b.lastVisit { return a.lastVisit > b.lastVisit }
            return a.site < b.site
        }
        return Array(busiest.prefix(maximumSites)).map { visit in
            var visit = visit
            visit.typedCount = min(visit.typedCount, visit.visitCount)
            return visit
        }
    }

    /// Chromium's time: microseconds since 1601-01-01 UTC.
    static func chromiumDate(microseconds: Int) -> Date {
        Date(timeIntervalSince1970: Double(microseconds) / 1_000_000 - 11_644_473_600)
    }

    /// Arc's profiles' names, by folder, from Chromium's `Local State` (`profile.info_cache.<folder>.name`).
    static func decodeProfileNames(_ data: Data) -> [String: String]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let cache = (root["profile"] as? [String: Any])?["info_cache"] as? [String: Any] ?? [:]
        var names: [String: String] = [:]
        for (folder, value) in cache {
            if let name = (value as? [String: Any])?["name"] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                names[folder] = name
            }
        }
        return names
    }

    /// Decodes `StorableSidebar.json`. Its `sidebar.containers` list holds one object with both a `spaces` and
    /// an `items` list; in each, an object follows its id. Space order is the synced order when one is saved,
    /// else the order of the `spaces` list.
    public static func decodeSidebar(_ data: Data) throws(Rejection) -> Sidebar {
        guard data.count <= maximumFileSize else { throw .tooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw .notReadable }
        let sidebar = root["sidebar"] as? [String: Any]
        let containers = sidebar?["containers"] as? [Any] ?? []
        guard let container = containers.lazy.compactMap({ $0 as? [String: Any] })
            .first(where: { $0["spaces"] is [Any] && $0["items"] is [Any] }) else { throw .notASidebar }

        let itemObjects = (container["items"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        guard itemObjects.count <= maximumItems else { throw .tooManyItems }
        var items: [String: Item] = [:]
        for object in itemObjects {
            guard let item = decodeItem(object) else { continue }
            items[item.id] = item
        }

        var spaces: [Space] = []
        for object in (container["spaces"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) {
            guard let id = object["id"] as? String else { continue }
            let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let (pinned, unpinned) = containerIDs(object["newContainerIDs"] as? [Any] ?? object["containerIDs"] as? [Any] ?? [])
            let fallback = containerIDs(object["containerIDs"] as? [Any] ?? [])
            spaces.append(Space(id: id, title: title?.isEmpty == false ? title! : "Space",
                                profile: profile(object["profile"]),
                                pinnedContainerID: pinned ?? fallback.pinned, unpinnedContainerID: unpinned ?? fallback.unpinned,
                                icon: icon(object["customInfo"]), color: themeColor(object["customInfo"])))
        }
        let order = orderedSpaceIDs(root) ?? orderedSpaceIDs(sidebar ?? [:]) ?? []
        if !order.isEmpty {
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let original = Dictionary(spaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            spaces.sort { a, b in
                switch (rank[a.id], rank[b.id]) {
                case let (x?, y?): x < y
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): original[a.id]! < original[b.id]!
                }
            }
        }

        var favorites: [Favorites] = []
        var tag: ArcProfile?
        for element in container["topAppsContainerIDs"] as? [Any] ?? [] {
            if let id = element as? String {
                favorites.append(Favorites(profile: tag ?? .default, containerID: id))
                tag = nil
            } else {
                tag = profile(element)
            }
        }
        return Sidebar(spaces: spaces, items: items, favorites: favorites)
    }

    private static func orderedSpaceIDs(_ root: [String: Any]) -> [String]? {
        let firebase = (((root["firebaseSyncState"] as? [String: Any])?["syncData"] as? [String: Any])?["orderedSpaceIDs"]
            as? [String: Any])?["value"] as? [Any]
        let synced = (((root["sidebarSyncState"] as? [String: Any])?["container"] as? [String: Any])?["value"]
            as? [String: Any])?["orderedSpaceIDs"] as? [Any]
        let ids = (firebase ?? synced)?.compactMap { $0 as? String }
        return ids?.isEmpty == false ? ids : nil
    }

    /// `{"default": true}`, or `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}`.
    private static func profile(_ value: Any?) -> ArcProfile {
        guard let object = value as? [String: Any],
              let custom = (object["custom"] as? [String: Any])?["_0"] as? [String: Any],
              let directory = custom["directoryBasename"] as? String, !directory.isEmpty, directory != "Default" else { return .default }
        return .custom(directory: directory)
    }

    /// `["pinned", id, "unpinned", id]` or `[{"pinned": {}}, id, {"unpinned": {…}}, id]`: the id after each marker.
    private static func containerIDs(_ list: [Any]) -> (pinned: String?, unpinned: String?) {
        var pinned: String?, unpinned: String?
        var marker: String?
        for element in list {
            if let object = element as? [String: Any] {
                marker = object.keys.first { $0 == "pinned" || $0 == "unpinned" }
            } else if let text = element as? String {
                if text == "pinned" || text == "unpinned" {
                    marker = text
                } else {
                    if marker == "pinned", pinned == nil { pinned = text }
                    if marker == "unpinned", unpinned == nil { unpinned = text }
                    marker = nil
                }
            }
        }
        return (pinned, unpinned)
    }

    private static func decodeItem(_ object: [String: Any]) -> Item? {
        guard let id = object["id"] as? String else { return nil }
        let title = (object["title"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let children = (object["childrenIds"] as? [Any] ?? []).compactMap { $0 as? String }
        let data = object["data"] as? [String: Any] ?? [:]
        let kind: Item.Kind
        if let tab = data["tab"] as? [String: Any] {
            let active = (tab["timeLastActiveAt"] as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
            kind = .tab(url: tab["savedURL"] as? String, title: tab["savedTitle"] as? String ?? "", lastActiveAt: active)
        } else if data["itemContainer"] != nil {
            kind = .container
        } else if let split = data["splitView"] as? [String: Any] {
            kind = .split(widths: splitWidths(split["itemWidthFactors"], children: children))
        } else if data.isEmpty || data["list"] != nil {
            // A folder carries a title and children and no page; public parsers read it so whatever else it holds.
            kind = title != nil || !children.isEmpty ? .folder : .other("empty")
        } else {
            kind = .other(data.keys.sorted().first ?? "unknown")
        }
        return Item(id: id, title: title, childIDs: children, kind: kind)
    }

    /// `itemWidthFactors`, as one number per member in order or as member ids each followed by its number (public
    /// readers of Arc's file have seen both); nil unless every member has one.
    private static func splitWidths(_ value: Any?, children: [String]) -> [Double]? {
        guard let list = value as? [Any], !children.isEmpty else { return nil }
        let numbers = list.compactMap { ($0 as? NSNumber)?.doubleValue }
        if numbers.count == list.count { return numbers.count == children.count ? numbers : nil }
        var byID: [String: Double] = [:]
        var pending: String?
        for element in list {
            if let id = element as? String { pending = id } else if let id = pending, let number = element as? NSNumber {
                byID[id] = number.doubleValue
                pending = nil
            }
        }
        let widths = children.compactMap { byID[$0] }
        return widths.count == children.count ? widths : nil
    }

    /// The space's theme color: the picked color of a one-color theme, else the first color of a gradient,
    /// else the palette's middle tone. Arc saves extended sRGB components, which may stray outside 0...1.
    private static func themeColor(_ customInfo: Any?) -> RGBAColor? {
        guard let theme = (customInfo as? [String: Any])?["windowTheme"] as? [String: Any] else { return nil }
        func object(_ value: Any?, _ path: [String]) -> Any? {
            path.reduce(value) { current, key in (current as? [String: Any])?[key] }
        }
        let style = object(theme, ["background", "single", "_0", "style", "color", "_0"])
        let candidates: [Any?] = [
            object(style, ["blendedSingleColor", "_0", "color"]),
            (object(style, ["blendedGradient", "_0", "baseColors"]) as? [Any])?.first,
            object(theme, ["primaryColorPalette", "midTone"]),
        ]
        for candidate in candidates {
            guard let color = candidate as? [String: Any],
                  let red = (color["red"] as? NSNumber)?.doubleValue, let green = (color["green"] as? NSNumber)?.doubleValue,
                  let blue = (color["blue"] as? NSNumber)?.doubleValue,
                  [red, green, blue].allSatisfy(\.isFinite) else { continue }
            func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
            return RGBAColor(red: clamp(red), green: clamp(green), blue: clamp(blue))
        }
        return nil
    }

    /// Decodes `StorableArchiveItems.json`: its `items` list, an object after each id, each holding the archived
    /// `sidebarItem`, `archivedAt` (seconds since 2001), `reason` and the space in `source.space._0`.
    static func decodeArchive(_ data: Data) -> [ArchivedTab]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var entries: [ArchivedTab] = []
        for object in (root["items"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) {
            guard let sidebarItem = object["sidebarItem"] as? [String: Any], let item = decodeItem(sidebarItem),
                  case let .tab(url, title, _) = item.kind else { continue }
            let archivedAt = (object["archivedAt"] as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) } ?? .distantPast
            let space = ((object["source"] as? [String: Any])?["space"] as? [String: Any])?["_0"] as? String
            entries.append(ArchivedTab(id: item.id, url: url, title: item.title ?? title, archivedAt: archivedAt, spaceID: space,
                                       closedByPerson: (object["reason"] as? String) == "manual"))
        }
        return entries
    }
}

// MARK: - Planning

extension ArcSidebarImport {
    /// What an import brings over, for its summary.
    public struct Counts: Hashable, Sendable {
        public var profiles = 0
        public var spaces = 0
        public var favorites = 0
        /// Pinned tabs and folders.
        public var pinnedTabs = 0
        public var folders = 0
        public var todayTabs = 0
        public var splits = 0
        public var archived = 0
        /// Sites added to or updated in site completion.
        public var sites = 0
        /// Items an earlier import already brought over, still in the library or its archive.
        public var alreadyImported = 0
        /// Addresses that are not web pages (`arc:`, `file:`, `chrome-extension:` and so on), or none.
        public var notWebPages = 0
        /// Addresses whose user name or password was left out.
        public var removedUserInfo = 0
        /// Items Arc saves that Loon has no place for, by the key Arc saves them under, such as `easel`.
        public var skippedKinds: [String: Int] = [:]
        /// Arc profiles left out because Loon is still removing a profile of that identity.
        public var skippedProfiles = 0
        /// Archive entries past `maximumArchiveEntries`.
        public var olderArchived = 0

        /// Folders and tabs in spaces and favorites.
        public var sidebarItems: Int { favorites + pinnedTabs + folders + todayTabs }
        public var skipped: Int { notWebPages + skippedKinds.values.reduce(0, +) }
    }

    /// Everything one import added, so it can be taken back.
    public struct Undo: Hashable, Sendable {
        public var profiles: [ProfileID] = []
        public var spaces: [SpaceID] = []
        public var nodes: [NodeID] = []
        public var archive: [NodeID] = []
        /// The space shown before the import.
        public var selectedSpaceID: SpaceID
        /// The untouched starter items the import took away first, which Undo puts back.
        public var starterSet: StarterSet.Removal?

        public init(selectedSpaceID: SpaceID) { self.selectedSpaceID = selectedSpaceID }

        /// The commands that remove what the import added from `state`, as one batch: its folders and tabs
        /// wherever they now are (or the archive, for a tab closed since), its archive entries, its spaces with
        /// their open tabs and its profiles with everything in them, then the starter items it took away, then the space
        /// shown before. Site visits stay.
        public func commands(for state: BrowserState) -> [Command] {
            let addedNodes = Set(nodes)
            let removedProfiles = profiles.filter { state.profiles[$0] != nil }
            let removedSpaces = spaces.filter { id in
                guard let space = state.spaces[id] else { return false }
                return !removedProfiles.contains(space.profileID)
            }
            var commands: [Command] = []
            for id in nodes where state.nodes[id] != nil {
                // A node inside another added node goes with it.
                var parent = state.nodes[id]?.parentID, carried = false
                while let current = parent {
                    if addedNodes.contains(current) { carried = true; break }
                    parent = state.nodes[current]?.parentID
                }
                if !carried { commands.append(.deleteNode(id, discardKeptItems: true)) }
            }
            let archived = (archive + nodes).filter { state.archive[$0] != nil }
            if !archived.isEmpty { commands.append(.deleteArchived(archived)) }
            commands += removedSpaces.map { .deleteSpace($0) }
            commands += removedProfiles.map { .deleteProfile($0, discardKeptItems: true) }
            if let starterSet {
                commands += starterSet.restoreCommands(for: state, leaving: addedNodes, spaces: Set(removedSpaces))
            }
            commands.append(.selectSpace(selectedSpaceID))
            return commands
        }
    }

    /// The commands that bring a library over, and what they bring.
    public struct Plan: Sendable {
        /// One atomic batch for `LoonStore.performArcImport(_:)`.
        public var commands: [Command] = []
        /// The busiest sites of each profile's history, to merge into its site completion.
        public var siteVisits: [ProfileID: [SiteVisit]] = [:]
        public var counts = Counts()
        /// The first space in Arc's order: the one to show afterwards.
        public var firstSpaceID: SpaceID?
        public var undo: Undo
        /// Profiles this import created, in order, with Arc's name for each.
        public var createdProfiles: [ProfileID] = []

        public var isEmpty: Bool { commands.isEmpty && siteVisits.isEmpty }
    }

    /// The Loon profile an Arc profile's things go into when Arc is brought into `profile`: `profile` itself for
    /// Arc's default one, and for each other one the Loon profile `plan` creates or created for it.
    public static func loonProfileID(for arc: ArcProfile, into profile: ProfileID) -> ProfileID {
        guard case .custom(let directory) = arc else { return profile }
        return ProfileID(stableID(["profile", directory, profile.description]))
    }

    /// The Loon profile an earlier import of `sidebar` went into (the `into` of `loonProfileID`): the one, `preferred`
    /// first, in which a space of the sidebar is found as that import made it. Nil when none of its spaces is in Loon.
    public static func importedInto(_ sidebar: Sidebar, state: BrowserState, preferred: ProfileID? = nil) -> ProfileID? {
        let candidates = (preferred.map { [$0] } ?? []) + state.orderedProfiles.map(\.id).filter { $0 != preferred }
        return candidates.first { into in
            state.profiles[into] != nil && sidebar.spaces.contains { space in
                state.spaces[spaceID(for: space, in: loonProfileID(for: space.profile, into: into))] != nil
            }
        }
    }

    /// The Loon space `arcSpace` becomes in the Loon profile its Arc profile goes into.
    static func spaceID(for arcSpace: Space, in loon: ProfileID) -> SpaceID {
        SpaceID(stableID(["space", arcSpace.id, loon.description]))
    }

    /// Plans bringing `library` into the library `state`. Arc's default profile goes into `profile`; each other
    /// Arc profile becomes a Loon profile named as in Arc. Every profile, space, folder, tab and archive entry
    /// gets an ID made from Arc's own ID and the Loon profile, so importing again adds only what is new, under
    /// its Arc parent's counterpart wherever that now is, and never removes, moves or renames anything. Profiles
    /// in `reservedProfiles` (deleted, their data not yet removed) are left out. `spaceSettings` dresses a new
    /// space given its position in its profile. `spaceIcon` gives a new space without an Arc icon one, given
    /// its position among the spaces this plan makes; nil leaves it without one. The pinned tabs of every space join
    /// the profile's one kept list after what is already there (`KeptJoin`); a repeat goes to the archive, dated `now`.
    public static func plan(_ library: Library, into profile: ProfileID, state: BrowserState,
                            reservedProfiles: Set<ProfileID> = [],
                            spaceSettings: (Int) -> SpaceSettings = { _ in SpaceSettings() },
                            spaceIcon: (Int) -> String? = { _ in nil }, now: Date = Date()) throws(CoreError) -> Plan {
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        var plan = Plan(undo: Undo(selectedSpaceID: state.selectedSpaceID))
        var nodes: [NewNode] = []
        var customTitles: [(NodeID, String)] = []
        var setup: [Command] = []
        var spacesPerProfile: [ProfileID: Int] = [:]
        var importedSpaces: [String: SpaceID] = [:]
        var firstSpaceOfProfile: [ProfileID: SpaceID] = [:]
        var splitCandidates: [SpaceID: (split: SplitView, lastActive: Date)] = [:]
        var visited = Set<String>()
        // One space's pinned items, folders before what they hold, until they join their profile's list.
        var pins: [Node] = []
        var kept: [(profile: ProfileID, join: KeptJoin)] = []
        // Folders of Arc's holding something an earlier import brought.
        var importedBefore = Set<NodeID>()
        var repeated: [ArchiveEntry] = []

        func loonProfile(_ arc: ArcProfile) -> ProfileID? {
            let id = loonProfileID(for: arc, into: profile)
            if id != profile, reservedProfiles.contains(id) { return nil }
            return id
        }
        func profileExists(_ id: ProfileID) -> Bool { state.profiles[id] != nil || plan.createdProfiles.contains(id) }
        func exists(_ id: NodeID) -> Bool { state.nodes[id] != nil || state.archive[id] != nil }
        var skippedProfiles = Set<ArcProfile>()

        func webAddress(_ text: String?) -> URL? {
            guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
            return url
        }

        enum Place { case pinned, today, favorites }

        /// Arc's theme color becomes the space's accent and its tint's hue; the tint's own strength stays none.
        func dressed(_ settings: SpaceSettings, _ arcSpace: Space) -> SpaceSettings {
            guard let color = arcSpace.color else { return settings }
            var settings = settings
            settings.accent = color
            settings.tint = RGBAColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
            return settings
        }

        /// Adds `ids` and what they hold at `location`. Outside the pinned tree, which alone holds folders, a folder's
        /// tabs go in a row where it was; a split's tabs always do.
        func add(_ ids: [String], at location: Location, top: Location, in loon: ProfileID, place: Place, space: SpaceID?) {
            for itemID in ids {
                guard let item = library.sidebar.items[itemID], visited.insert(itemID).inserted else { continue }
                let id = NodeID(stableID(["node", item.id, loon.description]))
                switch item.kind {
                case let .tab(address, title, _):
                    guard let url = webAddress(address) else {
                        plan.counts.notWebPages += 1
                        continue
                    }
                    if exists(id) {
                        plan.counts.alreadyImported += 1
                        if let folder = location.parent { importedBefore.insert(folder) }
                        continue
                    }
                    if url.hasUserInfo { plan.counts.removedUserInfo += 1 }
                    if place == .pinned {
                        let address = url.removingUserInfo
                        pins.append(Node(id: id, kind: .tab, container: location.container, parentID: location.parent, position: 0,
                                         title: title, customTitle: item.title, url: address, homeURL: address,
                                         createdAt: now, lastActiveAt: now))
                        continue
                    }
                    nodes.append(NewNode(id: id, .tab(url: url.removingUserInfo, title: title), at: location))
                    if let custom = item.title { customTitles.append((id, custom)) }
                    plan.undo.nodes.append(id)
                    switch place {
                    case .pinned: break
                    case .today: plan.counts.todayTabs += 1
                    case .favorites: plan.counts.favorites += 1
                    }
                case .folder:
                    guard place == .pinned else {
                        add(item.childIDs, at: location, top: top, in: loon, place: place, space: space)
                        continue
                    }
                    let inside: Location
                    if let existing = state.nodes[id] {
                        plan.counts.alreadyImported += 1
                        if let folder = location.parent { importedBefore.insert(folder) }
                        inside = existing.kind == .folder && state.profileID(ofNode: id) == loon
                            ? Location(existing.container, parent: id) : top
                    } else {
                        pins.append(Node(id: id, kind: .folder, container: location.container, parentID: location.parent, position: 0,
                                         title: item.title ?? "Untitled", createdAt: now, lastActiveAt: now))
                        inside = Location(location.container, parent: id)
                    }
                    add(item.childIDs, at: inside, top: top, in: loon, place: place, space: space)
                case .split(let widths):
                    let added = nodes.count, addedPins = pins.count
                    add(item.childIDs, at: location, top: top, in: loon, place: place, space: space)
                    guard let space, place != .favorites else { continue }
                    // Only a split whose every page is a tab this import adds can become the space's split.
                    let members = nodes[added...].map(\.id) + pins[addedPins...].map(\.id)
                    let tabs = item.childIDs.filter { child in
                        if case .tab? = library.sidebar.items[child]?.kind { return true }
                        return false
                    }
                    guard (2...SplitView.maximumPages).contains(members.count), members.count == item.childIDs.count,
                          tabs.count == members.count else { continue }
                    let lastActive = tabs.compactMap { child -> Date? in
                        if case let .tab(_, _, active)? = library.sidebar.items[child]?.kind { return active }
                        return nil
                    }.max() ?? .distantPast
                    var split = SplitView(members: Array(members))
                    if let widths, widths.count == members.count, members.count <= 3 {
                        let total = widths.reduce(0, +)
                        let shaped = SplitView(members: Array(members), widths: widths.map { $0 / total })
                        if total > 0, total.isFinite, shaped.sharesAreValid { split = shaped }
                    }
                    plan.counts.splits += 1
                    if splitCandidates[space].map({ $0.lastActive < lastActive }) ?? true {
                        splitCandidates[space] = (split, lastActive)
                    }
                case .container:
                    add(item.childIDs, at: location, top: top, in: loon, place: place, space: space)
                case .other(let kind):
                    plan.counts.skippedKinds[kind, default: 0] += 1
                }
            }
        }

        for arcSpace in library.sidebar.spaces {
            guard let loon = loonProfile(arcSpace.profile) else {
                skippedProfiles.insert(arcSpace.profile)
                continue
            }
            let spaceID = spaceID(for: arcSpace, in: loon)
            if let existing = state.spaces[spaceID] {
                guard existing.profileID == loon else { continue }
            } else if !profileExists(loon), case .custom(let directory) = arcSpace.profile {
                let name = library.profileNames[directory] ?? directory
                setup.append(.createProfile(id: loon, name: name, firstSpaceID: spaceID, firstSpaceName: arcSpace.title))
                setup.append(.updateSpaceSettings(spaceID, dressed(spaceSettings(0), arcSpace)))
                if let icon = arcSpace.icon ?? spaceIcon(plan.counts.spaces) { setup.append(.setSpaceIcon(spaceID, icon: icon)) }
                plan.createdProfiles.append(loon)
                plan.undo.profiles.append(loon)
                plan.counts.profiles += 1
                plan.counts.spaces += 1
                spacesPerProfile[loon] = 1
            } else {
                let position = state.spaces(in: loon).count + spacesPerProfile[loon, default: 0]
                setup.append(.createSpace(id: spaceID, profileID: loon, name: arcSpace.title,
                                          icon: arcSpace.icon ?? spaceIcon(plan.counts.spaces),
                                          settings: dressed(spaceSettings(position), arcSpace)))
                spacesPerProfile[loon, default: 0] += 1
                if !plan.createdProfiles.contains(loon) { plan.undo.spaces.append(spaceID) }
                plan.counts.spaces += 1
            }
            importedSpaces[arcSpace.id] = spaceID
            if firstSpaceOfProfile[loon] == nil { firstSpaceOfProfile[loon] = spaceID }
            if plan.firstSpaceID == nil { plan.firstSpaceID = spaceID }
            let root = Location(.kept(loon))
            if let pinned = arcSpace.pinnedContainerID, let container = library.sidebar.items[pinned] {
                add(container.childIDs, at: root, top: root, in: loon, place: .pinned, space: spaceID)
                if !kept.contains(where: { $0.profile == loon }) {
                    var join = KeptJoin()
                    join.add(try BrowserState.parentsFirst(state.nodes.values.filter { $0.container == root.container }),
                             apart: Set(state.folderSpaces.keys))
                    kept.append((loon, join))
                }
                let index = kept.firstIndex { $0.profile == loon }!
                let repeats = kept[index].join.repeats.count
                kept[index].join.add(pins)
                for node in kept[index].join.repeats[repeats...] {
                    repeated.append(ArchiveEntry(id: node.id, profileID: loon, spaceID: spaceID, url: node.url,
                                                 title: node.displayTitle, archivedAt: now, reason: .closed))
                }
                pins = []
            }
            if let unpinned = arcSpace.unpinnedContainerID, let container = library.sidebar.items[unpinned] {
                let today = Location(.temporary(spaceID))
                add(container.childIDs, at: today, top: today, in: loon, place: .today, space: spaceID)
            }
        }

        /// The new items of a joined list as commands' nodes, folders first. A folder is left out when all it would bring
        /// is what an earlier import already did: its own row joined another or was renamed since.
        func newNodes(in join: KeptJoin, of loon: ProfileID, under parent: NodeID?) -> [NewNode] {
            (join.children[parent] ?? []).flatMap { node -> [NewNode] in
                let inside = node.kind == .folder ? newNodes(in: join, of: loon, under: node.id) : []
                guard state.nodes[node.id] == nil, !(inside.isEmpty && (importedBefore.contains(node.id) || join.children[node.id] != nil)) else { return inside }
                let location = Location(.kept(loon), parent: parent)
                guard node.kind == .tab, let url = node.url else {
                    plan.counts.folders += 1
                    return [NewNode(id: node.id, .folder(title: node.title), at: location)] + inside
                }
                plan.counts.pinnedTabs += 1
                if let custom = node.customTitle { customTitles.append((node.id, custom)) }
                return [NewNode(id: node.id, .tab(url: url, title: node.title), at: location)]
            }
        }
        for (loon, join) in kept {
            let added = newNodes(in: join, of: loon, under: nil)
            nodes += added
            plan.undo.nodes += added.map(\.id)
        }

        for favorites in library.sidebar.favorites {
            guard let loon = loonProfile(favorites.profile) else {
                skippedProfiles.insert(favorites.profile)
                continue
            }
            // A profile with no space in Arc's sidebar has nowhere to be made.
            guard profileExists(loon), let container = library.sidebar.items[favorites.containerID] else { continue }
            let location = Location(.favorites(loon))
            add(container.childIDs, at: location, top: location, in: loon, place: .favorites, space: nil)
        }
        plan.counts.skippedProfiles = skippedProfiles.count

        // The archive's newest entries, in the profile of the space each came from.
        let spaceProfiles = Dictionary(library.sidebar.spaces.map { ($0.id, $0.profile) }, uniquingKeysWith: { first, _ in first })
        var entries = repeated
        plan.undo.archive += repeated.map(\.id)
        plan.counts.archived += repeated.count
        let newest = library.archive.sorted { $0.archivedAt > $1.archivedAt }
        plan.counts.olderArchived = max(newest.count - maximumArchiveEntries, 0)
        for archived in newest.prefix(maximumArchiveEntries) {
            guard let url = webAddress(archived.url) else {
                plan.counts.notWebPages += 1
                continue
            }
            let arcProfile = archived.spaceID.flatMap { spaceProfiles[$0] } ?? .default
            let loon = loonProfile(arcProfile).flatMap { profileExists($0) ? $0 : nil } ?? profile
            let id = NodeID(stableID(["archive", archived.id, loon.description]))
            guard !exists(id), !entries.contains(where: { $0.id == id }) else {
                plan.counts.alreadyImported += 1
                continue
            }
            var space = archived.spaceID.flatMap { importedSpaces[$0] }
            if let candidate = space, (state.spaces[candidate]?.profileID ?? loon) != loon { space = nil }
            space = space ?? firstSpaceOfProfile[loon]
            entries.append(ArchiveEntry(id: id, profileID: loon, spaceID: space, url: url.removingUserInfo, title: archived.title,
                                        archivedAt: archived.archivedAt, reason: archived.closedByPerson ? .closed : .idle))
            plan.undo.archive.append(id)
            plan.counts.archived += 1
        }

        for (arcProfile, sites) in library.sites {
            guard !sites.isEmpty, let loon = loonProfile(arcProfile), profileExists(loon) else { continue }
            plan.siteVisits[loon, default: []] += sites
            plan.counts.sites += sites.count
        }

        // A split's page may have been a repeat: the tab that stays takes its place.
        func importedJoin(of space: SpaceID) -> KeptJoin? {
            let loon = library.sidebar.spaces.first { importedSpaces[$0.id] == space }.flatMap { loonProfile($0.profile) }
            return kept.first { $0.profile == loon }?.join
        }
        plan.commands = setup
        if !nodes.isEmpty { plan.commands.append(.appendNodes(nodes)) }
        plan.commands += customTitles.map { .setCustomTitle($0.0, $0.1) }
        for (space, candidate) in splitCandidates.sorted(by: { $0.key.description < $1.key.description })
        where state.splitViews[space] == nil {
            let join = importedJoin(of: space)
            guard let split = join.map({ $0.repointed(candidate.split) }) ?? candidate.split else { continue }
            // A page an earlier import's folder took in shows where that folder does, which may be one other space.
            if let join, split.members.contains(where: { state.folderSpaces[join.top(of: $0)].map { $0 != space } ?? false }) { continue }
            plan.commands.append(.setSplitView(space, split))
        }
        if !entries.isEmpty { plan.commands.append(.addArchiveEntries(entries)) }
        return plan
    }

    /// An ID under this import's own seed, so its IDs never meet those of the export-file import.
    static func stableID(_ parts: [String]) -> UUID { ArcImport.stableID(parts, seed: "loon.arc-sidebar.v1") }
}
