// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import SQLite3
import WebKit
import XCTest
@testable import LoonBrowser

/// Site completion, the approved plan's piece 4, from the request that typing "YouTube" opens youtube.com
/// after the first visit: a visited site's start completes inline in the address field, the launcher and the
/// split picker, Return opens the site's home page, Backspace drops the completion and ⌘↩ searches what was
/// typed. The fixture site under the name `localhost` stands in for youtube.com; its search page stands in
/// for the web search, so a search is observed as the request it makes.
extension AddressSuggestionTests {
    var localSite: String { "localhost:\(server.port)" }
    var localHome: URL { URL(string: "http://localhost:\(server.port)/")! }

    /// Opens a deep page of the fixture site in the selected tab, the way following a link would: not typed.
    @discardableResult
    func visitLocalSite(_ path: String, title: String, in target: BrowserWindowController? = nil) async throws -> BrowserTab {
        let target = target ?? window!
        let tab = try XCTUnwrap(target.selectedTab)
        target.navigate(to: URL(string: "http://localhost:\(server.port)\(path)")!)
        try await waitForLoad(tab, title: title)
        return tab
    }

    func localPage(_ path: String) -> URL { URL(string: "http://localhost:\(server.port)\(path)")! }

    func searches(for query: String) -> Int {
        server.requests.filter { $0.path == "/page/search" && $0.query == "q=\(query)" }.count
    }

