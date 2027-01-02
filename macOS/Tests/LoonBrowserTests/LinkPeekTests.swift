// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Peek, as in Arc: a link to another site from a favorite or kept tab, or any link clicked with Shift, opens
/// over the page instead of in it. 127.0.0.1 and localhost on the fixture server stand in for two sites; its
/// /app page links to localhost (#out) and to its own host (#inside).
final class LinkPeekTests: ShellTestCase {
    // MARK: Which links peek

    /// "Another site" is another registrable domain under Mozilla's Public Suffix List, so a link between two
    /// hosts of one site stays in the tab where Arc would peek.
    func testRegistrableDomainFollowsThePublicSuffixList() {
        XCTAssertEqual(RegistrableDomain.of("docs.google.com"), "google.com")
        XCTAssertEqual(RegistrableDomain.of("Drive.Google.com."), "google.com")
        XCTAssertEqual(RegistrableDomain.of("news.bbc.co.uk"), "bbc.co.uk")
        // A private-section suffix: two people's pages are two sites.
        XCTAssertEqual(RegistrableDomain.of("alice.github.io"), "alice.github.io")
        XCTAssertNotEqual(RegistrableDomain.of("alice.github.io"), RegistrableDomain.of("bob.github.io"))
        // A wildcard rule (*.kobe.jp) and its exception (!city.kobe.jp).
        XCTAssertEqual(RegistrableDomain.of("a.b.kobe.jp"), "a.b.kobe.jp")
        XCTAssertEqual(RegistrableDomain.of("www.city.kobe.jp"), "city.kobe.jp")
        // Hosts with no registrable domain stand for themselves.
        XCTAssertEqual(RegistrableDomain.of("localhost"), "localhost")
        XCTAssertEqual(RegistrableDomain.of("127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(RegistrableDomain.of("co.uk"), "co.uk")
        XCTAssertTrue(RegistrableDomain.isSameSite(URL(string: "https://docs.google.com/a"), URL(string: "https://drive.google.com/b")))
        XCTAssertFalse(RegistrableDomain.isSameSite(URL(string: "http://127.0.0.1:80/"), URL(string: "http://localhost:80/")))
    }

    /// Meeting links never peek, whatever was held, and the two Peek ticks in Settings > General govern the rest.
    func testPolicyFollowsTheTicksAndSkipsMeetingLinks() {
        let page = URL(string: "https://docs.google.com/document/d/1")!
        let other = URL(string: "https://example.org/")!
        let on = LinkSettings()
        XCTAssertTrue(LinkPeekPolicy.opensPeek(link: other, from: page, fromKeptPage: true, shift: false, settings: on))
        XCTAssertFalse(LinkPeekPolicy.opensPeek(link: other, from: page, fromKeptPage: false, shift: false, settings: on))
        XCTAssertFalse(LinkPeekPolicy.opensPeek(link: URL(string: "https://drive.google.com/")!, from: page, fromKeptPage: true,
                                                shift: false, settings: on))
        XCTAssertTrue(LinkPeekPolicy.opensPeek(link: URL(string: "https://drive.google.com/")!, from: page, fromKeptPage: false,
                                               shift: true, settings: on))
        for meeting in ["https://meet.google.com/abc-defg-hij", "https://us02web.zoom.us/j/123", "https://teams.microsoft.com/l/meetup-join/x"] {
            XCTAssertFalse(LinkPeekPolicy.opensPeek(link: URL(string: meeting)!, from: page, fromKeptPage: true, shift: true, settings: on), meeting)
        }
        let off = LinkSettings(peeksOtherSites: false, shiftClickPeeks: false)
        XCTAssertFalse(LinkPeekPolicy.opensPeek(link: other, from: page, fromKeptPage: true, shift: false, settings: off))
        XCTAssertFalse(LinkPeekPolicy.opensPeek(link: other, from: page, fromKeptPage: false, shift: true, settings: off))
    }

    func testCrossSiteLinkFromKeptTabPeeksAndSameSiteLinkNavigates() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        XCTAssertEqual(peek.url?.host(), "localhost")
        XCTAssertTrue(peek.context === kept.context, "the Peek's page is in the profile of the page it came from")
        XCTAssertEqual(kept.url, server.url("/app?\(server.port)"), "the kept tab stayed where it was")
        XCTAssertNil(browser.liveTabs[peek.nodeID], "a Peek's page has no row")
        XCTAssertNil(browser.state.nodes[peek.nodeID])
        let overlay = try XCTUnwrap(window.linkPeek?.view)
        overlay.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.panel.frame.width, overlay.bounds.width * 0.9, accuracy: 1)
        XCTAssertEqual(overlay.panel.frame.height, overlay.bounds.height * 0.9, accuracy: 1)
        XCTAssertEqual(overlay.site.stringValue, "localhost:\(server.port)")
        try await saveScreenshot("link-peek")

        try await closeWithEscape(peek)
        try await click(elementID: "inside", in: kept)
        try await waitForLoad(kept, title: "Page inside")
        XCTAssertEqual(window.linkPeek?.isOpen, false, "a link to the same site navigates the kept tab")
    }

