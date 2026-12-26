// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore
import Foundation

/// One line of the command bar: a space, a folder, or a page (temporary, kept, favorite or web
/// app) of the profile the window shows. Built from the store on demand; nothing is persisted.
struct CommandBarEntry: Equatable {
    enum Kind: Equatable {
        case space, folder, tab, keptTab, favorite, webApp
        /// The typed text as an address, or as a web search; the row after the top hit.
        case openAddress, searchWeb
        /// The visited site the typed text is the start of, completed in the field; the top hit, or the row
        /// after an open tab on that site.
        case visitedSite
        /// Something Loon does, such as opening Extensions or a new space (`LauncherCommand`).
        case command
        /// A search the profile's engine suggests for the typed text, listed under the typed text's row.
        case searchSuggestion

        var isAction: Bool { self == .openAddress || self == .searchWeb || self == .searchSuggestion }

        var label: String {
            switch self {
            case .space: "Space"
            case .folder: "Folder"
            case .tab: "Tab"
            case .keptTab: "Kept tab"
            case .favorite: "Favorite"
            case .webApp: "Web app"
            case .openAddress: "Open address"
            case .searchWeb: "Search the web"
            case .visitedSite: "Visited site"
            case .command: "Command"
            case .searchSuggestion: "Search suggestion"
            }
        }

        /// What Return does on a row of this kind, shown on the selected row.
        var actionLabel: String {
            switch self {
            case .tab: "Switch to Tab"
            case .keptTab, .favorite, .webApp, .visitedSite, .openAddress: "Open"
            case .folder: "Show Folder"
            case .space: "Go to Space"
            case .searchWeb, .searchSuggestion: "Search"
            case .command: "Run"
            }
        }

        /// Whether a row of this kind is something of the profile, not one of the typed text's rows.
        var isListedItem: Bool { !isAction && self != .visitedSite }
    }

    /// What activating the entry acts on. It is resolved against the store again when it fires.
    enum Target: Hashable {
        case space(SpaceID)
        case node(NodeID)
        /// Does something with the typed text, which is read again when it fires.
        case action(Action)
        case command(LauncherCommand)
    }

    enum Action: Hashable {
        case openAddress, searchWeb
        /// Opens the home page of the site completed in the field.
        case openSite
        /// Searches the suggested words with the profile's engine.
        case searchSuggestion(String)
    }

    var target: Target
    var kind: Kind
    var title: String
    /// Where it lives: the folders of a kept item, empty at the top, the space of a temporary tab, or
    /// "Favorites". Empty for a space. For an action, the text it acts on.
    var location: String
    /// The page address without its scheme; nil for spaces and folders. A command shows its shortcut here.
    var address: String?
    var isCurrentSpace: Bool
    /// Other words that find the entry, matched like the address and never shown.
    var keywords = ""
    /// When a page or folder was last shown or changed (`Node.lastActiveAt`); nil for everything else.
    var lastActiveAt: Date?
    /// One of the recent tabs listed with nothing typed, where `location` is the tab's space alone, empty for a kept tab.
    var isRecent = false
    /// A page open in a space other than the window's, which Return would switch to. Favorites and kept items
    /// belong to every space and spaces are where they are, so neither is.
    var isInOtherSpace = false

    /// The row's title as drawn: the typed text's rows say what they open or search, and with which engine.
    var rowTitle: String {
        switch kind {
        case .openAddress: "Open \(location)"
        case .searchWeb: "\(title) for “\(location)”"
        default: title
        }
    }

    /// What the row is and where it lives, after its title on the same line.
    var detail: String {
        if isRecent { return kind == .keptTab ? kind.label : location }
        switch kind {
        case .space: return isCurrentSpace ? "Space · Current" : "Space"
        // Their titles carry the typed text.
        case .openAddress, .searchWeb, .searchSuggestion: return ""
        case .visitedSite: return kind.label
        // "Favorite · Favorites" would say the same thing twice; a favorite shows in every space.
        case .favorite: return "Favorite · every space"
        // A command's title says what it does.
        case .command: return ""
        default: return location.isEmpty ? kind.label : "\(kind.label) · \(location)"
        }
    }
}