    func testTheStartOfAVisitedSiteCompletesInlineAndReturnOpensItsHomePage() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: localSite.count - 3), "the added part is selected")
        // Typing on over the selection keeps completing.
        try type("al")
        XCTAssertEqual(field.stringValue, localSite)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 5, length: localSite.count - 5))

        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome, "the home page, not the page visited before")
        XCTAssertEqual(server.requests.filter { $0.path == "/page/search" }.count, 0, "nothing was searched")
        let visit = try XCTUnwrap(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"])
        XCTAssertEqual(visit.visitCount, 2)
        XCTAssertEqual(visit.typedCount, 1, "the completed site counts as typed")
    }

    func testTypingTheSitesNameOpensItsHomePage() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("Localhost")
        XCTAssertEqual(field.stringValue, "Localhost:\(server.port)", "what was typed stays as typed")
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome)
        XCTAssertEqual(searches(for: "Localhost"), 0)
    }

    func testANeverVisitedSiteSearchesAndAnotherProfileCompletesNothing() async throws {
        let library = try makeLibrary()
        try await visitLocalSite("/page/deep", title: "Page deep")
        let tab = try XCTUnwrap(window.selectedTab)
        try focusAddress()
        try type("fixture")
        XCTAssertEqual(field.stringValue, "fixture", "no site was visited that starts so")
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "fixture"), 1)

        let other = browser.openWindow(space: library.otherSpace)
        XCTAssertEqual(other.profileID, library.other)
        other.newTab()
        try focusAddress(in: other)
        try type("loc", in: other)
        XCTAssertEqual(other.sidebar.addressField.stringValue, "loc", "the other profile never visited the site")
        XCTAssertNil(other.sidebar.addressField.completedSite)
        let otherTab = try XCTUnwrap(other.selectedTab)
        try press("\r", keyCode: 36, in: other)
        try await waitForLoad(otherTab, title: "Page search")
        XCTAssertEqual(searches(for: "loc"), 1, "Return in the other profile searched what was typed")
        XCTAssertEqual(server.count("/"), 0, "the first profile's site was not opened")
    }

    func testBackspaceDropsTheCompletionAndCommandReturnSearchesWhatWasTyped() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try backspace()
        XCTAssertEqual(field.stringValue, "loc", "Backspace removed the completed part only")
        XCTAssertNil(field.completedSite)
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "loc"), 1)

        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try press("\r", keyCode: 36, modifiers: [.command])
        try await wait("the second search") { self.searches(for: "loc") == 2 }
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(server.count("/"), 0, "the completed site was not opened")
    }

    /// Return opens the home page the profile stored for the site, never what resolving the shown text gives.
    /// The stored site is https while the shown text resolves to http, so the two differ; the https attempt is
    /// stopped before it reaches the plain-http fixture.
    func testReturnOpensTheStoredHomePageNotTheShownTextResolved() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        window.navigate(to: server.url("/page/deep"))
        try await waitForLoad(tab, title: "Page deep")
        try browser.store.recordSiteVisit(to: URL(string: "https://localhost:\(server.port)/x")!, typed: false,
                                          in: window.profileID)
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try returnKey()
        try await wait("the home page load to start") { tab.page.current != nil }
        XCTAssertEqual(tab.page.current?.target, URL(string: "https://localhost:\(server.port)/"), "the stored https home page")
        tab.stopLoading()
        XCTAssertEqual(server.count("/"), 0, "the shown text, resolved as http, was not opened")
    }

    /// Typing a site's whole name keeps that site even when a longer site that starts the same way was
    /// visited more often.
    func testTheSitesWholeNameWinsOverAMoreVisitedLongerSite() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        let longer = URL(string: "http://localhostess.test/")!
        for _ in 0..<50 { try browser.store.recordSiteVisit(to: longer, typed: true, in: window.profileID) }
        try focusAddress()
        try type("localh")
        XCTAssertEqual(field.stringValue, "localhostess.test", "a start alone completes the more visited site")
        try type("ost")
        XCTAssertEqual(field.stringValue, localSite, "the whole name completes its own site")
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome)
        XCTAssertTrue(window.window?.firstResponder === tab.webView, "the page has the keyboard, as after Return in the field")
    }

    /// A site completed to its own home page, visited often, takes no second row for it (the approved preview leaves
    /// out what the field already offers).
    func testASiteCompletedToItsHomePageListsNoSecondRowForIt() async throws {
        try await visitLocalSite("/", title: "Fixture Home")
        try addMadeUpVisits(to: localHome, title: "Fixture Home", count: 2)
        try await visitLocalSite("/page/next", title: "Page next")
        try focusAddress()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        XCTAssertNil(field.completedSite?.page)
        XCTAssertFalse(suggestions.entries.contains { $0.target == .page(localHome) }, "\(suggestions.titles)")
    }

    /// Typing with many often visited pages: each page's search words are worked out once when the pages are read,
    /// not for each typed letter, and the figure a letter takes is logged for the record.
    func testTypingWithManyOftenVisitedPagesReusesTheirRows() async throws {
        _ = try await visitDeepPageOften()
        try addManyMadeUpPages(3000)
        try focusAddress()
        try await wait("the many pages to be read") { self.browser.oftenPages.pages(in: self.window.profileID).count > 3000 }
        let rows = browser.oftenPages.rows(in: window.profileID)
        var times: [Duration] = []
        for letter in "page 12" {
            let start = ContinuousClock.now
            try type(String(letter))
            times.append(ContinuousClock.now - start)
        }
        XCTAssertEqual(suggestions.entries.filter { $0.kind == .historyPage }.count, CommandBarSearch.historyPageLimit)
        let after = browser.oftenPages.rows(in: window.profileID)
        XCTAssertEqual(after.count, rows.count)
        XCTAssertTrue(zip(rows, after).allSatisfy { $0 === $1 }, "no row is made again for a typed letter")
        let slowest = times.max() ?? .zero
        print("often pages typing: \(rows.count) pages, slowest letter \(slowest), median \(times.sorted()[times.count / 2])")
    }

    /// ⌘↩ searches what was typed even when that text would open as an address by itself.
    func testCommandReturnSearchesTextThatReadsAsAnAddress() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("localhost")
        XCTAssertEqual(field.stringValue, localSite)
        try press("\r", keyCode: 36, modifiers: [.command])
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "localhost"), 1)
        XCTAssertEqual(server.count("/"), 0, "the completed site was not opened")
    }

    /// A visit counts as typed only when the typed navigation itself commits. A typed address that is stopped
    /// before it commits gives a later followed visit no credit.
    func testOnlyACommittedTypedNavigationCountsAsTyped() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("\(localSite)/slow-page?typed")
        try returnKey()
        try await wait("the typed page to start loading") { self.server.count("/slow-page") == 1 }
        tab.stopLoading()
        server.release("slow-typed")
        try await visitLocalSite("/page/after", title: "Page after")
        let visit = try XCTUnwrap(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"])
        XCTAssertEqual(visit.visitCount, 2, "the deep page and the followed page")
        XCTAssertEqual(visit.typedCount, 0, "the stopped typed address gave the followed page no credit")

        try focusAddress()
        try type("loc")
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"]?.typedCount, 1)
    }

    /// Clearing the memory while a completion shows takes it back.
    func testClearingWhileACompletionShowsTakesItBack() async throws {
        try await visitLocalSite("/page/deep", title: "Page deep")
        let tab = try XCTUnwrap(window.selectedTab)
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try await clearSiteSuggestions()
        XCTAssertTrue(field.isEditing)
        XCTAssertEqual(field.stringValue, "loc", "the completed part is gone")
        XCTAssertNil(field.completedSite)
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "loc"), 1)
        XCTAssertEqual(server.count("/"), 0)
    }

    /// A whole address typed opens as the field resolves it, never as a remembered `www.` alias of it, even
    /// one visited more often. The alias is never loaded: the test stops before Return if it was completed.
    func testAWholeAddressTypedOpensAsTypedNotAsAMoreVisitedAlias() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        let alias = URL(string: "http://www.localhost:\(server.port)/")!
        for _ in 0..<50 { try browser.store.recordSiteVisit(to: alias, typed: true, in: window.profileID) }
        try focusAddress()
        try type(localSite)
        XCTAssertEqual(field.stringValue, localSite)
        guard field.completedSite == nil else {
            XCTFail("completed \(String(describing: field.completedSite?.site.site)), not the address typed")
            field.abandonEditing()
            return
        }
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome)
    }

    /// Choosing Open Location again while a completion shows starts editing over, as ⌘L does while typing
    /// (AddressSuggestionTests.testReservedShortcutsStillWorkWhileTheListIsShown): the page's address comes
    /// back all selected with no completion and no list, so Return opens that address, never the completed
    /// text. Typing again completes again, and Return opens the stored https home page rather than the shown
    /// text resolved as http. The https attempt is stopped before it reaches the plain-http fixture, whose
    /// pages are no-store, so each Return that opens the deep page reaches it.
    func testFocusingTheFieldAgainStartsOverWithoutTheCompletion() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        window.navigate(to: server.url("/page/deep"))
        try await waitForLoad(tab, title: "Page deep")
        try browser.store.recordSiteVisit(to: URL(string: "https://localhost:\(server.port)/x")!, typed: false,
                                          in: window.profileID)
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try focusAddress()
        XCTAssertEqual(field.stringValue, tab.addressDisplay.text)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: (field.stringValue as NSString).length))
        XCTAssertNil(field.completedSite, "the completion went with the text it added")
        XCTAssertFalse(suggestions.isShown)
        let deepLoads = server.count("/page/deep")
        try returnKey()
        try await wait("the page's own address to load again") { self.server.count("/page/deep") == deepLoads + 1 }
        try await waitForLoad(tab, title: "Page deep")
        XCTAssertEqual(tab.url, server.url("/page/deep"))
        XCTAssertEqual(server.count("/"), 0, "Return opened nothing from the dropped completion")

        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        try returnKey()
        try await wait("the home page load to start") { tab.page.current != nil }
        XCTAssertEqual(tab.page.current?.target, URL(string: "https://localhost:\(server.port)/"))
        tab.stopLoading()
        XCTAssertEqual(server.count("/"), 0, "the shown text, resolved as http, was not opened")
    }

    /// ⌘↩ searches what was typed while the completion still shows, even after newer sites pushed its site
    /// out of the memory.
    func testCommandReturnAfterTheShownSiteWasForgottenSearchesWhatWasTyped() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("localhost")
        XCTAssertEqual(field.stringValue, localSite)
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        XCTAssertEqual(field.stringValue, localSite, "the field has not refreshed")
        try press("\r", keyCode: 36, modifiers: [.command])
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "localhost"), 1)
        XCTAssertEqual(server.count("/"), 0, "the shown text was not opened")
    }

    /// Typed credit belongs to the navigation issued for the typed address. A typed address still loading
    /// when a clicked link replaces it gives the linked page no credit, and its own site no visit; the
    /// next typed address that commits gets its credit. The two sites are the fixture under two names.
    func testTypedCreditStaysWithItsOwnNavigation() async throws {
        let tab = try await visitLocalSite("/split-docs", title: "Project Notes")
        let numeric = "http://127.0.0.1:\(server.port)", named = "http://localhost:\(server.port)"
        try focusAddress()
        try type("127.0.0.1:\(server.port)/slow-page?typed")
        try returnKey()
        try await wait("the typed page to start loading") { self.server.count("/slow-page") == 1 }
        try await click(elementID: "link", in: tab)
        try await waitForLoad(tab, title: "Page linked")
        server.release("slow-typed")
        XCTAssertNil(browser.store.siteVisits[window.profileID]?[numeric], "the replaced typed page never committed")
        XCTAssertEqual(browser.store.siteVisits[window.profileID]?[named]?.visitCount, 2)
        XCTAssertEqual(browser.store.siteVisits[window.profileID]?[named]?.typedCount, 0, "the linked page took no credit")

        try focusAddress()
        try type("127.0.0.1:\(server.port)/page/typed")
        try returnKey()
        try await waitForLoad(tab, title: "Page typed")
        XCTAssertEqual(browser.store.siteVisits[window.profileID]?[numeric]?.typedCount, 1)
        XCTAssertEqual(browser.store.siteVisits[window.profileID]?[named]?.typedCount, 0)
    }

    /// A typed address staged for a new tab is dropped when the library refuses the tab, here because another
    /// connection holds the library's write lock past the store's busy timeout.
    func testARefusedNewTabDropsItsTypedAddress() async throws {
        let tab = try holdingWriteLock(of: browser.store) {
            window.newTab(url: URL(string: "\(localHome)page/typed")!, typed: true)
        }
        XCTAssertNil(tab, "the library refused the tab")
        XCTAssertEqual(browser.typedLoads, [:], "nothing staged is left for a tab that was never made")
    }

    /// Typed credit rides on each navigation's own token, so a page whose commit reaches the tab after the
    /// next load was issued (W19) neither takes that load's credit nor loses its own. The two sites are the
    /// fixture under two names; `CommitOrderDelegate` issues the next load inside WebKit's commit callback,
    /// before the tab hears of the commit.
    func testACommitArrivingAfterTheNextLoadWasIssuedKeepsEachLoadsCredit() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        let numeric = "http://127.0.0.1:\(server.port)", named = "http://localhost:\(server.port)"
        let webView = try XCTUnwrap(tab.webView)
        let order = CommitOrderDelegate(tab: tab)
        webView.navigationDelegate = order
        defer { webView.navigationDelegate = tab }
        var sites: [String: SiteVisit] { browser.store.siteVisits[window.profileID] ?? [:] }

        order.beforeCommit = { tab.load(URL(string: "\(numeric)/page/typed")!, typed: true) }
        window.navigate(to: URL(string: "\(named)/page/followed")!)
        try await waitForLoad(tab, title: "Page typed")
        XCTAssertEqual(order.reorderedCommits, 1)
        XCTAssertEqual(sites[named]?.visitCount, 2, "the followed page committed")
        XCTAssertEqual(sites[named]?.typedCount, 0, "the followed page's late commit took no credit")
        XCTAssertEqual(sites[numeric]?.typedCount, 1, "the typed page kept its credit")

        order.beforeCommit = { tab.load(URL(string: "\(named)/page/after")!) }
        tab.load(URL(string: "\(numeric)/page/again")!, typed: true)
        try await waitForLoad(tab, title: "Page after")
        XCTAssertEqual(order.reorderedCommits, 2)
        XCTAssertEqual(sites[numeric]?.visitCount, 2)
        XCTAssertEqual(sites[numeric]?.typedCount, 2, "issuing the followed load left the typed page its credit")
        XCTAssertEqual(sites[named]?.visitCount, 3)
        XCTAssertEqual(sites[named]?.typedCount, 0, "the followed page took none")
    }

    /// A site that pushes ahead of the shown one while the field is open does not change it; what the field
    /// shows is what Return opens.
    func testASiteRankingHigherWhileTheFieldIsOpenKeepsTheShownSite() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        let longer = URL(string: "http://localhostess.test/")!
        for _ in 0..<50 { try browser.store.recordSiteVisit(to: longer, typed: true, in: window.profileID) }
        XCTAssertEqual(browser.store.siteCompletion(for: "loc", in: window.profileID)?.text, "localhostess.test")
        XCTAssertEqual(field.stringValue, localSite)
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome)
    }

    /// When newer sites push the shown site out of the memory while the field is open, Return searches what
    /// was typed instead of opening the shown text as an address.
    func testReturnAfterTheShownSiteWasForgottenSearchesWhatWasTyped() async throws {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite)
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        XCTAssertNil(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"], "the site was pushed out")
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "loc"), 1)
        XCTAssertEqual(server.count("/"), 0, "the shown text was not opened")
    }

    func testClearSiteSuggestionsForgetsThisProfilesSitesOnly() async throws {
        let library = try makeLibrary()
        try await visitLocalSite("/page/deep", title: "Page deep")
        let other = browser.openWindow(space: library.otherSpace)
        other.newTab()
        try await visitLocalSite("/page/elsewhere", title: "Page elsewhere", in: other)
        XCTAssertNotNil(browser.store.siteVisits[library.other])

        try await clearSiteSuggestions()
        XCTAssertNil(browser.store.siteVisits[window.profileID])
        XCTAssertNotNil(browser.store.siteVisits[library.other], "another profile keeps its sites")
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, "loc")
        field.abandonEditing()
    }

    func testOnlySitesAreRememberedAndTheySurviveARelaunch() async throws {
        try await visitLocalSite("/page/private?token=secret#part", title: "Page private")
        try relaunch()
        XCTAssertEqual(browser.store.siteVisits[window.profileID].map { Array($0.keys) }, ["http://localhost:\(server.port)"],
                       "the site alone, without the page's path, query or fragment")
        window.newTab()
        try focusAddress()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite, "the site completes after a relaunch")
        field.abandonEditing()
    }
}

