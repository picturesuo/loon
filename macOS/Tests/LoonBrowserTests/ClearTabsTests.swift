// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Clear, the plan's piece for an Arc switcher (Arc clears its Today tabs from the line under the pinned ones):
/// the Tabs line shows Clear while the pointer is over it, Tabs › Clear Tabs and the launcher do the same, and
/// one click archives every temporary tab of the space that no window shows, in one commit. Loon adds an
/// "Archived N tabs" notice whose Undo, for ten seconds, brings them back with their ids, order and history.
@MainActor
final class ClearTabsTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }

    private var state: BrowserState { browser.state }
    private var notice: NoticeView { window.sidebar.noticeView }
    private var clearButton: ClearTabsButton { window.sidebar.clearTabsButton }

    private func layout(_ target: BrowserWindowController? = nil) {
        (target ?? window).window?.contentView?.superview?.layoutSubtreeIfNeeded()
    }

    /// How many store transactions `action` committed.
    private func commits(_ action: () throws -> Void) rethrows -> Int {
        var count = 0
        FlowTrace.sink = { event in if event.kind == .end, event.name == "StoreCommit" { count += 1 } }
        defer { FlowTrace.sink = nil }
        try action()
        return count
    }

    /// Two kept tabs, then temporary tabs at `paths` in list order, each loaded once so it is a live page.
    private func makeSpace(_ paths: [String]) async throws -> (kept: [NodeID], tabs: [NodeID]) {
        let kept = [NodeID(), NodeID()]
        let tabs = paths.map { _ in NodeID() }
        try browser.tryPerform(
            zip(kept, ["docs", "mail"]).map { id, name in
                .openTab(id: id, url: server.url("/page/\(name)"), title: "Page \(name)", at: Location(.kept(window.spaceID)))
            } + zip(tabs, paths).map { id, path in
                .openTab(id: id, url: server.url(path), title: "", at: Location(.temporary(window.spaceID)))
            })
        for id in tabs {
            window.select(node: id)
            try await wait("a page to load", timeout: 30) {
                guard let tab = self.browser.liveTabs[id] else { return false }
                return !tab.isLoading && tab.committedNavigationCount > 0
            }
        }
        return (kept, tabs)
    }

    private var temporaryIDs: [NodeID] { state.children(of: .temporary(window.spaceID)).map(\.id) }

    /// The New Tab row's row view, which takes the pointer for the Tabs line.
    private func tabsLine() throws -> TabRowView {
        let outline = window.sidebar.outlineView
        let row = outline.row(forItem: window.sidebar.item(.section(.temporary)))
        return try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: false) as? TabRowView)
    }

    private func newTabRow() throws -> NewTabRowView {
        try XCTUnwrap(try tabsLine().subviews.compactMap { $0 as? NewTabRowView }.first)
    }

    private func hover(_ row: NSTableRowView, _ entered: Bool) throws {
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero,
                                                         modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.window!.windowNumber, context: nil,
                                                         eventNumber: 0, trackingNumber: 0, userData: nil))
        if entered { row.mouseEntered(with: event) } else { row.mouseExited(with: event) }
    }

    /// Whether a click at the center of the Clear button reaches it, as the window would route one.
    private func clearTakesClicks() throws -> Bool {
        let row = try newTabRow()
        let center = row.convert(NSPoint(x: clearButton.frame.midX, y: clearButton.frame.midY), to: row.superview)
        return row.hitTest(center) === clearButton
    }

    // MARK: Clearing

    /// Five temporary tabs: one shown alone in a second window, two shown as a split here, two on no screen.
    /// Clear archives exactly the two, in one commit, and leaves the kept items, the shown pages and the split;
    /// after a relaunch the rows and the archive are what the store kept.
    func testClearArchivesOnlyTheTabsNoWindowShowsInOneCommitAndTheResultSurvivesARelaunch() async throws {
        window.window?.setContentSize(NSSize(width: 1400, height: 820))
        let (kept, tabs) = try await makeSpace((1...5).map { "/page/tab-\($0)" })
        let other = browser.openWindow(space: window.spaceID)
        other.select(node: tabs[0])
        window.select(node: tabs[1])
        window.openSplitView(with: tabs[2])
        layout()
        XCTAssertEqual(window.shownSplit?.members, [tabs[1], tabs[2]], "two pages show as a split")
        let split = try XCTUnwrap(state.splitViews[window.spaceID])
        XCTAssertEqual(window.clearableTabs.map(\.id), [tabs[3], tabs[4]])

        let committed = try commits { XCTAssertEqual(window.clearTabs(), 2) }
        XCTAssertEqual(committed, 1, "archiving both is one store commit")
        XCTAssertEqual(temporaryIDs, [tabs[0], tabs[1], tabs[2]], "the pages on screen stay, in their order")
        XCTAssertEqual(state.children(of: .kept(window.spaceID)).map(\.id), kept, "kept items are untouched")
        XCTAssertEqual(state.splitViews[window.spaceID], split, "the split on screen is untouched")
        for id in [tabs[3], tabs[4]] {
            let entry = try XCTUnwrap(state.archive[id], "the cleared tab is in the archive")
            XCTAssertEqual(entry.reason, .closed)
            XCTAssertEqual(entry.spaceID, window.spaceID)
            XCTAssertNil(browser.liveTabs[id], "its page is released")
        }
        XCTAssertEqual(notice.text, "Archived 2 tabs")
        XCTAssertEqual(notice.actionTitle, "Undo")
        let shownFor = try XCTUnwrap(notice.hideDate).timeIntervalSinceNow
        XCTAssertEqual(shownFor, 10, accuracy: 1, "Undo is offered for ten seconds")
        try await saveScreenshot("after-clear-notice")
        try await saveScreenshot("after-clear-notice-dark", appearance: .darkAqua)
        // The notice goes when its time is up, taking Undo with it.
        notice.hide()
        XCTAssertNil(notice.actionTitle)

        other.close()
        try relaunch()
        XCTAssertEqual(temporaryIDs, [tabs[0], tabs[1], tabs[2]])
        let rows = window.sidebar.children(of: window.sidebar.item(.section(.temporary))).compactMap(\.nodeID)
        let splitRow = try XCTUnwrap(window.sidebar.splitRow)
        XCTAssertEqual(rows.flatMap { $0 == splitRow.lead ? splitRow.members : [$0] }, temporaryIDs,
                       "after a relaunch the Tabs rows are the store's")
        XCTAssertEqual(Set(state.archiveEntries(in: window.profileID).map(\.id)), [tabs[3], tabs[4]],
                       "and the archive holds what Clear archived")
    }

    /// Undo puts every cleared tab back where it was, with its id, in one commit, and a tab's saved back
    /// history comes with it. Cleared here through Tabs › Clear Tabs.
    func testUndoRestoresTheSameRowsInTheirOrderWithTheirHistory() async throws {
        let (_, tabs) = try await makeSpace((1...5).map { "/page/tab-\($0)" })
        let traveled = try XCTUnwrap(browser.liveTabs[tabs[3]])
        traveled.load(server.url("/page/tab-4-later"))
        try await waitForLoad(traveled, title: "Page tab-4-later")
        XCTAssertTrue(traveled.canGoBack)
        window.select(node: tabs[2])
        let before = temporaryIDs
        let titles = state.children(of: .temporary(window.spaceID)).map(\.title)

        let cleared = try commits { try performMenu("Tabs", "Clear Tabs") }
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(temporaryIDs, [tabs[2]], "only the shown page stays")
        XCTAssertEqual(notice.text, "Archived 4 tabs")

        let undone = commits { notice.actionButton.performClick(nil) }
        XCTAssertEqual(undone, 1, "Undo is one store commit")
        XCTAssertEqual(temporaryIDs, before, "the same tabs, by id, in the same order")
        XCTAssertEqual(state.children(of: .temporary(window.spaceID)).map(\.title), titles)
        XCTAssertTrue(state.archiveEntries(in: window.profileID).isEmpty, "none is left in the archive")
        XCTAssertNil(notice.text, "the notice goes with its Undo")
        XCTAssertEqual(window.selectedNodeID, tabs[2], "the shown page stays shown")

        window.select(node: tabs[3])
        let restored = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(restored, title: "Page tab-4-later")
        XCTAssertTrue(restored.canGoBack, "its back history came back")
        restored.goBack()
        try await waitForLoad(restored, title: "Page tab-4")
    }

    /// A split none of whose pages is on screen leaves with its pages and comes back with them.
    func testUndoBringsBackASplitTheClearEnded() async throws {
        window.window?.setContentSize(NSSize(width: 1400, height: 820))
        let (_, tabs) = try await makeSpace((1...3).map { "/page/tab-\($0)" })
        window.select(node: tabs[0])
        window.openSplitView(with: tabs[1])
        let split = try XCTUnwrap(state.splitViews[window.spaceID])
        window.select(node: tabs[2])
        layout()
        XCTAssertNil(window.shownSplit, "the split is not on screen")

        XCTAssertEqual(window.clearTabs(), 2)
        XCTAssertNil(state.splitViews[window.spaceID], "the split ended with its pages")
        XCTAssertEqual(commits { notice.actionButton.performClick(nil) }, 1)
        XCTAssertEqual(temporaryIDs, tabs)
        XCTAssertEqual(state.splitViews[window.spaceID], split, "the split came back as it was")
    }

    // MARK: When Clear is offered

    /// With every temporary tab on screen there is nothing to clear: no Clear on the line, a disabled menu item,
    /// no launcher command, nothing for VoiceOver and no commit. One tab off screen offers all of them.
    func testClearIsAbsentWithNothingToClear() async throws {
        let (_, tabs) = try await makeSpace(["/page/only"])
        window.select(node: tabs[0])
        layout()
        try hover(try tabsLine(), true)
        XCTAssertFalse(clearButton.isShowing, "no Clear while the pointer is over the line")
        XCTAssertFalse(try clearTakesClicks())
        XCTAssertFalse(clearButton.isAccessibilityElement(), "VoiceOver finds no Clear")
        let menuItem = try XCTUnwrap(MainMenu.make().item(withTitle: "Tabs")?.submenu?.item(withTitle: "Clear Tabs"))
        // The plan's choice: Arc's key for Clear.
        XCTAssertEqual(menuItem.keyEquivalent, "k")
        XCTAssertEqual(menuItem.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask), [.command, .shift])
        XCTAssertFalse(window.validateMenuItem(menuItem), "Tabs › Clear Tabs is disabled")
        XCTAssertFalse(window.launcherCommands.contains(.clearTabs), "the launcher does not offer it")
        XCTAssertEqual(commits { XCTAssertEqual(window.clearTabs(), 0) }, 0, "nothing is committed")
        XCTAssertNil(notice.text)
        try hover(try tabsLine(), false)

        _ = try await openTabAlone("/page/second", title: "Page second")
        XCTAssertTrue(window.validateMenuItem(menuItem))
        XCTAssertTrue(window.launcherCommands.contains(.clearTabs))
        XCTAssertTrue(clearButton.isAccessibilityElement())
        XCTAssertEqual(clearButton.accessibilityLabel(), "Clear tabs, 1")
        window.perform(LauncherCommand.clearTabs)
        XCTAssertEqual(temporaryIDs.count, 1, "the launcher's Clear Tabs archived the tab off screen")
        XCTAssertEqual(notice.text, "Archived 1 tab")
    }

    /// The pointer over the Tabs line shows Clear at its right end, clear of the New Tab words, and takes it away
    /// on leaving, at the narrowest, a middle and the widest sidebar; VoiceOver reads it as "Clear tabs, N".
    func testTheTabsLineShowsClearWhileThePointerIsOverItAtEveryWidth() async throws {
        window.window?.setContentSize(NSSize(width: 1000, height: 640))
        // As the Before pictures were taken: the newest of five tabs shown, at the top.
        let (_, tabs) = try await makeSpace(["/page/music", "/page/news", "/page/weather", "/page/flights", "/page/recipes"])
        window.select(node: tabs[0])
        for width in [180.0, 260.0, 320.0] {
            var settings = try XCTUnwrap(state.spaces[window.spaceID]).settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            layout()
            // The new width's save waits 0.4 s and then rebuilds the rows, which would drop the hover while a
            // picture below is still being taken.
            window.sidebar.fireWidthTimer()
            layout()
            let reloads = window.sidebar.reloadCount
            let line = try tabsLine()
            let row = try newTabRow()
            XCTAssertFalse(clearButton.isShowing, "\(width): no Clear before the pointer comes")

            try hover(line, true)
            layout()
            XCTAssertTrue(clearButton.isShowing, "\(width): the pointer over the line shows Clear")
            XCTAssertTrue(try clearTakesClicks(), "\(width): a click there reaches Clear")
            XCTAssertTrue(row.bounds.contains(clearButton.frame), "\(width): Clear is whole inside the row")
            XCTAssertEqual(clearButton.frame.maxX, row.lineEnd, accuracy: 1, "\(width): at the line's right end")
            XCTAssertLessThan(row.label.alignmentRect(forFrame: row.label.frame).minX + row.label.intrinsicContentSize.width,
                              clearButton.frame.minX, "\(width): clear of the New Tab words")
            XCTAssertEqual(clearButton.accessibilityLabel(), "Clear tabs, 4")
            try await saveScreenshot("after-hover-\(Int(width))")
            try await saveScreenshot("after-hover-\(Int(width))-dark", appearance: .darkAqua)
            XCTAssertEqual(window.sidebar.reloadCount, reloads, "\(width): the pictures show the line checked above")

            try hover(line, false)
            layout()
            XCTAssertFalse(clearButton.isShowing, "\(width): leaving the line takes Clear away")
            XCTAssertFalse(try clearTakesClicks(), "\(width): a click there opens a new tab instead")
        }
        try hover(try tabsLine(), true)
        clearButton.performClick(nil)
        XCTAssertEqual(temporaryIDs, [tabs[0]], "the button archived the four tabs off screen")
        XCTAssertFalse(clearButton.isShowing, "with nothing left to clear, Clear goes")
    }
}
