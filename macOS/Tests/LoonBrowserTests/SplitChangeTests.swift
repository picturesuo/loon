// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Changing a split view commits once and redraws once. Whatever each window then shows (the split on screen,
/// each pane's page, the selection, the sidebar's rows and tiles) must be what a full redraw of that window
/// shows. Selecting the page already on screen does nothing at all. Hidden windows.
@MainActor
final class SplitChangeTests: ShellTestCase {
    var state: BrowserState { browser.state }

    private func layout(_ controller: BrowserWindowController) { controller.window?.contentView?.layoutSubtreeIfNeeded() }

    override func setUp() async throws {
        try await super.setUp()
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        layout(window)
    }

    struct Snapshot: Equatable {
        var split: SplitView?
        var panes: [NodeID?]
        var selected: NodeID?
        var rows: [SidebarRowState]
        var tiles: [FavoritesGridView.TileState]
    }

    private func snapshot(_ controller: BrowserWindowController) -> Snapshot {
        layout(controller)
        let panes = controller.shownSplit == nil ? [controller.content.shownTab?.nodeID] : controller.pageArea.panes.map { $0.shownTab?.nodeID }
        return Snapshot(split: controller.shownSplit, panes: panes, selected: controller.selectedNodeID,
                        rows: controller.sidebar.rowStates(), tiles: controller.sidebar.favoritesGrid.tileStates())
    }

    /// Fails when a window shows something other than what a full redraw of it shows.
    private func assertMatchesAFullRedraw(_ what: @autoclosure () -> String, in controllers: [BrowserWindowController]? = nil,
                                          file: StaticString = #filePath, line: UInt = #line) {
        for (index, controller) in (controllers ?? browser.windows).enumerated() {
            let shown = snapshot(controller)
            controller.syncWithState()
            let redrawn = snapshot(controller)
            if shown != redrawn {
                var lines = ["\(what()): window \(index + 1) differs from a full redraw"]
                if shown.split != redrawn.split { lines.append("split \(String(describing: shown.split)) vs \(String(describing: redrawn.split))") }
                if shown.panes != redrawn.panes { lines.append("panes \(shown.panes) vs \(redrawn.panes)") }
                if shown.selected != redrawn.selected { lines.append("selected \(String(describing: shown.selected)) vs \(String(describing: redrawn.selected))") }
                for (a, b) in zip(shown.rows, redrawn.rows) where a != b { lines.append("row \(a)\n vs \(b)") }
                if shown.rows.count != redrawn.rows.count { lines.append("rows \(shown.rows.count) vs \(redrawn.rows.count)") }
                for (a, b) in zip(shown.tiles, redrawn.tiles) where a != b { lines.append("tile \(a)\n vs \(b)") }
                XCTFail(lines.joined(separator: "\n"), file: file, line: line)
            }
            if let id = controller.selectedNodeID, controller.sidebar.row(of: id) >= 0 {
                XCTAssertEqual(controller.sidebar.outlineView.selectedRowIndexes, IndexSet(integer: controller.sidebar.row(of: id)),
                               "\(what()): window \(index + 1) selects exactly the selected node's row", file: file, line: line)
            }
        }
    }

    /// Four temporary tabs and two kept ones in the window's space, the first four loaded.
    private func makePages() async throws -> [NodeID] {
        var ids: [NodeID] = []
        var commands: [Command] = []
        for index in 0..<6 {
            let id = NodeID()
            let container: Container = index < 4 ? .temporary(window.spaceID) : .kept(window.profileID)
            commands.append(.openTab(id: id, url: server.url("/page/split-\(index)"), title: "Split \(index)", at: Location(container)))
            ids.append(id)
        }
        try browser.tryPerform(commands)
        for id in ids.prefix(4) {
            window.select(node: id)
            try await wait("a page to load", timeout: 30) {
                guard let tab = self.browser.liveTabs[id] else { return false }
                return !tab.isLoading && tab.committedNavigationCount > 0
            }
        }
        return ids
    }

    // MARK: Characterization