extension AddressSuggestionTests {
    // MARK: Often visited pages

    /// Often visited pages, the approved plan of the request that Loon "get me back to the page that I visit more
    /// often": the fixture's deep page stands for one stock's page, visited once here and twice more in made-up
    /// History, then left for another page, so what Return opens shows which page it chose.
    func visitDeepPageOften() async throws -> BrowserTab {
        let tab = try await visitLocalSite("/page/deep", title: "Page deep")
        try addMadeUpVisits(to: localPage("/page/deep"), title: "Page deep", count: 2)
        try await visitLocalSite("/page/next", title: "Page next")
        return tab
    }

    func testTypingTheSiteOfAnOftenVisitedPageCompletesToThatPageAndReturnOpensIt() async throws {
        let tab = try await visitDeepPageOften()
        try focusAddress()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite + "/page/deep", "the page's address, without scheme or trailing slash")
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: field.stringValue.count - 3))
        XCTAssertEqual(suggestions.entries.first?.kind, .homePage, "the home page is the first row under it")
        XCTAssertEqual(suggestions.entries.first?.target, .page(localHome))
        XCTAssertEqual(suggestions.entries.first?.detail, "Home page", "labeled as the home page")
        XCTAssertNil(suggestions.entries.first?.address, "its address is its title; it is not shown twice")
        XCTAssertNil(suggestions.highlightedIndex, "nothing is chosen, so Return opens what the field reads")
        try returnKey()
        try await waitForLoad(tab, title: "Page deep")
        XCTAssertEqual(tab.url, localPage("/page/deep"))
        XCTAssertEqual(server.count("/"), 0, "the home page was not opened")
    }

    func testDownAndReturnOpensTheHomePageUnderACompletedPage() async throws {
        let tab = try await visitDeepPageOften()
        try focusAddress()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite + "/page/deep")
        try arrow(down: true)
        XCTAssertEqual(suggestions.highlightedIndex, 0)
        try returnKey()
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, localHome)
        XCTAssertTrue(window.window?.firstResponder === tab.webView, "the page has the keyboard, as after Return in the field")
    }

    /// Intent: a stock page checked often, at the narrowest sidebar. A page's long address completed after the typed
    /// letters must not scroll them out of the field, as selecting the added part did.
    func testALongCompletedAddressKeepsTheTypedLettersInViewAtTheNarrowestSidebar() async throws {
        try browser.tryPerform([.setSidebarWidth(180)])
        let name = "aapl-stock-quote-and-price-history-for-the-last-five-years"
        try await visitLocalSite("/page/\(name)", title: "Page \(name)")
        try addMadeUpVisits(to: localPage("/page/\(name)"), title: "Page \(name)", count: 2)
        try await visitLocalSite("/page/next", title: "Page next")
        try focusAddress()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite + "/page/" + name)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        try await wait("the typed letters back at the field's start", timeout: 3) { editor.visibleRect.minX < 0.5 }
    }

    func testAWordOfAnOftenVisitedPagesTitleListsItAndReturnStillSearches() async throws {
        let tab = try await visitDeepPageOften()
        try focusAddress()
        try await waitForOftenPages()
        try type("deep")
        XCTAssertEqual(field.stringValue, "deep", "no site starts so; nothing completes")
        let row = try XCTUnwrap(suggestions.entries.first { $0.kind == .historyPage })
        XCTAssertEqual(row.title, "Page deep")
        XCTAssertEqual(row.target, .page(localPage("/page/deep")))
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "deep"), 1, "Return searches the word")

        try focusAddress()
        try type("deep")
        let index = try XCTUnwrap(suggestions.entries.firstIndex { $0.kind == .historyPage })
        for _ in 0...index { try arrow(down: true) }
        try returnKey()
        try await waitForLoad(tab, title: "Page deep")
        XCTAssertEqual(tab.url, localPage("/page/deep"), "Down and Return opens the listed page")
    }

    func testClearingSiteSuggestionsWhileAPageIsCompletedTakesItBack() async throws {
        let tab = try await visitDeepPageOften()
        try focusAddress()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(field.stringValue, localSite + "/page/deep")
        try await clearSiteSuggestions()
        XCTAssertEqual(field.stringValue, "loc", "the completed page is gone")
        XCTAssertNil(field.completedSite)
        XCTAssertEqual(browser.oftenPages.pages(in: window.profileID), [], "nothing read before the clear is suggested")
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(searches(for: "loc"), 1)
        XCTAssertGreaterThanOrEqual(try browser.store.historyVisits(in: window.profileID, matching: "deep").count, 3,
                                    "History keeps the visits")
    }

    func testAPrivateWindowSuggestsNoOftenVisitedPage() async throws {
        _ = try await visitDeepPageOften()
        try focusAddress()
        try await waitForOftenPages()
        field.abandonEditing()
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        defer { privateWindow.window?.performClose(nil) }
        privateWindow.newTab()
        try focusAddress(in: privateWindow)
        let privateField = privateWindow.sidebar.addressField
        try type("loc", in: privateWindow)
        XCTAssertEqual(privateField.stringValue, "loc", "nothing completes in a private window")
        privateField.textField.currentEditor()?.selectAll(nil)
        try type("deep", in: privateWindow)
        XCTAssertEqual(privateField.stringValue, "deep")
        XCTAssertFalse(privateWindow.sidebar.suggestions.entries.contains { $0.kind == .historyPage || $0.kind == .visitedSite })
        XCTAssertEqual(privateWindow.application.oftenPages.pages(in: privateWindow.profileID), [])
    }
}

