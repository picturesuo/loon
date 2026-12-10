// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// Open in Split View adds the empty pane first and opens the launcher inside it (the approved split-first
/// pane: "when I say split, I want the second split to open and for the pane to insert in that"). Escape or the
/// pane's × removes it and restores the pages, shares and window size; nothing is saved until a choice, and a
/// choice is one store transaction.
@MainActor
final class SplitFirstPaneTests: ShellTestCase {
    private var nsWindow: NSWindow { window.window! }

    private func layout() { nsWindow.contentView?.superview?.layoutSubtreeIfNeeded() }

    /// How many store transactions `action` committed.
    private func commits(_ action: () throws -> Void) rethrows -> Int {
        var count = 0
        FlowTrace.sink = { event in if event.kind == .end, event.name == "StoreCommit" { count += 1 } }
        defer { FlowTrace.sink = nil }
        try action()
        return count
    }

    /// A click at the center of `view`, as the window's mouse-down monitor sees it before the view does.
    private func click(_ view: NSView) throws -> NSEvent {
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                                windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Escape typed in the launcher's field.
    private func pressEscape(_ bar: CommandBarController) throws {
        let editor = try XCTUnwrap(nsWindow.firstResponder as? NSTextView)
        XCTAssertTrue(bar.control(bar.overlay.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    }

    private func assertCardInsideWaitingPane(_ bar: CommandBarController, file: StaticString = #filePath, line: UInt = #line) throws {
        let waiting = try XCTUnwrap(window.waitingPane, file: file, line: line)
        let paneRect = waiting.view.convert(waiting.view.bounds, to: nil)
        let cardRect = bar.overlay.card.convert(bar.overlay.card.bounds, to: nil)
        XCTAssertGreaterThan(cardRect.width, 0, file: file, line: line)
        XCTAssertTrue(paneRect.contains(cardRect), "launcher card \(cardRect) inside the empty pane \(paneRect)", file: file, line: line)
    }

    func testSplitShowsTheEmptyPaneWithTheLauncherInsideItAndEscapeSavesNothing() async throws {
        nsWindow.setContentSize(NSSize(width: 1280, height: 820))
        let notes = try await openTab("/page/notes", title: "Page notes")
        _ = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.focusShownPage()
        let before = browser.state
        let frame = nsWindow.frame

        // The selected row's menu has one split-first entry beside the picker that names a tab at once.
        let rowTitles = window.contextMenuItems(for: notes.nodeID).map(\.title)
        XCTAssertEqual(rowTitles.filter { $0 == "Open in Split View" }.count, 1, "\(rowTitles)")
        XCTAssertTrue(rowTitles.contains("Split With Open Tab"), "\(rowTitles)")
        // The selected row's menu and the Tabs menu take the same path.
        XCTAssertFalse(rowTitles.contains("Leave Split View"), "\(rowTitles)")
        // The selected row's menu, the Tabs menu, the bottom strip's + menu and the launcher's command take the same path.
        for open in ["row", "menu", "plus", "launcher"] {
            XCTAssertEqual(try commits {
                switch open {
                case "row": try performContextMenu("Open in Split View", for: notes.nodeID)
                case "menu": try performMenu("Tabs", "Open in Split View")
                case "plus":
                    // As an open menu chooses: it validates its items, then sends the item's action itself.
                    let plus = try XCTUnwrap(window.sidebar.spaceBar.creationMenu())
                    plus.update()
                    let index = plus.indexOfItem(withTitle: "New Split")
                    let item = try XCTUnwrap(index >= 0 ? plus.items[index] : nil, "\(plus.items.map(\.title))")
                    XCTAssertTrue(item.isEnabled)
                    plus.performActionForItem(at: index)
                default:
                    window.showCommandBar(nil)
                    let launcher = try XCTUnwrap(window.commandBar)
                    launcher.setQuery("Open in Split View")
                    XCTAssertEqual(launcher.selectedTarget, .command(.openSplitView))
                    launcher.activateSelection()
                }
            }, 0, "opening the empty pane saves nothing (\(open))")
            layout()
            let bar = try XCTUnwrap(window.commandBar)
            XCTAssertTrue(bar.isOpen)
            XCTAssertEqual(window.pageArea.panes.count, 2)
            let waiting = try XCTUnwrap(window.waitingPane)
            XCTAssertTrue(waiting === window.pageArea.panes[1], "the empty pane takes the next slot")
            XCTAssertNil(waiting.shownTab)
            let header = try XCTUnwrap(waiting.paneHeader)
            XCTAssertFalse(header.isHidden)
            XCTAssertEqual(header.site.stringValue, "Search or enter address")
            XCTAssertFalse(header.back.isEnabled)
            XCTAssertFalse(header.forward.isEnabled)
            XCTAssertTrue(header.remove.isEnabled)
            try assertCardInsideWaitingPane(bar)
            XCTAssertTrue((nsWindow.firstResponder as? NSTextView)?.delegate === bar.overlay.field, "the launcher's field has the keyboard")
            XCTAssertEqual(browser.state, before)
            XCTAssertNil(window.shownSplit)

            XCTAssertEqual(try commits { try pressEscape(bar) }, 0, "Escape saves nothing")
            layout()
            XCTAssertFalse(bar.isOpen)
            XCTAssertNil(window.waitingPane)
            XCTAssertEqual(window.pageArea.panes.count, 1)
            XCTAssertEqual(browser.state, before)
            XCTAssertEqual(nsWindow.frame, frame)
            XCTAssertTrue(nsWindow.firstResponder === notes.webView)
        }
    }

    func testTheEmptyPanesCloseButtonRestoresTheWindowItGrewAndTheSplitsShares() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        let before = browser.state

        window.openSplitView()
        layout()
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width, "the window grows to hold the empty pane")
        let waiting = try XCTUnwrap(window.waitingPane)
        XCTAssertEqual(browser.state, before)
        // The × is under the launcher's shade: the click reaches it through the launcher.
        let remove = try XCTUnwrap(waiting.paneHeader?.remove)
        window.commandBar?.overlay.mouseDown(with: try click(remove))
        layout()
        XCTAssertNil(window.waitingPane)
        XCTAssertEqual(window.commandBar?.isOpen, false)
        XCTAssertEqual(nsWindow.frame, narrow)
        XCTAssertEqual(browser.state, before)

        // Moved while the pane waits: cancelling gives the growth back and keeps the move.
        window.openSplitView()
        let grown = nsWindow.frame
        nsWindow.setFrameOrigin(NSPoint(x: grown.minX + 40, y: grown.minY - 30))
        try pressEscape(try XCTUnwrap(window.commandBar))
        XCTAssertEqual(nsWindow.frame.size, narrow.size)
        XCTAssertEqual(nsWindow.frame.minX, narrow.minX + 40, accuracy: 0.5)
        XCTAssertEqual(nsWindow.frame.maxY, narrow.maxY - 30, accuracy: 0.5)
        XCTAssertEqual(browser.state, before)

        // A split of two with dragged shares: a third pane that is cancelled leaves them as they were, and a
        // drag while it waits saves nothing.
        nsWindow.setContentSize(NSSize(width: 1280, height: 820))
        window.openSplitView(with: chat.nodeID)
        _ = try XCTUnwrap(window.pageArea.grid.dividers.first).accessibilityPerformIncrement()
        window.saveSplitResize()
        let saved = try XCTUnwrap(browser.state.splitViews[window.spaceID])
        XCTAssertNotEqual(saved.widths, [0.5, 0.5], "the dragged shares are saved")
        let withSplit = browser.state
        window.openSplitView()
        layout()
        XCTAssertEqual(window.pageArea.panes.count, 3)
        XCTAssertEqual(commits {
            _ = window.pageArea.grid.dividers.last?.accessibilityPerformIncrement()
            window.saveSplitResize()
        }, 0, "a drag while the pane waits is not saved")
        // With the launcher closed, the × removes the pane directly and the keyboard goes to the page.
        window.commandBar?.close(restoringFocus: false)
        XCTAssertNotNil(window.waitingPane)
        XCTAssertEqual(try commits { try XCTUnwrap(window.waitingPane?.paneHeader?.remove).performClick(nil) }, 0)
        layout()
        XCTAssertEqual(window.pageArea.panes.count, 2)
        XCTAssertEqual(window.shownSplit, saved)
        XCTAssertEqual(window.pageArea.shownLayout, saved)
        XCTAssertEqual(browser.state, withSplit)
        XCTAssertTrue(nsWindow.firstResponder === window.selectedTab?.webView)
    }

    func testTheEmptyPaneWaitsWhileAnotherPaneIsUsedAndTakesTabAddressAndSearch() async throws {
        nsWindow.setContentSize(NSSize(width: 1400, height: 900))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        let chatView = chat.webView
        let count = browser.state.nodes.count

        window.openSplitView()
        layout()
        let bar = try XCTUnwrap(window.commandBar)
        // Where the launcher shows its first result.
        let firstRow = bar.overlay.table.convert(bar.overlay.table.rect(ofRow: 0), to: nil)
        XCTAssertFalse(firstRow.isEmpty)
        // A click in the other page closes the launcher and gives that page the keyboard; the empty pane waits.
        bar.overlay.mouseDown(with: try click(notes.webView!))
        XCTAssertFalse(bar.isOpen)
        XCTAssertTrue(nsWindow.firstResponder === notes.webView)
        let waiting = try XCTUnwrap(window.waitingPane)
        XCTAssertEqual(window.pageArea.panes.count, 2)
        // A click in the waiting pane, where the launcher's first result will be, only opens the launcher in it
        // again: the window's mouse-down monitor keeps the click from going on to that result.
        let reopening = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: firstRow.midX, y: firstRow.midY),
                                                         modifierFlags: [], timestamp: 0, windowNumber: nsWindow.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertTrue(waiting.view.convert(waiting.view.bounds, to: nil).contains(reopening.locationInWindow))
        XCTAssertEqual(commits { XCTAssertNil(window.passMouseDown(reopening), "the reopening click goes no further") }, 0)
        XCTAssertTrue(bar.isOpen)
        XCTAssertNotNil(bar.addingPane)
        layout()
        XCTAssertTrue(bar.overlay.table.convert(bar.overlay.table.rect(ofRow: 0), to: nil).contains(reopening.locationInWindow),
                      "a result sits under the click")
        XCTAssertTrue((nsWindow.firstResponder as? NSTextView)?.delegate === bar.overlay.field, "the launcher's field has the keyboard")
        XCTAssertNotNil(window.waitingPane)
        // The × in the waiting pane is not taken: the click goes on to the button.
        let remove = try XCTUnwrap(waiting.paneHeader?.remove)
        bar.close(restoringFocus: false)
        XCTAssertNotNil(window.passMouseDown(try click(remove)))
        XCTAssertNotNil(window.waitingPane)
        // With the ordinary launcher (⌘T) open, Open in Split View turns it into the one for the waiting pane.
        bar.show()
        XCTAssertTrue(bar.isOpen)
        XCTAssertNil(bar.addingPane)
        window.openSplitView()
        XCTAssertTrue(bar.isOpen)
        XCTAssertNotNil(bar.addingPane)
        XCTAssertEqual(window.pageArea.panes.count, 2)
        XCTAssertEqual(bar.results.map(\.target), [.node(chat.nodeID)])
        bar.moveSelection(by: 1)
        XCTAssertEqual(commits { bar.activateSelection() }, 1, "one transaction for the chosen tab")
        layout()
        XCTAssertEqual(window.shownSplit?.members, [notes, chat].map(\.nodeID))
        XCTAssertNil(window.waitingPane)
        XCTAssertTrue(window.pageArea.panes[1].shownTab === chat)
        XCTAssertTrue(chat.webView === chatView, "the same live page moves in")
        XCTAssertTrue(nsWindow.firstResponder === chat.webView, "typing goes to the page that filled the pane")
        XCTAssertEqual(chat.committedNavigationCount, 1, "without a reload")
        XCTAssertEqual(browser.state.nodes.count, count)

        // A third pane; clicking the first page focuses it and the empty pane keeps waiting for an address.
        window.openSplitView()
        layout()
        bar.overlay.mouseDown(with: try click(notes.webView!))
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.selectedNodeID, notes.nodeID)
        XCTAssertTrue(nsWindow.firstResponder === notes.webView, "typing goes to the clicked page")
        XCTAssertNotNil(window.waitingPane)
        XCTAssertEqual(window.pageArea.panes.count, 3)
        window.openSplitView()
        XCTAssertTrue(bar.isOpen, "Open in Split View again reopens the launcher for the waiting pane")
        XCTAssertEqual(window.pageArea.panes.count, 3)
        bar.setQuery(server.url("/page/third").absoluteString)
        XCTAssertEqual(commits { bar.activateSelection() }, 1, "one transaction for the address")
        let third = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(third, title: "Page third")
        XCTAssertTrue(nsWindow.firstResponder === third.webView, "typing goes to the address's new page")
        XCTAssertEqual(window.shownSplit?.members, [notes, chat, third].map(\.nodeID))
        XCTAssertTrue(window.pageArea.panes[2].shownTab === third)
        XCTAssertEqual(browser.state.nodes.count, count + 1)