    func testAddingRemovingAndClosingPanesDrawsWhatAFullRedrawDraws() async throws {
        let ids = try await makePages()
        let second = browser.openWindow(space: window.spaceID)
        second.window?.setContentSize(NSSize(width: 1400, height: 900))
        window.select(node: ids[0])
        for count in 2...4 {
            window.openSplitView(with: ids[count - 1])
            XCTAssertEqual(state.splitViews[window.spaceID]?.members, Array(ids.prefix(count)))
            XCTAssertEqual(window.shownSplit?.members, Array(ids.prefix(count)), "\(count) panes are on screen")
            XCTAssertEqual(window.selectedNodeID, ids[count - 1], "the added page has the focus")
            assertMatchesAFullRedraw("adding pane \(count)")
        }
        window.removeFromSplitView(ids[1])
        assertMatchesAFullRedraw("removing a pane that does not have the focus")
        XCTAssertEqual(window.shownSplit?.members, [ids[0], ids[2], ids[3]])
        window.removeFromSplitView(ids[3])
        assertMatchesAFullRedraw("removing the focused pane")
        XCTAssertEqual(window.shownSplit?.members, [ids[0], ids[2]])
        window.openSplitView(with: ids[4])
        assertMatchesAFullRedraw("adding a closed kept tab")
        window.movePane(ids[4], by: -1)
        assertMatchesAFullRedraw("moving a pane")
        window.closeSplitView()
        XCTAssertNil(window.shownSplit)
        assertMatchesAFullRedraw("closing the split")
        window.select(node: ids[0])
        window.openSplitView(with: ids[1])
        window.swapSplitSides()
        assertMatchesAFullRedraw("swapping the sides")
        window.openSplitView()
        let chooser = try XCTUnwrap(window.commandBar)
        chooser.setQuery(server.url("/page/added").absoluteString)
        chooser.performRawInput()
        XCTAssertEqual(window.shownSplit?.members.count, 3)
        assertMatchesAFullRedraw("adding a new tab")
        window.removeFromSplitView(try XCTUnwrap(window.selectedNodeID))
        assertMatchesAFullRedraw("removing the new tab's pane")
        // The pages of a split live in one window; the other one on the space shows the same split in its rows.
        XCTAssertEqual(second.splitPosition(of: ids[1]), window.splitPosition(of: ids[1]))
        second.close()
    }

    // MARK: Random journeys

    func testRandomSplitJourneysDrawWhatAFullRedrawDraws() async throws {
        let ids = try await makePages()
        let home = window.spaceID
        let away = SpaceID()
        try browser.tryPerform([.createSpace(id: away, profileID: window.profileID, name: "Away")])
        let seeds = journeySeedCount(of: 30, variable: "LOON_SPLIT_SEEDS")
        let started = ContinuousClock.now
        for seed in 0..<seeds {
            // A seed takes 10 to 20 s, so all thirty run past scripts/test.sh's ten minutes without output, which
            // it ends as a hang; a line per seed shows the run is moving and how far it got.
            print("SplitChangeTests: seed \(seed + 1) of \(seeds), \(started.duration(to: .now).formatted(.units(allowed: [.seconds]))) in")
            var random = SplitMix64(seed: UInt64(seed) &* 7919 &+ 3)
            if state.splitViews[home] != nil { window.closeSplitView() }
            for other in browser.windows where other !== window { other.close() }
            window.select(node: ids[0])
            for step in 0..<50 {
                let what = takeRandomStep(&random, ids: ids, away: away)
                assertMatchesAFullRedraw("seed \(seed) step \(step) (\(what))")
                try await Task.sleep(for: .milliseconds(2))
                if window.spaceID != home { window.show(space: home) }
            }
        }
    }

    private func leaves() -> [NodeID] {
        state.nodes.values.filter { $0.kind != .folder && $0.container.spaceID == window.spaceID && window.sidebar.row(of: $0.id) >= 0 }
            .map(\.id).sorted { $0.description < $1.description }
    }