extension CommandBarTests {
    var launcherSite: String { "localhost:\(server.port)" }
    func localPage(_ path: String) -> URL { URL(string: "http://localhost:\(server.port)\(path)")! }

    func visitLauncherSite() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        window.navigate(to: URL(string: "http://localhost:\(server.port)/page/deep")!)
        try await waitForLoad(tab, title: "Page deep")
    }

    func testTheLauncherCompletesAVisitedSiteFirstAndReturnOpensItsHomePage() async throws {
        try await visitLauncherSite()
        let before = Set(temporaryTabs().map(\.id))
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        let editor = try XCTUnwrap(bar.overlay.field.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: launcherSite.count - 3))
        XCTAssertEqual(bar.rows.first?.kind, .visitedSite)
        XCTAssertEqual(bar.rows.first?.title, launcherSite)
        XCTAssertEqual(bar.selectedIndex, 0, "the visited site is chosen")
        XCTAssertEqual(bar.query, "loc", "the list matches what was typed")
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        let fresh = temporaryTabs().filter { !before.contains($0.id) }
        XCTAssertEqual(fresh.count, 1)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Fixture Home")
        XCTAssertEqual(tab.url, URL(string: "http://localhost:\(server.port)/"))
        let visit = try XCTUnwrap(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"])
        XCTAssertEqual(visit.visitCount, 2)
        XCTAssertEqual(visit.typedCount, 1, "the completed site counts as typed")
    }

    /// Intent: as in Arc's ⌘T bar (the approved plan to match it), the field's magnifier gives way to the
    /// site's icon while a visited site completes in the field, and comes back when the completion goes.
    func testTheFieldShowsTheSitesIconWhileItCompletes() async throws {
        try await visitLauncherSite()
        try open()
        XCTAssertNil(bar.overlay.siteIcon, "the magnifier while nothing is typed")
        let magnifier = bar.overlay.fieldIcon.image
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        let icon = try XCTUnwrap(bar.overlay.siteIcon, "the site's icon while it completes")
        XCTAssertTrue(bar.overlay.fieldIcon.image === icon)
        XCTAssertFalse(bar.overlay.fieldIcon.image === magnifier)
        // Backspace takes the completed part away, and the magnifier comes back.
        try press("\u{7f}", keyCode: 51)
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertNil(bar.overlay.siteIcon)
        XCTAssertTrue(bar.overlay.fieldIcon.image === magnifier)
    }

    func testCommandReturnInTheLauncherSearchesWhatWasTyped() async throws {
        try await visitLauncherSite()
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        try commandReturn()
        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=loc")
    }

    /// ⌘↩ in the launcher searches what was typed even when that text would open as an address by itself.
    func testCommandReturnInTheLauncherSearchesTextThatReadsAsAnAddress() async throws {
        try await visitLauncherSite()
        try open()
        try type("localhost")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        try commandReturn()
        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=localhost")
        XCTAssertEqual(server.count("/"), 0, "the completed site was not opened")
    }

    /// A completion shown in the launcher goes when the memory is cleared, and Return then opens nothing from
    /// the forgotten site.
    func testClearingWhileTheLauncherShowsACompletionTakesItBack() async throws {
        try await visitLauncherSite()
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        try await clearSiteSuggestions()
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(bar.overlay.field.stringValue, "loc", "the completed part is gone")
        XCTAssertFalse(bar.rows.contains { $0.kind == .visitedSite }, "no Visited site row is left")
        try returnKey()
        XCTAssertFalse(browser.liveTabs.values.contains { $0.url == URL(string: "http://localhost:\(server.port)/") },
                       "the forgotten site's home page was not opened")
    }

    /// Switching the window to another profile's space while the launcher shows a completion takes it back,
    /// since that profile never visited the site. The chosen site row is gone, so Return opens nothing until
    /// a row is chosen again; choosing the search row then searches in the other profile.
    func testSwitchingProfileWhileTheLauncherShowsACompletionTakesItBack() async throws {
        let library = try makeLibrary()
        try await visitLauncherSite()
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        window.show(space: library.otherSpace)
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertFalse(bar.rows.contains { $0.kind == .visitedSite })
        XCTAssertNil(bar.selectedIndex, "no other row took the site's place")
        XCTAssertEqual(bar.overlay.noticeText, "That site is no longer suggested.")
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        bar.moveSelection(by: bar.rows.count)
        XCTAssertEqual(bar.selectedEntry?.target, .action(.searchWeb))
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=loc", "the other profile searched")
        XCTAssertEqual(server.count("/"), 0, "the first profile's site was not opened")
    }

    /// When newer sites push the shown site out of the memory while the launcher is open, Return takes the
    /// completion back and opens nothing.
    func testReturnInTheLauncherAfterTheShownSiteWasForgottenOpensNothing() async throws {
        try await visitLauncherSite()
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        XCTAssertNil(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"], "the site was pushed out")
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertFalse(bar.rows.contains { $0.kind == .visitedSite })
        XCTAssertFalse(browser.liveTabs.values.contains { $0.url == URL(string: "http://localhost:\(server.port)/") })
        try escapeKey()
    }

    /// Clearing while the split picker shows a completion takes it back, and Return then puts nothing from
    /// the forgotten site in the new pane.
    func testClearingWhileTheSplitPickerShowsACompletionOpensNothingFromIt() async throws {
        try await visitLauncherSite()
        window.openSplitView()
        XCTAssertNotNil(bar.addingPane)
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        try await clearSiteSuggestions()
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertFalse(bar.rows.contains { $0.kind == .visitedSite })
        try returnKey()
        XCTAssertFalse(browser.liveTabs.values.contains { $0.url == URL(string: "http://localhost:\(server.port)/") },
                       "the forgotten site's home page was not opened in the pane")
        XCTAssertEqual(server.count("/"), 0)
    }

    /// The completion belongs to the profile it was found in. Another profile that remembers the same site but
    /// ranks a busier one first does not inherit it when the window switches to that profile's space.
    func testAnotherProfileRememberingTheSameSiteDoesNotKeepTheShownCompletion() async throws {
        let library = try makeLibrary()
        try await visitLauncherSite()
        let site = URL(string: "http://localhost:\(server.port)/")!, busier = URL(string: "http://localhostess.test/")!
        try browser.store.recordSiteVisit(to: site, typed: false, in: library.other)
        for _ in 0..<50 { try browser.store.recordSiteVisit(to: busier, typed: true, in: library.other) }
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        window.show(space: library.otherSpace)
        XCTAssertEqual(bar.overlay.field.stringValue, "loc", "the first profile's choice is taken back")
        XCTAssertFalse(bar.rows.contains { $0.kind == .visitedSite })
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        XCTAssertEqual(server.count("/"), 0)
        try escapeKey()
    }

    /// A refresh that finds the shown site forgotten keeps another row the person chose, so Return acts on it.
    func testARowChosenBesideAForgottenSiteStaysChosenThroughARefresh() async throws {
        try await visitLauncherSite()
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        bar.moveSelection(by: 1)
        XCTAssertEqual(bar.selectedEntry?.target, .action(.searchWeb))
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        bar.reload()
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertEqual(bar.selectedEntry?.target, .action(.searchWeb), "the chosen row stays chosen")
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=loc")
        XCTAssertEqual(server.count("/"), 0)
    }

    /// Return that finds the shown site forgotten and the chosen row no longer matching, because another window
    /// changed its page without this launcher refreshing, opens nothing instead of a row that was not chosen.
    func testReturnFindingTheChosenRowGoneWithTheSiteOpensNothing() async throws {
        try await visitLauncherSite()
        let tabs = browser.liveTabs.count
        try open()
        try type("loc")
        let tabRow = try XCTUnwrap(bar.rows.firstIndex { $0.kind == .tab })
        bar.moveSelection(by: tabRow - (bar.selectedIndex ?? 0))
        guard case .node(let id) = bar.selectedEntry?.target else { return XCTFail("the tab row is chosen") }
        try browser.store.perform(.updatePage(id, url: URL(string: "http://127.0.0.1:\(server.port)/page/moved")!, title: "Page moved"))
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertNil(bar.selectedIndex)
        XCTAssertEqual(bar.overlay.noticeText, "That item is no longer available.")
        XCTAssertEqual(browser.liveTabs.count, tabs)
        XCTAssertEqual(server.count("/page/search"), 0)
        try escapeKey()
    }

    /// A real commit that both changes the chosen tab row's match and pushes the shown site out of a full
    /// memory leaves nothing chosen: the launcher's one refresh for the commit sees both, so it never moves
    /// the choice to another row that Return would then act on.
    func testACommitThatChangesTheChosenRowAndForgetsTheSiteChoosesNothing() async throws {
        try await visitLauncherSite()
        let tab = try XCTUnwrap(window.selectedTab)
        for index in 1..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        let tabs = browser.liveTabs.count
        try open()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        let tabRow = try XCTUnwrap(bar.rows.firstIndex { $0.target == .node(tab.nodeID) })
        bar.moveSelection(by: tabRow - (bar.selectedIndex ?? 0))
        XCTAssertEqual(bar.selectedEntry?.target, .node(tab.nodeID))
        tab.load(URL(string: "http://127.0.0.1:\(server.port)/page/moved")!)
        try await waitForLoad(tab, title: "Page moved")
        XCTAssertNil(browser.store.siteVisits[window.profileID]?["http://\(launcherSite)"], "the commit pushed the site out")
        XCTAssertNil(bar.selectedIndex, "nothing took the chosen row's place")
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        XCTAssertEqual(browser.liveTabs.count, tabs)
        XCTAssertEqual(server.count("/page/search"), 0)
        try escapeKey()
    }

    /// A refresh that finds the chosen site forgotten chooses nothing in its place and says so, the same as
    /// Return finding it first, so no other row is opened unseen.
    func testARefreshThatForgetsTheChosenSiteChoosesNothingInItsPlace() async throws {
        try await visitLauncherSite()
        let tabs = browser.liveTabs.count
        try open()
        try type("loc")
        XCTAssertEqual(bar.selectedEntry?.kind, .visitedSite)
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        bar.reload()
        XCTAssertEqual(bar.overlay.field.stringValue, "loc")
        XCTAssertNil(bar.selectedIndex)
        XCTAssertEqual(bar.overlay.noticeText, "That site is no longer suggested.")
        try returnKey()
        XCTAssertTrue(bar.isOpen, "Return opened nothing")
        XCTAssertEqual(browser.liveTabs.count, tabs)
        try escapeKey()
    }

    /// ⌘↩ in the launcher searches what was typed while the completion still shows, even after newer sites
    /// pushed its site out of the memory, rather than opening the typed text as an address.
    func testCommandReturnInTheLauncherAfterTheShownSiteWasForgottenSearchesWhatWasTyped() async throws {
        try await visitLauncherSite()
        try open()
        try type("localhost")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        for index in 0..<SiteMemory.capacity {
            try browser.store.recordSiteVisit(to: URL(string: "https://site\(index).test/")!, typed: false, in: window.profileID)
        }
        try commandReturn()
        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=localhost")
    }

    func testTheSplitPickerOpensTheCompletedSiteInTheNewPane() async throws {
        try await visitLauncherSite()
        let first = try XCTUnwrap(window.selectedNodeID)
        window.openSplitView()
        XCTAssertNotNil(bar.addingPane)
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite)
        XCTAssertEqual(bar.selectedEntry?.kind, .visitedSite)
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        let members = try XCTUnwrap(window.shownSplit?.members)
        XCTAssertEqual(members.count, 2)
        XCTAssertEqual(members.first, first)
        let pane = try XCTUnwrap(browser.liveTabs[members[1]])
        try await waitForLoad(pane, title: "Fixture Home")
        XCTAssertEqual(pane.url, URL(string: "http://localhost:\(server.port)/"))
        let visit = try XCTUnwrap(browser.store.siteVisits[window.profileID]?["http://localhost:\(server.port)"])
        XCTAssertEqual(visit.visitCount, 2)
        XCTAssertEqual(visit.typedCount, 1, "the completed site counts as typed")
    }

    /// A typed address staged for a pane the split picker adds is dropped when the library refuses the pane.
    func testARefusedAddedPaneDropsItsTypedAddress() async throws {
        try await visitLauncherSite()
        window.openSplitView()
        try type("loc")
        XCTAssertEqual(bar.selectedEntry?.kind, .visitedSite)
        try holdingWriteLock(of: browser.store) { try returnKey() }
        XCTAssertEqual(bar.overlay.noticeText, "Could not add this pane.")
        XCTAssertNil(window.shownSplit, "the library refused the pane")
        XCTAssertEqual(browser.typedLoads, [:], "nothing staged is left for a pane that was never made")
        try escapeKey()
    }

    /// A typed address staged for a new tab taking a split pane's place is dropped when the library refuses it.
    func testARefusedPaneReplacementDropsItsTypedAddress() async throws {
        try await visitLauncherSite()
        window.openSplitView()
        try type("loc")
        try returnKey()
        let members = try XCTUnwrap(window.shownSplit?.members)
        XCTAssertEqual(members.count, 2)
        let replaced = try holdingWriteLock(of: browser.store) {
            window.showInSplitPane(replacing: members[1], url: URL(string: "http://localhost:\(server.port)/page/typed")!, typed: true)
        }
        XCTAssertNil(replaced, "the library refused the replacement")
        XCTAssertEqual(window.shownSplit?.members, members)
        XCTAssertEqual(browser.typedLoads, [:], "nothing staged is left for a tab that was never made")
    }
}

