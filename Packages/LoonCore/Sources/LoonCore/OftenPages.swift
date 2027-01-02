// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A page of a profile's History visited often enough that typing may suggest it: at least
/// `OftenPages.minimumVisits` visits since `OftenPages.start`. Read from `history_visits`; nothing more is stored.
public struct OftenPage: Hashable, Sendable {
    public let url: URL
    /// The title of its latest visit.
    public let title: String
    public let visitCount: Int
    public let lastVisit: Date
    /// The site it belongs to (`SiteMemory.site(of:)`), worked out once since every typed letter compares it.
    public let site: String?
    /// What follows the site in its address, without a trailing `/`: `/quote/AAPL` for
    /// `https://finance.yahoo.com/quote/AAPL/`, empty for the home page.
    public let pathText: String

    public init(url: URL, title: String, visitCount: Int, lastVisit: Date) {
        self.url = url
        self.title = title
        self.visitCount = visitCount
        self.lastVisit = lastVisit
        let site = SiteMemory.site(of: url)
        self.site = site
        if let site, url.absoluteString.hasPrefix(site) {
            var rest = String(url.absoluteString.dropFirst(site.count))
            if rest.hasSuffix("/") { rest.removeLast() }
            pathText = rest
        } else {
            pathText = ""
        }
    }
}

public enum OftenPages {
    /// The fewest visits that make a page often visited. History already counts loads of one address within
    /// `History.repeatWindow` as one visit.
    public static let minimumVisits = 3

    /// The earliest visit counted: 90 days back (`History.retention`), or the profile's last Clear Site Suggestions
    /// when that is later, so a clear stops every page visited before it from being suggested without deleting History.
    static func start(now: Date, clearedAt: Date?) -> Date {
        let window = now.addingTimeInterval(-History.retention)
        guard let clearedAt else { return window }
        return max(window, clearedAt)
    }

    /// `pages` without the ones never suggested (`isNeverSuggested`), most visited first, then the most recent.
    static func suggested(_ pages: [OftenPage], searchEngine: SearchEngine?) -> [OftenPage] {
        pages.filter { $0.visitCount >= minimumVisits && !isNeverSuggested($0.url, searchEngine: searchEngine) }
            .sorted { a, b in
                if a.visitCount != b.visitCount { return a.visitCount > b.visitCount }
                if a.lastVisit != b.lastVisit { return a.lastVisit > b.lastVisit }
                return a.url.absoluteString < b.url.absoluteString
            }
    }

    // MARK: Never suggested

    // Words are compared within each piece of a name or segment between characters other than letters and digits,
    // lowercased: a word inside a longer piece counts, erring towards suggesting less, and so do whole neighboring
    // pieces that join to exactly a word, as people split one (`sign_in`, `log-in`, `php_sess_id`), while pieces that
    // only join into one by chance (`gold-spot` holds no `otp`) do not. The whole-word lists hold words too short to
    // count inside a longer piece (`auth` would take `/authors`).
    static let signInHostStarts = ["accounts.", "login.", "signin.", "auth.", "sso.", "oauth.", "idp."]
    static let signInPathWords = ["login", "signin", "signon", "logout", "logoff", "signout", "oauth", "authorize",
                                  "authenticat", "callback", "sso", "saml", "verify", "confirm", "reset", "password",
                                  "magic", "2fa", "mfa", "otp"]
    static let signInPathWholeWords = ["auth"]
    static let secretNameWords = ["token", "code", "state", "auth", "key", "sig", "session", "sessid", "nonce", "ticket",
                                  "otp", "password", "passwd", "passphrase", "secret", "jwt", "credential", "saml", "hmac"]
    static let secretNameWholeWords = ["sid", "pwd", "pass", "sess", "pw"]

