// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// Often visited pages (the approved plan of the request that Loon "get me back to the page that I visit more
/// often", such as one stock's page): a page of History visited at least 3 times in 90 days, or since the profile last
/// cleared its site suggestions, completes when typing its site's start if it has more visits than the home page, and
/// sign-in pages, addresses carrying a code, token or session, and search results pages are never suggested.
@MainActor
@Suite struct OftenPagesTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    static let quote = URL(string: "https://finance.yahoo.com/quote/AAPL/")!
    static let financeHome = URL(string: "https://finance.yahoo.com/")!

    /// Loads `url` `times` times, each a visit of its own: further apart than `History.repeatWindow`.
    func visit(_ url: URL, _ times: Int, title: String = "Page", in profile: ProfileID? = nil,
               store: LoonStore, clock: TestClock) throws {
        for _ in 0..<times {
            try store.recordHistoryVisit(to: url, title: title, in: profile ?? store.profile)
            try store.recordSiteVisit(to: url, typed: false, in: profile ?? store.profile)
            clock.advance(31 * 60)
        }
    }

    func addresses(_ pages: [OftenPage]) -> [String] { pages.map(\.url.absoluteString) }

    @Test func aPageVisitedThreeTimesInNinetyDaysIsOftenVisited() async throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let old = URL(string: "https://example.test/old")!
        try visit(old, 3, store: store, clock: clock)
        clock.advance(History.retention)
        try visit(Self.quote, 3, title: "AAPL Apple Inc.", store: store, clock: clock)
        try visit(URL(string: "https://example.test/twice")!, 2, store: store, clock: clock)
        // Reloads within 30 minutes are the one visit History records.
        for _ in 0..<5 {
            try store.recordHistoryVisit(to: URL(string: "https://example.test/reloaded")!, title: "Reloaded", in: store.profile)
            clock.advance(60)
        }
        let pages = try store.oftenPages(in: store.profile)
        #expect(addresses(pages) == [Self.quote.absoluteString], "3 visits count; 2, one reloaded visit, and 90-day-old visits do not")
        #expect(pages.first?.visitCount == 3)
        #expect(pages.first?.title == "AAPL Apple Inc.")

        let reader = try #require(try store.makeHistoryReader())
        #expect(try await reader.oftenPages(in: store.profile, now: clock.now, searchEngine: nil) == pages,
                "the reader off the main thread reads the same pages")
        reader.close()
        store.close()
    }

    @Test func typingTheSitesStartCompletesThePageOnlyWhenItBeatsTheHomePage() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        func completed() throws -> SiteCompletion {
            let site = try #require(store.siteCompletion(for: "fin", in: store.profile))
            return OftenPages.completion(site, among: try store.oftenPages(in: store.profile))
        }
        try visit(Self.quote, 3, store: store, clock: clock)
        var completion = try completed()
        #expect(completion.text == "finance.yahoo.com/quote/AAPL", "no scheme and no trailing slash; the path keeps its case")
        #expect(completion.suffix == "ance.yahoo.com/quote/AAPL")
        #expect(completion.url == Self.quote)
        #expect(completion.homeURL == Self.financeHome)

        try visit(Self.financeHome, 3, store: store, clock: clock)
        completion = try completed()
        #expect(completion.page == nil, "a tie goes to the home page")
        #expect(completion.text == "finance.yahoo.com")
        #expect(completion.url == Self.financeHome)

        try visit(Self.quote, 1, store: store, clock: clock)
        #expect(try completed().url == Self.quote, "4 visits beat the home page's 3")
        store.close()
    }

    /// Every kind the plan's Builder spec lists as never suggested, each visited often, beside one ordinary page.
    @Test func neverSuggestedPagesAreLeftOutHoweverOftenTheyAreVisited() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let custom = try SearchEngine.custom("https://search.example.test/find?words=%s")
        try store.setSearchEngine(custom, for: store.profile)
        var never = [
            "https://accounts.google.com/", "https://login.example.test/", "https://signin.example.test/start",
            "https://auth.example.test/", "https://sso.example.test/", "https://example.test/account/login",
            "https://example.test/SignIn", "https://example.test/sign-in", "https://example.test/logout",
            "https://example.test/oauth2/start", "https://example.test/authorize", "https://example.test/auth/callback",
            "https://example.test/sso", "https://example.test/saml/acs", "https://example.test/verify-email",
            "https://example.test/confirm", "https://example.test/reset", "https://example.test/password",
            "https://example.test/magic-link", "https://example.test/2fa", "https://example.test/mfa",
            "https://example.test/otp", "https://example.test/a?access_token=1", "https://example.test/a?code=1",
            "https://example.test/a?state=1", "https://example.test/a?auth=1", "https://example.test/a?api_key=1",
            "https://example.test/a?sig=1", "https://example.test/a?SESSION_ID=1", "https://example.test/a?nonce=1",
            "https://example.test/a?ticket=1", "https://example.test/a?otp=1", "https://example.test/a?password=1",
            "https://example.test/a?client_secret=1", "https://example.test/a?jwt=1",
            "https://example.test/a#id_token=1&expires=2", "https://example.test/a?x=1;session=2",
            "https://search.example.test/find?words=aapl",
            // Names outside the words above that sign-in pages and secrets go by on real sites.
            "https://example.test/users/sign_in", "https://example.test/log-in", "https://example.test/log_in",
            "https://example.test/sign-on", "https://example.test/auth", "https://app.example.test/#/login",
            "https://example.test/cart;jsessionid=1A2B", "https://us02web.zoom.us/j/123?pwd=abc",
            "https://example.test/a?pass=1", "https://example.test/a?sid=1", "https://example.test/a?PHPSESSID=1",
            "https://example.test/acs?SAMLResponse=1", "https://example.test/a?credential=1",
            "https://oauth.example.test/", "https://idp.example.test/",
            // A token a route writes into its path, as sites that once read `#access_token=` do, and more names.
            "https://app.example.test/#/access_token=abc&token_type=bearer", "https://app.example.test/#/home&access_token=abc",
            "https://example.test/authenticate", "https://example.test/authentication", "https://app.example.test/#login",
            "https://app.example.test/#login?next=/home",
            "https://app.example.test/#token:abc", "https://app.example.test/#access_token%3Dabc",
            "https://example.test/a?passphrase=1", "https://example.test/a?hmac=1", "https://example.test/a?sess=1",
            "https://example.test/a?pw=1",
            // Other results pages of the engines Loon names, and a results page kept at its own address.
            "https://www.bing.com/images/search?q=aapl", "https://search.brave.com/images?q=aapl",
            "https://www.perplexity.ai/search/aapl-stock-price-1a2b",
        ]
        never += SearchEngine.builtIn.map { $0.template.replacingOccurrences(of: "%s", with: "aapl") }
        // Pages whose words only hold a short word inside a longer one, or join into one across a hyphen by chance,
        // stay suggested.
        let ordinary = ["https://example.test/authors/1", "https://example.test/passage",
                        "https://example.test/quote?symbol=AAPL", "https://example.test/gold-spot-price",
                        "https://example.test/hot-picks", "https://example.test/business-solutions",
                        "https://example.test/press-office", "https://example.test/class-of-2026",
                        "https://example.test/blog-index", "https://example.test/blog-info", "https://example.test/team-facts"]
        for address in never + ordinary {
            try visit(URL(string: address)!, 3, store: store, clock: clock)
        }
        #expect(Set(addresses(try store.oftenPages(in: store.profile))) == Set(ordinary))
        for address in never {
            #expect(OftenPages.isNeverSuggested(URL(string: address)!, searchEngine: custom), "\(address)")
        }
        for (template, results) in [("https://hash.example.test/#q=%s", "https://hash.example.test/#q=aapl"),
                                    ("https://bare.example.test/find?%s", "https://bare.example.test/find?aapl")] {
            let engine = try SearchEngine.custom(template)
            #expect(OftenPages.isNeverSuggested(URL(string: results)!, searchEngine: engine), "\(results)")
        }
        store.close()
    }

    @Test func clearingSiteSuggestionsStopsEarlierPagesAndKeepsHistory() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        try visit(Self.quote, 3, store: store, clock: clock)
        try visit(Self.quote, 3, in: work, store: store, clock: clock)
        let removals = store.historyRemovals(in: store.profile), workRemovals = store.historyRemovals(in: work)
        // The last hour removes only the newest site visits; the page suggestions from before now go all the same.
        try store.clearBrowsingData(.siteSuggestions, from: .lastHour, in: store.profile)
        #expect(store.historyRemovals(in: store.profile) > removals, "a shell holding pages read earlier is told they may be stale")
        #expect(store.historyRemovals(in: work) == workRemovals, "another profile's pages read earlier stay suggested")
        #expect(try store.oftenPages(in: store.profile).isEmpty)
        #expect(try store.historyVisits(in: store.profile).count == 3, "History keeps the visits")
        #expect(addresses(try store.oftenPages(in: work)) == [Self.quote.absoluteString], "another profile keeps its own")

        try visit(Self.quote, 2, store: store, clock: clock)
        #expect(try store.oftenPages(in: store.profile).isEmpty, "only visits after the clear count")
        try visit(Self.quote, 1, store: store, clock: clock)
        #expect(try store.oftenPages(in: store.profile).first?.visitCount == 3)

        try store.clearSiteVisits(in: work)
        #expect(try store.oftenPages(in: work).isEmpty)
        try store.perform(.deleteProfile(work))
        try store.clearHistory(.all, in: store.profile)
        #expect(try store.oftenPages(in: store.profile).isEmpty)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'site_suggestions_cleared:\(work)'") == 0,
                "deleting the profile deletes its clear time")
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'site_suggestions_cleared:\(store.profile)'") == 1)
    }

    @Test func eachProfileReadsOnlyItsOwnPages() async throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        try visit(Self.quote, 3, store: store, clock: clock)
        #expect(try store.oftenPages(in: work).isEmpty)
        let reader = try #require(try store.makeHistoryReader())
        #expect(try await reader.oftenPages(in: work, now: clock.now, searchEngine: nil).isEmpty)
        reader.close()
        store.close()
    }

    /// Formal verification (bounded check): no address a never-suggest rule names is ever suggested, as a listed page
    /// or as the page a site completes to. It runs every word of the plan's list, written out here rather than read
    /// from `OftenPages` so a word dropped there fails it: each sign-in host start; each sign-in path word in a path, a
    /// `#/` route and a bare `#` view, alone and with its own query; each secret's name in a query, a fragment (bare too, as in `#token:abc`), a `;name=` path part and a `#/` route's
    /// own `name=` parts; the words people split (`sign_in`, `php_sess_id`) as they split them; and each search engine's results page, at its search address and on another results tab, with three custom
    /// addresses (`%s` in the path, after `#` and as a query part's name). Each is written into an ordinary page of a site
    /// with a seeded mix of capitals and text around it, beside ordinary pages of the same sites, near misses such as
    /// `/authors` included, which must stay suggested. The generator, not `isNeverSuggested`, knows which must stay out.
    @Test func noNeverSuggestedAddressIsEverSuggested() throws {
        var rng = SeededGenerator(seed: 1064)
        let clock = TestClock()
        let store = try LoonStore.inMemory(clock: { clock.now })
        let hostStarts = ["accounts.", "login.", "signin.", "auth.", "sso.", "oauth.", "idp."]
        let pathWords = ["login", "signin", "signon", "logout", "logoff", "signout", "oauth", "authorize", "callback", "sso",
                         "saml", "verify", "confirm", "reset", "password", "magic", "2fa", "mfa", "otp", "authenticat"]
        let secretNames = ["token", "code", "state", "auth", "key", "sig", "session", "sessid", "nonce", "ticket", "otp",
                           "password", "passwd", "passphrase", "secret", "jwt", "credential", "saml", "hmac"]
        let wholePathWords = ["auth"], wholeSecretNames = ["sid", "pwd", "pass", "sess", "pw"]
        // Words as people split them across pieces, each split where its own words meet.
        let splitPathWords = ["sign-in", "sign_in", "log-in", "log_in", "sign-on", "log-out", "log_out", "sign-out",
                              "log-off", "pass-word"]
        let splitSecretNames = ["php_sess_id", "sess_id", "pass_word", "pass-phrase", "client_session_id"]
        let hosts = ["finance.yahoo.com", "www.tradingview.com", "news.example.test", "shop.example.test"]
        let names = ["quote", "news", "watch", "chart", "docs", "inbox", "markets"]
        func pick<T>(_ items: [T]) -> T { items[Int(rng.next() % UInt64(items.count))] }
        func cased(_ word: String) -> String { rng.next() % 2 == 0 ? word : word.uppercased() }
        func ordinary() -> (host: String, path: String) { (pick(hosts), "/\(pick(names))/\(rng.next() % 1000)") }
        var risky: [(profile: ProfileID, address: String)] = []
        let main = store.profile
        for start in hostStarts {
            let page = ordinary()
            risky.append((main, "https://\(cased(start))\(page.host)\(page.path)"))
        }
        // A split word stands as whole pieces, so only a whole piece goes beside it (`my-sign-in`, never `xsign-in`).
        for (word, isSplit) in pathWords.map({ ($0, false) }) + splitPathWords.map({ ($0, true) }) {
            let page = ordinary()
            let segment = pick(isSplit ? ["", "my-"] : ["", "my-", "x"]) + cased(word) + pick(isSplit ? ["", "-page"] : ["", "-page", "2"])
            risky.append((main, "https://\(page.host)\(page.path)/\(segment)"))
            risky.append((main, "https://\(page.host)\(page.path)#\(pick(["/", "!/"]))\(segment)?next=1"))
            risky.append((main, "https://\(page.host)\(page.path)#\(segment)"))
            risky.append((main, "https://\(page.host)\(page.path)#\(segment)?next=1"))
        }
        for word in wholePathWords {
            let page = ordinary()
            risky.append((main, "https://\(page.host)\(pick(["", page.path]))/\(pick(["", "api-"]))\(cased(word))"))
        }
        func carry(_ name: String) {
            let page = ordinary()
            risky.append((main, "https://\(page.host)\(page.path)?symbol=\(pick(names))&\(name)=v"))
            risky.append((main, "https://\(page.host)\(page.path)#a=1&\(name)=v"))
            risky.append((main, "https://\(page.host)\(page.path)#\(name)\(pick(["", ":v", "/v"]))"))
            risky.append((main, "https://\(page.host)\(page.path);\(name)=v"))
            risky.append((main, "https://\(page.host)\(page.path)#/\(name)=v&x=1"))
            risky.append((main, "https://\(page.host)\(page.path)#/\(pick(names))&\(name)=v"))
        }
        for word in secretNames { carry(pick(["", "client_", "x"]) + cased(word) + pick(["", "_id"])) }
        for word in splitSecretNames { carry(pick(["", "client_"]) + cased(word) + pick(["", "_id"])) }
        for word in wholeSecretNames { carry(pick(["", "user_", "meeting-"]) + cased(word)) }
        let engines: [(engine: SearchEngine, otherTab: String?)] = [
            (.google, "https://www.google.com/images?q=%s"), (.duckDuckGo, "https://duckduckgo.com/html/?q=%s"),
            (.bing, "https://www.bing.com/images/search?q=%s"), (.braveSearch, "https://search.brave.com/images?q=%s"),
            (.ecosia, "https://www.ecosia.org/images?q=%s"), (.kagi, "https://kagi.com/images?q=%s"),
            (.startpage, "https://www.startpage.com/sp/search?query=%s"), (.perplexity, "https://www.perplexity.ai/search/%s"),
        ]
        #expect(engines.map(\.engine) == SearchEngine.builtIn, "every engine Loon names has its cases")
        for (engine, otherTab) in engines {
            risky.append((main, engine.template.replacingOccurrences(of: "%s", with: pick(names))))
            if let otherTab { risky.append((main, otherTab.replacingOccurrences(of: "%s", with: pick(names)))) }
        }
        let customs = ["https://find.example.test/s/%s", "https://hash.example.test/#q=%s", "https://bare.example.test/find?%s"]
        for template in customs {
            let profile = ProfileID()
            try store.perform(.createProfile(id: profile, name: template))
            try store.setSearchEngine(try SearchEngine.custom(template), for: profile)
            risky.append((profile, template.replacingOccurrences(of: "%s", with: pick(names))))
        }
        for (profile, address) in risky {
            try visit(URL(string: address)!, 3 + Int(rng.next() % 3), in: profile, store: store, clock: clock)
        }
        var ordinaryPages = ["https://example.test/authors/1", "https://example.test/passage", "https://example.test/a?sidebar=1",
                             "https://example.test/a?symbol=AAPL", "https://example.test/a#section-2",
                             "https://example.test/gold-spot-price", "https://example.test/business-solutions",
                             "https://example.test/blog-index", "https://example.test/team-facts", "https://example.test/#/markets"]
        for _ in 0..<20 {
            let page = ordinary()
            ordinaryPages.append("https://\(page.host)\(page.path)")
        }
        for address in ordinaryPages { try visit(URL(string: address)!, 3, store: store, clock: clock) }
        var typed: Set<String> = []
        for profile in Set(risky.map(\.profile)) {
            let pages = try store.oftenPages(in: profile)
            // As History keeps them, so a change it makes to an address cannot hide one.
            let mustStayOut = Set(risky.filter { $0.profile == profile }.map { History.address(of: URL(string: $0.address))!.absoluteString })
            for page in pages { #expect(!mustStayOut.contains(page.url.absoluteString), "\(page.url)") }
            for address in mustStayOut {
                // The first label of the host, without `www.`, completes to its site: `accounts`, `google`, `bing`.
                var host = URL(string: address)!.host()!.lowercased()
                if host.hasPrefix("www.") { host.removeFirst(4) }
                let start = String(host.prefix { $0 != "." })
                typed.insert(start)
                let site = try #require(store.siteCompletion(for: start, in: profile), "\(start) completes")
                let completed = OftenPages.completion(site, among: pages)
                #expect(!mustStayOut.contains(completed.url.absoluteString), "\(start) -> \(completed.url)")
            }
        }
        let suggested = Set(addresses(try store.oftenPages(in: main)))
        for address in ordinaryPages { #expect(suggested.contains(address), "\(address) stays suggested") }
        #expect(typed.count > 10)
        store.close()
    }
}