extension CommandBarTests {
    func testTheLauncherCompletesAnOftenVisitedPageFirstWithItsHomePageNext() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visitLauncherSite()
        try addMadeUpVisits(to: localPage("/page/deep"), title: "Page deep", count: 2)
        window.navigate(to: localPage("/page/next"))
        try await waitForLoad(tab, title: "Page next")
        let before = Set(temporaryTabs().map(\.id))
        try open()
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite + "/page/deep")
        XCTAssertEqual(bar.rows.first?.kind, .visitedPage)
        XCTAssertEqual(bar.rows.first?.detail, "Visited page")
        XCTAssertEqual(bar.rows.first?.title, launcherSite + "/page/deep")
        XCTAssertEqual(bar.rows.dropFirst().first?.target, .page(URL(string: "http://localhost:\(server.port)/")!),
                       "the home page right under it")
        XCTAssertEqual(bar.rows.dropFirst().first?.detail, "Home page")
        XCTAssertEqual(bar.selectedIndex, 0)
        try returnKey()
        let fresh = try XCTUnwrap(temporaryTabs().first { !before.contains($0.id) })
        let opened = try XCTUnwrap(browser.liveTabs[fresh.id])
        try await waitForLoad(opened, title: "Page deep")
    }

    func testAWordOfAnOftenVisitedPagesTitleIsListedInTheLauncherButReturnSearches() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visitLauncherSite()
        try addMadeUpVisits(to: localPage("/page/deep"), title: "Page deep", count: 2)
        window.navigate(to: localPage("/page/next"))
        try await waitForLoad(tab, title: "Page next")
        try open()
        try await waitForOftenPages()
        try type("deep")
        XCTAssertNotEqual(bar.rows.first?.kind, .historyPage, "never the top hit")
        XCTAssertEqual(bar.rows.first?.kind, .searchWeb)
        let index = try XCTUnwrap(bar.rows.firstIndex { $0.kind == .historyPage })
        XCTAssertEqual(bar.rows[index].title, "Page deep")
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: index, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(cell.suffixLabel.stringValue, " - localhost", "the row shows the site Return opens")
        try returnKey()
        let searched = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(searched, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=deep")
    }
}

