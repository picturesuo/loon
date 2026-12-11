// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation

/// Reads the file Arc saves from Settings > Advanced > Export Data (`Arc Data Export.md`) and plans
/// adding its links to a profile. Arc documents that file only as "a section for each Space, listing
/// your Favorites, pinned tabs, folders and other sidebar tabs as links", not its exact layout, so
/// this reads a plain Markdown outline of links: each heading becomes a folder, nested under the
/// nearest heading above it of a lower level, and each line or list item that holds exactly one web
/// link becomes a kept tab in its heading's folder, in file order. Nothing in it depends on the names
/// Arc gives its sections. See docs/import.md.
public enum ArcImport {
    /// Larger files are refused before they are read as text.
    public static let maximumFileSize = 4 * 1024 * 1024
    /// Longest line, in UTF-8 bytes.
    public static let maximumLineLength = 64 * 1024
    public static let maximumLinks = 10_000
    /// Leading columns (a tab counts four) past which a list item is refused as nested too deeply:
    /// eight levels of four-space indentation.
    public static let maximumIndent = 32
    /// Name of the space an import of Arc's export creates.
    public static let spaceName = Source.arc.spaceName
    /// Name given to a folder whose heading has no text.
    public static let untitledFolderName = "Untitled"

    /// One web link from the file.
    public struct Link: Hashable, Sendable {
        /// The address as the library records it: parsed by `URL(string:)`, user name and password removed.
        public var url: URL
        /// The text of a `[title](address)` link with its backslash escapes removed; empty for a bare address.
        public var title: String
        /// Whether the address in the file carried a user name or password, which are left out.
        public var hadUserInfo: Bool
        /// Line in the file, from 1.
        public var line: Int
    }

    /// A heading and everything under it up to the next heading of the same or a lower level, or a folder of a
    /// bookmarks file (`BookmarksHTML`).
    public struct Folder: Hashable, Sendable {
        /// The heading's text, without its `#` marks; `untitledFolderName` when it has none.
        public var title: String
        public var wasUntitled: Bool
        public var line: Int
        /// The links directly under the heading, in file order.
        public var links: [Link] = []
        /// Headings nested under this one, in file order.
        public var folders: [Folder] = []
        /// For each of `folders`, how many of `links` come before it in the file. Empty when every folder follows
        /// every link, as under a Markdown heading; a bookmarks file mixes them.
        public var linksBeforeEachFolder: [Int] = []
    }

    /// A line that holds something other than a heading or a web link, left out of the import.
    public struct SkippedLine: Hashable, Sendable {
        public enum Reason: Hashable, Sendable {
            /// Text that is neither a heading nor a link.
            case text
            /// A list item that is not exactly one link.
            case notALink
            /// A link to something other than a web page, such as `mailto:` or `javascript:`; the scheme, lowercased.
            case unsupportedScheme(String)
            /// A link whose address is not a complete web address.
            case invalidAddress
        }

        public var line: Int
        public var reason: Reason
        /// The line without surrounding spaces, cut to 80 characters.
        public var excerpt: String
    }

    /// What a file holds.
    public struct Export: Hashable, Sendable {
        /// Links before the first heading.
        public var links: [Link] = []
        public var folders: [Folder] = []
        /// As `Folder.linksBeforeEachFolder`, for the top level.
        public var linksBeforeEachFolder: [Int] = []
        public var skipped: [SkippedLine] = []

        public var linkCount: Int { links.count + folders.reduce(0) { $0 + $1.linkCount } }
        public var folderCount: Int { folders.reduce(0) { $0 + $1.folderCount } }
        /// Headings without text, named `untitledFolderName`.
        public var untitledFolderCount: Int { folders.reduce(0) { $0 + $1.untitledCount } }
    }

    /// Why a whole file is refused. Nothing in a refused file is imported.
    public enum Rejection: Error, Hashable, Sendable {
        case tooLarge
        /// It contains a NUL byte, so it is not a text file.
        case notText
        case notUTF8
        case lineTooLong(line: Int)
        case tooManyLinks
        /// It starts with a `---` metadata block.
        case frontMatter
        case codeBlock(line: Int)
        case table(line: Int)
        case html(line: Int)
        case nestedTooDeeply(line: Int)
    }