    /// Whether typing never suggests `url`, however often it was visited: a sign-in host (`signInHostStarts`); a sign-in
    /// page, whose path, `#/` route or bare `#` view has a part holding a sign-in word (`signInPathWords`,
    /// `signInPathWholeWords`); an address carrying a secret, a query, fragment, route or `;name=` path part whose name
    /// holds a secret's word (`secretNameWords`, `secretNameWholeWords`), such as a one-time `code`, a `session` or a
    /// meeting's `pwd`; or a results page of a search engine Loon names, or of `searchEngine` when it is a custom
    /// address (`isResultsPage`).
    public static func isNeverSuggested(_ url: URL, searchEngine: SearchEngine? = nil) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return true }
        let host = (components.host ?? "").lowercased()
        if signInHostStarts.contains(where: host.hasPrefix) { return true }
        var path = components.percentEncodedPath, names = partNames(components.percentEncodedQuery)
        if let fragment = components.percentEncodedFragment {
            // A `#/` or `#!/` fragment is a page's route, with its own path and query. Any other carries parts, each
            // a name like a query's, as `#token:abc` is; one without a value, as in `#login` or `#login?next=/home`,
            // also names the view it shows, like a path segment, up to that view's own query.
            if fragment.hasPrefix("/") || fragment.hasPrefix("!/") {
                let route = fragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
                path += "/" + route[0]
                if route.count > 1 { names += partNames(String(route[1])) }
            } else {
                names += partNames(fragment)
                path += "/" + fragment.split(whereSeparator: { $0 == "&" || $0 == ";" })
                    .map { $0.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0] }
                    .filter { !$0.contains("=") }.joined(separator: "/")
            }
        }
        for segment in path.split(separator: "/") {
            // `;name=value` parts of a segment, such as `;jsessionid=`, and `name=value` parts a route writes into
            // one, as `#/access_token=` does, are names like a query's.
            let pieces = segment.split(separator: ";", omittingEmptySubsequences: false)
            names += pieces.dropFirst().flatMap { partNames(String($0)) }
            let parts = pieces[0].split(separator: "&")
            names += parts.filter { $0.contains("=") }.flatMap { partNames(String($0)) }
            for part in parts where !part.contains("=") {
                if holds(decoded(part), signInPathWords, wholeWords: signInPathWholeWords) { return true }
            }
        }
        if names.contains(where: { holds($0, secretNameWords, wholeWords: secretNameWholeWords) }) { return true }
        let engines = SearchEngine.builtIn + (searchEngine.map { $0.isCustom ? [$0] : [] } ?? [])
        return engines.contains { isResultsPage(components, of: $0) }
    }

    private static func decoded(_ text: some StringProtocol) -> String {
        (String(text).removingPercentEncoding ?? String(text)).lowercased()
    }

    /// Whether lowercased `text` holds one of `words` in a piece, or whole neighboring pieces joined to exactly one of
    /// them, or is one of `wholeWords` in a piece or so joined.
    private static func holds(_ text: String, _ words: [String], wholeWords: [String]) -> Bool {
        let pieces = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let longest = (words + wholeWords).map(\.count).max() ?? 0
        for (index, piece) in pieces.enumerated() {
            if words.contains(where: piece.contains) || wholeWords.contains(piece) { return true }
            var joined = piece
            for next in pieces[(index + 1)...] {
                joined += next
                if joined.count > longest { break }
                if words.contains(joined) || wholeWords.contains(joined) { return true }
            }
        }
        return false
    }

    /// The names of `name=value` parts joined by `&` or `;`, decoded and lowercased; a part without `=` is its own name.
    private static func partNames(_ text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(whereSeparator: { $0 == "&" || $0 == ";" }).map { part in
            decoded(part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? part)
        }
    }

    /// Whether `page` is a results page of `engine`: on the host of its search address, `www.` aside, and carrying the
    /// part that holds the search words. That part is a query or fragment part's name (`q`), whatever the path, so
    /// other result tabs (`/images/search?q=`) count; a query or fragment of any name when the words are the name
    /// itself (`?%s`); or a path under where `%s` stands. A page under the search address's own path counts too, as
    /// a results page kept at its own address does (`/search/<words>`).
    static func isResultsPage(_ page: URLComponents, of engine: SearchEngine) -> Bool {
        let marker = "loon-search-words"
        func bare(_ host: String?) -> String? {
            host.map { $0.lowercased().hasPrefix("www.") ? String($0.lowercased().dropFirst(4)) : $0.lowercased() }
        }
        guard let template = URLComponents(string: engine.template.replacingOccurrences(of: "%s", with: marker)),
              let host = bare(template.host), bare(page.host) == host else { return false }
        let pagePath = page.path.lowercased(), templatePath = template.path.lowercased()
        if let range = templatePath.range(of: marker) {
            let before = templatePath[..<range.lowerBound]
            return pagePath.hasPrefix(before) && pagePath.count > before.count
        }
        if templatePath.count > 1, pagePath.hasPrefix(templatePath.hasSuffix("/") ? templatePath : templatePath + "/") {
            return true
        }
        func parts(_ text: String?) -> [(name: String, value: String)] {
            guard let text, !text.isEmpty else { return [] }
            return text.split(whereSeparator: { $0 == "&" || $0 == ";" }).map { part in
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return (decoded(pair[0]), pair.count > 1 ? decoded(pair[1]) : "")
            }
        }
        for (templateText, pageText) in [(template.percentEncodedQuery, page.percentEncodedQuery),
                                          (template.percentEncodedFragment, page.percentEncodedFragment)] {
            let carriers = parts(templateText).filter { $0.name.contains(marker) || $0.value.contains(marker) }
            let pageParts = parts(pageText)
            if carriers.contains(where: { $0.name.contains(marker) }), !pageParts.isEmpty { return true }
            let names = Set(carriers.map(\.name))
            if pageParts.contains(where: { names.contains($0.name) }) { return true }
        }
        return false
    }

    // MARK: Completing

    /// `completion` carrying the often page of its site to open instead of the home page: the site's most visited
    /// page in `pages` when it has more visits than the home page (`SiteVisit.homeURL`), which keeps a tie. A home
    /// page missing from `pages` has fewer than `minimumVisits`, so any page there beats it. The field then reads
    /// the page's address after the site, with no trailing `/`.
    public static func completion(_ completion: SiteCompletion, among pages: [OftenPage]) -> SiteCompletion {
        let site = completion.site.site, home = completion.homeURL
        var homeVisits = 0
        var best: OftenPage?
        for page in pages where page.site == site {
            if page.url == home || page.pathText.isEmpty {
                homeVisits = max(homeVisits, page.visitCount)
            } else if best.map({ ranks(page, before: $0) }) ?? true {
                best = page
            }
        }
        guard let best, best.visitCount > homeVisits else { return completion }
        var completed = completion
        completed.page = best
        completed.suffix = completion.suffix + best.pathText
        completed.text = completion.text + best.pathText
        return completed
    }

    private static func ranks(_ a: OftenPage, before b: OftenPage) -> Bool {
        if a.visitCount != b.visitCount { return a.visitCount > b.visitCount }
        if a.lastVisit != b.lastVisit { return a.lastVisit > b.lastVisit }
        if a.url.absoluteString.count != b.url.absoluteString.count { return a.url.absoluteString.count < b.url.absoluteString.count }
        return a.url.absoluteString < b.url.absoluteString
    }
}