extension CommandBarTests {
    /// A page open in a tab and visited often is listed once, as the tab.
    func testAnOftenVisitedPageOpenInATabIsListedOnce() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visitLauncherSite()
        try addMadeUpVisits(to: localPage("/page/deep"), title: "Page deep", count: 2)
        _ = try await openTab("/page/next", title: "Page next")
        XCTAssertFalse(window.selectedTab === tab)
        try open()
        try await waitForOftenPages()
        try type("deep")
        let address = launcherSite + "/page/deep"
        XCTAssertEqual(bar.rows.filter { $0.address == address }.count, 1, "\(bar.rows.map(\.title))")
        XCTAssertFalse(bar.rows.contains { $0.kind == .historyPage })
    }

    /// In Add Pane mode a site completed to its often visited page lists its home page right under it, as the
    /// launcher does.
    func testAddPaneListsTheHomePageUnderACompletedPage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visitLauncherSite()
        try addMadeUpVisits(to: localPage("/page/deep"), title: "Page deep", count: 2)
        window.navigate(to: localPage("/page/next"))
        try await waitForLoad(tab, title: "Page next")
        try performMenu("Tabs", "Open in Split View")
        XCTAssertTrue(bar.isOpen)
        try await waitForOftenPages()
        try type("loc")
        XCTAssertEqual(bar.overlay.field.stringValue, launcherSite + "/page/deep")
        XCTAssertEqual(bar.rows.first?.kind, .visitedPage)
        XCTAssertEqual(bar.rows.dropFirst().first?.kind, .homePage)
        XCTAssertEqual(bar.rows.dropFirst().first?.target, .page(URL(string: "http://localhost:\(server.port)/")!))
    }
}