    /// Where an export came from. Each source imports into a space of its own, under IDs of its own.
    public enum Source: Hashable, Sendable {
        /// Arc's export file, read by `ArcImport.parse`.
        case arc
        /// A bookmarks file another browser exported, read by `BookmarksHTML.parse`.
        case bookmarks

        /// Name of the space an import from this source creates.
        public var spaceName: String {
            switch self {
            case .arc: "Arc"
            case .bookmarks: "Bookmarks"
            }
        }

        /// The first part hashed into every ID an import from this source gives. Libraries hold those IDs and a
        /// repeated import finds what an earlier one added by them, so neither seed may change. Arc's keeps the name
        /// Loon had when Arc import shipped.
        var idSeed: String {
            switch self {
            case .arc: "crest.arc-import.v1"
            case .bookmarks: "loon.bookmarks-import.v1"
            }
        }
    }
}

extension ArcImport.Folder {
    var linkCount: Int { links.count + folders.reduce(0) { $0 + $1.linkCount } }
    var folderCount: Int { 1 + folders.reduce(0) { $0 + $1.folderCount } }
    var untitledCount: Int { (wasUntitled ? 1 : 0) + folders.reduce(0) { $0 + $1.untitledCount } }
}

// MARK: - Reading

extension ArcImport {
    /// Reads a file's bytes. Throws, having kept nothing, for a file that is not UTF-8 text, is too
    /// large, or holds structures a list of links never has (code blocks, tables, HTML, a metadata
    /// block, list items nested deeper than `maximumIndent`). Lines that are only out of place are
    /// skipped and listed in `Export.skipped`.
    public static func parse(_ data: Data) throws(Rejection) -> Export {
        guard data.count <= maximumFileSize else { throw .tooLarge }
        guard !data.contains(0) else { throw .notText }
        guard var text = String(validating: data, as: UTF8.self) else { throw .notUTF8 }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }

        var export = Export()
        var open: [(level: Int, folder: Folder)] = []
        var links = 0

        func close(downTo level: Int) {
            while let last = open.last, last.level >= level {
                let folder = open.removeLast().folder
                if open.isEmpty { export.folders.append(folder) } else { open[open.count - 1].folder.folders.append(folder) }
            }
        }

