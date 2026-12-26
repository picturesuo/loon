// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Which page each window shows, and what that spares: the idle sweep never archives a page a window
/// shows (D10a, which the defect ledger held), and a window that leaves a space and comes back shows the
/// page it showed there (D10b).
@MainActor
final class TabPresentationTests: ShellTestCase {

    // MARK: D10a Idle archiving spares what is on screen

    func test_D10a_idleArchivingKeepsATemporaryTabThatAWindowShows() async throws {
        var settings = window.space.settings
        settings.archiveTemporaryTabsAfter = 1
        try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
        let first = try await openTab("/page/one", title: "Page one")
        let other = browser.openWindow(space: window.spaceID)
        let second = try await openTab("/page/two", title: "Page two", in: other)
        XCTAssertEqual(browser.state.spaces[window.spaceID]?.selectedNodeID, second.nodeID)
        XCTAssertTrue(window.selectedTab === first)

        try await Task.sleep(for: .milliseconds(1500))
        browser.archiveIdleTabs()
        XCTAssertNotNil(browser.state.nodes[first.nodeID], "D10a: the tab on screen in a window is not archived")
        XCTAssertNotNil(browser.liveTabs[first.nodeID], "D10a: its page stays loaded")
        XCTAssertTrue(window.selectedTab === first, "D10a: the window still shows it")
    }

    // MARK: D10b A window remembers what it showed per space

    func test_D10b_switchingSpaceAndBackAfterOpeningAWindowedWebAppRestoresTheTab() async throws {
        let home = window.spaceID, other = SpaceID(), appID = NodeID()
        let tab = try await openTab("/page/one", title: "Page one")
        try browser.tryPerform([
            .addWebApp(id: appID, url: server.url("/app?\(server.port)"), title: "Fixture App", displayMode: .window,
                       at: Location(.kept(window.profileID))),
            .createSpace(id: other, profileID: window.profileID, name: "Other"),
        ])
        window.select(node: appID)
        let app = try XCTUnwrap(browser.appWindows[appID], "the web app opens in its own window")
        XCTAssertTrue(window.selectedTab === tab, "the browser window keeps its tab")
        try await waitForLoad(try XCTUnwrap(app.tab), title: "Fixture App")

        window.show(space: other)
        window.show(space: home)
        XCTAssertEqual(window.spaceID, home)
        XCTAssertTrue(window.selectedTab === tab, "D10b: coming back shows the tab the window showed")
    }

    // MARK: What a window shows when it comes to a space

