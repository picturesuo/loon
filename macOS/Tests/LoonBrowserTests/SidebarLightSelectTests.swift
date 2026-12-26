// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// A tab switch restates only the rows and tiles whose state it changes instead of reloading the whole
/// sidebar. Whatever it leaves on screen must be exactly what a full reload draws: every row's title, its
/// selection, its title color, its icon's dimming, its badge, its spinner and its close button, and every
/// favorite tile's state. Hidden window.
@MainActor
final class SidebarLightSelectTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var sidebar: SidebarViewController { window.sidebar }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    override func setUp() async throws {
        try await super.setUp()
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        layout()
    }

    /// Fails when the rows and tiles drawn now differ from what an immediate full reload draws, or when the
    /// selected node's visible row is not the one selected row.
    private func assertMatchesAFullReload(_ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        layout()
        let rows = sidebar.rowStates(), tiles = sidebar.favoritesGrid.tileStates()
        if let id = window.selectedNodeID {
            let row = sidebar.row(of: id)
            if row >= 0 {
                XCTAssertEqual(sidebar.outlineView.selectedRowIndexes, IndexSet(integer: row),
                               "\(what()): exactly the selected node's row is selected", file: file, line: line)
            }
        }
        // The sidebar's own reload keeps the rows that stay; the outline's makes every row again.
        sidebar.outlineView.reloadData()
        sidebar.reload()
        layout()
        let reloadedRows = sidebar.rowStates(), reloadedTiles = sidebar.favoritesGrid.tileStates()
        if rows != reloadedRows {
            XCTFail("\(what()): rows differ from a full reload:\n\(Self.difference(rows, reloadedRows))", file: file, line: line)
        }
        if tiles != reloadedTiles {
            XCTFail("\(what()): tiles differ from a full reload:\n\(Self.difference(tiles, reloadedTiles))", file: file, line: line)
        }
    }

    private static func difference<T: Equatable>(_ shown: [T], _ reloaded: [T]) -> String {
        var lines: [String] = []
        if shown.count != reloaded.count { lines.append("count \(shown.count) shown, \(reloaded.count) after reload") }
        for index in 0..<max(shown.count, reloaded.count) {
            let a = index < shown.count ? "\(shown[index])" : "-"
            let b = index < reloaded.count ? "\(reloaded[index])" : "-"
            if a != b { lines.append("[\(index)] shown:    \(a)\n[\(index)] reloaded: \(b)") }
        }
        return lines.joined(separator: "\n")
    }

    private func waitUntilLoaded(_ id: NodeID) async throws {
        try await wait("a page to load", timeout: 30) {
            guard let tab = self.browser.liveTabs[id] else { return false }
            return !tab.isLoading && tab.committedNavigationCount > 0
        }
    }

    // MARK: A small library

    struct Library {
        var space: SpaceID
        var temporary: [NodeID] = []
        var kept: [NodeID] = []
        var folders: [NodeID] = []
        var inFolders: [NodeID] = []
        var favorites: [NodeID] = []
    }

    /// In a new space of the window's profile: four temporary tabs, two kept tabs at the top, a folder with
    /// two kept tabs and a subfolder with two more; and, once per profile, three favorites. None is loaded.
    private func makeLibrary(name: String, favorites: Bool) throws -> Library {
        let space = SpaceID()
        var library = Library(space: space)
        var commands: [Command] = [.createSpace(id: space, profileID: window.profileID, name: name)]
        func tab(_ path: String, at location: Location) -> NodeID {
            let id = NodeID()
            commands.append(.openTab(id: id, url: server.url("/page/\(name.lowercased())-\(path)"), title: "\(name) \(path)", at: location))
            return id
        }
        for index in 0..<4 { library.temporary.append(tab("open-\(index)", at: Location(.temporary(space)))) }
        for index in 0..<2 { library.kept.append(tab("kept-\(index)", at: Location(.kept(window.profileID)))) }
        let folder = NodeID(), subfolder = NodeID()
        commands.append(.createFolder(id: folder, title: "\(name) folder", at: Location(.kept(window.profileID))))
        commands.append(.createFolder(id: subfolder, title: "\(name) subfolder", at: Location(.kept(window.profileID), parent: folder)))
        library.folders = [folder, subfolder]
        for index in 0..<2 { library.inFolders.append(tab("folder-\(index)", at: Location(.kept(window.profileID), parent: folder))) }
        for index in 0..<2 { library.inFolders.append(tab("subfolder-\(index)", at: Location(.kept(window.profileID), parent: subfolder))) }
        if favorites {
            for index in 0..<3 { library.favorites.append(tab("favorite-\(index)", at: Location(.favorites(window.profileID)))) }
        }
        commands.append(.setFolderExpanded(folder, true))
        commands.append(.setFolderExpanded(subfolder, true))
        try browser.tryPerform(commands)
        window.show(space: space)
        layout()
        return library
    }

    // MARK: Characterization

    func testSelectingEachKindOfRowDrawsWhatAFullReloadDraws() async throws {
        let library = try makeLibrary(name: "Kinds", favorites: true)
        let first = library.temporary[0], second = library.temporary[1], third = library.temporary[2]
        window.select(node: first)
        try await waitUntilLoaded(first)
        window.select(node: second)
        try await waitUntilLoaded(second)
        assertMatchesAFullReload("a loaded tab")
        window.select(node: first)
        assertMatchesAFullReload("another loaded tab")

        window.select(node: library.kept[0])
        assertMatchesAFullReload("a closed kept tab")
        XCTAssertEqual(window.selectedNodeID, library.kept[0])

        window.select(node: library.inFolders[3])
        assertMatchesAFullReload("a tab inside a subfolder")

        window.select(node: library.favorites[0])
        assertMatchesAFullReload("a favorite tile")
        window.select(node: library.favorites[1])
        assertMatchesAFullReload("another favorite tile")

        // A split of the first two tabs, then a tab outside it, then its pages from outside and inside.
        window.select(node: first)
        window.openSplitView(with: second)
        XCTAssertEqual(state.splitViews[library.space]?.members, [first, second])
        assertMatchesAFullReload("opening a split")
        window.select(node: third)
        assertMatchesAFullReload("a tab outside the split")
        window.select(node: second)
        assertMatchesAFullReload("a split page from outside the split")
        window.select(node: first)
        assertMatchesAFullReload("the other split page from inside the split")
        window.closeSplitView()
        assertMatchesAFullReload("closing the split")

        window.newTab()
        let blank = try XCTUnwrap(window.selectedNodeID)
        XCTAssertTrue(BrowserTab.isBlankURL(state.nodes[blank]?.url))
        assertMatchesAFullReload("a new blank tab")
        window.select(node: second)
        XCTAssertNil(state.nodes[blank], "leaving an untouched blank tab removes it")
        assertMatchesAFullReload("a tab while an untouched blank tab was selected")
    }

    /// Found by a random journey: with the list scrolled 0.5 pt past the kept tree's unprinted drop target (its
    /// first row), the rows shown counted that row and a full reload's did not, though it was out of sight in both.
    func testATabAtTheListsEndDrawsWhatAFullReloadDrawsWithTheFirstRowJustOutOfSight() throws {
        let library = try makeLibrary(name: "End", favorites: true)
        let last = NodeID()
        try browser.tryPerform([.openTab(id: last, url: server.url("/page/end-last"), title: "End last", at: Location(.temporary(library.space)))])
        sidebar.reload()
        layout()
        let outline = sidebar.outlineView
        let clip = try XCTUnwrap(outline.enclosingScrollView?.contentView)
        let past = outline.rect(ofRow: 0).maxY + 0.5
        let size = try XCTUnwrap(window.window?.contentView?.frame.size)
        window.window?.setContentSize(NSSize(width: size.width, height: size.height + outline.frame.height - clip.bounds.height - past))
        layout()
        window.select(node: library.temporary[0])
        outline.scrollRowToVisible(0)
        layout()
        XCTAssertEqual(outline.visibleRect.minY, 0, "the list starts at its top, the first row in sight")

        window.select(node: last)
        layout()
        XCTAssertEqual(outline.visibleRect.minY, past, "showing the last tab scrolls the list 0.5 pt past its first row")
        assertMatchesAFullReload("a tab at the list's end")
    }

    // MARK: Random journeys

    /// How long one journey (one seed's 60 steps in its own space) may take: several times the 5 to 21 seconds
    /// one took on a heavily loaded machine. Past it the test fails and stops, naming the seed and the step,
    /// instead of running on. Counted like `wait`'s timeouts, in time the Mac is awake: a Mac that sleeps under
    /// a run spends none of it. The check runs between steps, so it cannot end a step that never returns.
    private static let journeyLimit: Duration = .seconds(120)

    func testRandomJourneysDrawWhatAFullReloadDraws() async throws {
        let home = window.spaceID
        let seeds = journeySeedCount(of: 30, variable: "LOON_SIDEBAR_SEEDS")
        let clock = SuspendingClock()
        for seed in 0..<seeds {
            let began = clock.now
            var random = SplitMix64(seed: UInt64(seed) &* 0x9E37_79B9 &+ 17)
            let library = try makeLibrary(name: "Seed\(seed)", favorites: seed == 0)
            let space = library.space
            for step in 0..<60 {
                let what = try await takeRandomStep(&random, in: space)
                assertMatchesAFullReload("seed \(seed) step \(step) (\(what))")
                let taken = began.duration(to: clock.now)
                guard taken <= Self.journeyLimit else {
                    XCTFail("seed \(seed) step \(step) (\(what)): the journey has taken \(taken.components.seconds) s of "
                            + "awake time, over its limit of \(Self.journeyLimit.components.seconds) s; stopped here")
                    return
                }
                // Lets loads progress, so their own row updates interleave with the steps.
                try await Task.sleep(for: .milliseconds(2))
                if window.spaceID != space { window.show(space: space) }
            }
            if state.splitViews[space] != nil { window.closeSplitView() }
            window.show(space: home)
            // The kept items outlive the space, so each journey starts without the last one's.
            let kept = state.children(of: .kept(window.profileID)).map { Command.deleteNode($0.id, discardKeptItems: true) }
            try browser.tryPerform([.deleteSpace(space)] + kept)
        }
    }

    /// The tabs and web apps of the window's space with a visible row, and the profile's favorites.
    private func visibleLeaves() -> [NodeID] {
        let rows = spaceNodes(window.spaceID).filter { $0.kind != .folder && sidebar.row(of: $0.id) >= 0 }.map(\.id)
        return rows + sidebar.favoritesGrid.tiles.map(\.nodeID)
    }

    /// The profile's kept tree, each folder before what it holds, then the space's tabs. A step picks from this by index,
    /// so the order must be the same on every run for a seed to replay its journey; node IDs are new on each run.
    private func spaceNodes(_ space: SpaceID) -> [Node] {
        func listed(_ container: Container, in folder: NodeID? = nil) -> [Node] {
            state.children(of: container, parent: folder).flatMap { [$0] + listed(container, in: $0.id) }
        }
        return listed(.kept(window.profileID)) + listed(.temporary(space))
    }

    private func takeRandomStep(_ random: inout SplitMix64, in space: SpaceID) async throws -> String {
        let nodes = spaceNodes(space)
        let tabs = nodes.filter { $0.kind == .tab }
        let folders = nodes.filter { $0.kind == .folder }
        switch random.next(9) {
        case 0:
            guard let id = random.pick(visibleLeaves()) else { return "select nothing" }
            window.select(node: id)
            return "select \(state.nodes[id]?.title ?? "?")"
        case 1:
            window.newTab()
            return "new blank tab"
        case 2:
            guard tabs.count > 2, let node = random.pick(tabs) else { return "close nothing" }
            window.closeNode(node.id)
            return "close \(node.title)"
        case 3:
            guard let node = random.pick(tabs) else { return "keep nothing" }
            if node.isKept {
                try browser.tryPerform([.unkeepTab(node.id, into: space)])
                return "unkeep \(node.title)"
            }
            try browser.tryPerform([.keepTab(node.id)])
            return "keep \(node.title)"
        case 4:
            guard let node = random.pick(nodes) else { return "move nothing" }
            var places = [Location(.kept(window.profileID), index: random.next(4))]
            for folder in folders where !state.isSelfOrAncestor(node.id, of: folder.id) {
                places.append(Location(.kept(window.profileID), parent: folder.id, index: random.next(3)))
            }
            if node.kind == .tab { places.append(Location(.temporary(space), index: random.next(4))) }
            guard let place = random.pick(places) else { return "move nowhere" }
            do {
                try browser.tryPerform([.move([node.id], to: place)])
            } catch {
                return "move \(node.title) refused: \(error)"
            }
            return "move \(node.title)"
        case 5:
            guard let folder = random.pick(folders) else { return "toggle no folder" }
            window.setFolder(folder.id, expanded: !folder.isExpanded)
            return "\(folder.isExpanded ? "collapse" : "expand") \(folder.title)"
        case 6:
            guard window.selectedTab != nil, let other = random.pick(tabs.filter { $0.id != window.selectedNodeID }) else {
                return "split nothing"
            }
            window.openSplitView(with: other.id)
            return "split with \(other.title)"
        case 7:
            window.closeSplitView()
            return "close the split"
        default:
            let home = try XCTUnwrap(state.spaces.values.first { $0.profileID == window.profileID && $0.id != space })
            window.show(space: home.id)
            window.show(space: space)
            return "switch space and back"
        }
    }

    // MARK: Two windows

    /// Fails when `other`'s rows and tiles differ from what redrawing it now draws.
    private func assertMatchesARedraw(_ other: BrowserWindowController, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        other.window?.contentView?.layoutSubtreeIfNeeded()
        let rows = other.sidebar.rowStates(), tiles = other.sidebar.favoritesGrid.tileStates()
        other.syncWithState()
        other.window?.contentView?.layoutSubtreeIfNeeded()
        let redrawnRows = other.sidebar.rowStates(), redrawnTiles = other.sidebar.favoritesGrid.tileStates()
        if rows != redrawnRows {
            XCTFail("\(what): the other window's rows differ from a redraw:\n\(Self.difference(rows, redrawnRows))", file: file, line: line)
        }
        if tiles != redrawnTiles {
            XCTFail("\(what): the other window's tiles differ from a redraw:\n\(Self.difference(tiles, redrawnTiles))", file: file, line: line)
        }
    }

    /// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: a window
    /// showing nothing a change reached is not redrawn. One that shows it is, also when the change was made without
    /// a redraw and only a later one, which does not reach that window, asks for it.
    func testAWindowRedrawsOnlyForAChangeInWhatItShows() async throws {
        let home = window.spaceID
        let library = try makeLibrary(name: "Work", favorites: true)
        let other = browser.openWindow(space: home)
        /// How many times the other window redrew for `change`.
        func redraws(_ change: () throws -> Void) rethrows -> Int {
            let before = other.syncCount
            try change()
            return other.syncCount - before
        }
        let first = library.temporary[0], second = library.temporary[1]
        window.select(node: first)
        XCTAssertEqual(redraws { browser.perform([.setCustomTitle(first, "Plan")], in: window) }, 0, "a tab renamed in the first window's space")
        XCTAssertEqual(redraws { window.newTab(url: server.url("/page/work-new")) }, 0, "a tab opened there")
        XCTAssertEqual(redraws { window.closeNode(second) }, 0, "a tab closed there")
        XCTAssertEqual(redraws { window.show(space: home); window.show(space: library.space) }, 0, "the first window visiting the space")

        XCTAssertEqual(redraws { browser.perform([.keepTab(first)], in: window) }, 1, "a tab kept, which every space of the profile lists")
        XCTAssertGreaterThanOrEqual(other.sidebar.row(of: first), 0)
        XCTAssertEqual(redraws { browser.perform([.renameSpace(library.space, name: "Job")], in: window) }, 1, "a space renamed")

        let quiet = NodeID()
        XCTAssertEqual(redraws {
            browser.perform([.openTab(id: quiet, url: server.url("/page/quiet"), title: "Quiet", at: Location(.temporary(home)))],
                            in: window, refresh: false)
        }, 0, "a tab opened in its space without a redraw")
        XCTAssertLessThan(other.sidebar.row(of: quiet), 0)
        XCTAssertEqual(redraws { window.closeNode(library.temporary[2]) }, 1, "the next change, though it is in the first window's space")
        XCTAssertGreaterThanOrEqual(other.sidebar.row(of: quiet), 0, "draws that tab's row")

        other.showCommandBar(nil)
        XCTAssertEqual(redraws { window.closeNode(library.temporary[3]) }, 1, "its open launcher lists the tabs of every space")
        assertMatchesARedraw(other, "after all of them")
        other.close()
    }

    /// Whatever the first window does, a second one on another space of the profile, redrawn only for the changes that
    /// reach it, shows what a redraw would show. The kept items and favorites are in both.
    func testRandomJourneysLeaveAWindowOnAnotherSpaceAsARedrawDrawsIt() async throws {
        let other = browser.openWindow(space: window.spaceID)
        // With a page of its own it opens no launcher, which every change redraws.
        _ = try XCTUnwrap(other.newTab(url: server.url("/page/beside")))
        var untouched = 0
        for seed in 0..<journeySeedCount(of: 5) {
            var random = SplitMix64(seed: UInt64(seed) &* 0x9E37_79B9 &+ 41)
            let space = try makeLibrary(name: "Beside\(seed)", favorites: seed == 0).space
            for step in 0..<60 {
                let redrawn = other.syncCount
                let what = try await takeRandomStep(&random, in: space)
                if other.syncCount == redrawn { untouched += 1 }
                assertMatchesARedraw(other, "seed \(seed) step \(step) (\(what))")
                // Lets loads progress, so their own row updates interleave with the steps.
                try await Task.sleep(for: .milliseconds(2))
            }
            window.closeSplitView()
        }
        XCTAssertGreaterThan(untouched, 0, "some steps left the other window alone")
        other.close()
    }

    /// A kept page closes with the window showing it, and its row in another window says so at once. It read as open
    /// until the next change redrew every window.
    func testAKeptPageThatClosesWithItsWindowReadsAsClosedInTheOther() async throws {
        let library = try makeLibrary(name: "Closing", favorites: false)
        let other = browser.openWindow(space: library.space)
        let kept = library.kept[0]
        other.select(node: kept)
        try await waitUntilLoaded(kept)
        assertMatchesAFullReload("a kept page loaded in the other window")
        other.close()
        XCTAssertNil(browser.liveTabs[kept])
        assertMatchesAFullReload("the page gone with its window")
    }

    /// A second window on the space lists the same pages: a page loading in the first window, and a blank tab
    /// the first window removes on leaving it, show there at once, as a full redraw of it would.
    func testASecondWindowOnTheSpaceFollowsLoadsAndRemovedBlankTabs() async throws {
        let library = try makeLibrary(name: "Two", favorites: true)
        let second = browser.openWindow(space: library.space)
        let first = library.temporary[0]
        window.select(node: first)
        try await waitUntilLoaded(first)
        assertMatchesARedraw(second, "a page loaded in the first window")
        window.select(node: library.favorites[0])
        try await waitUntilLoaded(library.favorites[0])
        assertMatchesARedraw(second, "a favorite loaded in the first window")
        window.newTab()
        let blank = try XCTUnwrap(window.selectedNodeID)
        second.syncWithState()
        window.select(node: first)
        XCTAssertNil(state.nodes[blank])
        assertMatchesARedraw(second, "a blank tab the first window removed")
        second.close()
    }

    /// Another window on the space shows a live page's title in its row as soon as the page has it.
    /// (Pinned as known defect D11 until the page's changes reached the other windows.)
    func testAnotherWindowsRowShowsALivePagesTitle() async throws {
        let other = browser.openWindow(space: window.spaceID)
        let tab = try await openTab("/page/one", title: "Page one")
        try await wait("the title recorded") { self.browser.state.nodes[tab.nodeID]?.title == "Page one" }
        other.window?.layoutIfNeeded()
        let row = other.sidebar.row(of: tab.nodeID)
        XCTAssertGreaterThanOrEqual(row, 0, "the other window lists the tab")
        let cell = try XCTUnwrap(other.sidebar.outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView,
                                 "the other window shows the row")
        XCTAssertEqual(cell.titleLabel.stringValue, "Page one", "the other window's row shows the page's title")
    }

    // MARK: Reloads

    func testASwitchBetweenLoadedTabsDoesNotReloadTheOutline() async throws {
        let library = try makeLibrary(name: "Count", favorites: false)
        let first = library.temporary[0], second = library.temporary[1]
        window.select(node: first)
        try await waitUntilLoaded(first)
        window.select(node: second)
        try await waitUntilLoaded(second)
        layout()
        let before = sidebar.outlineView.reloadDataCount
        window.select(node: first)
        window.select(node: second)
        layout()
        XCTAssertEqual(sidebar.outlineView.reloadDataCount, before, "a plain switch restates its rows only")

        window.newTab()
        let blank = try XCTUnwrap(window.selectedNodeID)
        let withBlank = sidebar.reloadCount
        window.select(node: first)
        XCTAssertNil(state.nodes[blank])
        XCTAssertGreaterThan(sidebar.reloadCount, withBlank, "removing the blank tab's row reloads the sidebar")
        assertMatchesAFullReload("after the blank tab's row went")
    }

    /// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: a tab
    /// choice moves no row, so it checks none of the library's rows against the outline. Rows that did change,
    /// with their redraw skipped, are still found by the next restating of rows.
    func testATabChoiceChecksNoRowsUntilTheLibrarysRowsChange() async throws {
        let library = try makeLibrary(name: "Count", favorites: false)
        let first = library.temporary[0], second = library.temporary[1]
        window.select(node: first)
        try await waitUntilLoaded(first)
        window.select(node: second)
        try await waitUntilLoaded(second)
        // The first restating of rows since the library's rows last changed checks them, once.
        window.select(node: first)
        var checked = sidebar.nodesChecked
        window.select(node: library.kept[0])
        window.select(node: second)
        window.select(node: first)
        XCTAssertEqual(sidebar.nodesChecked, checked, "choosing a kept tab, a tab and a tab again checked no rows")

        browser.perform([.setSplitView(library.space, SplitView(leading: first, trailing: second))], in: window)
        layout()
        XCTAssertEqual(sidebar.splitRow?.members, [first, second], "the two tabs share one row")
        window.select(node: second)
        checked = sidebar.nodesChecked
        window.select(node: first)
        XCTAssertEqual(sidebar.nodesChecked, checked, "the rows as the split left them are confirmed too")
        let reloads = sidebar.reloadCount
        // Ends the split in the store without a redraw of the window, then restates the rows of its pages.
        window.closeSplitView()
        XCTAssertGreaterThan(sidebar.nodesChecked, checked, "the library has other rows, so they are checked")
        XCTAssertGreaterThan(sidebar.reloadCount, reloads, "which finds the outline behind and reloads it")
        XCTAssertNil(sidebar.splitRow)
        assertMatchesAFullReload("after the split ended")
    }
}
