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

/// One entry with its words as a search reads them, worked out once however many letters are then typed: its
/// title and address folded when it is made, its title's words split the first time a search asks for them.
final class SearchRow {
    let entry: CommandBarEntry
    /// `entry.title`, folded.
    let title: String
    /// What else finds the entry, folded: a page's address or a command's keywords. Empty when it has neither.
    let other: String
    /// Whether the entry is a page that holds a web address, which the address field may suggest.
    let isWebPage: Bool
    /// The words of `title`.
    private(set) lazy var titleWords: [Substring] = SearchRow.words(of: title)
    /// The words of `title` and `other`.
    private(set) lazy var allWords: [Substring] = SearchRow.words(of: title + " " + other)

    init(_ entry: CommandBarEntry, isWebPage: Bool = false) {
        self.entry = entry
        title = CommandBarSearch.fold(entry.title)
        // A command's shortcut is not something to search for; its keywords are.
        other = CommandBarSearch.fold(entry.kind == .command ? entry.keywords : entry.address ?? "")
        self.isWebPage = isWebPage
    }

    private static func words(of text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }
}

/// What the launcher and the address field of one window read from the library: read once for each version of the
/// library (`BrowserWindowController.searchList`), so a typed letter searches it without reading the library again.
struct SearchList {
    /// The profile's spaces, in order.
    var spaces: [SearchRow]
    /// Every command, whether or not it can act now.
    var commands: [LauncherCommand: SearchRow]
    /// Its favorites, then the kept tree, then the current space's temporary tabs, then those of the other spaces.
    var items: [SearchRow]
    /// The current space's own tabs, blank ones too, in no order: the launcher offers Clear Tabs while one is not in use.
    var spaceTabs: [NodeID]
    /// Whether the profile has an archived tab, which the launcher's Reopen Closed Tab brings back.
    var hasArchivedTabs: Bool

    /// The rows the launcher searches, in the order equal matches keep (`CommandBarSearch.entries`).
    func rows(with commands: [LauncherCommand]) -> FlattenSequence<[[SearchRow]]> {
        [spaces, commands.compactMap { self.commands[$0] }, items].joined()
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
        list(in: state, profile: profile, currentSpace: currentSpace).rows(with: commands).map(\.entry)
    }

    /// Reads the library for a window that shows `currentSpace` of `profile`: one pass over its nodes.
    static func list(in state: BrowserState, profile: ProfileID, currentSpace: SpaceID) -> SearchList {
        let spaces = state.spaces(in: profile)
        var grouped: [Parent: [Node]] = [:]
        for node in state.nodes.values where state.profileID(of: node.container) == profile {
            grouped[Parent(container: node.container, folder: node.parentID), default: []].append(node)
        }
        func children(of container: Container, folder: NodeID? = nil) -> [Node] {
            (grouped[Parent(container: container, folder: folder)] ?? []).sorted { $0.position < $1.position }
        }
        var items: [SearchRow] = []
        func add(_ node: Node, location: String, space: SpaceID? = nil) {
            guard let found = entry(for: node, in: state, location: location, currentSpace: currentSpace, space: space) else { return }
            items.append(SearchRow(found, isWebPage: node.kind != .folder && node.url.map(AddressInput.isWebAddress) == true))
        }
        for node in children(of: .favorites(profile)) { add(node, location: "Favorites") }
        func walk(_ nodes: [Node], path: [String]) {
            for node in nodes {
                add(node, location: path.joined(separator: " › "), space: currentSpace)
                if node.kind == .folder { walk(children(of: node.container, folder: node.id), path: path + [node.title]) }
            }
        }
        walk(children(of: .kept(profile)), path: [])
        for space in spaces.sorted(by: { ($0.id == currentSpace ? 0 : 1, $0.position) < ($1.id == currentSpace ? 0 : 1, $1.position) }) {
            for node in children(of: .temporary(space.id)) { add(node, location: space.name, space: space.id) }
        }
        let spaceRows = spaces.map { space in
            SearchRow(CommandBarEntry(target: .space(space.id), kind: .space, title: space.name, location: "", address: nil,
                                      isCurrentSpace: space.id == currentSpace))
        }
        let commands = Dictionary(uniqueKeysWithValues: LauncherCommand.allCases.map { ($0, SearchRow(entry(for: $0))) })
        return SearchList(spaces: spaceRows, commands: commands, items: items,
                          spaceTabs: (grouped[Parent(container: .temporary(currentSpace), folder: nil)] ?? []).map(\.id),
                          hasArchivedTabs: state.archive.values.contains { $0.profileID == profile })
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
        typedRows(entries.lazy.map { SearchRow($0) }, query: query, site: site, action: action, suggestions: suggestions,
                  shown: shown, isOnSite: isOnSite)
    }

    /// Where a match stands among the launcher's matches: by tier, the shown tab after the others of its tier, the
    /// most recently active first, and rows with no date of their own (spaces, commands) after dated ones, in the
    /// order of the rows searched.
    private struct Rank {
        var tier: Tier
        var isShown: Bool
        var date: Date
        var index: Int

