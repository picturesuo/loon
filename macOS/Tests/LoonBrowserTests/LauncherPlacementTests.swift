// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// Where the launcher sits in the real window, hidden. Intent: as in Arc's ⌘T bar (the approved plan to match
/// it, with its answer "in the middle of the window, sidebar or not"), the card is 765 pt wide and centered on
/// the whole window at every sidebar width and with the sidebar hidden, its top 34.5 % down the window; it
/// stays there while the divider moves, the sidebar hides and shows and the window is resized, keeps its top
/// while its list grows and shrinks, and never reaches past the bottom of a short window.
@MainActor
final class LauncherPlacementTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var bar: CommandBarController { window.commandBar! }

    func layout() {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func commandT(file: StaticString = #filePath, line: UInt = #line) throws {
        try performMenu("File", "New Tab", file: file, line: line)
        XCTAssertEqual(window.commandBar?.isOpen, true, file: file, line: line)
        layout()
    }

    /// A view's frame in the window's content, measured from its top left, as `LauncherLayout` measures.
    func frame(of view: NSView) -> CGRect {
        let overlay = bar.overlay
        let rect = overlay.convert(view.bounds, from: view)
        return CGRect(x: rect.minX, y: overlay.isFlipped ? rect.minY : overlay.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    var card: CGRect { frame(of: bar.overlay.card) }
    var pageArea: CGRect { frame(of: window.pageArea.view) }
    /// The window's content the card is centered on, sidebar included.
    var content: CGSize { bar.overlay.bounds.size }

    func setSidebar(_ width: Double) throws {
        var settings = try XCTUnwrap(state.spaces[window.spaceID]).settings
        settings.sidebarWidth = width
        try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
        layout()
    }

    func dragDivider(to width: CGFloat) {
        window.splitController.splitView.setPosition(width, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        layout()
    }

    /// The card is where the pure layout puts it for the window as it measures now, and inside the window.
    func assertPlacedByTheLayout(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let panes = window.pageArea.panes
        let expected = LauncherLayout.placement(
            contentSize: content, paneFrames: panes.map { frame(of: $0.view) },
            focusedPane: window.shownSplit == nil ? nil : panes.firstIndex { $0.isFocusedPane })
        XCTAssertEqual(bar.placement, expected, "\(what): the controller asked the layout with the window's measurements", file: file, line: line)
        let card = self.card
        XCTAssertEqual(card.minX, expected.frame.minX, accuracy: 0.01, "\(what): left edge", file: file, line: line)
        XCTAssertEqual(card.minY, expected.frame.minY, accuracy: 0.01, "\(what): top", file: file, line: line)
        XCTAssertEqual(card.width, expected.frame.width, accuracy: 0.01, "\(what): width", file: file, line: line)
        XCTAssertLessThanOrEqual(card.maxY, expected.frame.maxY + 0.01, "\(what): no taller than its room", file: file, line: line)
        XCTAssertEqual(card.midX, content.width / 2, accuracy: 0.5, "\(what): centered on the window", file: file, line: line)
    }

    // MARK: On the window

    func testTheCardIsCenteredOnTheWindowAtEverySidebarWidth() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        for width in [180.0, 220, 260, 320] {
            try setSidebar(width)
            try commandT()
            XCTAssertEqual(pageArea.minX, window.sidebarWidth, accuracy: 1.5, "the page area starts where the sidebar ends")
            XCTAssertEqual(card.midX, content.width / 2, accuracy: 0.5, "sidebar \(width): in the middle of the window")
            XCTAssertEqual(card.width, 765, accuracy: 0.01, "Arc's width")
            XCTAssertEqual(card.minY, (content.height * 0.345).rounded(), accuracy: 0.01, "34.5 % down the window")
            assertPlacedByTheLayout("sidebar \(width)")
            XCTAssertNil(bar.placement?.targetPane, "one page is no split")
            bar.close(restoringFocus: true)
        }
    }

    func testAHiddenSidebarLeavesTheCardWhereItWas() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        try commandT()
        let shown = card
        bar.close(restoringFocus: true)
        window.sidebarItem.isCollapsed = true
        layout()
        try commandT()
        XCTAssertEqual(card, shown, "the same frame with the sidebar hidden as shown")
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the launcher leaves a hidden sidebar hidden")
        assertPlacedByTheLayout("hidden sidebar")
    }

    func testTheCardStaysCenteredAsTheSidebarAndTheWindowChangeWhileOpen() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        try setSidebar(260)
        try commandT()
        bar.setQuery("pa")
        let field = bar.overlay.field
        func assertStillOpen(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(bar.isOpen, "\(what): the launcher stays open", file: file, line: line)
            XCTAssertEqual(bar.query, "pa", "\(what): with what was typed", file: file, line: line)
            XCTAssertTrue(window.window?.firstResponder === field.currentEditor(), "\(what): and the keyboard", file: file, line: line)
        }
        let start = card

        // The divider is dragged narrower, then as wide as it goes: the card stays where it is.
        for width in [240.0, 200, 180, 250, 320, 400] as [CGFloat] {
            dragDivider(to: width)
            XCTAssertEqual(card, start, "divider at \(width)")
            assertPlacedByTheLayout("divider at \(width)")
            assertStillOpen("divider at \(width)")
        }

        // Hiding and showing the sidebar.
        window.splitController.toggleSidebar(nil)
        layout()
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        XCTAssertEqual(card, start, "hidden sidebar: the same place")
        assertPlacedByTheLayout("sidebar hidden while open")
        assertStillOpen("sidebar hidden")
        window.splitController.toggleSidebar(nil)
        layout()
        XCTAssertFalse(window.sidebarItem.isCollapsed)
        XCTAssertEqual(card, start, "shown again: the same place")
        assertPlacedByTheLayout("sidebar shown while open")
        assertStillOpen("sidebar shown")

        // The window is resized.
        for size in [NSSize(width: 1000, height: 700), NSSize(width: 760, height: 500), NSSize(width: 1500, height: 900)] {
            window.window?.setContentSize(size)
            layout()
            XCTAssertEqual(card.midX, content.width / 2, accuracy: 0.5, "window \(size.width) wide")
            XCTAssertEqual(card.minY, max(52, (content.height * 0.345).rounded()), accuracy: 0.01, "window \(size.height) tall")
            assertPlacedByTheLayout("window \(size)")
            assertStillOpen("window \(size)")
        }
    }

    /// Intent: the card's top stays put while its list grows or shrinks (the approved plan); only its bottom moves.
    func testTheTopStaysPutWhileTheListGrowsAndShrinks() async throws {
        for name in ["one", "two", "three", "four", "five", "six"] { _ = try await openTab("/page/\(name)", title: "Page \(name)") }
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        try commandT()
        var tops: [CGFloat] = [], heights: [CGFloat] = []
        for query in ["", "page", "page t", "page three", "page", ""] {
            bar.setQuery(query)
            layout()
            tops.append(card.minY)
            heights.append(card.height)
        }
        XCTAssertEqual(Set(tops), [(content.height * 0.345).rounded()], "one top for every list: \(tops)")
        // Field 64 pt, 4 pt, five rows every 50 pt, 9.5 pt: Arc's card with five rows is 327.5 pt tall.
        XCTAssertEqual(heights[0], 327.5, accuracy: halfPointAccuracy, "nothing typed: five recent tabs")
        XCTAssertEqual(heights[3], 64 + 4 + 2 * 50 + 9.5, accuracy: halfPointAccuracy, "“page three”: the tab and the search row")
        XCTAssertEqual(heights[5], heights[0], accuracy: 0.01)
    }

    func testAShortWindowKeepsTheWholeCardInsideIt() async throws {
        for name in ["one", "two", "three", "four", "five", "six"] { _ = try await openTab("/page/\(name)", title: "Page \(name)") }
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        try commandT()
        bar.setQuery("page")
        layout()
        XCTAssertEqual(bar.rows.count, 5, "the most the launcher lists")
        XCTAssertEqual(bar.overlay.listRoom, CommandBarView.listHeightLimit, "a window with room lets the list grow to its limit")
        let scroll = try XCTUnwrap(bar.overlay.table.enclosingScrollView)
        XCTAssertEqual(scroll.frame.height, 5 * 50, accuracy: 0.01, "so all five rows show")
        bar.close(restoringFocus: true)

        window.window?.setContentSize(BrowserWindowController.minimumWindowSize)
        layout()
        try commandT()
        bar.setQuery("page")
        layout()
        let room = bar.overlay.listRoom
        XCTAssertTrue((50..<250).contains(room), "a short window gives the list less room (\(room))")
        // The list ends on a whole row, as docs/command-bar.md says: the rows that fit, then it scrolls.
        XCTAssertEqual(scroll.frame.height, (room / 50).rounded(.down) * 50, accuracy: 0.01, "the whole rows that fit")
        XCTAssertLessThanOrEqual(card.maxY, content.height - 24 + 0.5, "the card ends above the window's bottom")
        XCTAssertEqual(bar.overlay.table.numberOfRows, 5, "every row is still listed")
        assertPlacedByTheLayout("short window")
        bar.setQuery("nothing matches this at all")
        layout()
        XCTAssertLessThanOrEqual(card.maxY, content.height - 24 + 0.5, "with a single row too")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
    }
}

