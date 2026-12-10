// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// A launch shows its window with the restored panes first and creates their pages on the following turns of
/// the main queue: the focused pane's first, then the others in pane order. Closing the window, closing a
/// pane's tab or selecting another tab in between breaks nothing, and once every page exists the window is the
/// same as after a restore that created them at once. Hidden windows.
@MainActor
final class StagedRestoreTests: ShellTestCase {
    var state: BrowserState { browser.state }
    private var events: [String] = []
    private var created: [NodeID] = []
    private var watched: [NodeID] = []

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    override func tearDown() async throws {
        FlowTrace.sink = nil
        try await super.tearDown()
    }

    /// `count` loaded temporary tabs; with more than one, a split of them with the second page focused.
    private func makeLibrary(pages count: Int) async throws -> [NodeID] {
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        var ids: [NodeID] = []
        for index in 0..<count {
            let tab = try await openTab("/page/staged-\(index)", title: "Page staged-\(index)")
            ids.append(tab.nodeID)
        }
        if count > 1 {
            window.select(node: ids[0])
            for other in ids.dropFirst() { window.openSplitView(with: other) }
            window.select(node: ids[1])
            XCTAssertEqual(state.splitViews[window.spaceID]?.members, ids)
        }
        browser.flushSessionSaves()
        return ids
    }

    /// Quits and launches again on the same library, recording FlowTrace events and the order pages are created in.
    private func relaunch(staged: Bool, watching ids: [NodeID]) throws {
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        checkFinishedDownloadsWereRecorded()
        browser.shutDown()
        try openBrowser()
        events = []
        created = []
        watched = ids
        FlowTrace.sink = { [weak self] event in
            guard let self else { return }
            if event.kind != .begin { self.events.append(event.name) }
            // When its interval ends, the page that was just created is on its tab.
            if event.name == "WebViewCreate", event.kind == .end {
                for id in self.watched where !self.created.contains(id) && self.browser.liveTabs[id]?.webView != nil {
                    self.created.append(id)
                }
            }
        }
        window = browser.openWindow(stagedRestore: staged)
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
    }

    private func tabs(_ ids: [NodeID]) -> [BrowserTab] { ids.compactMap { browser.liveTabs[$0] } }

    private func waitForPages(_ ids: [NodeID]) async throws {
        try await wait("every page created and loaded", timeout: 30) {
            ids.allSatisfy { id in
                guard let tab = self.browser.liveTabs[id], tab.webView != nil else { return false }
                return !tab.isLoading && tab.committedNavigationCount > 0
            }
        }
    }

    struct Shown: Equatable {
        var split: SplitView?
        var panes: [NodeID?]
        var selected: NodeID?
        var rows: [SidebarRowState]
        var urls: [URL?]
    }

    private func shown(_ ids: [NodeID]) -> Shown {
        layout()
        let panes = window.shownSplit == nil ? [window.content.shownTab?.nodeID] : window.pageArea.panes.map { $0.shownTab?.nodeID }
        return Shown(split: window.shownSplit, panes: panes, selected: window.selectedNodeID, rows: window.sidebar.rowStates(),
                     urls: ids.map { browser.liveTabs[$0]?.url })
    }

    // MARK: Restores

    func testAFourPageSplitShowsFirstAndItsPagesComeFocusedFirst() async throws {
        let ids = try await makeLibrary(pages: 4)
        try relaunch(staged: true, watching: ids)
        // Before the run loop turns.
        XCTAssertEqual(window.shownSplit?.members, ids, "the split shows at once")
        XCTAssertEqual(window.pageArea.panes.count, 4)
        XCTAssertEqual(window.pageArea.panes.map { $0.shownTab?.nodeID }, ids)
        XCTAssertEqual(window.selectedNodeID, ids[1])
        XCTAssertEqual(window.sidebar.outlineView.selectedRow, window.sidebar.row(of: ids[1]), "the sidebar shows the selection")
        XCTAssertTrue(tabs(ids).allSatisfy { $0.webView == nil }, "no page is created before the window shows")
        XCTAssertEqual(events.filter { $0 == "WindowShown" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "WindowOpen" }.count, 1)

        try await waitForPages(ids)
        XCTAssertEqual(created, [ids[1], ids[0], ids[2], ids[3]], "the focused pane's page first, then pane order")
        XCTAssertTrue(window.pageArea.panes.allSatisfy { $0.shownTab?.webView?.superview != nil }, "every pane hosts its page")
    }

    func testASinglePageShowsFirstAndItsPageComesNext() async throws {
        let ids = try await makeLibrary(pages: 1)
        try relaunch(staged: true, watching: ids)
        XCTAssertNil(window.shownSplit)
        XCTAssertEqual(window.selectedNodeID, ids[0])
        XCTAssertTrue(window.content.shownTab === browser.liveTabs[ids[0]])
        XCTAssertNil(browser.liveTabs[ids[0]]?.webView)
        XCTAssertEqual(events.filter { $0 == "WindowShown" }.count, 1)
        try await waitForPages(ids)
        XCTAssertEqual(created, ids)
        XCTAssertNotNil(window.content.shownTab?.webView?.superview)
    }

    func testAStagedRestoreEndsTheSameAsOneThatCreatesThePagesAtOnce() async throws {
        let ids = try await makeLibrary(pages: 4)
        try relaunch(staged: true, watching: ids)
        try await waitForPages(ids)
        let staged = shown(ids)
        try relaunch(staged: false, watching: ids)
        XCTAssertTrue(tabs(ids).allSatisfy { $0.webView != nil }, "without staging the pages exist at once")
        XCTAssertEqual(events.filter { $0 == "WindowShown" }.count, 0)
        try await waitForPages(ids)
        XCTAssertEqual(staged, shown(ids))
    }

    // MARK: In between

    func testClosingTheWindowBetweenTheTurns() async throws {
        let ids = try await makeLibrary(pages: 4)
        try relaunch(staged: true, watching: ids)
        let restored = tabs(ids)
        window.close()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(created.count <= 1, "pages stop being created once the window is gone: \(created)")
        for tab in restored where tab.isClosed { XCTAssertNil(tab.webView) }
        window = browser.openWindow()
    }

    func testClosingAPanesTabBetweenTheTurns() async throws {
        let ids = try await makeLibrary(pages: 4)
        try relaunch(staged: true, watching: ids)
        let closing = try XCTUnwrap(browser.liveTabs[ids[3]])
        window.closeNode(ids[3])
        XCTAssertTrue(closing.isClosed)
        let remaining = Array(ids.prefix(3))
        try await waitForPages(remaining)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(closing.webView, "a closed tab never gets a page")
        XCTAssertFalse(created.contains(ids[3]))
    }

    func testSelectingAnotherTabBetweenTheTurns() async throws {
        let ids = try await makeLibrary(pages: 4)
        let other = try await openTabAlone("/page/staged-other", title: "Page staged-other")
        window.select(node: ids[1])
        browser.flushSessionSaves()
        try relaunch(staged: true, watching: ids + [other.nodeID])
        window.select(node: other.nodeID)
        XCTAssertNotNil(browser.liveTabs[other.nodeID]?.webView, "a tab selected before its turn gets its page at once")
        try await waitForPages([other.nodeID])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(window.selectedNodeID, other.nodeID)
        XCTAssertNil(window.shownSplit)
    }
}
