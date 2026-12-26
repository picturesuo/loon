// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Turns what a person types into the address field into a destination, and turns a
/// committed URL back into what the field shows. Pure logic, no WebKit.
public struct AddressInput: Sendable {
    /// A search URL template where `%s` is replaced by the percent-encoded query.
    public var searchTemplate: String
    /// The name of the engine `searchTemplate` searches, which the launcher's search row shows; nil for an address
    /// given with `--search-template`, which names no engine.
    public var searchEngineName: String?
    /// Where the launcher asks for searches to suggest (`SearchEngine.suggestionTemplate`); nil when the engine has
    /// none, and for an address given with `--search-template`.
    public var suggestionTemplate: String?

    public static let defaultSearchTemplate = SearchEngine.default.template

    public init(searchTemplate: String = AddressInput.defaultSearchTemplate, searchEngineName: String? = nil,
                suggestionTemplate: String? = nil) {
        self.searchTemplate = searchTemplate
        self.searchEngineName = searchEngineName
        self.suggestionTemplate = suggestionTemplate
    }

    /// Searches go to `engine`, under its name, and its suggestions come from it too.
    public init(engine: SearchEngine) {
        self.init(searchTemplate: engine.template, searchEngineName: engine.name, suggestionTemplate: engine.suggestionTemplate)
    }

    public enum Destination: Equatable, Sendable {
        case url(URL)
        case search(query: String, url: URL)

        public var url: URL {
            switch self {
            case .url(let url), .search(_, let url): url
            }
        }
    }

    /// Schemes a person may type directly. Anything else (javascript:, file:, data:,
    /// custom app schemes) is treated as a search query, never executed or opened.
    public static let typeableSchemes: Set<String> = ["http", "https"]

    /// True for an http(s) URL that names a host, the only kind of URL a tab is given.
    public static func isWebAddress(_ url: URL) -> Bool {
        typeableSchemes.contains(url.scheme?.lowercased() ?? "") && !(url.host() ?? "").isEmpty
    }

    /// Ports the Fetch standard forbids (https://fetch.spec.whatwg.org/#bad-port). WebKit
    /// silently replaces such loads with a blank page, so the shell says why instead.
    public static let badPorts: Set<Int> = [
        0, 1, 7, 9, 11, 13, 15, 17, 19, 20, 21, 22, 23, 25, 37, 42, 43, 53, 69, 77, 79, 87, 95, 101, 102, 103,
        104, 109, 110, 111, 113, 115, 117, 119, 123, 135, 137, 139, 143, 161, 179, 389, 427, 465, 512, 513, 514,
        515, 526, 530, 531, 532, 540, 548, 554, 556, 563, 587, 601, 636, 989, 990, 993, 995, 1719, 1720, 1723,
        2049, 3659, 4045, 4190, 5060, 5061, 6000, 6566, 6665, 6666, 6667, 6668, 6669, 6679, 6697, 10080,
    ]

    /// Why `url` cannot load, when its port is one web pages may not use.
    public static func blockedPortMessage(for url: URL) -> String? {
        guard let port = url.port, badPorts.contains(port) else { return nil }
        return "Port \(port) is blocked for web pages for security reasons."
    }

    public func resolve(_ raw: String) -> Destination? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.lowercased() == "about:blank" { return .url(URL(string: "about:blank")!) }

        // A path or query may hold a whole other address (web.archive.org, a sign-in's redirect) or a space, so only
        // what comes before it tells an address from a search.
        if let schemeEnd = text.range(of: "://"), !text[..<schemeEnd.lowerBound].contains(where: { "/?#".contains($0) }) {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            let hostEnd = text[schemeEnd.upperBound...].firstIndex { "/?#".contains($0) } ?? text.endIndex
            if Self.typeableSchemes.contains(scheme),
               let address = Self.encodingSpaces(in: text, after: hostEnd),
               let url = URL(string: address), Self.isWebAddress(url) {
                return .url(url)
            }
            return search(text)
        }

        // Without a scheme only a slash ends the host here: "node.js? is it good" is a question, not an address.
        guard let address = Self.encodingSpaces(in: text, after: text.firstIndex(of: "/") ?? text.endIndex) else {
            return search(text)
        }

