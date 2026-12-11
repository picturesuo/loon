// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the bookmarks file a browser exports: Chrome, Brave, Edge and Vivaldi (Chromium's writer), Safari and Firefox
/// all write the Netscape bookmark file format, `<!DOCTYPE NETSCAPE-Bookmark-file-1>`. A folder is
/// `<DT><H3>name</H3>` followed by a `<DL>` list of what it holds; a bookmark is `<DT><A HREF="address">title</A>`.
/// The exporters differ in what surrounds that: Chromium writes one outer `<DL>`, Safari none, Firefox separators
/// (`<HR>`) and `place:` entries. Only folders, titles and web addresses are kept; dates, icons, keywords, tags,
/// descriptions and separators are left out. The result is an `ArcImport.Export`, planned with
/// `ArcImport.plan(_:into:state:source:)` and `.bookmarks` like Arc's export. See docs/import.md.
public enum BookmarksHTML {
    /// Larger files are refused before they are read as text. Chromium and Firefox write each bookmark's icon into
    /// the file, a few kilobytes each, so 10,000 bookmarks can take tens of megabytes.
    public static let maximumFileSize = 64 * 1024 * 1024
    /// Most bookmarks a file may hold, the same as Arc's export (`ArcImport.maximumLinks`).
    public static let maximumLinks = ArcImport.maximumLinks
    /// Most folders a file may hold, so one import stays one bounded change.
    public static let maximumFolders = ArcImport.maximumLinks
    /// Deepest folder nesting read.
    public static let maximumDepth = 64

    /// Why a whole file is refused. Nothing in a refused file is imported.
    public enum Rejection: Error, Hashable, Sendable {
        case tooLarge
        /// It contains a NUL byte, so it is not a text file.
        case notText
        case notUTF8
        /// It does not start with the `<!DOCTYPE NETSCAPE-Bookmark-file-1>` every exporter writes.
        case notABookmarksFile
        case tooManyLinks
        case tooManyFolders
        /// A folder on this line sits more than `maximumDepth` folders deep.
        case nestedTooDeeply(line: Int)
        /// The folder list (`<DL>`) that starts on this line never closes, so the file was cut short.
        case unclosedList(line: Int)
    }

    /// Reads a file's bytes. Throws, having kept nothing, for a file that is not UTF-8 text, too large, not a
    /// bookmarks file, holds too much, nests too deeply or ends inside a folder. Bookmarks that are not web pages
    /// (`javascript:`, `place:`, `file:` and so on) are skipped and listed in `Export.skipped`, by the line of their
    /// `<A>` and their title.
    public static func parse(_ data: Data) throws(Rejection) -> ArcImport.Export {
        guard data.count <= maximumFileSize else { throw .tooLarge }
        guard !data.contains(0) else { throw .notText }
        guard String(validating: data, as: UTF8.self) != nil else { throw .notUTF8 }
        var reader = Reader(bytes: [UInt8](data))
        return try reader.read()
    }
}

// MARK: - Reading

extension BookmarksHTML {
    /// A folder being read, or a `<DL>` with no heading before it (Chromium's and Firefox's outer list), whose
    /// entries belong to the folder around it.
    private struct Level {
        var folder: ArcImport.Folder?
        var line: Int
    }

    /// What the text being read belongs to.
    private enum Capture {
        case none
        case heading(line: Int, text: [UInt8])
        case link(line: Int, href: String?, text: [UInt8])
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var line = 1
        var export = ArcImport.Export()
        var levels: [Level] = []
        /// A heading read whose `<DL>` has not come yet; a folder without one is empty.
        var pending: (title: String, line: Int)?
        var capture = Capture.none
        var links = 0
        var folders = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        }

        mutating func read() throws(Rejection) -> ArcImport.Export {
            try readDoctype()
            var text = index
            while index < bytes.count {
                guard bytes[index] == UInt8(ascii: "<") else { advance(); continue }
                let tagStart = index
                guard let tag = readTag() else {
                    // Not a tag: a `<` in text, or one cut off at the end.
                    if index >= bytes.count { break }
                    continue
                }
                keepText(from: text, to: tagStart)
                try handle(tag)
                text = index
            }
            keepText(from: text, to: bytes.count)
            try finishCapture()
            try flushPending()
            if let open = levels.last { throw .unclosedList(line: open.line) }
            return export
        }

        // MARK: Bytes

