// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import WebKit
import XCTest
@testable import LoonBrowser

/// The page lifecycle as a person meets it in the shell. The D tests were the defect ledger's
/// (KnownDefectTests) until BrowserTab moved onto the page lifecycle core, which fixed them; the
/// seeded property test drives real hidden pages through random steps and checks the shell against
/// the core after each.
@MainActor
final class PageLifecycleShellTests: ShellTestCase {

    // MARK: D01 D02 What a page-initiated navigation shows before it commits

    /// Loads page one, then has the page itself start a navigation to a slow page that stays
    /// provisional until the test releases it.
    private func startPageInitiatedSlowNavigation(_ name: String) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try await js("setTimeout(() => { location.href = '/slow-page?\(name)' }, 0)", in: tab)
        try await wait("the page's navigation is held") {
            self.server.isHolding("slow-\(name)") && tab.webView?.url?.path() == "/slow-page"
        }
        XCTAssertEqual(tab.title, "Page one", "page one is still the document on screen")
        return tab
    }

    private func finishSlowNavigation(_ name: String, of tab: BrowserTab) async throws {
        server.release("slow-\(name)")
        try await wait("the slow page commits") { tab.title == "Slow \(name)" && !tab.isLoading }
    }

    func test_D01_addressFieldKeepsTheCommittedPageWhileAPageInitiatedNavigationIsProvisional() async throws {
        let tab = try await startPageInitiatedSlowNavigation("d01")
        let pageOne = server.url("/page/one").absoluteString
        XCTAssertEqual(tab.addressDisplay.text, pageOne, "D01: the tab's address display names the page on screen")
        XCTAssertEqual(window.sidebar.addressField.stringValue, pageOne, "D01: the address field names the page on screen")
        try await finishSlowNavigation("d01", of: tab)
    }

    func test_D02_storeKeepsTheCommittedPageWhileAPageInitiatedNavigationIsProvisional() async throws {
        let tab = try await startPageInitiatedSlowNavigation("d02")
        let node = try XCTUnwrap(browser.state.nodes[tab.nodeID])
        XCTAssertEqual(node.url, server.url("/page/one"), "D02: the node records the committed page, not the provisional one")
        XCTAssertEqual(node.title, "Page one")
        try await finishSlowNavigation("d02", of: tab)
    }

    // MARK: D03 The crash view's Reload

    func test_D03_crashViewReloadReloadsTheCrashedPageNotAnEarlierFailedAddress() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let closed = URL(string: "http://127.0.0.1:\(try closedPort())/unreachable")!
        try typeAddress(closed.absoluteString)
        try await wait("the failed navigation") { tab.pageError != nil && !tab.isLoading }

        // The page one document underneath crashes.
        let pid = try XCTUnwrap(tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        try await wait("crash noticed") { tab.isCrashed }
        XCTAssertFalse(window.content.problemView.isHidden)
        XCTAssertEqual(window.content.problemView.titleLabel.stringValue, "This page stopped working")
        XCTAssertEqual(window.content.problemView.actionButton.title, "Reload Page")
        let commits = tab.committedNavigationCount

        window.content.problemView.actionButton.performClick(nil)
        try await wait("the reload settles") {
            !tab.isCrashed && !tab.isLoading && (tab.pageError != nil || tab.committedNavigationCount > commits)
        }
        XCTAssertNil(tab.pageError, "D03: Reload Page reloads the page that crashed, without an error")
        // A fresh web process tells WebKit the load finished before it tells it the title, so the title comes after.
        try await wait("D03: the crashed page is back") { tab.title == "Page one" }
    }

    // MARK: D04 A blocked port over a load in flight

    func test_D04_blockedPortErrorDoesNotStayOverAPageThatCommitsAfterIt() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        window.navigate(addressText: server.url("/slow-page?d04").absoluteString)
        try await wait("the slow load is held") { self.server.isHolding("slow-d04") && tab.isLoading }
        let commits = tab.committedNavigationCount

        window.navigate(addressText: "http://127.0.0.1:6000/")
        XCTAssertNotNil(tab.pageError, "the blocked port is explained")
        server.release("slow-d04")
        try await wait("loading settles") { !tab.isLoading }
        // Let a late commit land too.
        try await Task.sleep(for: .milliseconds(300))
        let committed = tab.committedNavigationCount > commits
        XCTAssertFalse(committed && tab.pageError != nil,
                       "D04: the blocked-port error covers \(tab.title), which committed after it")
        XCTAssertFalse(committed && !window.content.problemView.isHidden,
                       "D04: the problem view hides the page that committed")
    }

    // MARK: D05 A dismissed permission prompt

    func test_D05_permissionPromptDismissedByNavigationIsNotRememberedAsADenial() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/camera").absoluteString)
        try await waitForLoad(tab, title: "Page camera")
        let webView = try XCTUnwrap(tab.webView)
        let frame = try await mainFrame(of: tab)
        let request = Task {
            await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin, initiatedBy: frame, type: .camera)
        }
        try await wait("prompt") { !tab.prompts.isEmpty }

        // The person never answers: the page navigates (same site) and the prompt goes away.
        try typeAddress(server.url("/page/elsewhere").absoluteString)
        try await waitForLoad(tab, title: "Page elsewhere")
        let decision = await request.value
        XCTAssertEqual(decision, .deny, "the unanswered request is refused")
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertTrue(tab.context.deniedPermissions.isEmpty, "D05: nothing the person did not choose is remembered")

        // Asking again shows the question again.
        let again = try await mainFrame(of: tab)
        let answered = Flag()
        let second = Task {
            let decision = await tab.webView(webView, decideMediaCapturePermissionsFor: again.securityOrigin,
                                             initiatedBy: again, type: .camera)
            answered.value = true
            return decision
        }
        let settled = await eventually(within: 5) { !tab.prompts.isEmpty || answered.value }
        XCTAssertTrue(settled, "the second request is asked or answered")
        XCTAssertFalse(tab.prompts.isEmpty, "D05: the second request asks the person instead of being refused silently")
        if let prompt = tab.prompts.first { tab.answer(prompt, with: .deny) }
        _ = await second.value
    }

    // MARK: D15 Zoom during a first load

    func test_D15_zoomChosenWhileTheFirstNavigationLoadsSurvivesItsCommit() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(tab.isBlank)
        try typeAddress(server.url("/slow-page?d15").absoluteString)
        try await wait("the first load is held") { self.server.isHolding("slow-d15") && tab.webView != nil }
        XCTAssertEqual(tab.committedNavigationCount, 0)
        browser.zoom(tab, steps: 1)
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertEqual(Double(webView.pageZoom), 1.1, accuracy: 1e-9, "the zoom applies at once")

        server.release("slow-d15")
        try await wait("the page commits") { tab.committedNavigationCount > 0 && !tab.isLoading && tab.title == "Slow d15" }
        XCTAssertEqual(Double(webView.pageZoom), 1.1, accuracy: 1e-9, "D15: the chosen zoom survives the commit")
    }

    // MARK: A title changed while another navigation was provisional

    /// The page on screen changes its title while a navigation away is provisional (ignored then, T42);
    /// that navigation is stopped, so the page stays and its new title is shown and recorded.
    func testATitleChangedDuringAStoppedNavigationIsKept() async throws {
        let tab = try await openTab("/page/titled", title: "Page titled")
        try typeAddress(server.url("/slow-page?retitle").absoluteString)
        try await wait("the navigation is provisional") {
            self.server.isHolding("slow-retitle") && tab.page.current?.phase == .provisional
        }
        try await js("document.title = 'Changed title'", in: tab)
        try await wait("the view has the new title") { tab.webView?.title == "Changed title" }
        tab.stopLoading()
        try await wait("the page keeps its new title") { !tab.isLoading && tab.title == "Changed title" }
        try await wait("and records it") { self.browser.state.nodes[tab.nodeID]?.title == "Changed title" }
        server.release("slow-retitle")
    }

    // MARK: A site's zoom

    /// Zooming one page of a site moves its other pages, and the choice is remembered once: a page that
    /// follows never remembers it again, so no two pages can keep handing the zoom to each other.
    func testAFollowingPageDoesNotRememberTheZoomAgain() async throws {
        let first = try await openTab("/page/zoom-one", title: "Page zoom-one")
        let second = try await openTab("/page/zoom-two", title: "Page zoom-two")
        let context = first.context
        XCTAssertTrue(context === second.context)
        let remember = context.rememberZoom
        var calls = 0
        context.rememberZoom = { site, zoom, tab in
            calls += 1
            remember(site, zoom, tab)
        }
        defer { context.rememberZoom = remember }
        browser.zoom(second, steps: 1)
        XCTAssertEqual(Double(try XCTUnwrap(second.webView).pageZoom), 1.1, accuracy: 1e-9)
        XCTAssertEqual(Double(try XCTUnwrap(first.webView).pageZoom), 1.1, accuracy: 1e-9, "the other page of the site follows")
        XCTAssertEqual(calls, 1, "the zoom is remembered once, by the page the person zoomed")
        XCTAssertEqual(browser.store.pageZoom(forSite: try XCTUnwrap(PageZoom.site(of: first.url)), in: window.profileID), 1.1)
    }

    // MARK: The shell against the core, in random steps

    /// Seeded runs of 25 steps against real hidden pages, two routinely and ten with `LOON_ALL_SEEDS=1`;
    /// `LOON_SHELL_SEED` runs one of the ten alone. After each step settles: the address
    /// field shows the core's address, the node holds the core's committed page, the core has a
    /// navigation in flight exactly while the view loads, an idle page's committed URL is the view's,
    /// and the pane shows the core's surface.
    func testTheShellFollowsTheCoreThroughRandomSteps() async throws {
        let only = ProcessInfo.processInfo.environment["LOON_SHELL_SEED"].flatMap(UInt64.init)
        let seeds = only.map { $0...$0 } ?? (1...UInt64(journeySeedCount(of: 10)))
        for seed in seeds {
            let tab = try XCTUnwrap(window.selectedTab)
            if tab.webView != nil || !tab.isBlank {
                window.newTab()
            }
            try await runSteps(seed: seed, in: try XCTUnwrap(window.selectedTab))
        }
    }

    private enum Step: CaseIterable {
        case navigate, navigateSlow, pageNavigatesSlow, pushState, back, forward, reload, stop, blockedPort, crashThenReload
    }

    private func runSteps(seed: UInt64, in tab: BrowserTab) async throws {
        var random = ShellSeededRandom(seed: seed)
        let startNode = browser.state.nodes[tab.nodeID]
        var history: [String] = []
        for step in 0..<25 {
            let kind = Step.allCases[Int.random(in: 0..<Step.allCases.count, using: &random)]
            let key = "p\(seed)-\(step)"
            history.append("\(step): \(kind)")
            switch kind {
            case .navigate:
                try typeAddress(server.url("/page/\(key)").absoluteString)
            case .navigateSlow:
                try typeAddress(server.url("/slow-page?\(key)").absoluteString)
                let releases = Bool.random(using: &random)
                try await settle(tab)
                if releases { server.release("slow-\(key)") }
                history[history.count - 1] += releases ? " (released)" : " (held)"
            case .pageNavigatesSlow:
                guard tab.committedNavigationCount > 0, !tab.isCrashed else { continue }
                _ = try? await js("setTimeout(() => { location.href = '/slow-page?\(key)' }, 0)", in: tab)
            case .pushState:
                guard tab.committedNavigationCount > 0, !tab.isCrashed else { continue }
                _ = try? await js("history.pushState({}, '', '/page/pushed-\(key)')", in: tab)
            case .back: tab.goBack()
            case .forward: tab.goForward()
            case .reload: tab.reload()
            case .stop: tab.stopLoading()
            case .blockedPort: try typeAddress("http://127.0.0.1:6000/\(key)")
            case .crashThenReload:
                guard let pid = tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t, pid > 0 else { continue }
                kill(pid, SIGKILL)
                _ = await eventually(within: 10) { tab.isCrashed }
                tab.reload()
            }
            try await settle(tab)
            history[history.count - 1] += " -> \(tab.page.lifecycle) committed \(String(describing: tab.page.committed?.url)) "
                + "current \(String(describing: tab.page.current)) overlay \(tab.page.overlay) "
                + "view \(String(describing: tab.webView?.url)) loading \(tab.webView?.isLoading ?? false)"
            check(tab, startNode: startNode, context: "seed \(seed), step \(step)\n" + history.joined(separator: "\n"))
        }
    }

    /// Waits until the page and its view stop changing (progress aside) for 300 ms, at most 15 s.
    private func settle(_ tab: BrowserTab) async throws {
        func snapshot() -> String {
            var page = tab.page
            page.progress = 0
            return "\(page) \(tab.webView?.isLoading ?? false) \(String(describing: tab.webView?.url)) \(tab.webCanGoBack)"
        }
        var last = snapshot()
        var quiet = 0
        try await wait("the page settles") {
            let now = snapshot()
            if now == last { quiet += 1 } else { quiet = 0; last = now }
            return quiet >= 15
        }
    }

    private func check(_ tab: BrowserTab, startNode: Node?, context: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let page = tab.page
        let expected = AddressDisplay.make(url: PageLifecycle.addressURL(page), hasOnlySecureContent: false).text
        XCTAssertEqual(tab.addressDisplay.text, expected, "the tab's address is the core's\n\(context)", file: file, line: line)
        let field = window.sidebar.addressField
        if field.textField.currentEditor() == nil {
            XCTAssertEqual(field.stringValue, expected, "the address field shows the core's address\n\(context)", file: file, line: line)
        }
        let node = browser.state.nodes[tab.nodeID]
        if let committed = page.committed {
            XCTAssertEqual(node?.url, committed.url, "the node holds the committed URL\n\(context)", file: file, line: line)
            if !committed.title.isEmpty {
                XCTAssertEqual(node?.title, committed.title, "the node holds the committed title\n\(context)", file: file, line: line)
            }
        } else {
            XCTAssertEqual(node?.url, startNode?.url, "nothing committed, nothing recorded\n\(context)", file: file, line: line)
        }
        XCTAssertFalse(page.lifecycle == .live && page.documentLost && page.current == nil && page.overlay == .none,
                       "a lost document never shows as a page\n\(context)", file: file, line: line)
        let viewLoading = tab.webView?.isLoading ?? false
        XCTAssertEqual(page.current == nil, !viewLoading,
                       "a navigation is in flight exactly while the view loads (\(String(describing: page.current)))\n\(context)",
                       file: file, line: line)
        if !viewLoading, page.overlay == .none, let webView = tab.webView, page.committed != nil {
            XCTAssertEqual(page.committed?.url, webView.url, "an idle page's committed URL is the view's\n\(context)",
                           file: file, line: line)
        }
        let content = window.content
        let shown: Surface
        if !content.problemView.isHidden {
            shown = content.problemView.titleLabel.stringValue == "This page stopped working" ? .crashed : .failed
        } else if !content.startView.isHidden {
            shown = PageLifecycle.surface(page) == .noPage ? .noPage : .start
        } else {
            shown = .page
        }
        XCTAssertEqual(shown, PageLifecycle.surface(page), "the pane shows the core's surface\n\(context)", file: file, line: line)
    }

    // MARK: Helpers

    /// Polls until `condition` holds or `timeout` (awake time) passes; never fails the test itself.
    private func eventually(within timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// The page's live main frame, caught through a test-only message handler.
    private func mainFrame(of tab: BrowserTab) async throws -> WKFrameInfo {
        let webView = try XCTUnwrap(tab.webView)
        let catcher = FrameCatcher()
        webView.configuration.userContentController.add(catcher, name: "frame")
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame") }
        try await js("window.webkit.messageHandlers.frame.postMessage('main')", in: tab)
        try await wait("frame info") { !catcher.frames.isEmpty }
        let frame = try XCTUnwrap(catcher.frames.first)
        XCTAssertTrue(frame.isMainFrame)
        return frame
    }

    /// A TCP port on 127.0.0.1 with nothing listening.
    private func closedPort() throws -> Int {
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

/// A flag a task sets for the test to read.
@MainActor
private final class Flag {
    var value = false
}

/// SplitMix64, so a seed always replays the same steps.
private struct ShellSeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