extension ShellTestCase {
    /// Adds `count` distinct made-up pages to the window's profile's History, each visited three times an hour apart,
    /// in one transaction.
    func addManyMadeUpPages(_ count: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(try XCTUnwrap(browser.store.url).path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK,
                       file: file, line: line)
        defer { sqlite3_close(handle) }
        var sql = "BEGIN;"
        for page in 0..<count {
            for visit in 1...3 {
                let time = Date().addingTimeInterval(-3600 * Double(visit)).timeIntervalSinceReferenceDate
                sql += """
                    INSERT INTO history_visits (profile_id, url, title, visited_at, search_text)
                    VALUES ('\(window.profileID)', 'https://site\(page % 50).example.test/page/\(page)', 'Page \(page)',
                    \(time), 'page \(page)');
                    """
            }
        }
        sql += "COMMIT;"
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, file: file, line: line)
    }

    /// Adds `count` made-up visits of `url` to the window's profile's History, an hour apart before now, as days of
    /// checking a page would leave them; a test cannot wait the 30 minutes that make two loads two visits.
    func addMadeUpVisits(to url: URL, title: String, count: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(try XCTUnwrap(browser.store.url).path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK,
                       file: file, line: line)
        defer { sqlite3_close(handle) }
        for index in 1...count {
            let time = Date().addingTimeInterval(-3600 * Double(index)).timeIntervalSinceReferenceDate
            let sql = """
                INSERT INTO history_visits (profile_id, url, title, visited_at, search_text)
                VALUES ('\(window.profileID)', '\(url.absoluteString)', '\(title)', \(time), '\(title.lowercased())')
                """
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, file: file, line: line)
        }
    }

    /// Waits until the window's profile's often visited pages, read as editing started, have arrived.
    func waitForOftenPages(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the often visited pages to be read", file: file, line: line) {
            !self.browser.oftenPages.pages(in: self.window.profileID).isEmpty
        }
    }
}

