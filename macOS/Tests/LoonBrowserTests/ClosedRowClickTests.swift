// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Clicking the highlighted row of the window's last closed page reopens it. AppKit sends no
/// selection change for an already-selected row, so the outline's click action is the only signal;
/// the tests run that action with a chosen clicked row.
@MainActor
final class ClosedRowClickTests: ShellTestCase {
    var state: BrowserState { browser.state }

    /// Runs the outline's click action as if the row had been clicked.
    func click(action id: NodeID) {
        if let tile = window.sidebar.favoritesGrid.tiles.first(where: { $0.nodeID == id }) {
            window.sidebar.favoritesGrid.activate(tile)
            return
        }
        let outline = window.sidebar.outlineView
        outline.clickedRowForTesting = window.sidebar.row(of: id)
        defer { outline.clickedRowForTesting = nil }
        window.sidebar.outlineClicked()
    }

    /// Loads a page in the window's only tab, makes it `organize`, then closes it with ⌘W.
    func closeLastPage(_ path: String, title: String, organize: String) async throws -> NodeID {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url(path).absoluteString)
        try await waitForLoad(tab, title: title)
        try performMenu("Tabs", organize)
        try performMenu("File", "Close Tab")
        XCTAssertNil(browser.liveTabs[tab.nodeID], "unloaded")
        XCTAssertEqual(window.selectedNodeID, tab.nodeID, "no neighbour: the row stays selected")
        XCTAssertNil(window.selectedTab)
        return tab.nodeID
    }

    /// What the page area says without a page: its title, what VoiceOver hears (which says what was closed;
    /// no sentence about it is drawn) and whether it offers Open Again.
    func placeholder() -> (title: String, hint: String, button: Bool)? {
        let start = window.content.startView
        guard !start.isHidden else { return nil }
        XCTAssertTrue(start.hintLabel.isHidden || start.hintLabel.stringValue.isEmpty, "no instructions are drawn")
        return (start.titleLabel.stringValue, start.accessibilityLabel() ?? "", !start.actionButton.isHidden)
    }

    func testClickingTheClosedKeptRowReopensItOnce() async throws {
        let id = try await closeLastPage("/page/kept", title: "Page kept", organize: "Keep Tab")
        XCTAssertEqual(placeholder()?.hint, "Page kept, closed kept tab")
        try await saveScreenshot("n3-closed-kept")
        let count = server.count("/page/kept")
        click(action: id)
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.nodeID, id)
        try await wait("page loaded") { !tab.isLoading && tab.committedNavigationCount > 0 }
        click(action: id)
        XCTAssertTrue(window.selectedTab === tab, "a second click on the live row changes nothing")
        XCTAssertEqual(browser.liveTabs.count, 1)
        XCTAssertEqual(server.count("/page/kept"), count + 1, "reopened exactly once")
        XCTAssertEqual(state.nodes[id]?.container, .kept(window.profileID))
        XCTAssertEqual(state.nodes[id]?.homeURL, server.url("/page/kept"))
    }

    func testClickingTheClosedFavoriteRowReopensItAndSaysFavorite() async throws {
        let id = try await closeLastPage("/page/fav", title: "Page fav", organize: "Add to Favorites")
        XCTAssertEqual(placeholder()?.hint, "Page fav, closed favorite")
        try await saveScreenshot("n3-closed-favorite")
        click(action: id)
        XCTAssertEqual(window.selectedTab?.nodeID, id)
        XCTAssertEqual(state.nodes[id]?.container, .favorites(window.profileID))
    }

    func testClickingTheClosedWebAppRowReopensItAndSaysWebApp() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/app").absoluteString)
        try await waitForLoad(tab)
        try performMenu("File", "New Web App…")
        let sheet = try XCTUnwrap(window.webAppSheet)
        sheet.nameField.stringValue = "Fixture App"
        XCTAssertTrue(sheet.validate())
        sheet.addButton.performClick(nil)
        let app = try XCTUnwrap(state.children(of: .kept(window.profileID)).first { $0.kind == .webApp })
        _ = browser.perform([.setDisplayMode(app.id, .tab)], in: window)
        window.closeNode(tab.nodeID)
        clickRow(of: app.id)
        let appTab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(appTab.nodeID, app.id)
        try performMenu("File", "Close Tab")
        XCTAssertEqual(window.selectedNodeID, app.id, "no neighbour: the row stays selected")
        XCTAssertNil(browser.liveTabs[app.id])
        XCTAssertEqual(placeholder()?.hint, "Fixture App, closed web app")
        try await saveScreenshot("n3-closed-webapp")
        click(action: app.id)
        XCTAssertEqual(window.selectedTab?.nodeID, app.id)
        XCTAssertEqual(state.nodes[app.id]?.homeURL, app.homeURL)
    }

    func testFolderStaleAndNeighbourClicksKeepTheirBehaviour() async throws {
        let id = try await closeLastPage("/page/kept", title: "Page kept", organize: "Keep Tab")
        try performMenu("File", "New Folder")
        let folder = try XCTUnwrap(state.children(of: .kept(window.profileID)).first { $0.kind == .folder })
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let expanded = state.nodes[folder.id]?.isExpanded
        click(action: folder.id)
        XCTAssertNotEqual(state.nodes[folder.id]?.isExpanded, expanded, "folder click still toggles")
        XCTAssertNil(window.selectedTab, "a folder click reopens nothing")

        let outline = window.sidebar.outlineView
        outline.clickedRowForTesting = 9999
        window.sidebar.outlineClicked()
        outline.clickedRowForTesting = -1
        window.sidebar.outlineClicked()
        outline.clickedRowForTesting = nil
        XCTAssertNil(window.selectedTab, "stale or missing rows are ignored")
        XCTAssertNotNil(state.nodes[id])
    }

    // MARK: A page that is live in another window

    /// Window A closes the space's only page (with a back list), then a second window on the same space
    /// shows the page live: by opening and restoring the space's selection, or, with `quietly`, by making it
    /// live in a window opened earlier without that window selecting it. A draft typed there lets the
    /// later move prove it is the same page.
    func closeThenReopenElsewhere(organize: String, quietly: Bool = false)
        async throws -> (id: NodeID, tab: BrowserTab, other: BrowserWindowController) {
        let early = quietly ? browser.openWindow(space: window.spaceID) : nil
        let first = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(first, title: "Page one")
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(first, title: "Form")
        try performMenu("Tabs", organize)
        let id = first.nodeID
        try performMenu("File", "Close Tab")
        XCTAssertNil(browser.liveTabs[id])
        XCTAssertEqual(window.selectedNodeID, id)
        let other = early ?? browser.openWindow(space: window.spaceID)
        let shown = quietly ? browser.liveTab(for: id, host: other) : other.selectedTab
        let tab = try XCTUnwrap(shown, "the page is live in the second window")
        tab.ensureWebView()
        XCTAssertEqual(tab.nodeID, id)
        try await waitForLoad(tab, title: "Form")
        try await js("document.getElementById('field').value = 'typed in B'", in: tab)
        return (id, tab, other)
    }

    /// Asserts the page now shown here is the very page the other window had: same view, same JS heap,
    /// same draft and back list, and not one more request.
    func assertMovedHere(_ tab: BrowserTab, token: String?, requests: Int, other: BrowserWindowController) async throws {
        XCTAssertTrue(window.selectedTab === tab, "the same live page is shown here")
        XCTAssertTrue(tab.host === window)
        XCTAssertTrue(tab.webView?.superview === window.content.webContainer)
        XCTAssertNil(other.selectedTab, "one window shows a page at a time")
        XCTAssertEqual(tab.webView?.backForwardList.backList.count, 1)
        let value = try await js("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(value, "typed in B", "the draft survived")
        let now = try await js("return window.__token", in: tab) as? String
        XCTAssertEqual(now, token, "the page was not reloaded")
        XCTAssertEqual(server.count("/form"), requests, "no network request")
        XCTAssertEqual(browser.liveTabs.count, 1)
        XCTAssertFalse(other.content.startView.accessibilityLabel()?.contains("closed") ?? false)
    }

    func testAPageReopenedInAnotherWindowIsNotCalledClosedAndMovesBackOnRowSelection() async throws {
        let (id, tab, other) = try await closeThenReopenElsewhere(organize: "Keep Tab")
        XCTAssertNil(window.selectedTab)
        XCTAssertFalse(placeholder()?.hint.contains("closed") ?? false, "the page is live, so the placeholder cannot call it closed")
        XCTAssertNotEqual(placeholder()?.button, true, "no Open Again for a page that is live elsewhere")
        let token = try await js("return window.__token", in: tab) as? String
        let requests = server.count("/form")
        clickRow(of: id)
        try await assertMovedHere(tab, token: token, requests: requests, other: other)
    }

    func testClickingASelectedRowWhoseLivePageIsInAnotherWindowMovesItHere() async throws {
        // The page becomes live in B without A redrawing, so A's row is still the selected closed row
        // and AppKit sends no selection change for a click on it.
        let (id, tab, other) = try await closeThenReopenElsewhere(organize: "Keep Tab", quietly: true)
        XCTAssertEqual(window.selectedNodeID, id)
        XCTAssertNil(window.selectedTab)
        let token = try await js("return window.__token", in: tab) as? String
        let requests = server.count("/form")
        click(action: id)
        try await assertMovedHere(tab, token: token, requests: requests, other: other)
        click(action: id)
        XCTAssertTrue(window.selectedTab === tab, "a second click on the row that hosts the page changes nothing")
        XCTAssertEqual(server.count("/form"), requests)
    }
}