        if let hostKind = Self.hostKind(ofSchemelessInput: address) {
            let scheme = hostKind == .local ? "http" : "https"
            if let url = URL(string: "\(scheme)://\(address)"), url.host() != nil {
                return .url(url)
            }
        }
        return search(text)
    }

    /// The address `text` spells as an edit of `page`'s, whose `https://` the field hides, while it stays on that page's
    /// host. Nil for any other text, and for an email address at that host.
    public static func editedAddress(_ text: String, of page: URL) -> URL? {
        guard page.scheme?.lowercased() == "https",
              case .url(let url)? = AddressInput().resolve("https://" + text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.host()?.lowercased() == page.host()?.lowercased(), url.user() == nil else { return nil }
        return url
    }

    /// `text` with the whitespace from `hostEnd` on percent-encoded; nil when there is some before it.
    private static func encodingSpaces(in text: String, after hostEnd: String.Index) -> String? {
        guard !text[..<hostEnd].contains(where: \.isWhitespace) else { return nil }
        return text[hostEnd...].addingPercentEncoding(withAllowedCharacters: .whitespacesAndNewlines.inverted)
            .map { String(text[..<hostEnd]) + $0 }
    }

    public func search(_ query: String) -> Destination {
        let encoded = Self.encodedQuery(query)
        let url = URL(string: searchTemplate.replacingOccurrences(of: "%s", with: encoded))
            ?? URL(string: Self.defaultSearchTemplate.replacingOccurrences(of: "%s", with: encoded))!
        return .search(query: query, url: url)
    }

    /// The address that asks the engine for searches to suggest for `query`; nil without a suggestion address, or
    /// when it would not be https.
    public func suggestionURL(for query: String) -> URL? {
        guard let suggestionTemplate,
              let url = URL(string: suggestionTemplate.replacingOccurrences(of: "%s", with: Self.encodedQuery(query))),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    private static func encodedQuery(_ query: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    public enum HostKind { case local, publicDomain }

    /// Decides whether schemeless text such as `example.com/path`, `localhost:8080` or
    /// `192.168.1.2` names a host. Single words like `swift` are searches.
    public static func hostKind(ofSchemelessInput text: String) -> HostKind? {
        let authorityEnd = text.firstIndex(where: { "/?#".contains($0) }) ?? text.endIndex
        var authority = String(text[..<authorityEnd])
        if authority.contains("@") { return nil }

        if authority.hasPrefix("[") {
            // Bracketed IPv6 literal, optionally with a port.
            guard let close = authority.firstIndex(of: "]") else { return nil }
            let rest = authority[authority.index(after: close)...]
            if !rest.isEmpty && !isPortSuffix(rest) { return nil }
            return .local
        }
        if let colon = authority.lastIndex(of: ":") {
            guard isPortSuffix(authority[colon...]) else { return nil }
            authority = String(authority[..<colon])
        }
        let host = authority.lowercased()
        guard !host.isEmpty else { return nil }
        if host == "localhost" || host.hasSuffix(".localhost") { return .local }
        if isIPv4(host) { return .local }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        guard labels.allSatisfy({ $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        let tld = labels.last!
        let tldLooksReal = tld.hasPrefix("xn--") || (tld.count >= 2 && tld.allSatisfy(\.isLetter))
        guard tldLooksReal else { return nil }
        return tld == "local" ? .local : .publicDomain
    }

    public static func isPortSuffix(_ suffix: Substring) -> Bool {
        guard suffix.first == ":" else { return false }
        let digits = suffix.dropFirst()
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let port = Int(digits) else { return false }
        return port <= 65_535
    }

    public static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber)
                && Int(part)! <= 255
        }
    }
}

/// How the address field presents the page that is actually committed in a tab.
public struct AddressDisplay: Equatable, Sendable {
    public enum Security: Equatable, Sendable {
        /// HTTPS and every subresource arrived over a secure connection.
        case secure
        /// HTTPS page that loaded some insecure content.
        case mixed
        /// Plain HTTP (or another insecure scheme).
        case notSecure
        /// about:blank and similar internal pages.
        case local
        /// Plain HTTP to this Mac (localhost, `*.localhost`, 127.0.0.0/8, ::1): it never leaves the machine.
        case loopback
    }

    /// What the field holds while it is edited: the address, with the scheme hidden only behind the lock.
    public var text: String
    public var security: Security
    /// What the field shows at rest: the site alone (`site(of:)`).
    public var site: String
    /// The whole address, scheme included and user info left out: the tooltip, and what Copy Link copies.
    public var link: String

    /// `site` and `link` default to `text`, for a display made without a URL.
    public init(text: String, security: Security, site: String? = nil, link: String? = nil) {
        self.text = text
        self.security = security
        self.site = site ?? text
        self.link = link ?? text
    }

    /// The scheme is only hidden when the security chip states it, so the field never
    /// implies a connection the page does not have. Hosts stay in their ASCII (punycode)
    /// form as WebKit reports them, which keeps look-alike domains visible.
    ///
    /// Userinfo (`name:password@`) is never shown: ahead of the host it reads as part of the
    /// address and lets `https://bank.example:x@attacker.example/` pose as the bank.
    public static func make(url: URL?, hasOnlySecureContent: Bool) -> AddressDisplay {
        guard let url = url?.removingUserInfo else { return AddressDisplay(text: "", security: .local) }
        let scheme = url.scheme?.lowercased() ?? ""
        let (text, security): (String, Security)
        switch scheme {
        case "https":
            var https = url.absoluteString
            if https.lowercased().hasPrefix("https://") { https.removeFirst("https://".count) }
            if url.path() == "/" && url.query() == nil && url.fragment() == nil && https.hasSuffix("/") {
                https.removeLast()
            }
            (text, security) = (https, hasOnlySecureContent ? .secure : .mixed)
        case "about":
            if url.absoluteString == "about:blank" { return AddressDisplay(text: "", security: .local) }
            (text, security) = (url.absoluteString, .local)
        default:
            let loopback = scheme == "http" && isLoopback(url.host())
            (text, security) = (url.absoluteString, loopback ? .loopback : .notSecure)
        }
        // No site means the text field shows the address from its start, in regular weight: the site's place,
        // cut at its start, would let a page-chosen fragment (`about:blank#…accounts.bank.example`) read as a host.
        return AddressDisplay(text: text, security: security, site: site(of: url) ?? "", link: url.absoluteString)
    }

    /// The site a page is on, for the field at rest: an http(s) host without a leading `www.`, or a file's name.
    /// Nil when there is no such site (a hostless or other-scheme address), which then shows whole in the text field.
    ///
    /// The host is read from the address text, not `URL.host()`, so it stays exactly as the full address
    /// spells it: an internationalized host in its ASCII (punycode) form, an IPv6 literal in brackets. A
    /// named host drops its port, as the lock or warning beside it already says how the page arrived;
    /// an IP address or a loopback name keeps it, since there the port is what tells two sites apart.
    /// `url` must already be without user info.
    public static func site(of url: URL) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" {
            let name = url.lastPathComponent
            return name.isEmpty || name == "/" ? nil : name
        }
        guard scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return nil }
        let absolute = url.absoluteString
        guard let start = absolute.range(of: "://")?.upperBound else { return nil }
        let rest = absolute[start...]
        let authority = rest[..<(rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex)]
        guard !authority.isEmpty else { return nil }

        let hostPart: Substring
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return String(authority) }
            hostPart = authority[...close]
        } else if let colon = authority.lastIndex(of: ":") {
            hostPart = authority[..<colon]
        } else {
            hostPart = authority
        }
        if hostPart.hasPrefix("[") || AddressInput.isIPv4(String(hostPart)) || isLoopback(host) {
            return String(authority)
        }
        let named = String(hostPart)
        if named.lowercased().hasPrefix("www."), named.dropFirst(4).contains(".") { return String(named.dropFirst(4)) }
        return named
    }

    /// Whether `host` names this Mac: localhost, `*.localhost`, 127.0.0.0/8 or ::1.
    public static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { Array($0) == [UInt8](repeating: 0, count: 15) + [1] }
        }
        return false
    }
}