        func isBefore(_ other: Rank) -> Bool {
            if tier != other.tier { return tier.rawValue < other.tier.rawValue }
            if isShown != other.isShown { return other.isShown }
            return date != other.date ? date > other.date : index < other.index
        }
    }

    /// `typedRows` over rows whose words are already worked out (`SearchList.rows(with:)`). It reads the rows once,
    /// keeping in order only the matches the list can show, since sorting every match of a large library to show
    /// five took longer than finding them.
    static func typedRows(_ rows: some Sequence<SearchRow>, query: String, site: CommandBarEntry?, action: CommandBarEntry?,
                          suggestions: [CommandBarEntry] = [], shown: NodeID? = nil,
                          isOnSite: (CommandBarEntry) -> Bool) -> [CommandBarEntry] {
        let shownTarget = shown.map(CommandBarEntry.Target.node)
        let words = searchWords(query)
        // One more than the list holds: the top hit is taken out of them.
        let kept = rowLimit + 1
        var best: [(rank: Rank, entry: CommandBarEntry)] = []
        var count = 0
        // What may take the top: the best open tab on the completed site, or without a site the best match of each
        // tier that is not in another space.
        var siteTab: (rank: Rank, entry: CommandBarEntry)?
        var here: [(rank: Rank, entry: CommandBarEntry)?] = [nil, nil, nil, nil]
        if let first = words.first {
            for (index, row) in rows.enumerated() {
                guard matches(row, words: words) else { continue }
                let tier: Tier = if row.title.hasPrefix(first) {
                    .titleStart
                } else if row.titleWords.contains(where: { $0.hasPrefix(first) }) {
                    .wordPrefix
                } else if words.allSatisfy({ row.title.contains($0) }) {
                    .contains
                } else {
                    .addressOnly
                }
                let entry = row.entry
                let rank = Rank(tier: tier, isShown: entry.target == shownTarget, date: entry.lastActiveAt ?? .distantPast, index: index)
                count += 1
                if best.count < kept || rank.isBefore(best[kept - 1].rank) {
                    best.insert((rank, entry), at: best.firstIndex { rank.isBefore($0.rank) } ?? best.count)
                    if best.count > kept { best.removeLast() }
                }
                if site != nil {
                    if entry.kind == .tab, !entry.isInOtherSpace, !rank.isShown, siteTab.map({ rank.isBefore($0.rank) }) ?? true,
                       isOnSite(entry) {
                        siteTab = (rank, entry)
                    }
                } else if !entry.isInOtherSpace, here[tier.rawValue].map({ rank.isBefore($0.rank) }) ?? true {
                    here[tier.rawValue] = (rank, entry)
                }
            }
        }
        let hit = site != nil ? siteTab : best.first.flatMap { here[$0.rank.tier.rawValue] }
        if let hit {
            best.removeAll { $0.rank.index == hit.rank.index }
            count -= 1
        }
        let top = (hit.map { [$0.entry] } ?? []) + (site.map { [$0] } ?? [])
        let first = top + (action.map { [$0] } ?? [])
        let room = max(rowLimit - first.count, 0)
        let matchRows = min(max(min(count, matchRowsBesideSuggestions), room - suggestions.count), room)
        return first + suggestions.prefix(room - matchRows) + best.prefix(matchRows).map(\.entry)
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
        return words.isEmpty ? entries : matching(entries.lazy.map { SearchRow($0) }, words: words, limit: nil)
    }

    /// The entries of `rows` matching `words` in the order `filter` gives them, the first `limit` when one is given.
    /// It reads the rows once and stops when the titles that start with the first word fill the limit.
    static func matching(_ rows: some Sequence<SearchRow>, words: [String], limit: Int?) -> [CommandBarEntry] {
        // Typed text that leaves no word to search, such as a lone "/", narrows nothing.
        guard let first = words.first else { return rows.prefix(limit ?? .max).map(\.entry) }
        var tiers: [[CommandBarEntry]] = [[], [], []]
        for row in rows {
            if tiers[0].count == limit { break }
            guard matches(row, words: words) else { continue }
            let tier = row.title.hasPrefix(first) ? 0 : words.allSatisfy({ row.title.contains($0) }) ? 1 : 2
            if tiers[tier].count != limit { tiers[tier].append(row.entry) }
        }
        let found = tiers.flatMap { $0 }
        return limit.map { Array(found.prefix($0)) } ?? found
    }

    /// The typed words as they are searched: each read like an address without its scheme, folded.
    static func searchWords(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).compactMap { addressText(String($0)).map(fold) }
    }

    /// Whether every word appears in the row's title or in its address. A command's words must each start
    /// a word of its title or keywords: a command can be the top hit, and text that only falls inside its words, such
    /// as "loc" in "blocking" or "ark" in "Markdown", is far more likely a search, which Return would otherwise skip.
    private static func matches(_ row: SearchRow, words: [String]) -> Bool {
        guard row.entry.kind != .command else {
            return words.allSatisfy { word in row.allWords.contains { $0.hasPrefix(word) } }
        }
        return words.allSatisfy { row.title.contains($0) || row.other.contains($0) }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