    private func takeRandomStep(_ random: inout SplitMix64, ids: [NodeID], away: SpaceID) -> String {
        switch random.next(10) {
        case 0:
            guard window.selectedTab != nil, let other = random.pick(leaves().filter { $0 != window.selectedNodeID }) else { return "split nothing" }
            window.openSplitView(with: other)
            return "split with \(other)"
        case 1:
            guard window.shownSplit != nil else { return "add to no split" }
            // A confirmed choice mutates synchronously; reuse loaded fixtures for long random walks.
            window.openSplitView()
            guard let bar = window.commandBar, bar.isOpen else { return "no room for a pane" }
            if bar.results.isEmpty {
                bar.setQuery(server.url("/page/added").absoluteString)
                bar.performRawInput()
            } else {
                bar.moveSelection(by: 1)
                bar.activateSelection()
            }
            return "add the chosen pane"
        case 2:
            guard let split = state.splitViews[window.spaceID], let id = random.pick(split.members) else { return "remove no pane" }
            window.removeFromSplitView(id)
            return "remove pane \(id)"
        case 3:
            window.closeSplitView()
            return "close the split"
        case 4:
            guard let id = random.pick(leaves()) else { return "select nothing" }
            window.select(node: id)
            return "select \(id)"
        case 5:
            guard let id = window.selectedNodeID else { return "reselect nothing" }
            window.select(node: id)
            return "select the selected \(id)"
        case 6:
            window.newTab()
            return "new tab"
        case 7:
            let closable = leaves().filter { !ids.contains($0) }
            guard let id = random.pick(closable) else { return "close nothing" }
            window.closeNode(id)
            return "close \(id)"
        case 8:
            let home = window.spaceID
            window.show(space: away)
            window.show(space: home)
            return "switch space and back"
        default:
            if browser.windows.count < 3 {
                let other = browser.openWindow(space: window.spaceID)
                other.window?.setContentSize(NSSize(width: 1400, height: 900))
                return "open a second window"
            }
            return "enough windows"
        }
    }

    // MARK: Narrower windows