        // With a fourth pane waiting the grid is two rows of two: the arrows follow it, never into the empty pane.
        window.openSplitView()
        XCTAssertEqual(window.pageArea.panes.count, 4)
        bar.close(restoringFocus: false)
        window.select(node: chat.nodeID)
        XCTAssertNil(window.splitNeighbour(.right), "nothing right of the top right")
        XCTAssertNil(window.splitNeighbour(.down), "below the top right is the empty pane")
        window.select(node: notes.nodeID)
        XCTAssertEqual(window.splitNeighbour(.down), third.nodeID)
        XCTAssertEqual(window.splitNeighbour(.right), chat.nodeID)
        XCTAssertNotNil(window.waitingPane)

        // Shares dragged while it waits are saved with the search, in its one transaction.
        window.openSplitView()
        let undragged = try XCTUnwrap(window.pageArea.shownLayout)
        _ = try XCTUnwrap(window.pageArea.grid.dividers.first).accessibilityPerformIncrement()
        let dragged = try XCTUnwrap(window.pageArea.shownLayout)
        XCTAssertNotEqual(dragged.widths, undragged.widths, "the drag changed a share")
        bar.setQuery("local search words")
        XCTAssertEqual(commits { bar.activateSelection() }, 1, "one transaction for the search")
        let fourth = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(fourth, title: "Page search")
        XCTAssertTrue(nsWindow.firstResponder === fourth.webView, "typing goes to the search's new page")
        XCTAssertEqual(window.shownSplit?.members, [notes, chat, third, fourth].map(\.nodeID))
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.widths, dragged.widths)
        XCTAssertTrue(window.pageArea.panes[3].shownTab === fourth)
        XCTAssertEqual(browser.state.nodes.count, count + 2)
    }

    func testANarrowThirdPaneKeepsItsLauncherInside() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        // The widest sidebar: a window grown for the third pane shows it wider than the narrow window did.
        var settings = try XCTUnwrap(browser.state.spaces[window.spaceID]).settings
        settings.sidebarWidth = SidebarWidth.maximum
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        window.openSplitView(with: chat.nodeID)
        window.openSplitView()
        layout()
        let bar = try XCTUnwrap(window.commandBar)
        let waiting = try XCTUnwrap(window.waitingPane)
        XCTAssertEqual(window.sidebarWidth, CGFloat(SidebarWidth.maximum), accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(window.pageArea.grid.bounds.width, PageAreaController.minimumWidth(for: 3) - 0.5,
                                    "the window grew enough for three panes beside the wider sidebar")
        XCTAssertLessThan(waiting.view.bounds.width - 2 * 16, 280, "the pane is narrower than an ordinary card over a pane")
        XCTAssertEqual(bar.placement?.isOverPane, true)
        try assertCardInsideWaitingPane(bar)
    }

    func testSharesDraggedJustBeforeSplittingAreNeitherSavedNorLost() async throws {
        nsWindow.setContentSize(NSSize(width: 1400, height: 900))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.openSplitView(with: chat.nodeID)
        let saved = try XCTUnwrap(browser.state.splitViews[window.spaceID])
        _ = try XCTUnwrap(window.pageArea.grid.dividers.first).accessibilityPerformIncrement()
        let dragged = try XCTUnwrap(window.pageArea.shownLayout)
        XCTAssertNotEqual(dragged.widths, saved.widths)
        // Opening the empty pane straight after the drag, before its save, saves nothing.
        XCTAssertEqual(commits { window.openSplitView() }, 0)
        XCTAssertEqual(browser.state.splitViews[window.spaceID], saved)
        XCTAssertEqual(commits { window.cancelPendingPane() }, 0)
        layout()
        XCTAssertEqual(window.pageArea.shownLayout?.widths, dragged.widths, "the dragged shares are back on screen")
        // They then save on their own, as a drag does, once its save timer fires.
        var resumed = 0
        FlowTrace.sink = { event in if event.kind == .end, event.name == "StoreCommit" { resumed += 1 } }
        defer { FlowTrace.sink = nil }
        try await wait("the held shares to save") { self.browser.state.splitViews[self.window.spaceID]?.widths == dragged.widths }
        XCTAssertEqual(resumed, 1)

        // A split command that ends the wait starts from shares still held for it, as it would from saved ones.
        _ = try XCTUnwrap(window.pageArea.grid.dividers.first).accessibilityPerformIncrement()
        let again = try XCTUnwrap(window.pageArea.shownLayout)
        XCTAssertNotEqual(again.widths, dragged.widths)
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        window.swapSplitSides()
        XCTAssertNil(window.waitingPane)
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, [chat, notes].map(\.nodeID))
        let swappedWidths = try XCTUnwrap(browser.state.splitViews[window.spaceID]?.widths)
        XCTAssertEqual(swappedWidths.first ?? 0, again.widths.last ?? 0, accuracy: 0.001, "each page keeps the width it was dragged to")
    }

    func testGrowthForTheEmptyPaneIsTakenBackAfterARefitAndWhenTheWindowCloses() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        _ = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.sidebarItem.isCollapsed = true
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertEqual(nsWindow.frame, narrow, "two panes fit without the sidebar")
        // Showing the sidebar while the pane waits grows the window again; that growth is the pane's too.
        window.sidebarItem.isCollapsed = false
        layout()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width)
        XCTAssertEqual(commits { window.cancelPendingPane() }, 0)
        XCTAssertEqual(nsWindow.frame, narrow)

        // Resized by the person while the pane waits, then grown again when the sidebar shows: cancelling takes
        // back only that later growth. A drag ends with AppKit's end-of-live-resize call, made here as it does.
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setFrame(narrow, display: false)
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        nsWindow.setContentSize(NSSize(width: 860, height: 700))
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: nsWindow))
        let resized = nsWindow.frame
        window.sidebarItem.isCollapsed = false
        layout()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, resized.width, "showing the sidebar grows the window again")
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame.size, resized.size, "the person's resize stays")

        // Moved while the pane waits, then grown when the sidebar shows: cancelling keeps the move.
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setFrame(narrow, display: false)
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        nsWindow.setFrameOrigin(NSPoint(x: narrow.minX + 40, y: narrow.minY - 20))
        let movedFrame = nsWindow.frame
        window.sidebarItem.isCollapsed = false
        layout()
        XCTAssertGreaterThan(nsWindow.frame.width, movedFrame.width)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, movedFrame, "the person's move stays and only the growth goes")

        // Shrunk by the person without a drag while the pane waits (tiling the window sets a smaller frame without a
        // live resize), then grown when the sidebar shows: cancelling returns to the smaller size.
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setFrame(narrow, display: false)
        window.openSplitView()
        nsWindow.setContentSize(NSSize(width: 960, height: 700))
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: nsWindow))
        nsWindow.setFrame(narrow, display: false)
        window.sidebarItem.isCollapsed = false
        layout()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "growth after the shrink is the pane's and goes with it")

        // Grown by the person without a drag while the pane waits (tiling the window larger): cancelling keeps it.
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setFrame(narrow, display: false)
        window.openSplitView()
        let tiled = NSRect(x: narrow.minX, y: narrow.minY - 100, width: narrow.width + 200, height: narrow.height + 100)
        nsWindow.setFrame(tiled, display: false)
        XCTAssertNotNil(window.waitingPane)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, tiled, "a size the person gave the window is kept")

        // Zoomed and back while the pane waits: leaving zoom returns to the grown windowed frame, and cancelling
        // still takes the pane's growth back. Cancelling while zoomed takes it back once the window is unzoomed.
        func openGrown() throws -> NSRect {
            window.sidebarItem.isCollapsed = true
            layout()
            nsWindow.setFrame(narrow, display: false)
            window.openSplitView()
            window.sidebarItem.isCollapsed = false
            layout()
            XCTAssertNotNil(window.waitingPane)
            XCTAssertGreaterThan(nsWindow.frame.width, narrow.width)
            return nsWindow.frame
        }
        func zoomAndSettle() async throws {
            nsWindow.zoom(nil)
            try await wait("the zoom to settle") { self.window.nativeTransition == nil }
        }
        var grown = try openGrown()
        try await zoomAndSettle()
        XCTAssertTrue(nsWindow.isZoomed)
        XCTAssertNotEqual(nsWindow.frame, grown)
        try await zoomAndSettle()
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertEqual(nsWindow.frame, grown)
        XCTAssertNotNil(window.waitingPane)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "the round trip through zoom leaves the growth the pane's")

        _ = try openGrown()
        try await zoomAndSettle()
        XCTAssertTrue(nsWindow.isZoomed)
        window.cancelPendingPane()
        XCTAssertNil(window.waitingPane)
        try await zoomAndSettle()
        XCTAssertEqual(nsWindow.frame, narrow, "growth left while zoomed goes once the window is unzoomed")

        // Cancelled while zoomed, then left zoom by a drag rather than a zoom: the dragged size is the person's, and
        // the frame is autosaved again at once.
        let dragAutosave = "LoonTestSplitFirstZoomDrag-\(UUID().uuidString)"
        XCTAssertTrue(nsWindow.setFrameAutosaveName(dragAutosave))
        _ = try openGrown()
        XCTAssertEqual(nsWindow.frameAutosaveName, "", "set aside while the pane waits")
        try await zoomAndSettle()
        window.cancelPendingPane()
        XCTAssertNotNil(window.growthAwaitingWindowedFrame)
        let dragged = NSRect(x: narrow.minX, y: narrow.minY, width: narrow.width + 50, height: narrow.height)
        nsWindow.setFrame(dragged, display: false)
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: nsWindow))
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertNil(window.growthAwaitingWindowedFrame)
        XCTAssertEqual(nsWindow.frame, dragged)
        XCTAssertEqual(nsWindow.frameAutosaveName, dragAutosave, "the window saves its frame again")
        nsWindow.setFrameAutosaveName("")
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(dragAutosave)")

        // Opened while zoomed, then unzoomed to a windowed frame too narrow for the panes: the growth the panes then
        // need is the pane's, and cancelling takes it back.
        window.sidebarItem.isCollapsed = false
        layout()
        nsWindow.setFrame(narrow, display: false)
        try await zoomAndSettle()
        XCTAssertTrue(nsWindow.isZoomed)
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        try await zoomAndSettle()
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width, "the windowed frame grew for the panes")
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "growth after leaving zoom is the pane's")

        // A pane opened while growth from one cancelled while zoomed waits takes that growth over.
        _ = try openGrown()
        try await zoomAndSettle()
        window.cancelPendingPane()
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertNil(window.growthAwaitingWindowedFrame)
        try await zoomAndSettle()
        XCTAssertNotNil(window.waitingPane, "unzooming leaves the new pane waiting")
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "both panes' growth goes with the second")

        // Zoomed, then brought back by a zoom to a size the person gave it before (a zoomed window dragged by its
        // title bar, then zoomed twice): that size is theirs, and cancelling keeps it.
        grown = try openGrown()
        try await zoomAndSettle()
        let theirs = NSRect(x: grown.minX, y: grown.minY - 60, width: grown.width + 80, height: grown.height + 60)
        XCTAssertTrue(window.windowShouldZoom(nsWindow, toFrame: theirs))
        nsWindow.setFrame(theirs, display: false)
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: nsWindow))
        XCTAssertNil(window.nativeTransition)
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertNotNil(window.waitingPane)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, theirs, "a size the window comes back at other than the pane's is the person's")

        // Cancelled while zoomed, then moved out of zoom by its title bar: the zoomed size is the person's now, the
        // frame is autosaved again at once, and the next pane counts none of it as its growth.
        let moveAutosave = "LoonTestSplitFirstZoomMove-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(moveAutosave)") }
        XCTAssertTrue(nsWindow.setFrameAutosaveName(moveAutosave))
        _ = try openGrown()
        try await zoomAndSettle()
        window.cancelPendingPane()
        XCTAssertNotNil(window.growthAwaitingWindowedFrame)
        nsWindow.setFrameOrigin(NSPoint(x: nsWindow.frame.minX + 30, y: nsWindow.frame.minY - 30))
        let movedOut = nsWindow.frame
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertNil(window.growthAwaitingWindowedFrame, "a move out of zoom settles the parked growth")
        XCTAssertEqual(nsWindow.frameAutosaveName, moveAutosave, "the window saves its frame again")
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, movedOut, "the next pane takes back no growth it did not make")
        nsWindow.setFrameAutosaveName("")

        // A zoom on a window on screen animates: AppKit passes frames on the way, neither zoomed nor a live resize,
        // and may end it as a live resize. None of them is the person's or the pane's.
        grown = try openGrown()
        XCTAssertTrue(window.windowShouldZoom(nsWindow, toFrame: nsWindow.frame.insetBy(dx: -150, dy: -100)))
        nsWindow.setFrame(grown.insetBy(dx: -60, dy: -40), display: false)
        nsWindow.setFrame(grown.insetBy(dx: -30, dy: -20), display: false)
        nsWindow.setFrame(grown, display: false)
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: nsWindow))
        XCTAssertNil(window.nativeTransition)
        XCTAssertNotNil(window.waitingPane)
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "frames on the way through a zoom leave the growth the pane's")

        // A window closed while its empty pane waits is left at the size it had, which is the one saved for it.
        let other = browser.openWindow(urls: [server.url("/page/third")])
        let otherWindow = try XCTUnwrap(other.window)
        let state = browser.state
        otherWindow.setContentSize(NSSize(width: 760, height: 700))
        let small = otherWindow.frame
        // A disposable autosave name: the frame saved under it is what the next window under that name would take.
        let autosave = "LoonTestSplitFirst-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(autosave)") }
        XCTAssertTrue(otherWindow.setFrameAutosaveName(autosave))
        func savedSize() -> NSSize? {
            guard let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(autosave)") else { return nil }
            let numbers = saved.split(separator: " ").compactMap { Double($0) }
            return numbers.count >= 4 ? NSSize(width: numbers[2], height: numbers[3]) : nil
        }
        other.openSplitView()
        XCTAssertNotNil(other.waitingPane)
        XCTAssertGreaterThan(otherWindow.frame.width, small.width)
        otherWindow.setFrameOrigin(NSPoint(x: otherWindow.frame.minX + 10, y: otherWindow.frame.minY))
        let moved = otherWindow.frame.origin
        XCTAssertNotEqual(savedSize(), otherWindow.frame.size, "the grown size is not saved while the pane waits")
        otherWindow.close()
        XCTAssertEqual(savedSize(), small.size, "the size saved at close is the one before the pane")
        XCTAssertNil(other.pendingPane)
        // The move made while the pane waited is the person's and stays; only the growth is taken back.
        XCTAssertEqual(otherWindow.frame, NSRect(origin: moved, size: small.size))
        XCTAssertEqual(browser.state.splitViews, state.splitViews)
    }

    func testGrowthAPaneMadeBeforeAZoomIsTakenBackWithGrowthTheZoomsReturnGaveIt() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        window.openSplitView(with: chat.nodeID)
        XCTAssertEqual(nsWindow.frame, narrow, "two panes fit without the sidebar")
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        let grown = nsWindow.frame
        XCTAssertGreaterThan(grown.width, narrow.width, "the window grew for the third pane")
        func zoomAndSettle() async throws {
            nsWindow.zoom(nil)
            try await wait("the zoom to settle") { self.window.nativeTransition == nil }
        }
        // Showing the sidebar while zoomed raises the window's minimum size, so AppKit returns it from zoom wider
        // than the frame it left: both that and the third pane's own growth are the pane's.
        try await zoomAndSettle()
        XCTAssertTrue(nsWindow.isZoomed)
        window.sidebarItem.isCollapsed = false
        layout()
        try await zoomAndSettle()
        XCTAssertFalse(nsWindow.isZoomed)
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, grown.width, "the window came back wider for the sidebar")
        window.sidebarItem.isCollapsed = true
        layout()
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frame, narrow, "cancelling takes back all the growth the pane needed")
    }

    func testAWindowOpenedWhileThePaneWaitsDoesNotTakeTheWaitingWindowsFrameName() async throws {
        _ = try await openTab("/page/notes", title: "Page notes")
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let small = nsWindow.frame
        // A disposable name, seeded with this window's frame, stands in for the one every browser window saves under.
        let autosave = "LoonTestSplitFirstOwner-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(autosave)") }
        XCTAssertTrue(nsWindow.setFrameAutosaveName(autosave))
        nsWindow.saveFrame(usingName: autosave)
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, small.width)
        let other = browser.openWindow(urls: [server.url("/page/third")])
        let otherWindow = try XCTUnwrap(other.window)
        defer { otherWindow.close() }
        otherWindow.setContentSize(NSSize(width: 1000, height: 800))
        browser.nameFrame(of: otherWindow, as: autosave, replacing: [])
        XCTAssertNotEqual(otherWindow.frameAutosaveName, autosave, "the second window does not take the name")
        XCTAssertEqual(otherWindow.frame.size, small.size, "the second window opens at the frame saved under the name")
        window.cancelPendingPane()
        XCTAssertEqual(nsWindow.frameAutosaveName, autosave, "the waiting window gets its name back")
        let saved = try XCTUnwrap(UserDefaults.standard.string(forKey: "NSWindow Frame \(autosave)"))
        let numbers = saved.split(separator: " ").compactMap { Double($0) }
        XCTAssertEqual(numbers.count >= 4 ? NSSize(width: numbers[2], height: numbers[3]) : nil, small.size)
    }

    func testLostRoomTakesBackTheWindowsGrowthAndGivesThePageTheLaunchersKeyboard() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.sidebarItem.isCollapsed = true
        layout()
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        window.openSplitView(with: chat.nodeID)
        XCTAssertEqual(nsWindow.frame, narrow, "two panes fit without the sidebar")
        let count = browser.state.nodes.count
        window.openSplitView()
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width, "the window grew for the third pane")
        XCTAssertTrue(bar.hasKeyboard)
        // Showing the sidebar needs more room than the window may now take. AppKit still widens the window to the
        // columns' minimums, past the cap, and with its maximum below its minimum AppKit calls it zoomed. The pane
        // goes, and Loon takes back all the growth made for it, with nothing setting the frame here.
        nsWindow.maxSize = narrow.size
        defer { nsWindow.maxSize = NSSize(width: 10000, height: 10000) }
        window.sidebarItem.isCollapsed = false
        layout()
        XCTAssertNil(window.waitingPane)
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(nsWindow.frame, narrow)
        XCTAssertTrue(nsWindow.firstResponder === chat.webView, "the page takes back the keyboard the launcher had")
        XCTAssertEqual(browser.state.nodes.count, count)
    }

    func testLostRoomLeavesTheKeyboardWithAControlFocusedWhileThePaneWaited() async throws {
        let notes = try await openTab("/page/notes", title: "Page notes")
        let count = browser.state.nodes.count
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        // ⌘L while the Add Pane launcher is still open puts the keyboard in the sidebar's address field.
        try performMenu("File", "Open Location…")
        XCTAssertTrue(window.sidebar.addressField.isEditing)
        nsWindow.maxSize = narrow.size
        defer { nsWindow.maxSize = NSSize(width: 10000, height: 10000) }
        XCTAssertEqual(commits { nsWindow.setFrame(narrow, display: false) }, 0)
        XCTAssertNil(window.waitingPane)
        XCTAssertTrue(window.sidebar.addressField.isEditing, "the address field keeps the keyboard")
        XCTAssertEqual(window.sidebar.noticeView.text, "Not enough room for another pane. Make the window larger.")
        XCTAssertTrue(window.selectedTab === notes)
        XCTAssertEqual(browser.state.nodes.count, count)
    }

    /// Closing one of the split's pages while the empty pane waits keeps a divider drag made just before the pane
    /// was added, as closing it would without the pane.
    func testADragHeldWhileThePaneWaitsSurvivesClosingOneOfTheSplitsPages() async throws {
        nsWindow.setContentSize(NSSize(width: 1600, height: 900))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        let third = try await openTab("/page/third", title: "Page third")
        window.select(notes)
        window.openSplitView(with: chat.nodeID)
        window.openSplitView(with: third.nodeID)
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, [notes, chat, third].map(\.nodeID))
        window.select(notes)
        _ = try XCTUnwrap(window.pageArea.grid.dividers.first).accessibilityPerformIncrement()
        let dragged = try XCTUnwrap(window.pageArea.shownLayout).widths
        XCTAssertNotEqual(dragged[0], dragged[1], accuracy: 0.001)
        XCTAssertEqual(commits { window.openSplitView() }, 0)
        XCTAssertNotNil(window.waitingPane)
        window.close(third)
        XCTAssertNil(window.waitingPane)
        // The two pages left keep their dragged widths relative to each other, on screen at once and then saved.
        let expected = [dragged[0], dragged[1]].map { $0 / (dragged[0] + dragged[1]) }
        layout()
        let shown = try XCTUnwrap(window.pageArea.shownLayout?.widths)
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(shown.first ?? 0, expected[0], accuracy: 0.001, "the panes show the widths that are saved")
        try await wait("the held shares to save for the pages left") {
            guard let widths = self.browser.state.splitViews[self.window.spaceID]?.widths, widths.count == 2 else { return false }
            return zip(widths, expected).allSatisfy { abs($0 - $1) < 0.001 }
        }
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, [notes, chat].map(\.nodeID))
    }

    func testARefusedChoiceLeavesThePaneWaiting() async throws {
        nsWindow.setContentSize(NSSize(width: 1400, height: 900))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        let before = browser.state.nodes.count
        window.openSplitView()
        let bar = try XCTUnwrap(window.commandBar)
        let placement = try XCTUnwrap(window.pendingPane?.placement)
        // Closing the tab reloads the launcher's rows, so the stale choice goes straight to confirmPane,
        // as a row picked just before the tab closed would.
        window.close(chat)
        var refusal: String?
        XCTAssertEqual(commits { refusal = window.confirmPane(placement, destination: .tab(chat.nodeID)) }, 0)
        XCTAssertEqual(refusal, "That tab is no longer available.")
        XCTAssertTrue(bar.isOpen)
        XCTAssertNotNil(window.waitingPane, "the empty pane is still there to fill or remove")
        XCTAssertNotNil(window.pendingPane)
        try pressEscape(bar)
        XCTAssertNil(window.waitingPane)
        XCTAssertEqual(window.pageArea.panes.count, 1)
        XCTAssertEqual(browser.state.nodes.count, before - 1)
    }

    func testAWaitingPaneIsNotThereAfterRelaunch() async throws {
        nsWindow.setContentSize(NSSize(width: 1400, height: 900))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.openSplitView(with: chat.nodeID)
        let members = try XCTUnwrap(window.shownSplit).members
        let count = browser.state.nodes.count
        window.openSplitView()
        XCTAssertEqual(window.pageArea.panes.count, 3)
        browser.flushSessionSaves()

        try relaunch()
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, members)
        XCTAssertEqual(browser.state.nodes.count, count)
        XCTAssertNil(window.waitingPane)
        XCTAssertFalse(window.pageArea.panes.contains { $0.isWaitingForPage })
    }
}
