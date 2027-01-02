// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// A split whose pages all sit in Tabs shows as one row of equal halves in its first page's place, as in Arc
/// (asked for with a picture of Arc's split row). A click on a half shows the split with that page focused, the
/// keyboard's pane is outlined, the row's menu separates it, dragging the row moves every page and dragging a half
/// out separates that page. A page that is a favorite or sits in another list keeps its own row and split badge.
@MainActor
final class SplitRowTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var sidebar: SidebarViewController { window.sidebar }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    /// Pages opened as tabs of their own, in the order given.
    private func pages(_ names: [String]) async throws -> [BrowserTab] {
        var tabs: [BrowserTab] = []
        for name in names { tabs.append(try await openTabAlone("/page/\(name)", title: "Page \(name)")) }
        return tabs
    }

    /// The outline's split rows, each as its pages' ids in the halves' order.
    private func splitRows() -> [[NodeID]] {
        (0..<sidebar.outlineView.numberOfRows).compactMap { row in
            (sidebar.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? SplitRowCellView)?.members
        }
    }

    /// The node ids of the outline's rows in the Tabs list, top to bottom (a split row by its first page).
    private func tabRows() -> [NodeID] {
        let section = sidebar.item(.section(.temporary))
        return sidebar.children(of: section).compactMap(\.nodeID)
    }

    private func splitCell() throws -> SplitRowCellView {
        let lead = try XCTUnwrap(sidebar.splitRow?.lead)
        return try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: sidebar.row(of: lead), makeIfNecessary: true) as? SplitRowCellView)
    }

    /// The middle of a page's half, in the outline's coordinates.
    private func center(of id: NodeID) throws -> NSPoint {
        layout()
        let half = try XCTUnwrap(sidebar.nodeCell(of: id))
        return sidebar.outlineView.convert(NSPoint(x: half.bounds.midX, y: half.bounds.midY), from: half)
    }

    /// The row as it reads: one row per split, the halves in reading order, side by side inside it, each a 16 pt
    /// icon, with only `focused`'s half outlined. The halves are equal, except where equal halves would each be too
    /// narrow to read: there `focused`'s half takes the room and the others show their icons alone.
    private func assertSplitRow(_ tabs: [BrowserTab], focused: BrowserTab?, file: StaticString = #filePath, line: UInt = #line) throws {
        layout()
        let ids = tabs.map(\.nodeID)
        XCTAssertEqual(splitRows(), [ids], "one split row, its halves in the split's order", file: file, line: line)
        let firstInList = try XCTUnwrap(temporaryNodes.first { ids.contains($0.id) }?.id)
        XCTAssertEqual(tabRows().filter { ids.contains($0) }, [firstInList], "the row takes the first page's place; the others have none",
                       file: file, line: line)
        XCTAssertEqual(tabRows().count, temporaryNodes.count - ids.count + 1, file: file, line: line)
        let cell = try splitCell()
        let widths = cell.halves.map(\.frame.width)
        let equal = widths.reduce(0, +) / CGFloat(widths.count)
        if let focused, tabs.count > 2, equal < SplitRowCellView.readableWidth {
            for (half, tab) in zip(cell.halves, tabs) where tab !== focused {
                XCTAssertEqual(half.frame.width, SplitRowCellView.iconWidth, accuracy: 1, "the others show their icons", file: file, line: line)
                XCTAssertTrue(half.titleLabel.isHidden, file: file, line: line)
            }
        } else {
            XCTAssertLessThanOrEqual((widths.max() ?? 0) - (widths.min() ?? 0), 1, "equal halves: \(widths)", file: file, line: line)
        }
        for (left, right) in zip(cell.halves, cell.halves.dropFirst()) {
            XCTAssertEqual(right.frame.minX - left.frame.maxX, SplitRowCellView.gap, accuracy: 1, "side by side", file: file, line: line)
        }
        let rowView = try XCTUnwrap(cell.superview, file: file, line: line)
        let span = rowView.convert(cell.halves.first!.frame.union(cell.halves.last!.frame), from: cell)
        XCTAssertEqual(span.minX, 11, accuracy: 1, "the halves start inside the row's rounded fill", file: file, line: line)
        XCTAssertEqual(span.maxX, rowView.bounds.maxX - 11, accuracy: 1, "and end inside it", file: file, line: line)
        for (half, tab) in zip(cell.halves, tabs) {
            XCTAssertEqual(half.icon.frame.size, NSSize(width: 16, height: 16), file: file, line: line)
            XCTAssertEqual(half.isFocusedHalf, tab === focused, "only the focused pane's half is outlined", file: file, line: line)
            XCTAssertTrue(half.badge.isHidden, "a half shows no split badge", file: file, line: line)
            XCTAssertTrue(half.closeButton.isHidden, "a half's close button waits for the pointer", file: file, line: line)
        }
        XCTAssertEqual(sidebar.outlineView.selectedRow >= 0 && sidebar.outlineView.selectedRow == sidebar.row(of: ids[0]), focused != nil,
                       "the row is selected while one of its pages is", file: file, line: line)
    }

    func testTwoThreeAndFourPageSplitsShowAsOneRowInTheFirstPagesPlace() async throws {
        let tabs = try await pages(["one", "two", "three", "four", "five"])
        window.select(node: tabs[1].nodeID)
        window.openSplitView(with: tabs[3].nodeID)
        try assertSplitRow([tabs[1], tabs[3]], focused: tabs[3])
        XCTAssertEqual(sidebar.nodeCell(of: tabs[1].nodeID)?.titleLabel.stringValue, "Page two")
        XCTAssertEqual(sidebar.nodeCell(of: tabs[3].nodeID)?.accessibilityLabel(), "Page four, in split view on the right")

        window.openSplitView(with: tabs[0].nodeID)
        try assertSplitRow([tabs[1], tabs[3], tabs[0]], focused: tabs[0])
        window.openSplitView(with: tabs[4].nodeID)
        try assertSplitRow([tabs[1], tabs[3], tabs[0], tabs[4]], focused: tabs[4])
        XCTAssertTrue(window.pageArea.isSplit)

        // Another page selected: the split leaves the screen, its row stays, with nothing outlined.
        window.select(node: tabs[2].nodeID)
        XCTAssertNil(window.shownSplit)
        try assertSplitRow([tabs[1], tabs[3], tabs[0], tabs[4]], focused: nil)
    }

    func testAClickOnAHalfShowsTheSplitWithThatPaneFocusedAndTheKeyboardMovesTheOutline() async throws {
        let tabs = try await pages(["left", "right", "other"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        window.select(node: tabs[2].nodeID)
        XCTAssertNil(window.shownSplit)

        // A press on the left half selects the row, as AppKit does on mouse down.
        sidebar.outlineView.clickedPointForTesting = try center(of: tabs[0].nodeID)
        defer { sidebar.outlineView.clickedPointForTesting = nil; sidebar.outlineView.clickedRowForTesting = nil }
        sidebar.outlineView.selectRowIndexes(IndexSet(integer: sidebar.row(of: tabs[0].nodeID)), byExtendingSelection: false)
        XCTAssertTrue(window.selectedTab === tabs[0], "the left half's page has the keyboard")
        XCTAssertEqual(window.shownSplit?.members, [tabs[0].nodeID, tabs[1].nodeID], "and the split shows")
        try assertSplitRow([tabs[0], tabs[1]], focused: tabs[0])

        // A click on the other half of the selected row moves the keyboard there.
        sidebar.outlineView.clickedPointForTesting = try center(of: tabs[1].nodeID)
        sidebar.outlineView.clickedRowForTesting = sidebar.row(of: tabs[1].nodeID)
        sidebar.outlineClicked()
        XCTAssertTrue(window.selectedTab === tabs[1])
        XCTAssertTrue(window.focusedPane.shownTab === tabs[1])
        try assertSplitRow([tabs[0], tabs[1]], focused: tabs[1])

        // The keyboard's twin moves the outline with it.
        try performMenu("Tabs", "Focus Left Side")
        try assertSplitRow([tabs[0], tabs[1]], focused: tabs[0])

        // Chosen by the keyboard in the list, the row brings back the page that last had the keyboard.
        window.select(node: tabs[2].nodeID)
        sidebar.outlineView.clickedPointForTesting = nil
        sidebar.outlineView.selectRowIndexes(IndexSet(integer: sidebar.row(of: tabs[0].nodeID)), byExtendingSelection: false)
        XCTAssertTrue(window.selectedTab === tabs[0])
        XCTAssertNotNil(window.shownSplit)

        // VoiceOver presses a half as a click does.
        window.select(node: tabs[2].nodeID)
        let right = try XCTUnwrap(sidebar.nodeCell(of: tabs[1].nodeID))
        XCTAssertEqual(right.accessibilityRole(), .button)
        XCTAssertTrue(right.accessibilityPerformPress())
        XCTAssertTrue(window.selectedTab === tabs[1])
        XCTAssertNotNil(window.shownSplit)
    }

    func testHoveringAHalfShowsItsCloseButtonWhichClosesThatPage() async throws {
        let tabs = try await pages(["left", "right", "third"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        window.openSplitView(with: tabs[2].nodeID)
        layout()
        let left = try XCTUnwrap(sidebar.nodeCell(of: tabs[0].nodeID)), middle = try XCTUnwrap(sidebar.nodeCell(of: tabs[1].nodeID))
        XCTAssertTrue(left.closeButton.isHidden && middle.closeButton.isHidden)
        middle.setHover(true)
        XCTAssertFalse(middle.closeButton.isHidden, "the half under the pointer shows its close button")
        XCTAssertTrue(left.closeButton.isHidden, "the others do not")
        XCTAssertTrue(middle.closeButton.frame.maxX <= middle.bounds.maxX && middle.closeButton.frame.minX >= 0, "inside its own half")
        middle.closeButton.performClick(nil)
        XCTAssertTrue(tabs[1].isClosed || state.nodes[tabs[1].nodeID] == nil, "the middle page closed")
        try assertSplitRow([tabs[0], tabs[2]], focused: window.selectedTab === tabs[0] ? tabs[0] : tabs[2])
    }

    func testAFavoriteOrAPageInAnotherListKeepsTodaysRowsAndBadges() async throws {
        let tabs = try await pages(["left", "right"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        try assertSplitRow(tabs, focused: tabs[1])

        // Kept: the left page sits in the kept list, the right one in Tabs.
        try performContextMenu("Keep Tab", for: tabs[0].nodeID)
        layout()
        XCTAssertEqual(splitRows(), [], "no split row across two lists")
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, tabs.map(\.nodeID), "the split itself is unchanged")
        for (tab, side) in zip(tabs, ["left", "right"]) {
            let cell = try XCTUnwrap(cell(of: tab), "each page has its own row")
            XCTAssertFalse(cell.isHalf)
            XCTAssertEqual(cell.badge.image?.accessibilityDescription, "In split view, on the \(side)")
        }

        // Back in one list, then the right page a favorite: its tile keeps the badge, the left page its row.
        try performContextMenu("Unkeep Tab", for: tabs[0].nodeID)
        layout()
        XCTAssertEqual(splitRows(), [tabs.map(\.nodeID)])
        try performContextMenu("Add to Favorites", for: tabs[1].nodeID)
        layout()
        XCTAssertEqual(splitRows(), [])
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, tabs.map(\.nodeID))
        XCTAssertEqual(cell(of: tabs[0])?.badge.image?.accessibilityDescription, "In split view, on the left")
        let tile = try XCTUnwrap(sidebar.favoritesGrid.tiles.first { $0.nodeID == tabs[1].nodeID })
        XCTAssertFalse(tile.splitBadge.isHidden, "the favorite's tile keeps its split badge")
    }

    func testTheRowMenuSeparatesTheSplitIntoARowForEachPage() async throws {
        let tabs = try await pages(["left", "right"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        let titles = window.contextMenuItems(for: tabs[0].nodeID).map(\.title)
        XCTAssertTrue(titles.contains("Separate Split"))
        XCTAssertFalse(titles.contains("Close Split View"), "one item ends the split")
        try performContextMenu("Separate Split", for: tabs[0].nodeID)
        layout()
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertEqual(splitRows(), [])
        XCTAssertGreaterThanOrEqual(sidebar.row(of: tabs[0].nodeID), 0)
        XCTAssertNotEqual(sidebar.row(of: tabs[0].nodeID), sidebar.row(of: tabs[1].nodeID), "a row for each page")
        XCTAssertFalse(tabs[0].isClosed || tabs[1].isClosed, "both pages stay open")
    }

    func testDraggingTheRowMovesEveryPageAndDraggingAHalfOutSeparatesIt() async throws {
        let tabs = try await pages(["one", "two", "three", "four"])
        window.select(node: tabs[1].nodeID)
        window.openSplitView(with: tabs[3].nodeID)
        let members = [tabs[1].nodeID, tabs[3].nodeID]
        let inListOrder = temporaryNodes.map(\.id).filter(members.contains)

        // The row's drag carries both pages, in their list order, and drops them together in the kept list.
        let drag = try dragPasteboard(for: [try XCTUnwrap(sidebar.splitRow?.lead)])
        XCTAssertEqual(SidebarViewController.draggedNodeIDs(drag.draggingPasteboard), inListOrder)
        let kept = sidebar.item(.section(.kept))
        XCTAssertEqual(validateDrop(drag, item: kept, index: 0), .move)
        XCTAssertTrue(acceptDrop(drag, item: kept, index: 0))
        sidebar.halfDragEnded(at: .zero, operation: .move)
        sidebar.sidebarDragDidEnd()
        layout()
        XCTAssertEqual(state.children(of: .kept(window.profileID)).map(\.id), inListOrder, "both pages moved")
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, members, "still one split")
        XCTAssertEqual(splitRows(), [], "kept tabs show in every space, so each keeps a row of its own")
        for id in members { XCTAssertGreaterThanOrEqual(sidebar.row(of: id), 0) }

        // Back in Tabs the two are one row again.
        try browser.tryPerform([.move(inListOrder, to: Location(.temporary(window.spaceID), index: 0))])
        layout()
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, members)
        XCTAssertEqual(splitRows(), [members])

        // A half let go back on its own row changes nothing.
        XCTAssertNotNil(sidebar.halfPasteboardWriter(tabs[3].nodeID))
        let row = sidebar.outlineView.rect(ofRow: sidebar.row(of: tabs[3].nodeID))
        let onRow = try XCTUnwrap(window.window).convertToScreen(sidebar.outlineView.convert(NSRect(x: row.midX, y: row.midY, width: 0, height: 0), to: nil)).origin
        sidebar.halfDragEnded(at: onRow, operation: [])
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, members)

        // A half dragged out and dropped in Tabs leaves the split; both pages stay open.
        let halfWriter = try XCTUnwrap(sidebar.halfPasteboardWriter(tabs[3].nodeID))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([halfWriter])
        let halfDrag = FakeDrag(pasteboard: pasteboard, source: sidebar.outlineView)
        XCTAssertEqual(SidebarViewController.draggedNodeIDs(pasteboard), [tabs[3].nodeID], "only that page")
        let tabsSection = sidebar.item(.section(.temporary))
        XCTAssertTrue(acceptDrop(halfDrag, item: tabsSection, index: 0))
        sidebar.halfDragEnded(at: .zero, operation: .move)
        layout()
        XCTAssertNil(state.splitViews[window.spaceID], "a split of two ends when one page leaves")
        XCTAssertEqual(splitRows(), [])
        XCTAssertEqual(state.children(of: .temporary(window.spaceID)).first?.id, tabs[3].nodeID)
        XCTAssertFalse(tabs[1].isClosed || tabs[3].isClosed)
    }

    func testTheSplitRowComesBackAfterARelaunch() async throws {
        let tabs = try await pages(["left", "middle", "right"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        window.openSplitView(with: tabs[2].nodeID)
        let members = tabs.map(\.nodeID)
        try relaunch()
        layout()
        XCTAssertEqual(splitRows(), [members], "the row comes from the saved split alone")
        let cell = try splitCell()
        XCTAssertEqual(cell.halves.map(\.titleLabel.stringValue), ["Page left", "Page middle", "Page right"])
        XCTAssertEqual(cell.halves.filter(\.isFocusedHalf).compactMap(\.nodeID), [members[2]], "the page that had the keyboard")
    }

    /// The row at the sidebar's narrowest, default and widest widths: halves stay inside the row, the focused page's
    /// title reads, and a half too narrow for words shows its icon alone in its middle. Pictures go to LOON_TEST_ARTIFACTS.
    func testTheSplitRowAtNarrowDefaultAndWideSidebars() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let tabs = try await pages(["Calendar", "Mentors", "Notes", "Inbox", "Other"])
        window.select(node: tabs[0].nodeID)
        window.openSplitView(with: tabs[1].nodeID)
        for count in [2, 3, 4] {
            if count > 2 { window.openSplitView(with: tabs[count - 1].nodeID) }
            for width in [180.0, 260, 320] {
                browser.perform([.setSidebarWidth(width)], in: window)
                layout()
                try assertSplitRow(Array(tabs.prefix(count)), focused: tabs[count - 1])
                let cell = try splitCell()
                for half in cell.halves {
                    if half.titleLabel.isHidden { XCTAssertEqual(half.icon.frame.midX, half.bounds.midX, accuracy: 1) }
                    else {
                        // Words or none: a shown title has room for its first two letters and the ellipsis (plus the
                        // label cell's 4 pt of padding), never the ellipsis alone four pages once showed beside each icon.
                        let font = try XCTUnwrap(half.titleLabel.font)
                        let least = (String(half.titleLabel.stringValue.prefix(2)) + "…") as NSString
                        XCTAssertGreaterThanOrEqual(half.titleLabel.frame.width, least.size(withAttributes: [.font: font]).width + 4,
                                                    "\(count) pages at \(Int(width)) pt show some of each title")
                    }
                }
                // The review found three and four pages at 260 pt cut to "Sear…", "Rele…": the page with the
                // keyboard now shows at least ten characters of its title.
                if width == 260, count > 2 {
                    let focusedHalf = try XCTUnwrap(cell.halves.last)
                    let font = try XCTUnwrap(focusedHalf.titleLabel.font)
                    let ten = (String(focusedHalf.titleLabel.stringValue.prefix(10)) + "…") as NSString
                    XCTAssertFalse(focusedHalf.titleLabel.isHidden, "\(count) pages at \(Int(width)) pt")
                    XCTAssertGreaterThanOrEqual(focusedHalf.titleLabel.frame.width, ten.size(withAttributes: [.font: font]).width + 4,
                                                "the focused page's title reads: \(count) pages at \(Int(width)) pt")
                }
                let widths = cell.halves.map(\.frame.width)
                if count == 2 || (width == 320 && count == 3) {
                    XCTAssertLessThanOrEqual((widths.max() ?? 0) - (widths.min() ?? 0), 1, "equal halves: \(widths)")
                    XCTAssertTrue(cell.halves.allSatisfy { !$0.titleLabel.isHidden },
                                  "two pages, and three at the widest sidebar, show words in every half: \(count) pages at \(Int(width)) pt")
                }
                if artifactsDirectory() != nil {
                    try await Task.sleep(for: .milliseconds(150))
                    layout()
                    try await saveScreenshot("split-row-\(count)-pages-\(Int(width))pt", appearance: .aqua)
                }
            }
        }
        try await saveScreenshot("split-row-4-pages-320pt-dark", appearance: .darkAqua)
    }
}