    /// A window made too narrow for the split on screen shows the focused page alone with the notice, without
    /// laying the panes out below their minimums; made wide again it shows the split with the same shares.
    func testAWindowTooNarrowForItsSplitShowsTheFocusedPageAndWideningBringsTheSplitBack() async throws {
        let ids = try await makePages()
        window.select(node: ids[0])
        window.openSplitView(with: ids[1])
        window.openSplitView(with: ids[2])
        layout(window)
        let split = try XCTUnwrap(window.shownSplit)
        XCTAssertEqual(split.members, Array(ids.prefix(3)))
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.maxSize = NSSize(width: 900, height: 2000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 880, height: 900), display: false)
        layout(window)
        XCTAssertFalse(window.pageArea.isSplit, "too narrow for three: the focused page alone")
        XCTAssertTrue(window.content.shownTab?.nodeID == ids[2])
        XCTAssertTrue(window.sidebar.noticeView.text?.hasPrefix(BrowserWindowController.tooNarrowNoticeStart) ?? false)
        XCTAssertTrue(window.sidebar.noticeView.text?.contains("all 3 pages") ?? false)
        nsWindow.maxSize = NSSize(width: 10_000, height: 10_000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 1500, height: 900), display: false)
        layout(window)
        XCTAssertTrue(window.pageArea.isSplit, "wide enough again, the split is back")
        XCTAssertEqual(window.shownSplit, split, "with the same pages and shares")
        XCTAssertEqual(window.pageArea.panes.map { $0.shownTab?.nodeID }, Array(ids.prefix(3)))
    }

    // MARK: Counts

    private func counting(_ action: () -> Void) -> [String: Int] {
        var counts: [String: Int] = [:]
        FlowTrace.sink = { event in if event.kind == .end { counts[event.name, default: 0] += 1 } }
        defer { FlowTrace.sink = nil }
        action()
        return counts
    }

    /// Selecting the page a window shows is a no-op only while the store's selection is that page too.
    func testSelectingTheShownPageAfterAnotherWindowMovedTheSelectionShowsItAgain() async throws {
        let ids = try await makePages()
        window.select(node: ids[0])
        let second = browser.openWindow(space: window.spaceID)
        second.select(node: ids[1])
        XCTAssertEqual(state.spaces[window.spaceID]?.selectedNodeID, ids[1])
        let again = counting { window.select(node: ids[0], activate: false) }
        XCTAssertEqual(again["ShowPages", default: 0], 1, "the window shows its page again: \(again)")
        XCTAssertEqual(again["StoreCommit", default: 0], 0, "without activating, nothing is committed")
        second.close()
    }

    func testAPaneAddCommitsOnceAndSelectingTheShownPageDoesNothing() async throws {
        let ids = try await makePages()
        window.select(node: ids[0])
        window.openSplitView(with: ids[1])
        layout(window)
        let add = counting { window.openSplitView(with: ids[2]) }
        XCTAssertEqual(add["StoreCommit", default: 0], 1, "one commit for a pane add: \(add)")
        XCTAssertLessThanOrEqual(add["SidebarReload", default: 0], 1, "\(add)")
        XCTAssertEqual(window.shownSplit?.members, Array(ids.prefix(3)))
        layout(window)
        let again = counting { window.select(node: ids[2]) }
        XCTAssertEqual(again["StoreCommit", default: 0], 0, "\(again)")
        XCTAssertEqual(again["SidebarReload", default: 0], 0, "\(again)")
        XCTAssertEqual(again["ShowPages", default: 0], 0, "\(again)")
        assertMatchesAFullRedraw("after selecting the shown page")
    }

    /// LOON-1080: closing the focused pane froze the window for 40 to 50 ms, measured alone, because it redrew the
    /// whole window and then showed the pages again for the page taking the keyboard.
    func testRemovingTheFocusedPaneShowsThePagesOnceWithoutRedrawingTheWindow() async throws {
        let ids = try await makePages()
        window.select(node: ids[0])
        window.openSplitView(with: ids[1])
        window.openSplitView(with: ids[2])
        layout(window)
        let remove = counting { window.removeFromSplitView(ids[2]) }
        XCTAssertEqual(remove["StoreCommit", default: 0], 1, "\(remove)")
        XCTAssertEqual(remove["ShowPages", default: 0], 1, "\(remove)")
        XCTAssertEqual(remove["WindowSync", default: 0], 0, "\(remove)")
        XCTAssertLessThanOrEqual(remove["SidebarReload", default: 0], 1, "\(remove)")
        XCTAssertEqual(window.selectedNodeID, ids[1], "the next page takes the keyboard")
        assertMatchesAFullRedraw("removing the focused pane")
    }

    /// An untouched blank page in a split stays when the focused pane leaves it, whether it takes the keyboard or
    /// stays beside it: the person is still in the split. The page leaving is still on screen as the next is selected.
    func testABlankPageStaysInTheSplitWhenTheFocusedPaneLeaves() async throws {
        let ids = try await makePages()
        window.select(node: ids[0])
        let blank = try XCTUnwrap(window.newTab(activate: false)).nodeID
        window.openSplitView(with: blank)
        window.openSplitView(with: ids[1])
        window.openSplitView(with: ids[2])
        window.select(node: ids[1])
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, [ids[0], blank, ids[1], ids[2]])
        window.removeFromSplitView(ids[1])
        XCTAssertNotNil(state.nodes[blank], "a blank page beside the next one stays")
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, [ids[0], blank, ids[2]])
        XCTAssertEqual(window.selectedNodeID, ids[2])
        assertMatchesAFullRedraw("removing the focused pane beside a blank one")
        window.removeFromSplitView(ids[2])
        XCTAssertNotNil(state.nodes[blank], "a blank page taking the keyboard stays")
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, [ids[0], blank])
        XCTAssertEqual(window.selectedNodeID, blank)
        assertMatchesAFullRedraw("removing the focused pane before a blank one")
    }
}