/// Which entries the bar offers, how a query narrows them and how the launcher groups them. Plain substring
/// matching on titles and addresses, folded for case and accents; the launcher ranks its rows in four fixed
/// tiers, then by how recently each was active, and lists at most five, as Arc's ⌘T bar does.
enum CommandBarSearch {
    /// Everything searchable in `profile`, in the order equal matches keep: its spaces, then
    /// `commands`, then favorites, then the kept tree, then the current space's temporary tabs, then those of the
    /// other spaces. Blank tabs and archived tabs are not offered.
    static func entries(in state: BrowserState, profile: ProfileID, currentSpace: SpaceID,
                        commands: [LauncherCommand] = []) -> [CommandBarEntry] {
        let spaces = state.spaces(in: profile)
        // The profile's nodes under their container and folder, from one pass over the library.
        var grouped: [Parent: [Node]] = [:]
        for node in state.nodes.values where state.profileID(of: node.container) == profile {
            grouped[Parent(container: node.container, folder: node.parentID), default: []].append(node)
        }
        func children(of container: Container, folder: NodeID? = nil) -> [Node] {
            (grouped[Parent(container: container, folder: folder)] ?? []).sorted { $0.position < $1.position }
        }
        var result = spaces.map { space in
            CommandBarEntry(target: .space(space.id), kind: .space, title: space.name, location: "", address: nil,
                            isCurrentSpace: space.id == currentSpace)
        }
        result += commands.map(entry(for:))
        result += children(of: .favorites(profile)).compactMap {
            entry(for: $0, in: state, location: "Favorites", currentSpace: currentSpace)
        }
        func walk(_ nodes: [Node], path: [String]) {
            for node in nodes {
                if let found = entry(for: node, in: state, location: path.joined(separator: " › "), currentSpace: currentSpace,
                                     space: currentSpace) {
                    result.append(found)
                }
                if node.kind == .folder { walk(children(of: node.container, folder: node.id), path: path + [node.title]) }
            }
        }
        walk(children(of: .kept(profile)), path: [])
        for space in spaces.sorted(by: { ($0.id == currentSpace ? 0 : 1, $0.position) < ($1.id == currentSpace ? 0 : 1, $1.position) }) {
            for node in children(of: .temporary(space.id)) {
                if let found = entry(for: node, in: state, location: space.name, currentSpace: currentSpace, space: space.id) {
                    result.append(found)
                }
            }
        }
        return result
    }

    static func entry(for command: LauncherCommand) -> CommandBarEntry {
        CommandBarEntry(target: .command(command), kind: .command, title: command.title, location: "",
                        address: command.shortcut, isCurrentSpace: false, keywords: command.keywords)
    }

    /// Where a node sits: its container, and its folder unless it is at the container's top.
    private struct Parent: Hashable {
        var container: Container
        var folder: NodeID?
    }

    private static func entry(for node: Node, in state: BrowserState, location: String, currentSpace: SpaceID,
                              space: SpaceID? = nil) -> CommandBarEntry? {
        let kind: CommandBarEntry.Kind
        switch node.kind {
        case .folder: kind = .folder
        case .webApp: kind = .webApp
        case .easel: return nil
        case .tab:
            if node.url == nil || node.url?.absoluteString == "about:blank" { return nil }
            kind = switch node.container {
            case .favorites: .favorite
            case .kept: .keptTab
            case .temporary: .tab
            }
        }
        let address = node.kind.isPage ? addressText(node.url) : nil
        let title = node.displayTitle.isEmpty ? (node.url?.host() ?? "New Tab") : node.displayTitle
        return CommandBarEntry(target: .node(node.id), kind: kind, title: title, location: location, address: address,
                               isCurrentSpace: space == currentSpace, lastActiveAt: node.lastActiveAt,
                               isInOtherSpace: space.map { $0 != currentSpace } ?? false)
    }

    // MARK: The launcher's rows

    /// The most rows the launcher lists, typed or not.
    static let rowLimit = 5

    /// What the launcher lists with nothing typed: the open and kept tabs of `profile` most recently
    /// active, at most `rowLimit`, newest first, without `shown`, blank tabs and favorites, which are
    /// already in view. Tabs active at the same moment are listed by title, then
    /// by identifier, so the order never depends on how the library happens to be stored.
    static func recentTabs(in state: BrowserState, profile: ProfileID, currentSpace: SpaceID, shown: NodeID?) -> [CommandBarEntry] {
        func isNewer(_ a: Node, _ b: Node) -> Bool {
            if a.lastActiveAt != b.lastActiveAt { return a.lastActiveAt > b.lastActiveAt }
            let order = a.displayTitle.localizedStandardCompare(b.displayTitle)
            return order == .orderedSame ? a.id.description < b.id.description : order == .orderedAscending
        }
        // The newest few, kept in order while the library is read once.
        var newest: [Node] = []
        for node in state.nodes.values where node.kind == .tab && node.id != shown {
            guard node.container != .favorites(profile), state.profileID(of: node.container) == profile,
                  let url = node.url, url.absoluteString != "about:blank" else { continue }
            if newest.count == rowLimit, !isNewer(node, newest[rowLimit - 1]) { continue }
            newest.insert(node, at: newest.firstIndex { isNewer(node, $0) } ?? newest.count)
            if newest.count > rowLimit { newest.removeLast() }
        }
        return newest.compactMap { node in
            let space = node.container.spaceID
            guard var found = entry(for: node, in: state, location: space.flatMap { state.spaces[$0]?.name } ?? "",
                                    currentSpace: currentSpace, space: space ?? currentSpace) else { return nil }
            found.isRecent = true
            return found
        }
    }