// MARK: - A split

/// The launcher in a split view: it opens in the middle of the window as everywhere (the approved plan's answer
/// "in the middle of the window, sidebar or not"), aimed at the pane with the keyboard, and what it opens takes
/// that pane's place in the split while the page it replaces stays in the sidebar as an ordinary tab.
@MainActor
final class LauncherSplitTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var space: SpaceID { window.spaceID }
    var bar: CommandBarController { window.commandBar! }

    func layout() {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func commandT(file: StaticString = #filePath, line: UInt = #line) throws {
        try performMenu("File", "New Tab", file: file, line: line)
        XCTAssertEqual(window.commandBar?.isOpen, true, file: file, line: line)
        layout()
    }

    func frame(of view: NSView) -> CGRect {
        let overlay = bar.overlay
        let rect = overlay.convert(view.bounds, from: view)
        return CGRect(x: rect.minX, y: overlay.isFlipped ? rect.minY : overlay.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    var card: CGRect { frame(of: bar.overlay.card) }

    /// A page with a text field holding `typed`, and a script token that a reload would replace.
    func livePage(_ name: String, typed: String) async throws -> (tab: BrowserTab, token: String) {
        let tab = try await openTab("/form?\(name)", title: "Form")
        try await js("document.getElementById('field').value = \(String(reflecting: typed))", in: tab)
        let raw = try await js("return window.__token", in: tab)
        let token = try XCTUnwrap(raw as? String)
        return (tab, token)
    }

    func assertUnreloaded(_ page: (tab: BrowserTab, token: String), typed: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let value = try await js("return document.getElementById('field').value", in: page.tab) as? String
        XCTAssertEqual(value, typed, "typed text survived", file: file, line: line)
        let token = try await js("return window.__token", in: page.tab) as? String
        XCTAssertEqual(token, page.token, "same page, no reload", file: file, line: line)
        XCTAssertEqual(page.tab.committedNavigationCount, 1, file: file, line: line)
    }

    /// Shows `tabs` as the space's split with `focused` holding the keyboard.
    func split(_ tabs: [BrowserTab], widths: [Double]? = nil, focused: BrowserTab) throws {
        try browser.tryPerform([.setSplitView(space, SplitView(members: tabs.map(\.nodeID), widths: widths))])
        window.select(tabs[0])
        window.select(focused)
        layout()
        XCTAssertEqual(window.pageArea.panes.count, tabs.count)
        XCTAssertTrue(window.selectedTab === focused)
    }

    /// The card is centered on the window, Arc's width, and aimed at pane `index`.
    func assertCardAimedAt(_ index: Int, file: StaticString = #filePath, line: UInt = #line) {
        let content = bar.overlay.bounds.size
        let card = self.card
        XCTAssertEqual(bar.placement?.targetPane, index, "the launcher is aimed at the focused pane", file: file, line: line)
        XCTAssertEqual(bar.placement?.isOverPane, false, "and stays on the window", file: file, line: line)
        XCTAssertEqual(card.midX, content.width / 2, accuracy: 0.5, "centered on the window", file: file, line: line)
        XCTAssertEqual(card.width, min(765, content.width - 48), accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(card.minY, bar.placement?.frame.minY ?? -1, accuracy: 0.01, file: file, line: line)
    }

    func row(of id: NodeID) -> Int { window.sidebar.row(of: id) }

    func testCommandTInASplitOfTwoAimsAtTheFocusedPaneAndWhatItOpensGoesThere() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let left = try await livePage("left", typed: "left draft")
        let right = try await livePage("right", typed: "right draft")
        try split([left.tab, right.tab], widths: [0.6, 0.4], focused: right.tab)
        let nodes = state.nodes.count

        // Aimed at the right pane, which has the keyboard.
        try commandT()
        assertCardAimedAt(1)
        XCTAssertEqual(bar.targetMember, right.tab.nodeID)
        XCTAssertEqual(state.nodes.count, nodes, "opening the launcher creates nothing")

        // Escape closes it and changes nothing.
        let before = state
        bar.setQuery(server.url("/page/never").absoluteString)
        bar.close(restoringFocus: true)
        XCTAssertEqual(state, before, "Escape changes nothing in the library")
        XCTAssertEqual(window.shownSplit?.members, [left.tab.nodeID, right.tab.nodeID])
        XCTAssertTrue(window.selectedTab === right.tab)
        XCTAssertEqual(server.count("/page/never"), 0)

        // A typed address opens a new tab in the right pane, in the right page's place.
        try commandT()
        bar.setQuery(server.url("/page/new").absoluteString)
        bar.activateSelection()
        XCTAssertFalse(bar.isOpen)
        let opened = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(opened, title: "Page new")
        layout()
        XCTAssertEqual(state.nodes.count, nodes + 1, "one new tab")
        XCTAssertEqual(state.splitViews[space]?.members, [left.tab.nodeID, opened.nodeID], "it took the right pane's place in the split")
        XCTAssertEqual(state.splitViews[space]?.widths[0] ?? 0, 0.6, accuracy: 0.001, "and its size")
        XCTAssertEqual(window.shownSplit?.members, [left.tab.nodeID, opened.nodeID], "the split is still on screen")
        XCTAssertTrue(window.pageArea.panes[0].shownTab === left.tab)
        XCTAssertTrue(window.pageArea.panes[1].shownTab === opened)
        XCTAssertTrue(window.pageArea.panes[1].isFocusedPane, "the new page has the keyboard")
        XCTAssertTrue(window.window?.firstResponder === opened.webView)
        XCTAssertEqual(state.nodes[opened.nodeID]?.container, .temporary(space))
        XCTAssertEqual(temporaryNodes.first?.id, opened.nodeID, "a temporary tab at the top of the Tabs list")

        // The replaced page stays in the sidebar as an ordinary tab, still live, not in the split.
        XCTAssertNotNil(state.nodes[right.tab.nodeID], "the replaced tab is kept")
        XCTAssertGreaterThanOrEqual(row(of: right.tab.nodeID), 0, "with its row in the sidebar")
        XCTAssertNil(window.splitPosition(of: right.tab.nodeID), "as an ordinary tab, without a split badge")
        XCTAssertTrue(browser.liveTabs[right.tab.nodeID] === right.tab, "its page still live")
        XCTAssertNil(right.tab.webView?.window, "and off screen")
        try await assertUnreloaded(left, typed: "left draft")
        try await assertUnreloaded(right, typed: "right draft")

        // Selecting the replaced tab shows it alone; the split comes back with its pages.
        clickRow(of: right.tab)
        XCTAssertNil(window.shownSplit)
        clickRow(of: left.tab)
        layout()
        XCTAssertEqual(window.shownSplit?.members, [left.tab.nodeID, opened.nodeID])

        // With the left pane focused, the launcher is aimed at the left pane, and a blank tab goes there.
        try commandT()
        assertCardAimedAt(0)
        XCTAssertNil(bar.selectedEntry)
        bar.activateSelection()
        let blank = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(blank.isBlank)
        XCTAssertEqual(state.splitViews[space]?.members, [blank.nodeID, opened.nodeID])
        XCTAssertTrue(window.pageArea.panes[0].shownTab === blank)
        XCTAssertTrue(window.window?.firstResponder === window.sidebar.addressField.textField.currentEditor(), "the address field is ready")
        XCTAssertGreaterThanOrEqual(row(of: left.tab.nodeID), 0, "the left page stays as a tab")
        try await assertUnreloaded(left, typed: "left draft")

        // Left untouched and replaced again, the blank tab is removed like any blank tab that is left.
        try commandT()
        bar.setQuery(server.url("/page/again").absoluteString)
        bar.activateSelection()
        let again = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(again, title: "Page again")
        XCTAssertNil(state.nodes[blank.nodeID], "the untouched blank tab is gone")
        XCTAssertEqual(state.splitViews[space]?.members, [again.nodeID, opened.nodeID])
        XCTAssertEqual(server.count("/page/new"), 1, "nothing reloaded along the way")
    }

    func testCommandTInASplitOfFourTargetsTheFocusedPaneAndAResultReplacesItsPage() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        var pages: [(tab: BrowserTab, token: String)] = []
        for index in 0..<4 { pages.append(try await livePage("p\(index)", typed: "draft \(index)")) }
        let extra = try await openTab("/page/extra", title: "Page extra")
        let tabs = pages.map(\.tab)
        try split(tabs, focused: tabs[3])

        // Every pane in turn: the launcher is aimed at the one with the keyboard.
        for index in [3, 0, 1, 2] {
            window.select(tabs[index])
            layout()
            try commandT()
            assertCardAimedAt(index)
            XCTAssertEqual(bar.targetMember, tabs[index].nodeID)
            bar.close(restoringFocus: true)
        }

        // In the bottom right pane, a result (an open tab of this space) takes that pane's place.
        window.select(tabs[3])
        layout()
        let shares = try XCTUnwrap(state.splitViews[space])
        try commandT()
        assertCardAimedAt(3)
        bar.setQuery("Page extra")
        XCTAssertEqual(bar.selectedEntry?.title, "Page extra")
        let nodes = state.nodes.count
        bar.activateSelection()
        layout()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(state.nodes.count, nodes, "the same page, not a copy")
        XCTAssertEqual(state.splitViews[space]?.members, [tabs[0].nodeID, tabs[1].nodeID, tabs[2].nodeID, extra.nodeID])
        XCTAssertEqual(state.splitViews[space]?.widths, shares.widths, "every pane keeps its size")
        XCTAssertEqual(state.splitViews[space]?.topShare, shares.topShare)
        XCTAssertEqual(window.pageArea.panes.count, 4)
        for (pane, tab) in zip(window.pageArea.panes, [tabs[0], tabs[1], tabs[2], extra]) {
            XCTAssertTrue(pane.shownTab === tab)
            XCTAssertTrue(tab.webView?.isDescendant(of: pane.view) == true, "\(tab.displayTitle) is live in its pane")
        }
        XCTAssertTrue(window.selectedTab === extra && window.pageArea.panes[3].isFocusedPane)
        XCTAssertTrue(window.window?.firstResponder === extra.webView)
        XCTAssertEqual(extra.committedNavigationCount, 1, "the found page was not reloaded")
        XCTAssertGreaterThanOrEqual(row(of: tabs[3].nodeID), 0, "the replaced page keeps its row")
        XCTAssertNil(window.splitPosition(of: tabs[3].nodeID))
        XCTAssertNotNil(window.splitPosition(of: extra.nodeID))
        for (page, index) in zip(pages, 0...) { try await assertUnreloaded(page, typed: "draft \(index)") }

        // A result that is already in the split is shown where it is: its pane gets the keyboard.
        try commandT()
        assertCardAimedAt(3)
        // Its address finds it among four pages of the same title.
        bar.setQuery("form?p1")
        let form = try XCTUnwrap(bar.rows.firstIndex { $0.target == .node(tabs[1].nodeID) })
        bar.moveSelection(by: form - (bar.selectedIndex ?? -1))
        XCTAssertEqual(bar.selectedEntry?.target, .node(tabs[1].nodeID))
        bar.activateSelection()
        XCTAssertEqual(state.splitViews[space]?.members, [tabs[0].nodeID, tabs[1].nodeID, tabs[2].nodeID, extra.nodeID], "the split is unchanged")
        XCTAssertTrue(window.selectedTab === tabs[1] && window.pageArea.panes[1].isFocusedPane)

        // Escape in a split of four changes nothing.
        let before = state
        try commandT()
        assertCardAimedAt(1)
        bar.setQuery("Page")
        bar.close(restoringFocus: true)
        XCTAssertEqual(state, before)
        XCTAssertTrue(window.selectedTab === tabs[1])
    }

    func testANarrowPaneStillTakesWhatOpens() async throws {
        var tabs: [BrowserTab] = []
        for name in ["a", "b", "c"] { tabs.append(try await openTab("/page/\(name)", title: "Page \(name)")) }
        // Three side by side in a window that leaves each pane narrower than the card.
        window.window?.setContentSize(NSSize(width: 1100, height: 820))
        try split(tabs, focused: tabs[1])
        XCTAssertLessThan(window.pageArea.panes[1].view.frame.width, 312)
        try commandT()
        assertCardAimedAt(1)
        bar.setQuery(server.url("/page/middle").absoluteString)
        bar.activateSelection()
        let opened = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(opened, title: "Page middle")
        XCTAssertEqual(state.splitViews[space]?.members, [tabs[0].nodeID, opened.nodeID, tabs[2].nodeID])
        XCTAssertGreaterThanOrEqual(row(of: tabs[1].nodeID), 0)
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
    }

    func testOutsideASplitCommandTOpensANewTabAloneAsBefore() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let second = try await openTab("/page/two", title: "Page two")
        // The space has a split, but the window shows another tab alone.
        let third = try await openTab("/page/three", title: "Page three")
        try browser.tryPerform([.setSplitView(space, SplitView(leading: first.nodeID, trailing: second.nodeID))])
        window.select(third)
        layout()
        XCTAssertNil(window.shownSplit)
        try commandT()
        XCTAssertNil(bar.placement?.targetPane)
        XCTAssertNil(bar.targetMember)
        bar.setQuery(server.url("/page/alone").absoluteString)
        bar.activateSelection()
        let opened = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(opened, title: "Page alone")
        XCTAssertNil(window.shownSplit, "the new tab shows alone")
        XCTAssertEqual(state.splitViews[space]?.members, [first.nodeID, second.nodeID], "and the space's split is as it was")
    }
}
