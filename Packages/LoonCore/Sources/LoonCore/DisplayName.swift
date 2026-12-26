// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The short names rows show for pages and files, worked out from text Loon already has. Pure string rules:
/// nothing is read, fetched or saved, and the original title, address or file name is never changed.
public enum DisplayName {
    /// What a page's row shows.
    public struct Page: Hashable, Sendable {
        /// The name, then shorter forms of it cut at a colon or dash, longest first. A row shows the longest that fits.
        public var forms: [String]
        /// The site, without `www.`, when its name was taken out of the title.
        public var droppedSite: String?
        /// The site without `www.`.
        public var site: String?

        public var name: String { forms[0] }

        public init(forms: [String], droppedSite: String? = nil, site: String? = nil) {
            self.forms = forms.isEmpty ? [""] : forms
            self.droppedSite = droppedSite
            self.site = site
        }
    }

    /// A shorter form must keep more than this many characters, so a cut never leaves a stub like "Re".
    static let shortestCut = 7

    /// The name of a page with `title` at `url`. `siteName` is the name the page gives its site (its
    /// `og:site_name`), when Loon has read it.
    public static func page(title: String, url: URL?, siteName: String? = nil) -> Page {
        let host = url.flatMap(Self.host)
        let site = host.map(Self.withoutWWW)
        let cleaned = collapse(title)
        if let query = searchQuery(url) { return Page(forms: [query], site: site) }
        guard !cleaned.isEmpty else { return Page(forms: [title], site: site) }
        let parts = split(withoutCount(cleaned))
        guard !parts.isEmpty else { return Page(forms: [cleaned], site: site) }
        let words = SiteWords(host: host, siteName: siteName)
        func isSite(_ index: Int) -> Bool {
            parts.count > 1 && (index == 0 || index == parts.count - 1) && words.names(parts[index])
        }
        if isHome(url), let index = parts.indices.first(where: isSite) { return Page(forms: [parts[index]], site: site) }
        var kept = parts.indices.filter { !isSite($0) }.map { parts[$0] }
        let dropped = !kept.isEmpty && kept.count < parts.count
        if kept.isEmpty { kept = parts }
        let name = kept.joined(separator: " – ")
        return Page(forms: [name] + cuts(of: name), droppedSite: dropped ? site : nil, site: site)
    }

    /// What a file's row shows before anything is read from the file, and whether the name says nothing about
    /// it, so a title or date read from the file itself would say more.
    public struct File: Hashable, Sendable {
        public var name: String
        public var isGeneric: Bool
    }

    /// `filename` without its copy marker, extension and underscores. A generic name keeps the original file
    /// name until something read from the file names it.
    public static func file(_ filename: String) -> File {
        let (stem, _) = splitExtension(filename)
        var tidy = stem
        while let shorter = withoutCopyMarker(tidy) { tidy = shorter }
        tidy = collapse(tidy.replacingOccurrences(of: "_", with: " "))
        guard !tidy.isEmpty else { return File(name: filename, isGeneric: true) }
        if isGeneric(tidy) { return File(name: filename, isGeneric: true) }
        return File(name: tidy, isGeneric: false)
    }

    /// A file's name from what was read from it, cheapest source first: Spotlight's title, the PDF's own title,
    /// then the date a photo was taken. With none of them, a generic name stays the original file name.
    public static func file(_ filename: String, spotlightTitle: String?, documentTitle: String?, photoDate: Date?,
                            locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let tidy = file(filename)
        guard tidy.isGeneric else { return tidy.name }
        for candidate in [spotlightTitle, documentTitle] {
            guard let candidate else { continue }
            let title = collapse(candidate)
            // A title that is itself a placeholder ("Untitled", "Scan_0001") says no more than the name.
            if !title.isEmpty, !file(title).isGeneric { return title }
        }
        if let photoDate { return photoName(photoDate, locale: locale, timeZone: timeZone) }
        return filename
    }

