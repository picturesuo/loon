// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// As in Arc, closing a kept tab or a favorite sends it back to its home page, and ⌘-click on its icon opens the page
/// it shows as a new tab. Loon keeps the page it was left on one Back away (the approved Arc comparison plan).
@MainActor
final class KeptTabHomeTests: ShellTestCase {
    var state: BrowserState { browser.state }

    /// A tab opened at /page/home, organized with `organize`, then taken to each of `away` in turn.
    func keptTab(_ organize: String = "Keep Tab", away: [String]) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/home").absoluteString)
        try await waitForLoad(tab, title: "Page home")
        try performMenu("Tabs", organize)
        XCTAssertEqual(state.nodes[tab.nodeID]?.homeURL, server.url("/page/home"))
        for name in away {
            try typeAddress(server.url("/page/\(name)").absoluteString)
            try await waitForLoad(tab, title: "Page \(name)")
        }
        try await wait("page recorded") { self.state.nodes[tab.nodeID]?.url == tab.url }
        return tab
    }

    /// Clicks `id`'s row. A closed page whose row stays selected (it had no neighbour) gets no selection change, so
    /// the outline's click action runs too, as a real click's does.
    func reopen(_ id: NodeID) async throws -> BrowserTab {
        clickRow(of: id)
        if window.selectedTab == nil {
            let outline = window.sidebar.outlineView
            outline.clickedRowForTesting = window.sidebar.row(of: id)
            defer { outline.clickedRowForTesting = nil }
            window.sidebar.outlineClicked()
        }
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.nodeID, id)
        try await wait("reopened") { !tab.isLoading && tab.committedNavigationCount > 0 }
        return tab
    }

    func urls(_ items: [WKBackForwardListItem]) -> [String] { items.map(\.url.path) }

    func checkClosedAndReopenedAtHome(_ organize: String) async throws {
        let tab = try await keptTab(organize, away: ["a", "b"])
        let id = tab.nodeID
        try await saveScreenshot("kept-home-\(organize == "Keep Tab" ? "kept" : "favorite")-1-away")
        try performMenu("File", "Close Tab")
        try await saveScreenshot("kept-home-\(organize == "Keep Tab" ? "kept" : "favorite")-2-closed")
        XCTAssertNil(browser.liveTabs[id])
        XCTAssertEqual(state.nodes[id]?.url, server.url("/page/home"), "the row is back on its home page")
        XCTAssertEqual(state.nodes[id]?.title, "Page home", "its title is the home page's, from the history")

        let reopened = try await reopen(id)
        XCTAssertEqual(reopened.url, server.url("/page/home"))
        let list = try XCTUnwrap(reopened.webView?.backForwardList)
        XCTAssertEqual(urls(list.backList), ["/page/home", "/page/a", "/page/b"], "the page it was left on is one Back away")
        XCTAssertEqual(urls(list.forwardList), [])
        reopened.goBack()
        try await waitForLoad(reopened, title: "Page b")
    }

    func testClosingAKeptTabReopensItsHomePageWithTheLeftPageOneBackAway() async throws {
        try await checkClosedAndReopenedAtHome("Keep Tab")
    }

    func testClosingAFavoriteReopensItsHomePageWithTheLeftPageOneBackAway() async throws {
        try await checkClosedAndReopenedAtHome("Add to Favorites")
    }

    func testAKeptTabClosedAtHomeReopensWithoutAnExtraEntry() async throws {
        let tab = try await keptTab(away: ["a"])
        tab.goBack()
        try await waitForLoad(tab, title: "Page home")
        try await wait("page recorded") { self.state.nodes[tab.nodeID]?.url == self.server.url("/page/home") }
        try performMenu("File", "Close Tab")
        let reopened = try await reopen(tab.nodeID)
        XCTAssertEqual(reopened.url, server.url("/page/home"))
        let list = try XCTUnwrap(reopened.webView?.backForwardList)
        XCTAssertEqual(urls(list.backList), [], "no extra entry")
        XCTAssertEqual(urls(list.forwardList), ["/page/a"], "the history came back as it was")
    }

    func testARelaunchAfterClosingOpensTheHomePageWithTheLeftPageOneBackAway() async throws {
        let id = try await keptTab(away: ["a"]).nodeID
        try performMenu("File", "Close Tab")
        try relaunch()
        let reopened = try await reopen(id)
        XCTAssertEqual(reopened.url, server.url("/page/home"))
        XCTAssertEqual(urls(try XCTUnwrap(reopened.webView?.backForwardList.backList)), ["/page/home", "/page/a"])
    }

    func testASleepingKeptTabWakesWhereItWas() async throws {
        let tab = try await keptTab(away: ["a"])
        let id = tab.nodeID
        _ = try await openTab("/page/other", title: "Page other")
        browser.sleep(id)
        XCTAssertNil(browser.liveTabs[id])
        XCTAssertEqual(state.nodes[id]?.url, server.url("/page/a"), "sleeping is not closing")
        let woken = try await reopen(id)
        XCTAssertEqual(woken.url, server.url("/page/a"))
        XCTAssertEqual(urls(try XCTUnwrap(woken.webView?.backForwardList.backList)), ["/page/home"])
    }

    func contextMenuTitles(_ id: NodeID) -> [String] { window.contextMenuItems(for: id).map(\.title) }

    /// The menu of a kept tab's row takes the tab back to its home page, and offers the home commands only while they
    /// would do something (the Arc comparison of pinned tabs). The row looks the same away as at home (the request to
    /// remove the sidebar's little arrows); only VoiceOver says it is away.
    func testTheMenuOfAnAwayRowTakesTheTabBackToItsHomePage() async throws {
        let tab = try await keptTab(away: [])
        let id = tab.nodeID
        XCTAssertFalse(contextMenuTitles(id).contains("Go to Home Page"))
        XCTAssertFalse(contextMenuTitles(id).contains("Make This Page Its Home"))

        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(tab, title: "Page a")
        try await wait("page recorded") { self.state.nodes[id]?.url == self.server.url("/page/a") }
        let other = try await openTab("/page/other", title: "Page other")
        let away = try XCTUnwrap(cell(of: id))
        XCTAssertEqual(Set(away.subviews.filter { !$0.isHidden && $0 is NSControl }), [away.icon, away.titleLabel],
                       "its icon and title and nothing else")
        XCTAssertEqual(away.accessibilityLabel(), "Page a, away from its home page")
        XCTAssertTrue(contextMenuTitles(id).contains("Go to Home Page"))
        XCTAssertTrue(contextMenuTitles(id).contains("Make This Page Its Home"))
        try await saveScreenshot("kept-away-row-1-away")

        try performContextMenu("Go to Home Page", for: id)
        XCTAssertTrue(window.selectedTab === tab, "the command shows the kept tab")
        XCTAssertFalse(window.selectedTab === other)
        try await waitForLoad(tab, title: "Page home")
        XCTAssertEqual(tab.url, server.url("/page/home"))
        XCTAssertEqual(urls(try XCTUnwrap(tab.webView?.backForwardList.backList)), ["/page/home", "/page/a"],
                       "the page it left is one Back away")
        try await wait("page recorded") { self.state.nodes[id]?.url == self.server.url("/page/home") }
        XCTAssertFalse(contextMenuTitles(id).contains("Go to Home Page"))
        try await saveScreenshot("kept-away-row-2-home")
    }

    /// ⌘-click at the centre of `id`'s row icon, or at its title with `onTitle`.
    func commandClick(_ id: NodeID, onTitle: Bool = false) throws -> Bool {
        let cell = try XCTUnwrap(cell(of: id))
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let target = onTitle ? cell.titleLabel.frame : cell.icon.frame
        let outline = window.sidebar.outlineView
        return window.sidebar.commandClicked(at: outline.convert(NSPoint(x: target.midX, y: target.midY), from: cell))
    }

    func testCommandClickOnTheIconMovesTheLivePageToANewTabAndSendsTheKeptOneHome() async throws {
        let tab = try await keptTab(away: ["a"])
        let id = tab.nodeID
        let webView = try XCTUnwrap(tab.webView)
        let loads = server.count("/page/a")
        try await saveScreenshot("kept-home-cmdclick-1-before")
        XCTAssertFalse(try commandClick(id, onTitle: true), "a ⌘-click beside the icon is an ordinary click")
        XCTAssertTrue(try commandClick(id))

        try await saveScreenshot("kept-home-cmdclick-2-after")
        let moved = try XCTUnwrap(window.selectedTab)
        XCTAssertNotEqual(moved.nodeID, id)
        XCTAssertTrue(moved === tab && moved.webView === webView, "the same page and web view")
        let temporary = state.children(of: .temporary(window.spaceID))
        XCTAssertEqual(temporary.map(\.id), [moved.nodeID], "one new temporary tab")
        XCTAssertEqual(temporary.first?.url, server.url("/page/a"))
        XCTAssertEqual(server.count("/page/a"), loads, "no reload")
        XCTAssertEqual(urls(webView.backForwardList.backList), ["/page/home"], "its history came along")

        XCTAssertNil(browser.liveTabs[id])
        XCTAssertEqual(state.nodes[id]?.url, server.url("/page/home"))
        XCTAssertEqual(state.nodes[id]?.title, "Page home")
        XCTAssertNil(try browser.store.sessionState(for: id), "the kept tab starts over at its home page")
        let home = try await reopen(id)
        XCTAssertEqual(home.url, server.url("/page/home"))
        XCTAssertFalse(home.canGoBack)
        XCTAssertFalse(try commandClick(id), "at its home page there is nothing to open")
    }
}