        for (index, line) in lines.enumerated() {
            let number = index + 1
            guard line.utf8.count <= maximumLineLength else { throw .lineTooLong(line: number) }
            let indent = columns(of: line)
            let body = line.drop { $0 == " " || $0 == "\t" }
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if number == 1, trimmed == "---" { throw .frontMatter }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { throw .codeBlock(line: number) }
            if trimmed.hasPrefix("|") || isTableDelimiterRow(trimmed) { throw .table(line: number) }
            if isHTML(trimmed) { throw .html(line: number) }
            func skip(_ reason: SkippedLine.Reason) {
                let excerpt = trimmed.count > 80 ? String(trimmed.prefix(79)) + "…" : trimmed
                export.skipped.append(SkippedLine(line: number, reason: reason, excerpt: excerpt))
            }

            if indent <= 3, let (level, title) = heading(body) {
                close(downTo: level)
                let untitled = title.isEmpty
                open.append((level, Folder(title: untitled ? untitledFolderName : title, wasUntitled: untitled, line: number)))
                continue
            }
            // A link alone on its line counts as much as one in a list item: Arc does not say which it writes.
            let item = listItem(body)
            if item != nil, indent > maximumIndent { throw .nestedTooDeeply(line: number) }
            let link: Link
            switch self.link(in: item ?? Substring(trimmed), line: number) {
            case .link(let found): link = found
            case .skipped(.notALink) where item == nil: skip(.text); continue
            case .skipped(let reason): skip(reason); continue
            }
            links += 1
            guard links <= maximumLinks else { throw .tooManyLinks }
            if open.isEmpty { export.links.append(link) } else { open[open.count - 1].folder.links.append(link) }
        }
        close(downTo: 1)
        return export
    }

    /// Leading indentation in columns, a tab counting four.
    private static func columns(of line: Substring) -> Int {
        var count = 0
        for character in line {
            if character == " " { count += 1 } else if character == "\t" { count += 4 } else { break }
        }
        return count
    }

    /// An ATX heading: one to six `#`, then a space or the end of the line. An optional closing run
    /// of `#` is removed, as Markdown does.
    private static func heading(_ text: Substring) -> (level: Int, title: String)? {
        let level = text.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = text.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        // Trimmed as the library trims folder names, so the name it stores is this text.
        var title = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        let closing = title.reversed().prefix { $0 == "#" }.count
        if closing > 0 {
            let before = title.dropLast(closing)
            if before.isEmpty { title = "" } else if before.last == " " || before.last == "\t" {
                title = before.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (level, title)
    }

    /// The content of a list item (`-`, `*`, `+`, or one to nine digits and `.` or `)`), without
    /// surrounding spaces; nil when the text is not a list item.
    private static func listItem(_ text: Substring) -> Substring? {
        var rest: Substring
        if let first = text.first, "-*+".contains(first) {
            rest = text.dropFirst()
        } else {
            let digits = text.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let mark = text.dropFirst(digits.count).first, mark == "." || mark == ")" else {
                return nil
            }
            rest = text.dropFirst(digits.count + 1)
        }
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        return Substring(rest.trimmingCharacters(in: .whitespaces))
    }

    enum ListItem {
        case link(Link)
        case skipped(SkippedLine.Reason)
    }

    /// The single link a list item holds: a bare address, `<address>` or `[title](address)`.
    private static func link(in content: Substring, line: Int) -> ListItem {
        let found: (address: String, title: String, isMarkdown: Bool)
        if content.first == "[" {
            guard let parsed = markdownLink(content) else { return .skipped(.notALink) }
            found = (parsed.address, parsed.title, true)
        } else if content.first == "<", content.last == ">", content.count > 2 {
            let inner = content.dropFirst().dropLast()
            guard !inner.contains(where: { $0 == "<" || $0 == ">" || $0.isWhitespace }) else { return .skipped(.notALink) }
            found = (String(inner), "", true)
        } else {
            guard !content.contains(where: \.isWhitespace) else { return .skipped(.notALink) }
            found = (String(content), "", false)
        }
        let (address, title, isMarkdown) = found
        guard let scheme = scheme(of: address) else { return .skipped(isMarkdown ? .invalidAddress : .notALink) }
        return webLink(to: address, scheme: scheme, title: title, line: line)
    }

    /// The link to `address`, whose scheme is `scheme`, when it is a complete `http` or `https` address, as the
    /// library records it: parsed by `URL(string:)`, its user name and password removed. Otherwise why it is left out.
    static func webLink(to address: String, scheme: String, title: String, line: Int) -> ListItem {
        guard scheme == "http" || scheme == "https" else { return .skipped(.unsupportedScheme(scheme)) }
        guard let parsed = URL(string: address), let host = parsed.host(), !host.isEmpty else { return .skipped(.invalidAddress) }
        let url = parsed.removingUserInfo
        return .link(Link(url: url, title: title, hadUserInfo: url != parsed, line: line))
    }

    /// The lowercased scheme an absolute address starts with.
    static func scheme(of address: String) -> String? {
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    /// `[title](address)` or `[title](address "tooltip")`, with nothing after it. Backslash escapes of
    /// ASCII punctuation are removed from the title and the address, as Markdown does; nothing else
    /// in either is changed.
    private static func markdownLink(_ text: Substring) -> (title: String, address: String)? {
        var i = text.index(after: text.startIndex)
        var title = ""
        var depth = 0
        func isEscapable(_ c: Character) -> Bool { c.isASCII && c.isPunctuation || c.isASCII && c.isSymbol }
        while i < text.endIndex {
            let c = text[i]
            if c == "\\", text.index(after: i) < text.endIndex, isEscapable(text[text.index(after: i)]) {
                title.append(text[text.index(after: i)])
                i = text.index(i, offsetBy: 2)
                continue
            }
            if c == "[" { depth += 1 } else if c == "]" {
                if depth == 0 { break }
                depth -= 1
            }
            title.append(c)
            i = text.index(after: i)
        }
        // "](" must follow the title.
        guard i < text.endIndex else { return nil }
        i = text.index(after: i)
        guard i < text.endIndex, text[i] == "(" else { return nil }
        i = text.index(after: i)
        while i < text.endIndex, text[i] == " " || text[i] == "\t" { i = text.index(after: i) }

        var address = ""
        if i < text.endIndex, text[i] == "<" {
            i = text.index(after: i)
            while i < text.endIndex, text[i] != ">" {
                if text[i] == "<" { return nil }
                if text[i] == "\\", text.index(after: i) < text.endIndex, isEscapable(text[text.index(after: i)]) {
                    i = text.index(after: i)
                }
                address.append(text[i])
                i = text.index(after: i)
            }
            guard i < text.endIndex else { return nil }
            i = text.index(after: i)
        } else {
            var parentheses = 0
            while i < text.endIndex {
                let c = text[i]
                if c.isWhitespace { break }
                if c == "\\", text.index(after: i) < text.endIndex, isEscapable(text[text.index(after: i)]) {
                    address.append(text[text.index(after: i)])
                    i = text.index(i, offsetBy: 2)
                    continue
                }
                if c == "(" { parentheses += 1 } else if c == ")" {
                    if parentheses == 0 { break }
                    parentheses -= 1
                }
                address.append(c)
                i = text.index(after: i)
            }
        }
        while i < text.endIndex, text[i] == " " || text[i] == "\t" { i = text.index(after: i) }
        // An optional tooltip in quotes or parentheses, which Loon has no place for.
        let closers: [Character: Character] = ["\"": "\"", "'": "'", "(": ")"]
        if i < text.endIndex, let close = closers[text[i]] {
            i = text.index(after: i)
            while i < text.endIndex, text[i] != close {
                if text[i] == "\\", text.index(after: i) < text.endIndex { i = text.index(after: i) }
                i = text.index(after: i)
            }
            guard i < text.endIndex else { return nil }
            i = text.index(after: i)
            while i < text.endIndex, text[i] == " " || text[i] == "\t" { i = text.index(after: i) }
        }
        guard i < text.endIndex, text[i] == ")", text[text.index(after: i)...].allSatisfy(\.isWhitespace),
              !address.isEmpty else { return nil }
        return (title, address)
    }

    /// A Markdown table's delimiter row, such as `--- | :---:`.
    private static func isTableDelimiterRow(_ text: String) -> Bool {
        guard text.contains("|"), text.contains("-") else { return false }
        return text.allSatisfy { "|-: \t".contains($0) }
    }

    /// The start of a raw HTML block: a tag, a closing tag, a comment, a declaration or an
    /// instruction. `<https://…>` is an address, not a tag.
    private static func isHTML(_ text: String) -> Bool {
        guard text.first == "<", let second = text.dropFirst().first else { return false }
        if second == "!" || second == "?" { return true }
        let name = text.dropFirst(second == "/" ? 2 : 1).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard let first = name.first, first.isLetter else { return false }
        let after = text.dropFirst((second == "/" ? 2 : 1) + name.count).first
        return after == nil || after == ">" || after == "/" || after!.isWhitespace
    }
}

// MARK: - Planning

extension ArcImport {
    /// The commands that add a file's links to a profile, and what they will do.
    public struct Plan: Sendable {
        public var source: Source
        public var profileID: ProfileID
        /// The import space: created by this plan, or kept from an earlier import into the profile.
        public var spaceID: SpaceID
        public var createsSpace: Bool
        /// One atomic batch for `LoonStore.perform(_:)`: the space if it is new, then every folder
        /// and tab in one `appendNodes`. Empty when there is nothing new to add.
        public var commands: [Command]
        public var linksToAdd = 0
        public var foldersToAdd = 0
        /// Links and folders an earlier import of this file into the profile already added, still
        /// in the library or its archive. They are not added again.
        public var alreadyImported = 0
        /// Links and folders left out because the folder an earlier import put them in now belongs
        /// to another profile.
        public var inAnotherProfile = 0
        /// Links to add whose address carried a user name or password, which the library never records.
        public var removedUserInfo = 0

        public var isEmpty: Bool { commands.isEmpty }
    }

    /// Plans adding `export` to `profile`: the outline goes into one space named after `source`,
    /// headings as nested kept folders and links as kept tabs, in file order. Every node gets an ID
    /// derived from the source, the profile and its place in the outline, so importing the same file again adds
    /// nothing, and a newer export adds only what is new, appended to the folder an earlier import
    /// made wherever it now is in the profile. An item whose ID is still in the library or its
    /// archive is not added again; one that was deleted is. `spaceIcon` and `spaceSettings` dress a
    /// space the plan creates.
    public static func plan(_ export: Export, into profile: ProfileID, state: BrowserState, source: Source = .arc,
                            spaceIcon: String? = nil, spaceSettings: SpaceSettings = SpaceSettings()) throws(CoreError) -> Plan {
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        let spaceID = Self.spaceID(in: profile, source: source)
        if let space = state.spaces[spaceID], space.profileID != profile {
            throw .invalidState("import space \(spaceID) belongs to another profile")
        }
        let createsSpace = state.spaces[spaceID] == nil
        var plan = Plan(source: source, profileID: profile, spaceID: spaceID, createsSpace: createsSpace, commands: [])
        // A file without links imports nothing, not even its headings.
        guard export.linkCount > 0 else { return plan }
        var nodes: [NewNode] = []

        // A link's or folder's ID counts only earlier links or earlier folders, so where folders sit among links
        // changes no ID.
        func add(_ links: [Link], _ folders: [Folder], linksBefore: [Int], path: [String], at location: Location?) {
            var seenLinks: [String: Int] = [:]
            var nextLink = 0
            func addLinks(upTo end: Int) {
                while nextLink < min(end, links.count) {
                    let link = links[nextLink]
                    nextLink += 1
                    let address = link.url.absoluteString
                    let occurrence = seenLinks[address, default: 0]
                    seenLinks[address] = occurrence + 1
                    let id = NodeID(stableID(["tab", profile.description] + path + [address, String(occurrence)], seed: source.idSeed))
                    if state.nodes[id] != nil || state.archive[id] != nil {
                        plan.alreadyImported += 1
                    } else if let location {
                        nodes.append(NewNode(id: id, .tab(url: link.url, title: link.title), at: location))
                        plan.linksToAdd += 1
                        if link.hadUserInfo { plan.removedUserInfo += 1 }
                    } else {
                        plan.inAnotherProfile += 1
                    }
                }
            }
            var seenFolders: [String: Int] = [:]
            for (index, folder) in folders.enumerated() {
                addLinks(upTo: index < linksBefore.count ? linksBefore[index] : links.count)
                let occurrence = seenFolders[folder.title, default: 0]
                seenFolders[folder.title] = occurrence + 1
                let folderPath = path + [folder.title, String(occurrence)]
                let id = NodeID(stableID(["folder", profile.description] + folderPath, seed: source.idSeed))
                let inside: Location?
                if let existing = state.nodes[id] {
                    plan.alreadyImported += 1
                    inside = state.profileID(ofNode: id) == profile ? Location(existing.container, parent: id) : nil
                } else if let location {
                    nodes.append(NewNode(id: id, .folder(title: folder.title), at: location))
                    plan.foldersToAdd += 1
                    inside = Location(location.container, parent: id)
                } else {
                    plan.inAnotherProfile += 1
                    inside = nil
                }
                add(folder.links, folder.folders, linksBefore: folder.linksBeforeEachFolder, path: folderPath, at: inside)
            }
            addLinks(upTo: links.count)
        }
        add(export.links, export.folders, linksBefore: export.linksBeforeEachFolder, path: [], at: Location(.kept(spaceID)))

        guard !nodes.isEmpty else { return plan }
        if createsSpace {
            plan.commands.append(.createSpace(id: spaceID, profileID: profile, name: source.spaceName, icon: spaceIcon,
                                              settings: spaceSettings))
        }
        plan.commands.append(.appendNodes(nodes))
        return plan
    }

    /// The space an export-file import from `source` into `profile` creates, the same for every such import into it.
    public static func spaceID(in profile: ProfileID, source: Source = .arc) -> SpaceID {
        SpaceID(stableID(["space", profile.description], seed: source.idSeed))
    }

    /// A UUID (RFC 9562 version 8) from the SHA-256 of length-prefixed parts after `seed`, so no two different
    /// part lists can collide by concatenation, and IDs under one seed never meet those under another.
    static func stableID(_ parts: [String], seed: String = Source.arc.idSeed) -> UUID {
        var hash = SHA256()
        for part in [seed] + parts {
            let bytes = Data(part.utf8)
            withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        var b = Array(hash.finalize().prefix(16))
        b[6] = (b[6] & 0x0F) | 0x80
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
