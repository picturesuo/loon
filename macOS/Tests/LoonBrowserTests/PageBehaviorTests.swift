// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Page behavior a person sees that `BrowserTab` must keep when its fields move to the page lifecycle
/// core: back and forward, titles and addresses while loading, the progress line, session saves, how
/// often a load redraws the window, same-document navigations, and Stop. Each passes on the shell
/// before the move and after it.
@MainActor
final class PageBehaviorTests: ShellTestCase {
    private var sidebar: SidebarViewController { window.sidebar }

    // MARK: Back and forward

    func testBackAndForwardFollowHistoryAndTheErrorView() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(tab, title: "Page a")
        try typeAddress(server.url("/page/b").absoluteString)
        try await waitForLoad(tab, title: "Page b")
        try await wait("history settles") { tab.webCanGoBack }
        XCTAssertTrue(tab.canGoBack)
        XCTAssertFalse(tab.canGoForward)
        XCTAssertTrue(sidebar.backButton.isEnabled)
        XCTAssertFalse(sidebar.forwardButton.isEnabled)

        tab.goBack()
        try await wait("back to A") { tab.title == "Page a" && !tab.isLoading && tab.webCanGoForward }
        XCTAssertTrue(tab.canGoForward)
        XCTAssertTrue(sidebar.forwardButton.isEnabled)