    func testANewWindowShowsTheSpacesSelectedNode() async throws {
        let kept = NodeID()
        try browser.tryPerform([
            .openTab(id: kept, url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(window.profileID))),
            .activate(kept),
        ])
        XCTAssertNil(browser.liveTabs[kept], "no window shows it yet")
        let other = browser.openWindow(space: window.spaceID)
        XCTAssertEqual(other.selectedNodeID, kept, "a new window restores the space's selected node")
    }

    func testAWindowComingBackToASpaceShowsItsTab() async throws {
        let home = window.spaceID, other = SpaceID()
        let tab = try await openTab("/page/one", title: "Page one")
        try browser.tryPerform([.createSpace(id: other, profileID: window.profileID, name: "Other")])
        window.show(space: other)
        window.show(space: home)
        XCTAssertTrue(window.selectedTab === tab, "coming back shows the tab")
    }

    func testAPageAnotherWindowTookIsNotTakenBack() async throws {
        let home = window.spaceID, other = SpaceID()
        let tab = try await openTab("/page/one", title: "Page one")
        try browser.tryPerform([.createSpace(id: other, profileID: window.profileID, name: "Other")])
        let second = browser.openWindow(space: home)
        window.show(space: other)
        second.select(node: tab.nodeID)
        XCTAssertTrue(second.selectedTab === tab, "the second window took the page")
        window.show(space: home)
        XCTAssertFalse(window.selectedTab === tab, "the first window does not take it back")
        XCTAssertTrue(second.selectedTab === tab)
    }

    // MARK: Random steps over two windows and two spaces

    /// Five seeded runs of 30 steps: two hidden windows, two spaces, four fixture tabs and a web app that
    /// opens in its own window; steps select, switch space, open, close and run the idle sweep. After each:
    /// the sweep archived and unloaded nothing on screen (I1), no browser window shows a window-mode web
    /// app (I2), a window that came back to a space shows what it showed there when that still can be
    /// (I3), and no page is in two panes (I5). Tabs are idle after one second, so the sweep has work.
    func testWindowsKeepWhatTheyShowThroughRandomSteps() async throws {
        let second = browser.openWindow(space: window.spaceID)
        var returns = 0
        for seed in UInt64(1)...5 {
            returns += try await runPresentationSteps(seed: seed, windows: [window, second])
        }
        XCTAssertFalse(browser.state.archive.filter { $0.value.reason == .idle }.isEmpty, "the sweep archived idle tabs")
        // How many returns can be checked depends on what the one-second sweep archived, which is timing.
        XCTAssertGreaterThan(returns, 0, "windows came back to a page they showed")
    }

    /// Runs one seed; returns how many times a window came back to a space whose page it could show again.
    private func runPresentationSteps(seed: UInt64, windows: [BrowserWindowController]) async throws -> Int {
        var returns = 0
        var random = PresentationRandom(seed: seed)
        let home = windows[0].spaceID, away = SpaceID(), app = NodeID()
        try browser.tryPerform([
            .createSpace(id: away, profileID: window.profileID, name: "Away \(seed)"),
            .addWebApp(id: app, url: server.url("/app?\(server.port)"), title: "Fixture App", displayMode: .window,
                       at: Location(.kept(window.profileID))),
        ])
        for space in [home, away] {
            var settings = try XCTUnwrap(browser.state.spaces[space]).settings
            settings.archiveTemporaryTabsAfter = 1
            try browser.tryPerform([.updateSpaceSettings(space, settings)])
        }
        for index in 0..<4 {
            windows[index % 2].newTab(url: server.url("/page/s\(seed)-\(index)"))
        }
        /// What each window showed in each space when it last left it.
        var leftShowing: [ObjectIdentifier: [SpaceID: NodeID]] = [:]
        var history: [String] = []
        for step in 0..<30 {
            let which = Int.random(in: 0..<2, using: &random)
            let target = windows[which]
            let visible = browser.state.nodes.values.filter { $0.kind != .folder && target.isVisible($0) }
                .sorted { $0.id.description < $1.id.description }
            var returnedTo: SpaceID?
            var swept: (onScreen: Set<NodeID>, live: Set<NodeID>)?
            switch Int.random(in: 0..<5, using: &random) {
            case 0:
                guard !visible.isEmpty else { continue }
                let node = visible[Int.random(in: 0..<visible.count, using: &random)]
                history.append("\(step): window \(which) selects \(node.title)")
                target.select(node: node.id)
            case 1:
                let space = target.spaceID == home ? away : home
                history.append("\(step): window \(which) shows \(space == home ? "home" : "away")")
                leftShowing[ObjectIdentifier(target), default: [:]][target.spaceID] = target.selectedNodeID
                target.show(space: space)
                returnedTo = space
            case 2:
                history.append("\(step): window \(which) opens a tab")
                target.newTab(url: server.url("/page/s\(seed)-step\(step)"))
            case 3:
                let tabs = visible.filter { $0.kind == .tab }
                guard !tabs.isEmpty else { continue }
                let node = tabs[Int.random(in: 0..<tabs.count, using: &random)]
                history.append("\(step): window \(which) closes \(node.title)")
                target.closeNode(node.id)
            default:
                history.append("\(step): idle sweep")
                swept = (browser.nodesOnScreen, Set(browser.liveTabs.keys))
                browser.archiveIdleTabs()
            }
            try await Task.sleep(for: .milliseconds(40))
            let context = "seed \(seed)\n" + history.joined(separator: "\n")

            if let swept {  // I1
                for id in swept.onScreen {
                    XCTAssertNil(browser.state.archive[id], "I1: the sweep archived \(id), which a window showed\n\(context)")
                    if swept.live.contains(id), browser.state.nodes[id] != nil {
                        XCTAssertNotNil(browser.liveTabs[id], "I1: the sweep unloaded \(id), which a window showed\n\(context)")
                    }
                }
            }
            for browserWindow in browser.windows {  // I2
                if let id = browserWindow.selectedNodeID, let node = browser.state.nodes[id] {
                    XCTAssertFalse(node.kind == .webApp && node.displayMode == .window,
                                   "I2: a browser window shows a window-mode web app\n\(context)")
                }
            }
            if let space = returnedTo, let remembered = leftShowing[ObjectIdentifier(target)]?[space],
               let node = browser.state.nodes[remembered], target.isVisible(node),
               !(node.kind == .webApp && node.displayMode == .window),
               browser.liveTabs[remembered].map({ $0.host === target || $0.host == nil }) ?? true {  // I3
                returns += 1
                XCTAssertEqual(target.selectedNodeID, remembered, "I3: coming back shows what the window showed\n\(context)")
            }
            let shown = browser.windows.flatMap { $0.pageArea.panes.compactMap(\.shownTab) }.map(\.nodeID)  // I5
            XCTAssertEqual(shown.count, Set(shown).count, "I5: a page is in two panes\n\(context)")
        }
        return returns
    }
}

/// SplitMix64, so a seed replays the same steps.
private struct PresentationRandom: RandomNumberGenerator {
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