    func testTemporaryTabNavigatesToAnotherSite() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        window.navigate(to: server.url("/app?\(server.port)"))
        try await waitForLoad(tab, title: "Fixture App")
        try await click(elementID: "out", in: tab)
        try await waitForLoad(tab, title: "Page outside")
        XCTAssertNil(window.linkPeek?.tab, "a temporary tab follows links to other sites")
    }

    func testShiftClickPeeksFromAnyTabAndLinksInsideThePeekStayThere() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        window.navigate(to: server.url("/app?\(server.port)"))
        try await waitForLoad(tab, title: "Fixture App")
        try await click(elementID: "inside", in: tab, modifiers: .shift)
        let peek = try await waitForPeek(title: "Page inside")
        XCTAssertEqual(tab.title, "Fixture App")
        // A link in the Peek's page loads in the Peek.
        try await click(elementID: "next-link", in: peek, setUp: "document.querySelector('a').id = 'next-link'")
        try await waitForLoad(peek, title: "Page next")
        XCTAssertTrue(window.linkPeek?.tab === peek)
        XCTAssertEqual(tab.title, "Fixture App")
    }

    func testOpenAsTabKeepsTheLivePageWithoutReloading() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        let webView = try XCTUnwrap(peek.webView)
        let commits = peek.committedNavigationCount
        let requests = server.count("/page/outside")

        // ⌘O as AppKit offers it: to the window first, then to the menu bar, whose ⌘O item is a little window's
        // Open in Space; hidden test windows are never key, so the menu's items are aimed at this window.
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        let menu = MainMenu.make()
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu) } else if let action = item.action, window.responds(to: action) { item.target = window }
            }
        }
        aim(menu)
        NSApp.mainMenu = menu
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 31, keyDown: true))
        cgEvent.flags = .maskCommand
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(nsWindow.performKeyEquivalent(with: event) || menu.performKeyEquivalent(with: event), "⌘O is claimed")

        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertTrue(window.selectedTab === peek)
        XCTAssertTrue(window.selectedTab?.webView === webView, "the same web view moved into the page area")
        XCTAssertEqual(temporaryNodes.first?.id, peek.nodeID, "the new tab is at the top of Tabs")
        XCTAssertEqual(temporaryNodes.first?.url, server.url("/page/outside").replacing(host: "localhost"))
        XCTAssertTrue(webView.isDescendant(of: window.content.view), "the page area shows it")
        XCTAssertEqual(peek.committedNavigationCount, commits)
        XCTAssertEqual(server.count("/page/outside"), requests, "nothing reloaded")
        XCTAssertFalse(window.hasClosedTabs, "a Peek opened as a tab leaves nothing to reopen")
    }

    /// The Peek has the keyboard, so the menu bar's page commands act on it; the page dimmed under it never moves out
    /// of sight. Find, which the Peek has no bar for, waits until it closes.
    func testPageCommandsActOnThePeekNotThePageUnderIt() async throws {
        let kept = try await showKeptApp()
        kept.load(server.url("/page/before"))
        try await waitForLoad(kept, title: "Page before")
        kept.goBack()
        try await waitForLoad(kept, title: "Fixture App")
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        peek.load(server.url("/page/second").replacing(host: "localhost"))
        try await waitForLoad(peek, title: "Page second")
        let keptAddress = kept.url
        func validates(_ action: Selector) -> Bool {
            window.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        }

        XCTAssertTrue(validates(#selector(BrowserWindowController.goBack(_:))))
        XCTAssertFalse(validates(#selector(BrowserWindowController.goForward(_:))), "the Peek has no page ahead, the page under it has one")
        window.goBack(nil)
        try await waitForLoad(peek, title: "Page outside")
        XCTAssertTrue(validates(#selector(BrowserWindowController.goForward(_:))))
        window.goForward(nil)
        try await waitForLoad(peek, title: "Page second")

        let underRequests = server.count("/app"), peekRequests = server.count("/page/second")
        window.reloadPage(nil)
        try await wait("the Peek to reload") { self.server.count("/page/second") == peekRequests + 1 }
        try await waitForLoad(peek, title: "Page second")
        XCTAssertEqual(server.count("/app"), underRequests, "the page under the Peek did not reload")

        window.zoomInPage(nil)
        XCTAssertEqual(peek.pageZoom ?? 1, 1.1, accuracy: 0.001)
        XCTAssertEqual(kept.pageZoom ?? 1, 1, accuracy: 0.001)
        window.actualSizePage(nil)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        window.linkPeek?.pasteboard = pasteboard
        window.sidebar.addressField.pasteboard = pasteboard
        window.copyLink(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "http://localhost:\(server.port)/page/second")
        XCTAssertTrue(window.pageWithKeyboard === peek, "Print, Share, Capture Page and Copy Link as Markdown take the Peek's page")

        XCTAssertFalse(validates(#selector(BrowserWindowController.findInPage(_:))))
        window.findInPage(nil)
        XCTAssertFalse(window.content.isFindOpen, "no find bar opens on the page under the Peek")

        let close = NSMenuItem(title: "Close Tab", action: #selector(BrowserWindowController.closeTab(_:)), keyEquivalent: "w")
        XCTAssertTrue(window.validateMenuItem(close))
        XCTAssertEqual(close.title, "Close Peek")
        XCTAssertEqual(kept.url, keptAddress, "the page under the Peek stayed where it was")
        XCTAssertEqual(kept.title, "Fixture App")

        window.closeTab(nil)
        XCTAssertTrue(window.validateMenuItem(close))
        XCTAssertEqual(close.title, "Close Tab")
        XCTAssertTrue(validates(#selector(BrowserWindowController.findInPage(_:))))
        XCTAssertTrue(window.pageWithKeyboard === kept)
    }

    func testOpenInSplitViewPutsThePeekBesideItsPage() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        let webView = try XCTUnwrap(peek.webView)

        window.openPeekInSplitView(nil)

        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, [kept.nodeID, peek.nodeID])
        XCTAssertTrue(window.selectedTab === peek)
        XCTAssertTrue(peek.webView === webView)
        XCTAssertEqual(window.linkPeek?.isOpen, false)
    }

    func testClickOnTheDimmedPageClosesThePeekAndReleasesItsPage() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        weak var webView = peek.webView
        let overlay = try XCTUnwrap(window.linkPeek?.view)
        overlay.layoutSubtreeIfNeeded()
        let corner = overlay.convert(NSPoint(x: 4, y: 4), to: nil)
        overlay.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: corner, modifierFlags: [],
                                                                 timestamp: 0, windowNumber: try XCTUnwrap(window.window?.windowNumber),
                                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertTrue(peek.isClosed)
        try await wait("the Peek's web view to be released") { webView == nil }
    }

    func testCloseTabClosesThePeekFirst() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        _ = try await waitForPeek(title: "Page outside")
        window.closeTab(nil)
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertTrue(window.selectedTab === kept, "⌘W closed the Peek, not the tab under it")
    }

    /// The checkmark answers "copy link buttons doesn't show that you copied the URL", for the Peek's button.
    func testCopyLinkWritesThePeekAddress() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        _ = try await waitForPeek(title: "Page outside")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        window.linkPeek?.pasteboard = pasteboard
        let button = try XCTUnwrap(window.linkPeek?.view?.copyLinkButton)
        button.performClick(nil)
        XCTAssertTrue(showsCopied(button), "a checkmark says the address was copied")
        try await saveScreenshot("link-peek-copied")
        XCTAssertEqual(pasteboard.string(forType: .string), "http://localhost:\(server.port)/page/outside")
        try await wait("the link icon to come back") { !self.showsCopied(button) }
        XCTAssertEqual(button.image?.accessibilityDescription, "Copy Link")
    }

    /// The Peek's Copy Link leaves out tracking parameters as the window's Copy Link does: Arc's Copy Link,
    /// which the approved plan matches, copies a shared link without them.
    func testCopyLinkLeavesOutThePeekAddressTrackingParameters() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        peek.load(try XCTUnwrap(URL(string: "http://localhost:\(server.port)/page/outside?utm_source=news&fbclid=abc&id=2#part")))
        try await wait("the tracked address to load") { !peek.isLoading && peek.addressDisplay.link.contains("utm_source") }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        window.linkPeek?.pasteboard = pasteboard
        window.linkPeek?.view?.copyLinkButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "http://localhost:\(server.port)/page/outside?id=2#part")
        XCTAssertEqual(pasteboard.string(forType: .URL), "http://localhost:\(server.port)/page/outside?id=2#part")
    }

    func testReopenClosedTabBringsBackTheLastPeekThenArchivedTabs() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        peek.load(server.url("/page/second").replacing(host: "localhost"))
        try await waitForLoad(peek, title: "Page second")
        window.closeTab(nil)
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertTrue(window.hasClosedTabs)

        window.reopenClosedTab(nil)
        let reopened = try await waitForPeek(title: "Page second")
        XCTAssertFalse(reopened === peek)
        try await wait("the reopened Peek's history") { reopened.canGoBack }
        reopened.goBack()
        try await waitForLoad(reopened, title: "Page outside")

        // A tab closed after the Peek is what ⇧⌘T brings back next.
        try await closeWithEscape(reopened)
        let temporary = try XCTUnwrap(window.newTab(url: server.url("/page/temp")))
        try await waitForLoad(temporary, title: "Page temp")
        window.close(temporary)
        window.select(node: kept.nodeID)
        window.reopenClosedTab(nil)
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertEqual(window.selectedNodeID, temporary.nodeID, "the archived tab came back")
    }

    /// The ask: ⇧⌘T brings back what was closed last, so the newer of a Peek and a kept tab comes first, and a tab Loon
    /// put away for being idle comes before neither.
    func testReopenClosedTabBringsBackTheNewerOfAPeekAndAKeptTabBeforeAnIdleTab() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        _ = try await waitForPeek(title: "Page outside")
        window.closeTab(nil)
        let idle = NodeID()
        var settings = window.space.settings
        settings.archiveTemporaryTabsAfter = 0.000_001
        try browser.tryPerform([.openTab(id: idle, url: server.url("/page/idle"), title: "Page idle", at: Location(.temporary(window.spaceID))),
                                .updateSpaceSettings(window.spaceID, settings)])
        browser.archiveIdleTabs()
        XCTAssertEqual(browser.state.archive[idle]?.reason, .idle)

        window.reopenClosedTab(nil)
        _ = try await waitForPeek(title: "Page outside")
        // Closing the kept tab closes the Peek over it first, so the tab is what was closed last.
        window.closeNode(kept.nodeID)
        XCTAssertNil(browser.liveTabs[kept.nodeID])
        window.reopenClosedTab(nil)
        XCTAssertEqual(window.selectedNodeID, kept.nodeID)
        XCTAssertNotNil(window.selectedTab, "the kept tab is open again")
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        window.reopenClosedTab(nil)
        _ = try await waitForPeek(title: "Page outside")
        XCTAssertNotNil(browser.state.archive[idle])
    }

    func testTicksPersistAcrossRelaunchAndTurnPeekOff() async throws {
        let general = SettingsWindowController.show(for: browser, pane: .general).general
        XCTAssertEqual(general.peekOtherSitesSwitch.state, .on, "on by default, as in Arc")
        XCTAssertEqual(general.shiftClickPeekSwitch.state, .on)
        general.peekOtherSitesSwitch.performClick(nil)
        general.shiftClickPeekSwitch.performClick(nil)
        XCTAssertEqual(general.peekOtherSitesSwitch.state, .off)

        try relaunch()
        XCTAssertEqual(browser.linkSettings, LinkSettings(peeksOtherSites: false, shiftClickPeeks: false))
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        try await waitForLoad(kept, title: "Page outside")
        XCTAssertNil(window.linkPeek?.tab, "with the tick off, the kept tab follows the link")
    }

    // MARK: A sign-in opened from a Peek

    /// The ask: a sign-in opened from a Peek keeps its page. The Peek becomes a tab first, so the sign-in still has
    /// the page that opened it to report back to, and what was typed in the Peek is kept.
    func testASignInOpenedFromAPeekKeepsItsPageAsATab() async throws {
        let kept = try await showKeptApp()
        try await click(elementID: "out", in: kept)
        let peek = try await waitForPeek(title: "Page outside")
        peek.load(server.url("/sign-in-opener").replacing(host: "localhost"))
        try await waitForLoad(peek, title: "Comment")
        let webView = try XCTUnwrap(peek.webView)
        try await js("document.getElementById('draft').focus(); document.execCommand('insertText', false, 'Half a comment');", in: peek)
        try await saveScreenshot("peek-sign-in-before")

        try await click(elementID: "sign-in", in: peek)
        try await wait("the sign-in to open as a tab") { self.window.selectedTab?.title == "Sign in" }
        let signIn = try XCTUnwrap(window.selectedTab)
        try await saveScreenshot("peek-sign-in-open")
        XCTAssertEqual(window.linkPeek?.isOpen, false)
        XCTAssertFalse(peek.isClosed, "the Peek's page is still there")
        XCTAssertTrue(browser.liveTabs[peek.nodeID] === peek, "as a tab")
        XCTAssertTrue(peek.webView === webView, "with the same web view, so nothing reloaded")
        XCTAssertEqual(temporaryNodes.map(\.id), [peek.nodeID, signIn.nodeID], "the sign-in is the tab under it")

        try await click(elementID: "continue", in: signIn)
        try await wait("the page that opened the sign-in to hear who signed in") { peek.title == "Signed in as ana" }
        try await wait("the sign-in to close itself") { self.browser.liveTabs[signIn.nodeID] == nil }
        XCTAssertTrue(window.selectedTab === peek, "the page that asked for the sign-in is shown")
        let draft = try await js("return document.getElementById('draft').value", in: peek) as? String
        XCTAssertEqual(draft, "Half a comment", "what was typed in the Peek is kept")
        try await saveScreenshot("peek-sign-in-done")
    }

    // MARK: A Peek whose page fails to load

    /// The ask: a Peek whose page fails to load says so instead of showing an empty panel, as a tab does, and its
    /// Try Again loads the page once the site answers.
    func testAPeekWhosePageFailsToLoadSaysSoAndTryAgainLoadsIt() async throws {
        // A site that is down: the port of a server that has stopped.
        let down = try FixtureServer()
        let port = down.port
        down.stop()
        let kept = try await showKeptApp(outsidePort: port)
        try await click(elementID: "out", in: kept)
        try await wait("the Peek's load to fail") { self.window.linkPeek?.tab.map { $0.pageError != nil && !$0.isLoading } ?? false }
        let peek = try XCTUnwrap(window.linkPeek?.tab)
        let overlay = try XCTUnwrap(window.linkPeek?.view)
        window.window?.layoutIfNeeded()
        try await saveScreenshot("peek-failed-load", appearance: .aqua)
        try await saveScreenshot("peek-failed-load-dark", appearance: .darkAqua)
        let problem = overlay.problemView
        XCTAssertFalse(problem.isHidden)
        XCTAssertEqual(problem.titleLabel.stringValue, "Can’t open this page")
        XCTAssertTrue(problem.detailLabel.stringValue.contains("http://localhost:\(port)/page/outside"), problem.detailLabel.stringValue)
        XCTAssertEqual(problem.actionButton.title, "Try Again")
        XCTAssertEqual(problem.frame, overlay.pageContainer.frame, "it fills the Peek under its bar")
        XCTAssertEqual(overlay.site.stringValue, "localhost:\(port)", "the bar still names the site")
        XCTAssertEqual(overlay.site.toolTip, "localhost:\(port)", "and so does its tooltip")

        // The site comes back, and Try Again loads it in the Peek.
        let back = try FixtureServer(port: port)
        defer { back.stop() }
        problem.actionButton.performClick(nil)
        try await waitForLoad(peek, title: "Page outside")
        XCTAssertTrue(window.linkPeek?.tab === peek)
        XCTAssertTrue(problem.isHidden)
        XCTAssertEqual(peek.pageView?.isHidden, false, "the page shows in its place")
        try await saveScreenshot("peek-failed-load-retried")
    }

    // MARK: Helpers

    /// A kept tab on the fixture's /app page, selected and loaded. Its link to another site goes to localhost at
    /// `outsidePort`, the fixture server's own unless a test names another.
    private func showKeptApp(outsidePort: UInt16? = nil) async throws -> BrowserTab {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: server.url("/app?\(outsidePort ?? server.port)"), title: "Fixture App",
                                         at: Location(.kept(window.profileID)))])
        window.select(node: id)
        let tab = try XCTUnwrap(browser.liveTabs[id])
        try await waitForLoad(tab, title: "Fixture App")
        return tab
    }

    private func waitForPeek(title: String, file: StaticString = #filePath, line: UInt = #line) async throws -> BrowserTab {
        try await wait("a Peek showing \(title)", file: file, line: line) {
            window.linkPeek?.tab.map { !$0.isLoading && $0.title == title } ?? false
        }
        let peek = try XCTUnwrap(window.linkPeek?.tab, file: file, line: line)
        window.window?.layoutIfNeeded()
        return peek
    }

    /// Presses Escape in the Peek's page and waits for its web view to go.
    private func closeWithEscape(_ peek: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        weak var webView = peek.webView
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.window?.windowNumber ?? 0, context: nil,
                                                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                    isARepeat: false, keyCode: PageWebView.escapeKeyCode))
        try XCTUnwrap(peek.webView, file: file, line: line).keyDown(with: escape)
        XCTAssertEqual(window.linkPeek?.isOpen, false, file: file, line: line)
        try await wait("the Peek's web view to be released", file: file, line: line) { webView == nil }
    }

    private func click(elementID: String, in tab: BrowserTab, setUp script: String) async throws {
        try await js(script, in: tab)
        try await click(elementID: elementID, in: tab)
    }
}

private extension URL {
    func replacing(host: String) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        components.host = host
        return components.url!
    }
}
