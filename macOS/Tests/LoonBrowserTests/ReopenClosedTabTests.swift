// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The ask these answer: Reopen Closed Tab brings back what was closed last, also when it was a kept tab or a favorite,
/// on the page it was on, and after a Clear all its tabs at once; never a tab Loon put away for being idle, nor anything
/// closed before Loon was last opened.
@MainActor
final class ReopenClosedTabTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }

    private var state: BrowserState { browser.state }
    private var temporaryIDs: [NodeID] { temporaryNodes.map(\.id) }

    /// Adds temporary tabs named `names` at the end of the list, their pages not loaded.
    private func addTabs(_ names: [String]) throws -> [NodeID] {
        let ids = names.map { _ in NodeID() }
        try browser.tryPerform(zip(ids, names).map { id, name in
            .openTab(id: id, url: server.url("/page/\(name)"), title: "Page \(name)", at: Location(.temporary(window.spaceID)))
        })
        return ids
    }

    /// Makes every temporary tab no window shows idle at the next sweep, as a night does.
    private func letTabsGoIdleAtOnce() throws {
        var settings = window.space.settings
        settings.archiveTemporaryTabsAfter = 0.000_001
        try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
    }

    // MARK: A kept tab

    /// Keeps the shown tab with `organize`, leaves it on another page, closes it and reopens it.
    private func checkComesBackOnThePageItWasLeftOn(_ organize: String, picture: String) async throws {
        let tab = try await openTab("/page/home", title: "Page home")
        let id = tab.nodeID
        try performMenu("Tabs", organize)
        try typeAddress(server.url("/page/away").absoluteString)
        try await waitForLoad(tab, title: "Page away")
        try await wait("the page is recorded") { self.state.nodes[id]?.url == self.server.url("/page/away") }
        let place = try XCTUnwrap(state.nodes[id]?.container)
        let archived = Set(state.archive.keys)
        try await saveScreenshot("\(picture)-1-away")
        try performMenu("File", "Close Tab")
        XCTAssertNil(browser.liveTabs[id])
        try await saveScreenshot("\(picture)-2-closed")

        let homeLoads = server.count("/page/home")
        try performMenu("File", "Reopen Closed Tab")
        let back = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(back)
        try await saveScreenshot("\(picture)-3-reopened")
        XCTAssertEqual(back.nodeID, id, "the tab closed last is back")
        XCTAssertEqual(back.url, server.url("/page/away"), "on the page it was on")
        XCTAssertEqual(back.committedNavigationCount, 1, "in one load")
        XCTAssertEqual(server.count("/page/home"), homeLoads, "its home page is not loaded on the way")
        XCTAssertEqual(state.nodes[id]?.container, place, "in its own row")
        XCTAssertEqual(state.nodes[id]?.title, "Page away")
        XCTAssertEqual(Set(state.archive.keys), archived, "no other tab came back")
        back.goBack()
        try await waitForLoad(back, title: "Page home")
    }

    func testAKeptTabClosedLastComesBackOnThePageItWasOnNotAnOlderClosedTab() async throws {
        let older = try await openTab("/page/older", title: "Page older")
        _ = try await openTab("/page/shown", title: "Page shown")
        window.close(older)
        try await checkComesBackOnThePageItWasLeftOn("Keep Tab", picture: "reopen-kept")
    }

    func testAFavoriteComesBackOnThePageItWasOnWithNothingInTheArchive() async throws {
        XCTAssertTrue(state.archive.isEmpty)
        try await checkComesBackOnThePageItWasLeftOn("Add to Favorites", picture: "reopen-favorite")
    }

    /// A plain click opens a closed kept tab on its home page, and that is the page it goes to sleep on.
    func testAKeptTabOpenedByHandSinceItsCloseIsNotBroughtBackOnceItSleeps() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let kept = NodeID()
        try browser.tryPerform([.openTab(id: kept, url: server.url("/page/home"), title: "Page home", at: Location(.kept(window.profileID)))])
        window.select(node: kept)
        try browser.tryPerform([.updatePage(kept, url: server.url("/page/away"), title: "Page away")])
        window.closeNode(kept)
        XCTAssertTrue(window.hasClosedTabs)

        window.select(node: kept)
        window.select(node: shown)
        browser.sleep(kept)
        XCTAssertFalse(window.hasClosedTabs)
        window.reopenClosedTab(nil)
        XCTAssertEqual(state.nodes[kept]?.url, server.url("/page/home"))
        XCTAssertEqual(window.selectedNodeID, shown)
    }

    // MARK: Idle tabs and the last launch

    func testATabClosedBeforeTheIdleSweepComesBackAndTheIdleOnesNever() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown")
        let closed = try addTabs(["closed"])[0]
        window.closeNode(closed)
        let idle = try addTabs(["idle-1", "idle-2"])
        try letTabsGoIdleAtOnce()
        browser.archiveIdleTabs()
        XCTAssertEqual(idle.map { state.archive[$0]?.reason }, [.idle, .idle])
        XCTAssertEqual(temporaryIDs, [shown.nodeID])

        try performMenu("File", "Reopen Closed Tab")
        try await waitForLoad(try XCTUnwrap(window.selectedTab))
        try await saveScreenshot("reopen-after-idle")
        XCTAssertEqual(window.selectedNodeID, closed, "the closed tab comes back")

        XCTAssertFalse(window.hasClosedTabs, "the menu row is dim with only idle tabs in the archive")
        XCTAssertFalse(window.launcherCommands.contains(.reopenClosedTab))
        window.reopenClosedTab(nil)
        XCTAssertEqual(Set(state.archive.keys), Set(idle), "and the key opens none of them")
    }

    func testAClearedTabThatWentIdleSinceItCameBackStaysAwayWhenTheRestReturn() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let cleared = try addTabs(["tab-1", "tab-2", "tab-3"])
        window.clearTabs()
        try browser.tryPerform([.restoreArchived(cleared[1])])
        try letTabsGoIdleAtOnce()
        browser.archiveIdleTabs()
        XCTAssertEqual(state.archive[cleared[1]]?.reason, .idle)

        window.reopenClosedTab(nil)
        XCTAssertEqual(temporaryIDs, [shown, cleared[0], cleared[2]])
        XCTAssertFalse(window.hasClosedTabs)
    }

    func testNothingClosedBeforeLoonWasLastOpenedComesBack() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let earlier = try addTabs(["earlier"])[0]
        window.closeNode(earlier)
        XCTAssertTrue(window.hasClosedTabs)
        try relaunch()

        XCTAssertFalse(window.hasClosedTabs)
        window.reopenClosedTab(nil)
        XCTAssertEqual(temporaryIDs, [shown])
        XCTAssertEqual(state.archive[earlier]?.reason, .closed, "it stays in Archived tabs")
        let now = try addTabs(["now"])[0]
        window.closeNode(now)
        window.reopenClosedTab(nil)
        XCTAssertEqual(window.selectedNodeID, now)
        window.reopenClosedTab(nil)
        XCTAssertEqual(Set(state.archive.keys), [earlier])
    }

    // MARK: From a little window

    /// A single tab opens in a little window (`LittleWindowTests`); a kept one has its row in the browser window.
    func testALittleWindowsKeyBringsAKeptTabBackInTheBrowserWindow() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let kept = NodeID()
        try browser.tryPerform([.openTab(id: kept, url: server.url("/page/home"), title: "Page home", at: Location(.kept(window.profileID)))])
        window.select(node: kept)
        try browser.tryPerform([.updatePage(kept, url: server.url("/page/away"), title: "Page away")])
        window.closeNode(kept)
        window.select(node: shown)
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/little")))

        little.reopenClosedTab(nil)
        XCTAssertEqual(window.selectedNodeID, kept)
        XCTAssertEqual(state.nodes[kept]?.url, server.url("/page/away"))
        XCTAssertEqual(Array(browser.littleWindows.keys), [little.nodeID])
    }

    // MARK: Tabs closed together

    func testOnePressBringsBackAllEightClearedTabsInTheirPlacesAndTheNextOnesOnlyWhatClosedSince() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let cleared = try addTabs((1...8).map { "tab-\($0)" })
        window.clearTabs()
        XCTAssertEqual(temporaryIDs, [shown])
        XCTAssertEqual(window.sidebar.noticeView.text, "Archived 8 tabs")
        try await saveScreenshot("reopen-clear-1-cleared")

        try performMenu("File", "Reopen Closed Tab")
        try await saveScreenshot("reopen-clear-2-reopened")
        XCTAssertEqual(temporaryIDs, [shown] + cleared, "all eight are back in their order")
        XCTAssertNil(window.sidebar.noticeView.text, "the notice goes, as its Undo has nothing left to do")
        XCTAssertEqual(window.selectedNodeID, shown, "the page being read stays")

        // One is brought back from the Library and closed again: it was closed last, by itself.
        window.clearTabs()
        try browser.tryPerform([.restoreArchived(cleared[4])])
        window.closeNode(cleared[4])
        window.reopenClosedTab(nil)
        XCTAssertEqual(temporaryIDs, [cleared[4], shown], "only that one comes back")
        window.reopenClosedTab(nil)
        XCTAssertEqual(temporaryIDs.filter { $0 != cleared[4] && $0 != shown }, cleared.filter { $0 != cleared[4] },
                       "then the seven others together, in their order")
        XCTAssertTrue(state.archive.isEmpty)
    }

    /// Several chosen rows closed at once: their temporary tabs come back together, then the kept one on its page.
    func testClosingSeveralRowsAtOnceComesBackWithTheKeptOneOnThePageItWasOn() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown").nodeID
        let tabs = try addTabs(["tab-1", "tab-2"]), kept = NodeID()
        try browser.tryPerform([.openTab(id: kept, url: server.url("/page/home"), title: "Page home", at: Location(.kept(window.profileID)))])
        window.select(node: kept)
        try browser.tryPerform([.updatePage(kept, url: server.url("/page/away"), title: "Page away")])
        window.select(node: shown)

        window.closeChosen([kept] + tabs)
        XCTAssertEqual(temporaryIDs, [shown])
        XCTAssertNil(browser.liveTabs[kept])
        window.reopenClosedTab(nil)
        XCTAssertEqual(temporaryIDs, [shown] + tabs)
        XCTAssertNil(browser.liveTabs[kept])
        window.reopenClosedTab(nil)
        XCTAssertEqual(window.selectedNodeID, kept)
        XCTAssertEqual(state.nodes[kept]?.url, server.url("/page/away"))
    }

    // MARK: Every order

    private enum Step: CaseIterable { case closeTab, closeKept, clear, idleSweep, openKeptByHand, reopen }

    /// What the steps so far closed, in the test's own account of them.
    private struct Closed {
        enum Close { case tabs([NodeID]), kept(NodeID, URL) }
        /// Oldest first.
        var closes: [Close] = []

        var ids: Set<NodeID> {
            Set(closes.flatMap { close in
                switch close {
                case .tabs(let tabs): tabs
                case .kept(let id, _): [id]
                }
            })
        }
        var keptIDs: [NodeID] { closes.compactMap { close -> NodeID? in if case .kept(let id, _) = close { id } else { nil } } }
        mutating func opened(_ kept: NodeID) { closes.removeAll { if case .kept(kept, _) = $0 { true } else { false } } }
    }

    /// The rule, from the ask: each press brings back what was closed last of all that is still closed - a tab, the tabs
    /// closed together, or a kept tab on the page it was left on - and never an idle tab.
    /// Every order of three steps, then a press for everything that is closed.
    func testEachPressBringsBackWhatWasClosedLastInEveryOrderOfThreeSteps() async throws {
        var base = try await openTab("/page/base", title: "Page base").nodeID
        let kept = [NodeID(), NodeID()]
        try browser.tryPerform(zip(kept, [Container.kept(window.profileID), .favorites(window.profileID)]).map { id, place in
            .openTab(id: id, url: server.url("/page/home"), title: "Page home", at: Location(place))
        })
        for id in kept + [base] { window.select(node: id) }
        try letTabsGoIdleAtOnce()

        var pages = 0
        var idle: Set<NodeID> = []
        func openedInTheBackground(_ count: Int) throws { _ = try addTabs((0..<count).map { "tab-\($0)" }) }
        func offScreen() -> [NodeID] { temporaryIDs.filter { $0 != window.selectedNodeID } }

        func press(_ closed: inout Closed, _ order: [Step]) {
            XCTAssertEqual(window.hasClosedTabs, !closed.ids.isEmpty, "\(order): the menu row is on while something is closed")
            window.reopenClosedTab(nil)
            switch closed.closes.popLast() {
            case .tabs(let ids)?:
                XCTAssertEqual(temporaryIDs.filter(ids.contains), ids, "\(order): tabs closed together come back in their order")
                if ids.count == 1 { XCTAssertEqual(window.selectedNodeID, ids[0], "\(order): the tab is shown") }
            case .kept(let id, let url)?:
                XCTAssertEqual(window.selectedNodeID, id, "\(order): the kept tab is shown")
                XCTAssertEqual(state.nodes[id]?.url, url, "\(order): on the page it was left on")
            case nil:
                break
            }
            assertClosed(closed, order)
        }
        func assertClosed(_ closed: Closed, _ order: [Step]) {
            let really = Set(state.archive.keys).union(kept.filter { browser.liveTabs[$0] == nil })
            XCTAssertEqual(really, closed.ids.union(idle), "\(order): nothing else came back or closed")
        }

        var orders = 0
        for first in Step.allCases { for second in Step.allCases { for third in Step.allCases {
            let order = [first, second, third]
            var closed = Closed()
            for step in order {
                switch step {
                case .closeTab:
                    try openedInTheBackground(1)
                    let id = try XCTUnwrap(offScreen().last)
                    window.closeNode(id)
                    closed.closes.append(.tabs([id]))
                case .closeKept:
                    let id = kept.first { !closed.keptIDs.contains($0) } ?? kept[0]
                    window.select(node: id)
                    closed.opened(id)
                    pages += 1
                    let url = server.url("/page/away-\(pages)")
                    try browser.tryPerform([.updatePage(id, url: url, title: "Page away-\(pages)")])
                    window.closeNode(id)
                    closed.closes.append(.kept(id, url))
                case .clear:
                    try openedInTheBackground(2)
                    let ids = offScreen()
                    window.clearTabs()
                    closed.closes.append(.tabs(ids))
                case .idleSweep:
                    try openedInTheBackground(1)
                    let ids = offScreen()
                    browser.archiveIdleTabs()
                    idle.formUnion(ids)
                case .openKeptByHand:
                    guard let id = closed.keptIDs.last else { break }
                    window.select(node: id)
                    XCTAssertEqual(state.nodes[id]?.url, server.url("/page/home"), "\(order): opened by hand it shows its home page")
                    closed.opened(id)
                case .reopen:
                    press(&closed, order)
                }
                assertClosed(closed, order)
            }
            while !closed.ids.isEmpty { press(&closed, order) }
            press(&closed, order)
            // Every order starts alike: the shown page and the kept ones, all open, and nothing closed.
            if state.nodes[base] == nil { base = try addTabs(["base"])[0] }
            window.select(node: base)
            try browser.tryPerform(offScreen().map { .deleteNode($0) })
            finishRunLoopTurn()
            orders += 1
        } } }
        XCTAssertEqual(orders, 216)
    }
}