    /// How well an entry's title matches: it starts with the first typed word, a later word of it does, it
    /// contains every typed word, or only the address (a command's keywords) matches.
    private enum Tier: Int { case titleStart, wordPrefix, contains, addressOnly }

    /// Rows the best other matches keep when the engine's suggestions would fill the list, so a match, such as a
    /// tab in another space that no longer takes the top, stays one arrow away.
    static let matchRowsBesideSuggestions = 2

    /// The launcher's list for a typed `query` over `entries` (those of `entries(in:)`), at most `rowLimit` rows.
    ///
    /// The top hit comes first: an open tab on the visited site completed in the field (`site` is that site's
    /// row and `isOnSite` says whether a tab's page is on it), else that site, else the best match. The site's
    /// row follows a tab that took the top, then `action`, the row that opens or searches the typed text, then
    /// `suggestions`, the engine's (`suggestionEntries`). The best other matches fill the rest, at least
    /// `matchRowsBesideSuggestions` of them when there are that many: titles that start with the first typed word,
    /// then titles in which a later word starts with it, then titles that only contain the words, then
    /// address-only matches, and within those the most recently active first.
    /// The tab the window shows (`shown`) is the most recently active by definition and the one tab nobody
    /// is looking for, so it ranks after the others of its tier and never takes the top from its site.
    /// A page open in another space never takes the top: Return would carry the person into that space
    /// when they most likely meant to search. A match of the best tier in this space takes the top in its place,
    /// else the typed text's row leads, and the page stays listed below it.
    /// Text with no searchable word in it, such as a bare `http://`, matches nothing.
    static func typedRows(_ entries: [CommandBarEntry], query: String, site: CommandBarEntry?, action: CommandBarEntry?,
                          suggestions: [CommandBarEntry] = [], shown: NodeID? = nil,
                          isOnSite: (CommandBarEntry) -> Bool) -> [CommandBarEntry] {
        let shownTarget = shown.map(CommandBarEntry.Target.node)
        let words = searchWords(query)
        var ranked: [(entry: CommandBarEntry, tier: Tier, index: Int)] = []
        if let first = words.first {
            for (index, entry) in entries.enumerated() {
                let title = fold(entry.title)
                guard matches(entry, title: title, words: words) else { continue }
                let tier: Tier = if title.hasPrefix(first) {
                    .titleStart
                } else if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(first) }) {
                    .wordPrefix
                } else if words.allSatisfy({ title.contains($0) }) {
                    .contains
                } else {
                    .addressOnly
                }
                ranked.append((entry, tier, index))
            }
        }
        // Rows with no date of their own (spaces, commands) come after dated ones of the same tier, in the
        // order of `entries`.
        ranked.sort { a, b in
            if a.tier != b.tier { return a.tier.rawValue < b.tier.rawValue }
            let aShown = a.entry.target == shownTarget, bShown = b.entry.target == shownTarget
            if aShown != bShown { return bShown }
            let aDate = a.entry.lastActiveAt ?? .distantPast, bDate = b.entry.lastActiveAt ?? .distantPast
            return aDate != bDate ? aDate > bDate : a.index < b.index
        }
        var top: [CommandBarEntry] = []
        if let site {
            if let tab = ranked.firstIndex(where: {
                $0.entry.kind == .tab && !$0.entry.isInOtherSpace && $0.entry.target != shownTarget && isOnSite($0.entry)
            }) {
                top = [ranked.remove(at: tab).entry, site]
            } else {
                top = [site]
            }
        } else if let best = ranked.first?.tier,
                  let hit = ranked.firstIndex(where: { $0.tier == best && !$0.entry.isInOtherSpace }) {
            top = [ranked.remove(at: hit).entry]
        }
        let first = top + (action.map { [$0] } ?? [])
        let room = max(rowLimit - first.count, 0)
        let matchRows = min(max(min(ranked.count, matchRowsBesideSuggestions), room - suggestions.count), room)
        return first + suggestions.prefix(room - matchRows) + ranked.prefix(matchRows).map(\.entry)
    }

    /// The rows for the engine's `suggestions` for `query`, leaving out the one that only repeats the typed text,
    /// which the search row already searches.
    static func suggestionEntries(_ suggestions: [String], query: String) -> [CommandBarEntry] {
        let typed = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return suggestions.filter { fold($0) != typed }.map { text in
            CommandBarEntry(target: .action(.searchSuggestion(text)), kind: .searchSuggestion, title: text, location: text,
                            address: nil, isCurrentSpace: false)
        }
    }

    /// A page address as the bar shows and searches it: without scheme or trailing slash.
    static func addressText(_ url: URL?) -> String? {
        url.flatMap { addressText($0.absoluteString) }
    }

    /// `text` without scheme or trailing slash, or nil when nothing else is left.
    static func addressText(_ address: String) -> String? {
        var text = address
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if text.hasSuffix("/") { text.removeLast() }
        return text.isEmpty ? nil : text
    }

    /// The row that opens or searches what was typed, nil while nothing but blanks is typed. The
    /// address resolver and search provider are the address field's own, so a plain word is a search
    /// and `example.com` an address. A search is titled with the engine it goes to, such as "Search DuckDuckGo",
    /// or "Search the web" for an address given at launch, which names none. Nothing is fetched while typing.
    static func action(for query: String, input: AddressInput) -> CommandBarEntry? {
        guard let destination = input.resolve(query) else { return nil }
        let isAddress = if case .url = destination { true } else { false }
        let searchTitle = input.searchEngineName.map { "Search \($0)" } ?? CommandBarEntry.Kind.searchWeb.label
        return CommandBarEntry(target: .action(isAddress ? .openAddress : .searchWeb),
                               kind: isAddress ? .openAddress : .searchWeb,
                               title: isAddress ? CommandBarEntry.Kind.openAddress.label : searchTitle,
                               location: query.trimmingCharacters(in: .whitespacesAndNewlines), address: nil,
                               isCurrentSpace: false)
    }

    /// The row for the visited site `completion` names: its address as the field shows it, opening its home page.
    static func siteEntry(for completion: SiteCompletion) -> CommandBarEntry {
        CommandBarEntry(target: .action(.openSite), kind: .visitedSite, title: completion.text.lowercased(),
                        location: completion.typed, address: nil, isCurrentSpace: false)
    }

    /// The entries matching `query`. Every whitespace-separated word, read like an address without
    /// its scheme, must appear in the title or in the address. Titles that start with the first word
    /// come first, then titles containing all words, then address-only matches; within a tier the order is the one of `entries`.
    static func filter(_ entries: [CommandBarEntry], query: String) -> [CommandBarEntry] {
        let words = searchWords(query)
        guard let first = words.first else { return entries }
        var tiers: [[CommandBarEntry]] = [[], [], []]
        for entry in entries {
            let title = fold(entry.title)
            guard matches(entry, title: title, words: words) else { continue }
            if title.hasPrefix(first) {
                tiers[0].append(entry)
            } else if words.allSatisfy({ title.contains($0) }) {
                tiers[1].append(entry)
            } else {
                tiers[2].append(entry)
            }
        }
        return tiers.flatMap { $0 }
    }

    /// The typed words as they are searched: each read like an address without its scheme, folded.
    private static func searchWords(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).compactMap { addressText(String($0)).map(fold) }
    }

    /// Whether every word appears in the entry's folded `title` or in its address. A command's words must each start
    /// a word of its title or keywords: a command can be the top hit, and text that only falls inside its words, such
    /// as "loc" in "blocking" or "ark" in "Markdown", is far more likely a search, which Return would otherwise skip.
    private static func matches(_ entry: CommandBarEntry, title: String, words: [String]) -> Bool {
        guard entry.kind != .command else {
            // A command's shortcut is not something to search for; its keywords are.
            let starts = (title + " " + fold(entry.keywords)).split { !$0.isLetter && !$0.isNumber }
            return words.allSatisfy { word in starts.contains { $0.hasPrefix(word) } }
        }
        let address = entry.address.map(fold) ?? ""
        return words.allSatisfy { title.contains($0) || address.contains($0) }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