        let closed = URL(string: "http://127.0.0.1:\(try unusedPort())/unreachable")!
        try typeAddress(closed.absoluteString)
        try await wait("the failed navigation") { tab.pageError != nil && !tab.isLoading }
        XCTAssertTrue(tab.canGoBack, "Back dismisses the error view")
        XCTAssertFalse(tab.canGoForward, "Forward is off while the error shows")
        XCTAssertTrue(sidebar.backButton.isEnabled)
        XCTAssertFalse(sidebar.forwardButton.isEnabled)
        tab.goBack()
        XCTAssertNil(tab.pageError)
        XCTAssertEqual(tab.title, "Page a", "Back without a reload shows the page underneath")
    }

    // MARK: Titles and addresses while loading

    func testTitlesWhileLoading() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/slow-page?first").absoluteString)
        try await wait("the first load is held") { self.server.isHolding("slow-first") }
        XCTAssertEqual(tab.displayTitle, "127.0.0.1", "a first load shows the typed address's host")
        server.release("slow-first")
        try await waitForLoad(tab, title: "Slow first")

        try typeAddress(server.url("/slow-page?second").absoluteString)
        try await wait("the second load is held") { self.server.isHolding("slow-second") && tab.isLoading }
        XCTAssertEqual(tab.displayTitle, "Slow first", "a shell navigation keeps the page's title until it commits")
        server.release("slow-second")
        try await waitForLoad(tab, title: "Slow second")
    }

    func testAnUnloadedKeptTabShowsItsNodeTitle() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/kept").absoluteString)
        try await waitForLoad(tab, title: "Page kept")
        let nodeID = tab.nodeID
        try relaunch()
        let unloaded = BrowserTab(nodeID: nodeID, context: browser.requireContext(for: try XCTUnwrap(browser.state.profileID(ofNode: nodeID))),
                                  url: server.url("/page/kept"), title: "Page kept")
        XCTAssertNil(unloaded.webView)
        XCTAssertEqual(unloaded.displayTitle, "Page kept")
        XCTAssertEqual(unloaded.addressDisplay.text, server.url("/page/kept").absoluteString)
        unloaded.close()
    }

    func testARestoredTabBeforeItsCommit() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/slow-page?restore").absoluteString)
        try await wait("held") { self.server.isHolding("slow-restore") }
        server.release("slow-restore")
        try await waitForLoad(tab, title: "Slow restore")
        try await wait("the history is saved") {
            (try? self.browser.store.sessionState(for: tab.nodeID)) != nil
        }
        try relaunch()
        try await wait("the restored load is held") { self.server.isHolding("slow-restore") }
        let restored = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(restored.addressDisplay.text, server.url("/slow-page?restore").absoluteString,
                       "a restored tab names its address before the commit")
        XCTAssertEqual(browser.state.nodes[restored.nodeID]?.title, "Slow restore", "the node keeps its title")
        server.release("slow-restore")
        try await waitForLoad(restored, title: "Slow restore")
    }

    // MARK: Progress line

    func testTheProgressLineFollowsLoading() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        let line = window.content.progressBar
        try typeAddress(server.url("/slow-page?bar").absoluteString)
        try await wait("held") { self.server.isHolding("slow-bar") && tab.isLoading }
        XCTAssertFalse(line.isHidden, "the line shows while a load is held")
        server.release("slow-bar")
        try await waitForLoad(tab, title: "Slow bar")
        XCTAssertTrue(line.isHidden, "and hides once it finishes")

        try typeAddress(server.url("/slow-page?stopped").absoluteString)
        try await wait("held") { self.server.isHolding("slow-stopped") && tab.isLoading }
        XCTAssertFalse(line.isHidden)
        tab.stopLoading()
        try await wait("stopped") { !tab.isLoading }
        XCTAssertTrue(line.isHidden, "Stop hides it")
        server.release("slow-stopped")

        try typeAddress(server.url("/slow-page?crash").absoluteString)
        try await wait("held") { self.server.isHolding("slow-crash") && tab.isLoading }
        let pid = try XCTUnwrap(tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        try await wait("crash noticed") { tab.isCrashed }
        XCTAssertTrue(line.isHidden, "a crash hides it")
        server.release("slow-crash")
    }

    // MARK: Session saves

    func testHistoryIsSavedAfterALoadAndAPushStateAndNotWhileLoading() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/saved").absoluteString)
        try await waitForLoad(tab, title: "Page saved")
        try await wait("the finished page's history is saved", timeout: 3) {
            (try? self.browser.store.sessionState(for: tab.nodeID)) != nil
        }
        let afterLoad = try browser.store.sessionState(for: tab.nodeID)

        try await js("history.pushState({}, '', '/page/saved-pushed')", in: tab)
        try await wait("the pushed entry is saved", timeout: 3) {
            (try? self.browser.store.sessionState(for: tab.nodeID)) != afterLoad
        }
        let afterPush = try browser.store.sessionState(for: tab.nodeID)

        try typeAddress(server.url("/slow-page?saving").absoluteString)
        try await wait("held") { self.server.isHolding("slow-saving") && tab.isLoading }
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(try browser.store.sessionState(for: tab.nodeID), afterPush, "nothing is saved while loading")
        server.release("slow-saving")
        try await waitForLoad(tab, title: "Slow saving")
    }

    // MARK: Window redraws per load

    func testOneLoadRedrawsTheWindowABoundedNumberOfTimes() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        var changes = 0
        FlowTrace.sink = { event in if event.name == "TabDidChange", event.kind == .begin { changes += 1 } }
        defer { FlowTrace.sink = nil }
        try typeAddress(server.url("/page/counted").absoluteString)
        try await waitForLoad(tab, title: "Page counted")
        print("PageBehaviorTests: one typed load redrew the window \(changes) times")
        XCTAssertGreaterThanOrEqual(changes, 1, "a load redraws the window")
        XCTAssertLessThanOrEqual(changes, Self.redrawCeiling, "a load redraws the window at most \(Self.redrawCeiling) times")

        changes = 0
        tab.close()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(changes, 0, "a closed page redraws nothing")
    }

    /// One typed load redrew the window 11 times before the page core moved in; this allows half again.
    static let redrawCeiling = 16

    // MARK: Same-document navigations

    func testSameDocumentNavigationsMoveTheAddressAndTheNode() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/spa").absoluteString)
        try await waitForLoad(tab, title: "Page spa")
        try await js("history.pushState({}, '', '/page/spa-route')", in: tab)
        let pushed = server.url("/page/spa-route")
        try await wait("the pushed URL shows") { tab.addressDisplay.text == pushed.absoluteString }
        try await wait("the node follows") { self.browser.state.nodes[tab.nodeID]?.url == pushed }
        XCTAssertEqual(browser.state.nodes[tab.nodeID]?.title, "Page spa", "the title is kept")

        try await js("location.hash = 'part'", in: tab)
        let fragment = URL(string: pushed.absoluteString + "#part")!
        try await wait("the fragment shows") { tab.addressDisplay.text == fragment.absoluteString }
        try await wait("the node follows") { self.browser.state.nodes[tab.nodeID]?.url == fragment }
        XCTAssertEqual(browser.state.nodes[tab.nodeID]?.title, "Page spa")
    }

    // MARK: Stop

    func testStopDuringAShellLoadReturnsToThePageOnScreen() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/before-stop").absoluteString)
        try await waitForLoad(tab, title: "Page before-stop")
        try typeAddress(server.url("/slow-page?stop").absoluteString)
        try await wait("held") { self.server.isHolding("slow-stop") && tab.isLoading }
        tab.stopLoading()
        try await wait("stopped") { !tab.isLoading }
        try await wait("the address returns") {
            tab.addressDisplay.text == self.server.url("/page/before-stop").absoluteString
        }
        XCTAssertNil(tab.pageError, "Stop shows no error")
        XCTAssertTrue(window.content.problemView.isHidden)
        XCTAssertEqual(tab.title, "Page before-stop")
        server.release("slow-stop")
    }

    // MARK: Helpers

    /// A local port nothing listens on: bound, read, then released.
    private func unusedPort() throws -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard Darwin.bind(socket, raw, length) == 0, Darwin.getsockname(socket, raw, &length) == 0 else {
                    throw POSIXError(.EADDRNOTAVAIL)
                }
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