        mutating func advance() {
            let byte = bytes[index]
            index += 1
            // CR LF, LF and a lone CR each end one line.
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") && (index >= bytes.count || bytes[index] != UInt8(ascii: "\n")) {
                line += 1
            }
        }

        /// Whether `pattern`, ASCII, is at `offset`, ignoring case.
        func starts(with pattern: StaticString, at offset: Int) -> Bool {
            let count = pattern.utf8CodeUnitCount
            guard offset + count <= bytes.count else { return false }
            return pattern.withUTF8Buffer { pattern in
                for i in 0..<count where lowercased(bytes[offset + i]) != lowercased(pattern[i]) { return false }
                return true
            }
        }

        func lowercased(_ byte: UInt8) -> UInt8 {
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
        }

        func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
        }

        /// Skips past the next `terminator`, or to the end.
        mutating func skip(past terminator: StaticString) {
            while index < bytes.count, !starts(with: terminator, at: index) { advance() }
            for _ in 0..<terminator.utf8CodeUnitCount where index < bytes.count { advance() }
        }

        mutating func readDoctype() throws(Rejection) {
            while index < bytes.count, isSpace(bytes[index]) { advance() }
            guard starts(with: "<!DOCTYPE", at: index) else { throw .notABookmarksFile }
            let start = index
            skip(past: ">")
            let declaration = String(decoding: bytes[start..<index], as: UTF8.self).uppercased()
            guard declaration.contains("NETSCAPE-BOOKMARK-FILE-1") else { throw .notABookmarksFile }
        }

        // MARK: Tags

        struct Tag {
            var name: String
            var isClosing: Bool
            var attributes: [String: String]
        }

        /// Reads the tag at `index`, a `<`, skipping comments and declarations. Nil, with `index` past the `<`, when
        /// it starts no tag.
        mutating func readTag() -> Tag? {
            if starts(with: "<!--", at: index) {
                skip(past: "-->")
                return Tag(name: "!", isClosing: false, attributes: [:])
            }
            if starts(with: "<!", at: index) || starts(with: "<?", at: index) {
                skip(past: ">")
                return Tag(name: "!", isClosing: false, attributes: [:])
            }
            advance()
            var isClosing = false
            if index < bytes.count, bytes[index] == UInt8(ascii: "/") { isClosing = true; advance() }
            let nameStart = index
            while index < bytes.count, isNameByte(bytes[index]) { advance() }
            guard index > nameStart, isLetter(bytes[nameStart]) else { return nil }
            let name = String(decoding: bytes[nameStart..<index], as: UTF8.self).uppercased()
            // Only a bookmark's address is read from attributes; the rest are passed over, quotes and all, since an
            // address or icon may hold a `>`.
            var attributes: [String: String] = [:]
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: ">") { advance(); break }
                if isSpace(byte) || byte == UInt8(ascii: "/") { advance(); continue }
                let attributeStart = index
                while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "="),
                      bytes[index] != UInt8(ascii: ">") { advance() }
                let attribute = String(decoding: bytes[attributeStart..<index], as: UTF8.self).uppercased()
                while index < bytes.count, isSpace(bytes[index]) { advance() }
                guard index < bytes.count, bytes[index] == UInt8(ascii: "=") else { continue }
                advance()
                while index < bytes.count, isSpace(bytes[index]) { advance() }
                guard index < bytes.count else { break }
                let value: ArraySlice<UInt8>
                let quote = bytes[index]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    advance()
                    let valueStart = index
                    while index < bytes.count, bytes[index] != quote { advance() }
                    value = bytes[valueStart..<index]
                    if index < bytes.count { advance() }
                } else {
                    let valueStart = index
                    while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { advance() }
                    value = bytes[valueStart..<index]
                }
                if name == "A", attribute == "HREF" { attributes[attribute] = String(decoding: value, as: UTF8.self) }
            }
            return Tag(name: name, isClosing: isClosing, attributes: attributes)
        }

        func isLetter(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lowercased(byte))
        }

        func isNameByte(_ byte: UInt8) -> Bool {
            isLetter(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }

        mutating func handle(_ tag: Tag) throws(Rejection) {
            switch (tag.name, tag.isClosing) {
            case ("A", true):
                if case .link = capture { try finishCapture() }
            case ("H3", true):
                if case .heading = capture { try finishCapture() }
            case ("A", false):
                try finishCapture()
                try flushPending()
                capture = .link(line: line, href: tag.attributes["HREF"], text: [])
            case ("H3", false):
                try finishCapture()
                try flushPending()
                capture = .heading(line: line, text: [])
            case ("DL", false):
                try finishCapture()
                if let pending {
                    self.pending = nil
                    guard levels.count(where: { $0.folder != nil }) < maximumDepth else { throw .nestedTooDeeply(line: pending.line) }
                    levels.append(Level(folder: try newFolder(pending.title, line: pending.line), line: line))
                } else {
                    levels.append(Level(folder: nil, line: line))
                }
            case ("DL", true):
                try finishCapture()
                try flushPending()
                // A close with nothing open is extra, not missing: what came before it is whole.
                guard let level = levels.popLast() else { return }
                if let folder = level.folder { append(folder) }
            case ("DT", _), ("DD", _), ("HR", _), ("H1", _), ("HTML", true):
                try finishCapture()
            default:
                // `<p>`, `<META>`, `<TITLE>` and the like carry nothing; a tag inside a title is not part of it.
                break
            }
        }

        // MARK: Entries

        mutating func keepText(from start: Int, to end: Int) {
            guard start < end else { return }
            switch capture {
            case .none: return
            case .heading(let line, var text):
                text.append(contentsOf: bytes[start..<end])
                capture = .heading(line: line, text: text)
            case .link(let line, let href, var text):
                text.append(contentsOf: bytes[start..<end])
                capture = .link(line: line, href: href, text: text)
            }
        }

        mutating func finishCapture() throws(Rejection) {
            let finished = capture
            capture = .none
            switch finished {
            case .none:
                return
            case .heading(let line, let text):
                pending = (BookmarksHTML.text(text), line)
            case .link(let line, let href, let text):
                let title = BookmarksHTML.text(text)
                guard let href else { return skip(.notALink, title: title, address: "", line: line) }
                let address = BookmarksHTML.decodingEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let scheme = ArcImport.scheme(of: address) else { return skip(.invalidAddress, title: title, address: address, line: line) }
                switch ArcImport.webLink(to: address, scheme: scheme, title: title, line: line) {
                case .skipped(let reason):
                    skip(reason, title: title, address: address, line: line)
                case .link(let link):
                    links += 1
                    guard links <= maximumLinks else { throw .tooManyLinks }
                    if let top = levels.lastIndex(where: { $0.folder != nil }) {
                        levels[top].folder!.links.append(link)
                    } else {
                        export.links.append(link)
                    }
                }
            }
        }

        mutating func skip(_ reason: ArcImport.SkippedLine.Reason, title: String, address: String, line: Int) {
            let shown = title.isEmpty ? address : title
            let excerpt = shown.count > 80 ? String(shown.prefix(79)) + "…" : shown
            export.skipped.append(ArcImport.SkippedLine(line: line, reason: reason, excerpt: excerpt))
        }

        mutating func newFolder(_ title: String, line: Int) throws(Rejection) -> ArcImport.Folder {
            folders += 1
            guard folders <= maximumFolders else { throw .tooManyFolders }
            let untitled = title.isEmpty
            return ArcImport.Folder(title: untitled ? ArcImport.untitledFolderName : title, wasUntitled: untitled, line: line)
        }

        /// A heading followed by no list is an empty folder.
        mutating func flushPending() throws(Rejection) {
            guard let pending else { return }
            self.pending = nil
            guard levels.count(where: { $0.folder != nil }) < maximumDepth else { throw .nestedTooDeeply(line: pending.line) }
            append(try newFolder(pending.title, line: pending.line))
        }

        /// Adds a finished folder to the folder around it, after the links read so far there.
        mutating func append(_ folder: ArcImport.Folder) {
            if let top = levels.lastIndex(where: { $0.folder != nil }) {
                levels[top].folder!.linksBeforeEachFolder.append(levels[top].folder!.links.count)
                levels[top].folder!.folders.append(folder)
            } else {
                export.linksBeforeEachFolder.append(export.links.count)
                export.folders.append(folder)
            }
        }
    }

    // MARK: Text

    /// A title as written between its tags: entities decoded, line breaks and tabs read as spaces, and the spaces
    /// around it removed.
    static func text(_ bytes: [UInt8]) -> String {
        let decoded = decodingEntities(String(decoding: bytes, as: UTF8.self))
        var text = ""
        var previousWasCR = false
        for scalar in decoded.unicodeScalars {
            switch scalar {
            case "\r": text.unicodeScalars.append(" ")
            case "\n": if !previousWasCR { text.unicodeScalars.append(" ") }
            case "\t": text.unicodeScalars.append(" ")
            default: text.unicodeScalars.append(scalar)
            }
            previousWasCR = scalar == "\r"
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Decodes the character references exporters write: `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;` and
    /// numeric ones such as `&#39;` and `&#x27;`. A reference must end in `;`, so the bare `&` Chromium leaves in an
    /// address's query stays as it is, and any other `&` is kept as written.
    static func decodingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [Substring: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]
        var result = ""
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            let after = rest[rest.index(after: ampersand)...]
            if let semicolon = after.prefix(10).firstIndex(of: ";") {
                let name = after[..<semicolon]
                var decoded: String?
                if let value = named[name] {
                    decoded = value
                } else if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let number = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
                    if let number, number != 0, let scalar = Unicode.Scalar(number) { decoded = String(scalar) }
                }
                if let decoded {
                    result += decoded
                    rest = after[after.index(after: semicolon)...]
                    continue
                }
            }
            result += "&"
            rest = after
        }
        result += rest
        return result
    }
}
