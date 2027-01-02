// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonWebKit
import WebKit
import XCTest
@testable import LoonBrowser

/// Live tabs as core nodes: switching, ordering, closing, popups and crash containment.
@MainActor
final class TabTests: ShellTestCase {
    /// A hidden run never shows its windows, so its pages must not be suspended as inactive: a
    /// suspended page answers snapshots and close requests only when something resumes it. A
    /// profile for shown windows keeps WebKit's default.
    func testHiddenRunsKeepTheirPagesRunningAndShownProfilesKeepTheDefault() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertEqual(webView.configuration.preferences.inactiveSchedulingPolicy, .none)
        let shownID = ProfileID(UUID())
        profileIDs.insert(shownID.rawValue)
        let shown = BrowserProfile(id: shownID, extensionsDirectory: dataDirectory.appending(path: "shown-extensions"),
                                   persistsExtensionStorage: false)
        XCTAssertEqual(shown.makeConfiguration().preferences.inactiveSchedulingPolicy,
                       WKPreferences().inactiveSchedulingPolicy)
        XCTAssertEqual(WKPreferences().inactiveSchedulingPolicy, .suspend)
    }

    /// Every tab of a profile gets its own copy of one configuration, so the profile's pages share one
    /// WebKit process pool, with the same store, extension controller and settings; another profile's
    /// copies keep its own store.
    func testATabsConfigurationIsACopyOfItsProfilesOne() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let profile = tab.context.profile
        let first = profile.makeConfiguration(), second = profile.makeConfiguration()
        XCTAssertTrue(first !== second, "each tab gets its own configuration object")
        XCTAssertTrue(first.websiteDataStore === profile.dataStore)
        XCTAssertTrue(second.websiteDataStore === first.websiteDataStore)
        let controller = try XCTUnwrap(profile.extensions, "the test profile's extension host starts").controller
        XCTAssertTrue(first.webExtensionController === controller)
        XCTAssertTrue(second.webExtensionController === first.webExtensionController)
        for configuration in [first, second] {
            XCTAssertEqual(configuration.applicationNameForUserAgent, WebKitPage.applicationNameForUserAgent)
            XCTAssertTrue(configuration.upgradeKnownHostsToHTTPS)
            XCTAssertTrue(configuration.preferences.isFraudulentWebsiteWarningEnabled)
            XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
            XCTAssertTrue(configuration.preferences.isElementFullscreenEnabled)
            XCTAssertEqual(configuration.preferences.inactiveSchedulingPolicy, .none, "a hidden run keeps its pages running")
            XCTAssertEqual(configuration.defaultWebpagePreferences.preferredContentMode, .desktop)
        }
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertTrue(webView.configuration.websiteDataStore === profile.dataStore)

        let otherID = ProfileID(UUID())
        profileIDs.insert(otherID.rawValue)
        let other = BrowserProfile(id: otherID, extensionsDirectory: dataDirectory.appending(path: "other-extensions"),
                                   persistsExtensionStorage: false)
        let elsewhere = other.makeConfiguration()
        XCTAssertTrue(elsewhere.websiteDataStore === other.dataStore)
        XCTAssertTrue(elsewhere.websiteDataStore !== first.websiteDataStore, "profiles never share a data store")
        XCTAssertEqual(elsewhere.preferences.inactiveSchedulingPolicy, WKPreferences().inactiveSchedulingPolicy)
    }

    func testSwitchingTabsKeepsLivePageStateWithoutReload() async throws {
        let first = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(first, title: "Form")
        try await js("document.getElementById('field').value = 'typed by a person'", in: first)
        let token = try await js("return window.__token", in: first) as? String
        XCTAssertNotNil(token)

        let second = try await openTab("/page/two", title: "Page two")
        XCTAssertEqual(temporaryNodes.count, 2)
        XCTAssertNil(first.webView?.superview, "background tab is detached from the view tree")
        XCTAssertNotNil(first.webView, "background tab keeps its web view alive")

        // Switch back by clicking the row in the sidebar.
        clickRow(of: first)
        XCTAssertTrue(window.selectedTab === first)
        XCTAssertTrue(first.webView?.superview === window.content.webContainer)
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/form").absoluteString)
        let value = try await js("return document.getElementById('field').value", in: first) as? String
        XCTAssertEqual(value, "typed by a person")
        let tokenAfter = try await js("return window.__token", in: first) as? String
        XCTAssertEqual(tokenAfter, token, "same JS heap, so no reload happened")
        XCTAssertEqual(server.count("/form"), 1)
        XCTAssertEqual(first.committedNavigationCount, 1)
        XCTAssertEqual(browser.state.selectedSpace.selectedNodeID, first.nodeID, "selection is recorded in the core")
        _ = second
        try await saveScreenshot("02-two-tabs")
    }

    func testReorderByDragAndByKeyboardAndCloseByButton() async throws {
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")
        // New tabs open at the top of the list, next to the New Tab button.
        XCTAssertEqual(temporaryTitles, ["Page c", "Page b", "Page a"])

        // Drag a to the top of the Tabs section through the outline's drag-and-drop data source.
        let drag = try dragPasteboard(for: [a.nodeID])
        let section = window.sidebar.item(.section(.temporary))
        XCTAssertEqual(validateDrop(drag, item: section, index: 0), .move)
        XCTAssertTrue(acceptDrop(drag, item: section, index: 0))
        XCTAssertEqual(temporaryTitles, ["Page a", "Page c", "Page b"])
        XCTAssertEqual(cell(of: a)?.titleLabel.stringValue, "Page a")
        XCTAssertTrue(window.selectedTab === c, "reordering keeps the selection")

        // Keyboard twin: Move Tab Down / Up from the menu.
        try performMenu("Tabs", "Move Tab Down")
        XCTAssertEqual(temporaryTitles, ["Page a", "Page b", "Page c"])
        try performMenu("Tabs", "Move Tab Up")
        XCTAssertEqual(temporaryTitles, ["Page a", "Page c", "Page b"])
        XCTAssertEqual(server.count("/page/c"), 1, "moving never reloads")

        // Close b with the close button its row holds under the pointer; the selection stays on c and b is archived.
        let bView = b.webView
        let row = try XCTUnwrap(cell(of: b))
        row.setHover(true)
        row.closeButton.performClick(nil)
        XCTAssertEqual(temporaryTitles, ["Page a", "Page c"])
        XCTAssertTrue(b.isClosed)
        XCTAssertNil(b.webView)
        XCTAssertNil(bView?.navigationDelegate, "closed tab's web view is released from the shell")
        XCTAssertTrue(window.selectedTab === c)
        XCTAssertEqual(browser.state.archive[b.nodeID]?.title, "Page b", "a closed temporary tab goes to the archive")

        // Closing the selected tab selects its neighbour; reopening restores it with history.
        try performMenu("File", "Close Tab")
        XCTAssertEqual(temporaryTitles, ["Page a"])
        XCTAssertTrue(window.selectedTab === a)
        try performMenu("File", "Reopen Closed Tab")
        let reopened = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(reopened.nodeID, c.nodeID, "the archived tab comes back with its identity")
        try await wait("reopened tab") { reopened.title == "Page c" && !reopened.isLoading }
        XCTAssertEqual(reopened.url, server.url("/page/c"))
    }

    func testLeavingAFocusedNewTabShowsTheSelectedTabsAddress() async throws {
        let first = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(first, title: "Page one")
        try performMenu("File", "New Tab")
        XCTAssertEqual(window.commandBar?.isOpen, true, "New Tab opens the launcher")
        XCTAssertEqual(temporaryNodes.count, 1, "and opens nothing yet")
        window.commandBar?.activateSelection()
        XCTAssertTrue(window.sidebar.addressField.isEditing, "Return with nothing typed focuses a blank tab's address field")
        XCTAssertEqual(temporaryNodes.count, 2)

        clickRow(of: first)
        XCTAssertTrue(window.selectedTab === first)
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/page/one").absoluteString)
        XCTAssertFalse(window.sidebar.addressField.isEditing)
        XCTAssertEqual(temporaryNodes.count, 1, "an untouched blank tab is removed, not archived")
        XCTAssertTrue(browser.state.archive.isEmpty)
    }

    func testKeyboardTabSelection() async throws {
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")
        try performMenu("Tabs", "Select Tab 1")
        XCTAssertTrue(window.selectedTab === c)
        try performMenu("Tabs", "Select Last Tab")
        XCTAssertTrue(window.selectedTab === a)
        try performMenu("Tabs", "Select Next Tab")
        XCTAssertTrue(window.selectedTab === c, "wraps around")
        try performMenu("Tabs", "Select Previous Tab")
        XCTAssertTrue(window.selectedTab === a)
        try performMenu("Tabs", "Select Tab 2")
        XCTAssertTrue(window.selectedTab === b)
        XCTAssertEqual(window.sidebar.outlineView.selectedRow, window.sidebar.row(of: b.nodeID))
    }

    func testUserGesturePopupOpensInSameProfileAndScriptPopupIsBlocked() async throws {
        let opener = try XCTUnwrap(window.selectedTab)
        // Give the profile a cookie first so the popup's request proves which store it used.
        try typeAddress(server.url("/xfo").absoluteString)
        try await waitForLoad(opener, title: "Framing Forbidden")
        try typeAddress(server.url("/popup-opener").absoluteString)
        try await waitForLoad(opener, title: "Popup Opener")

        let auto = try await js("return window.__autoPopup", in: opener) as? String
        XCTAssertEqual(auto, "null", "window.open without a user gesture is blocked")
        XCTAssertEqual(temporaryNodes.count, 1)
        XCTAssertEqual(server.requests.filter { $0.path == "/popup-target" }.count, 0)

        try await click(elementID: "open", in: opener)
        try await wait("popup tab") { self.temporaryNodes.count == 2 }
        let popup = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(popup === opener)
        XCTAssertEqual(window.sidebar.row(of: popup.nodeID), window.sidebar.row(of: opener.nodeID) + 1,
                       "popup opens next to its opener")
        try await wait("popup load") { popup.title == "Popup loon_session=xfo-ok with opener" && !popup.isLoading }
        XCTAssertTrue(popup.webView?.configuration.websiteDataStore === window.context.profile.dataStore)
        XCTAssertTrue(popup.webView?.superview === window.content.webContainer)
        try await wait("popup recorded") { self.browser.state.nodes[popup.nodeID]?.url == self.server.url("/popup-target") }

        // window.close() from the opener closes the popup tab.
        try await js("window.__popup.close()", in: opener)
        try await wait("popup closed") { self.temporaryNodes.count == 1 }
        XCTAssertTrue(popup.isClosed)
        XCTAssertTrue(window.selectedTab === opener)
    }

    /// Bug fix: nothing of a tab opened behind loaded until it was picked. It loads at once, at the page area's size,
    /// and picking it loads nothing again.
    func testCommandClickOpensBackgroundTab() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/download-link").absoluteString)
        try await waitForLoad(tab, title: "Download Link")
        try await js("document.getElementById('dl').href = '/page/background'", in: tab)
        try await click(elementID: "dl", in: tab, modifiers: [.command])
        try await wait("background tab") { self.temporaryNodes.count == 2 }
        XCTAssertTrue(window.selectedTab === tab, "command-click keeps the current tab selected")
        let background = try XCTUnwrap(browser.liveTabs[temporaryNodes[1].id])
        try await waitForLoad(background, title: "Page background")
        let width = try await js("return window.innerWidth", in: background) as? Double
        XCTAssertEqual(width, Double(window.content.webContainer.bounds.width))
        window.select(background)
        XCTAssertFalse(background.isLoading)
        XCTAssertEqual(server.count("/page/background"), 1)
    }

    func testMiddleClickOpensBackgroundTab() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/download-link").absoluteString)
        try await waitForLoad(tab, title: "Download Link")
        try await js("document.getElementById('dl').href = '/page/middle'", in: tab)
        try await click(elementID: "dl", in: tab, middleButton: true)
        try await wait("background tab") { self.temporaryNodes.count == 2 }
        XCTAssertTrue(window.selectedTab === tab, "middle-click keeps the current tab selected")
        XCTAssertEqual(tab.url, server.url("/download-link"), "middle-click does not navigate the current tab")
        let background = try XCTUnwrap(browser.liveTabs[temporaryNodes[1].id])
        try await waitForLoad(background, title: "Page middle")
        window.select(background)
        XCTAssertFalse(background.isLoading)
        XCTAssertEqual(server.count("/page/middle"), 1)
    }

    func testOpenedURLsWithoutAHostAreIgnored() async throws {
        // With Settings > General > Open links from other apps in a little window off, links open as tabs.
        browser.setOpensLinksInLittleWindow(false)
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        delegate.application(NSApp, open: [URL(string: "https:x")!, URL(string: "file:///etc/hosts")!])
        XCTAssertEqual(temporaryNodes.count, 1)
        XCTAssertEqual(window.sidebar.noticeView.text, "Loon didn’t open “https:x”. It opens web addresses and Boosts.")
        // Loon claims HTML documents to be listed as a browser, so macOS can hand it a file it does not open.
        delegate.application(NSApp, open: [dataDirectory.appending(path: "index.html")])
        XCTAssertEqual(temporaryNodes.count, 1)
        XCTAssertEqual(window.sidebar.noticeView.text, "Loon didn’t open “index.html”. It opens web addresses and Boosts.")
        try await saveScreenshot("opened-file-refused", appearance: .aqua)
        delegate.application(NSApp, open: [URL(string: "https:x")!, server.url("/page/opened")])
        // The untouched blank tab the window started with gives way to the opened page.
        XCTAssertEqual(temporaryNodes.map(\.url), [server.url("/page/opened")])
        delegate.application(NSApp, open: [server.url("/page/second")])
        XCTAssertEqual(temporaryNodes.map(\.url), [server.url("/page/second"), server.url("/page/opened")])
    }

    func testContentProcessCrashIsContainedAndRecoverable() async throws {
        let survivor = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/survivor").absoluteString)
        try await waitForLoad(survivor, title: "Page survivor")
        let victim = try await openTab("/page/one", title: "Page one")
        try typeAddress(server.url("/page/victim").absoluteString)
        try await waitForLoad(victim, title: "Page victim")

        let victimPID = try XCTUnwrap(victim.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        let survivorPID = try XCTUnwrap(survivor.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        XCTAssertGreaterThan(victimPID, 0)
        XCTAssertNotEqual(victimPID, survivorPID, "independent tabs use separate web content processes")
        XCTAssertEqual(kill(victimPID, SIGKILL), 0)

        try await wait("crash noticed") { victim.isCrashed }
        XCTAssertFalse(window.content.problemView.isHidden)
        XCTAssertEqual(window.content.problemView.titleLabel.stringValue, "This page stopped working")
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/page/victim").absoluteString)
        XCTAssertEqual(browser.state.nodes[victim.nodeID]?.url, server.url("/page/victim"), "a crash does not rewrite the node")
        try await saveScreenshot("06-crashed-tab")

        // The other tab's page is still alive and scriptable.
        window.select(survivor)
        XCTAssertTrue(window.content.problemView.isHidden)
        let alive = try await js("return document.title", in: survivor) as? String
        XCTAssertEqual(alive, "Page survivor")
        XCTAssertFalse(survivor.isCrashed)

        // Recovery: reload from the crash view, history intact.
        window.select(victim)
        window.content.problemView.actionButton.performClick(nil)
        try await wait("recovered") { !victim.isCrashed && victim.title == "Page victim" && !victim.isLoading }
        XCTAssertTrue(window.content.problemView.isHidden)
        XCTAssertTrue(victim.canGoBack)
        window.sidebar.backButton.performClick(nil)
        try await wait("history survived crash") { victim.title == "Page one" && !victim.isLoading }
    }

    func testDraggingATabToAnotherWindowMovesTheLivePage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        try await js("document.getElementById('field').value = 'moving'", in: tab)
        let stays = try await openTab("/page/stays", title: "Page stays")

        let other = browser.openWindow(space: window.spaceID)
        let drag = try dragPasteboard(for: [tab.nodeID])
        let section = other.sidebar.item(.section(.temporary))
        XCTAssertEqual(other.sidebar.outlineView(other.sidebar.outlineView, validateDrop: drag, proposedItem: section,
                                                 proposedChildIndex: 0), .move)
        XCTAssertTrue(other.sidebar.outlineView(other.sidebar.outlineView, acceptDrop: drag, item: section, childIndex: 0))

        XCTAssertEqual(window.tabs.map(\.title), ["Page stays"], "the first window no longer hosts the moved page")
        XCTAssertTrue(window.selectedTab === stays || window.selectedTab == nil)
        XCTAssertTrue(other.selectedTab === tab)
        XCTAssertTrue(tab.webView?.superview === other.content.webContainer)
        let value = try await js("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(value, "moving")
        XCTAssertEqual(server.count("/form"), 1, "the page moved without reloading")
        XCTAssertEqual(tab.committedNavigationCount, 1)
    }
}