extension ShellTestCase {
    /// History > Clear Browsing Data… with only Site suggestions ticked, over all time: how a person forgets every site
    /// the window's profile completes.
    func clearSiteSuggestions(file: StaticString = #filePath, line: UInt = #line) async throws {
        try performMenu("History", "Clear Browsing Data…", file: file, line: line)
        let prompt = try XCTUnwrap(window.clearBrowsingDataPrompt, "the sheet opened", file: file, line: line)
        prompt.ranges.selectItem(at: prompt.ranges.indexOfItem(withRepresentedObject: HistoryClearRange.all.rawValue))
        for (item, tick) in prompt.ticks where (tick.state == .on) != (item == .siteSuggestions) { tick.performClick(nil) }
        XCTAssertEqual(prompt.chosen, [.siteSuggestions], file: file, line: line)
        prompt.clear()
        await prompt.clearing?.value
    }
}

/// Runs `body` while a second connection holds the library's write lock, so the store's writes in it fail once
/// its busy timeout passes.
@MainActor
private func holdingWriteLock<T>(of store: LoonStore, _ body: () throws -> T) throws -> T {
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(try XCTUnwrap(store.url).path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
    defer { sqlite3_close(handle) }
    XCTAssertEqual(sqlite3_exec(handle, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
    defer { XCTAssertEqual(sqlite3_exec(handle, "ROLLBACK", nil, nil, nil), SQLITE_OK) }
    return try body()
}

/// Hands WebKit's navigation callbacks to the tab, except that the next commit first runs `beforeCommit`:
/// the order W19 records, where a load issued in the same turn as a page's commit is already under way when
/// that commit reaches the tab.
@MainActor
private final class CommitOrderDelegate: NSObject, WKNavigationDelegate {
    private weak var tab: BrowserTab?
    var beforeCommit: (() -> Void)?
    private(set) var reorderedCommits = 0

    init(tab: BrowserTab) { self.tab = tab }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (tab?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { tab }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let run = beforeCommit {
            beforeCommit = nil
            reorderedCommits += 1
            run()
        }
        tab?.webView(webView, didCommit: navigation)
    }
}