    /// "Photo, Dec 1 at 3:12 PM".
    public static func photoName(_ date: Date, locale: Locale = .autoupdatingCurrent,
                                 timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let day = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone).month(.abbreviated).day()
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
        // ICU puts a narrow no-break space before AM and PM; a plain one reads the same and searches alike.
        return "Photo, \(date.formatted(day)) at \(date.formatted(time))".replacingOccurrences(of: "\u{202F}", with: " ")
    }

    // MARK: Pages

    /// Query parameters that hold what was searched for, on the search engines and sites people use most.
    static let queryKeys = ["q", "search_query", "query", "p", "wd", "text", "k"]

    /// What a search results page searched for: a known query parameter on a path that reads as a search.
    static func searchQuery(_ url: URL?) -> String? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        let path = components.percentEncodedPath.lowercased()
        let searchPath = path.isEmpty || path == "/" || path == "/s" || path.contains("search") || path.contains("results")
            || host.hasPrefix("search.")
        guard searchPath, let items = components.percentEncodedQueryItems else { return nil }
        for key in queryKeys {
            // `+` is a space in a query; a typed plus arrives as %2B, so it is decoded after this.
            guard let raw = items.first(where: { $0.name == key })?.value,
                  let value = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else { continue }
            let query = collapse(value)
            // Digits alone are a post id or page number (`?p=4521`), not words someone searched for.
            if !query.isEmpty, !query.allSatisfy(\.isNumber) { return query }
        }
        return nil
    }

    /// A site's front page: no path and no query.
    static func isHome(_ url: URL?) -> Bool {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.isEmpty == false else { return false }
        return (components.path.isEmpty || components.path == "/") && (components.query ?? "").isEmpty
    }

    static func host(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        return host
    }

    static func withoutWWW(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// The words that name a site: its host's labels and the name the page gives it.
    struct SiteWords {
        /// Normalized words a title part must equal.
        var exact: Set<String> = []
        /// Host labels a title part may start or end with ("Example Mail" on mail.example.com).
        var labels: [String] = []

        init(host: String?, siteName: String?) {
            if let siteName {
                let name = DisplayName.normalized(siteName)
                if !name.isEmpty { exact.insert(name) }
            }
            guard let host, host.contains(where: \.isLetter) else { return }
            var parts = withoutWWW(host).split(separator: ".").map(String.init)
            if parts.count > 1 { parts.removeLast() }
            // example.co.uk and example.com.au name the site with the label before the second-level domain.
            if parts.count > 1, ["co", "com", "org", "net", "ac", "gov", "edu"].contains(parts[parts.count - 1]),
               host.split(separator: ".").last?.count == 2 { parts.removeLast() }
            for label in parts.map(DisplayName.normalized) where label.count >= 3 {
                exact.insert(label)
                if label.count >= 4 { labels.append(label) }
            }
        }

        func names(_ part: String) -> Bool {
            let word = DisplayName.normalized(part)
            guard !word.isEmpty else { return false }
            return exact.contains(word) || labels.contains { word.hasPrefix($0) || word.hasSuffix($0) }
        }
    }

    /// Lowercased letters and digits only, so "You Tube" and "YouTube" are the same word.
    public static func normalized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// Whitespace runs, line breaks included, as one space, trimmed.
    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The title without a leading unread count such as "(3) " or "(99+) ".
    static func withoutCount(_ title: String) -> String {
        guard title.first == "(", let close = title.firstIndex(of: ")") else { return title }
        let inside = title[title.index(after: title.startIndex)..<close]
        let digits = inside.hasSuffix("+") ? inside.dropLast() : inside[...]
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return title }
        let rest = title[title.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? title : rest
    }

    static let separators: Set<Character> = ["-", "–", "—", "|", "·", "•", "~"]

    /// The title's parts between separators that stand alone between spaces ("Inbox - Mail", not "e-mail").
    static func split(_ title: String) -> [String] {
        let characters = Array(title)
        var parts: [String] = [], current = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if separators.contains(character), index > 0, characters[index - 1] == " ",
               index + 1 < characters.count, characters[index + 1] == " " {
                parts.append(current)
                current = ""
                index += 2
                continue
            }
            current.append(character)
            index += 1
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Shorter forms of `name`, cut before each colon or dash, longest first.
    static func cuts(of name: String) -> [String] {
        let characters = Array(name)
        var forms: [String] = []
        for index in characters.indices.reversed() {
            let cutsHere = (characters[index] == ":" && index + 1 < characters.count && characters[index + 1] == " ")
                || (index > 0 && characters[index - 1] == " " && "–—-".contains(characters[index])
                    && index + 1 < characters.count && characters[index + 1] == " ")
            guard cutsHere else { continue }
            let prefix = String(characters[..<index]).trimmingCharacters(in: .whitespaces)
            if prefix.count > shortestCut, prefix != name, !forms.contains(prefix) { forms.append(prefix) }
        }
        return forms
    }

    // MARK: Files

    static func splitExtension(_ filename: String) -> (stem: String, ext: String) {
        guard let dot = filename.lastIndex(of: "."), dot != filename.startIndex else { return (filename, "") }
        let ext = filename[filename.index(after: dot)...]
        guard (1...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return (filename, "") }
        return (String(filename[..<dot]), String(ext))
    }

    /// The name without one trailing copy marker: " (2)" as Loon and browsers add, or " copy" and " copy 2" as
    /// Finder does. Nil when there is none.
    static func withoutCopyMarker(_ stem: String) -> String? {
        let trimmed = stem.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "("), open != trimmed.startIndex {
            let inside = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            if !inside.isEmpty, inside.allSatisfy({ $0.isASCII && $0.isNumber }) {
                let rest = trimmed[..<open].trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? nil : rest
            }
        }
        if trimmed.lowercased().hasSuffix(" copy"), trimmed.count > 5 { return String(trimmed.dropLast(5)) }
        if let range = trimmed.range(of: " copy ", options: [.backwards, .caseInsensitive]) {
            let tail = trimmed[range.upperBound...]
            if !tail.isEmpty, tail.allSatisfy({ $0.isASCII && $0.isNumber }), range.lowerBound > trimmed.startIndex {
                return String(trimmed[..<range.lowerBound])
            }
        }
        return nil
    }

    static let genericWords: Set<String> = ["document", "download", "untitled", "file", "image", "scan", "photo", "picture"]

    /// A name that says nothing about what is in the file: a placeholder word, a camera or scanner counter,
    /// or a run of hexadecimal like a content hash or identifier.
    static func isGeneric(_ tidy: String) -> Bool {
        let lower = tidy.lowercased()
        let words = lower.split(separator: " ")
        if let first = words.first, genericWords.contains(String(first)),
           words.dropFirst().allSatisfy({ $0.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "-") } }) { return true }
        // IMG 4821 (from IMG_4821), IMG-4821, DSC01234, Scan0001, Untitled-2.
        for prefix in ["img", "dsc", "scan", "untitled", "document", "download"] where lower.hasPrefix(prefix) {
            let rest = lower.dropFirst(prefix.count).drop { $0 == " " || $0 == "-" || $0 == "_" }
            if rest.isEmpty || rest.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-" || $0 == " ") }) { return true }
        }
        let compact = lower.filter { $0 != "-" }
        return !lower.contains(" ") && compact.count >= 8 && compact.allSatisfy(\.isHexDigit) && compact.contains(where: \.isNumber)
    }
}
