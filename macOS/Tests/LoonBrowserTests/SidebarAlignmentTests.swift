// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Where the sidebar's rows put their parts, read from the real views of a hidden window, against Arc's sidebar
/// measured at 2x: folders show no disclosure triangle and their glyph sits in the icon column at every depth, and the
/// New Tab row's words line up with the tab titles under it.
@MainActor
final class SidebarAlignmentTests: ShellTestCase {
    var outline: SidebarOutlineView { window.sidebar.outlineView }

    /// Where a view's words or picture start, in the outline or `container`, whose left edges are the sidebar's.
    func outlineX(of view: NSView, in container: NSView? = nil) -> CGFloat {
        view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: container ?? outline).minX
    }

    func testFoldersHaveNoTriangleAndTheirIconsSitInTheIconColumnAtEveryDepth() throws {
        let space = window.spaceID
        let folder = NodeID(), nested = NodeID(), inner = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research", at: Location(.kept(space))),
            .createFolder(id: nested, title: "Archive", at: Location(.kept(space), parent: folder)),
            .openTab(id: inner, url: server.url("/page/inner"), title: "Inner", at: Location(.kept(space), parent: nested)),
        ])
        window.setFolder(folder, expanded: true)
        window.setFolder(nested, expanded: true)
        window.window?.layoutIfNeeded()
        XCTAssertEqual(outline.indentationPerLevel, 14, "a new space's 250 pt sidebar keeps 14 pt levels")
        for (id, level) in [(folder, 1), (nested, 2), (inner, 3)] {
            let row = window.sidebar.row(of: id)
            XCTAssertGreaterThanOrEqual(row, 0)
            XCTAssertEqual(outline.level(forRow: row), level)
            XCTAssertTrue(outline.frameOfOutlineCell(atRow: row).isEmpty, "no triangle at level \(level)")
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeCellView)
            cell.layoutSubtreeIfNeeded()
            XCTAssertEqual(outlineX(of: cell.icon), 18 + 14 * CGFloat(level - 1), accuracy: 0.5,
                           "the icon at level \(level) is 18 pt in, 14 pt further per level")
        }
    }

    /// The sidebar's top, as Arc lays it out (measured at 2x): 28 pt toolbar buttons centered 23.5 pt below the top,
    /// reload's center 22 pt from the right edge and Forward and Back 34 pt apart to its left; a 36 pt address field 46 pt
    /// below the top, 8 pt from each edge; three 47 pt tiles to a row, 8 pt apart and 8 pt in; the space heading's center
    /// 26 pt below the tiles; and the line above New Tab 18 pt from both edges.
    func testTheToolbarAddressFieldTilesHeadingAndLineSitWhereArcsDo() throws {
        let sidebar = window.sidebar
        let ids = (0..<4).map { _ in NodeID() }
        try browser.tryPerform(ids.enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/f\(index)"), title: "Pinned \(index)", at: Location(.favorites(window.profileID)))
        } + [.openTab(url: server.url("/page/kept"), title: "Kept", at: Location(.kept(window.spaceID)))])
        window.window?.layoutIfNeeded()
        let root = sidebar.contentView!
        func frame(_ view: NSView) -> NSRect {
            let rect = view.convert(view.bounds, to: root)
            // From the top, whichever way the root counts.
            return root.isFlipped ? rect : NSRect(x: rect.minX, y: root.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        XCTAssertEqual(window.sidebarWidth, 250, accuracy: 0.5, "a new space's sidebar")
        let width = root.bounds.width

        let back = frame(sidebar.backButton), forward = frame(sidebar.forwardButton), reload = frame(sidebar.reloadButton)
        for button in [back, forward, reload] {
            XCTAssertEqual(button.size, NSSize(width: 28, height: 28))
            XCTAssertEqual(button.midY, 23.5, accuracy: 0.5, "toolbar buttons centered 23.5 pt below the top")
        }
        XCTAssertEqual(width - reload.midX, 22, accuracy: 0.5)
        XCTAssertEqual(reload.midX - forward.midX, 34, accuracy: 0.5)
        XCTAssertEqual(forward.midX - back.midX, 34, accuracy: 0.5)
        XCTAssertEqual(frame(sidebar.toggleButton).midY, 23.5, accuracy: 0.5)

        let address = frame(sidebar.addressField)
        XCTAssertEqual(address.minY, 46, accuracy: 0.5)
        XCTAssertEqual(address.height, 36)
        XCTAssertEqual(address.minX, 8)
        XCTAssertEqual(width - address.maxX, 8, accuracy: 0.5)

        let tiles = sidebar.favoritesGrid.tiles.map(frame)
        XCTAssertEqual(tiles.count, 4)
        XCTAssertEqual(tiles[0].minX, 8)
        XCTAssertEqual(tiles[0].height, 47)
        XCTAssertEqual(tiles[1].minX - tiles[0].maxX, 8, accuracy: 0.5, "8 pt between tiles")
        XCTAssertEqual(tiles[3].minY - tiles[0].maxY, 8, accuracy: 0.5, "8 pt between rows, three to a row")
        XCTAssertEqual(width - tiles[2].maxX, 8, accuracy: 1, "the third tile ends 8 pt from the edge, give or take rounding")
        XCTAssertEqual(frame(sidebar.spaceHeading).midY - tiles[3].maxY, 26, accuracy: 0.5)
        let heading = sidebar.spaceHeading
        XCTAssertEqual(outlineX(of: heading.iconView, in: root), 18, accuracy: 0.5, "the heading's icon in the rows' icon column")
        XCTAssertEqual(outlineX(of: heading.nameField, in: root), 44.5, accuracy: 0.5, "its name where the titles start")

        let newTab = try newTabRow()
        newTab.layoutSubtreeIfNeeded()
        XCTAssertTrue(newTab.showsLine, "a kept tab is set apart from the tabs")
        let lineFrame = frame(newTab.line)
        XCTAssertEqual(lineFrame.minX, 18, accuracy: 0.5)
        XCTAssertEqual(width - lineFrame.maxX, 18, accuracy: 0.5)
        XCTAssertEqual(lineFrame.height, 1)
    }

    /// The New Tab row's hover pill starts left of its cell, where its button does not reach; a click there opens the
    /// launcher too, and a click left of the pill does not.
    func testTheWholeNewTabPillIsClickable() throws {
        window.window?.layoutIfNeeded()
        let newTab = try newTabRow()
        let rowView = try XCTUnwrap(newTab.superview as? TabRowView)
        XCTAssertGreaterThan(newTab.frame.minX, 10, "the cell starts right of x = 10, so the click below misses its button")
        let nsWindow = try XCTUnwrap(window.window)
        // The pill's top, under the line (row views are flipped).
        let top = newTab.frame.minY + (newTab.showsLine ? NewTabRowView.lineHeight : 0) - 1
        func click(atX x: CGFloat, y: CGFloat? = nil) throws {
            let y = y ?? newTab.frame.maxY - 8   // in the pill
            let location = rowView.convert(NSPoint(x: x, y: y), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1))
            }
            // The release is queued first, so a click AppKit tracks ends at once.
            NSApp.postEvent(try event(.leftMouseUp), atStart: false)
            rowView.mouseDown(with: try event(.leftMouseDown))
            while let pending = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) {
                _ = pending
            }
        }
        try click(atX: 2)
        XCTAssertNotEqual(window.commandBar?.isOpen, true, "a click left of the pill does nothing")
        try click(atX: 8.5, y: top + 0.5)
        XCTAssertNotEqual(window.commandBar?.isOpen, true, "nor does one outside the pill's rounded corner")
        try click(atX: 10)
        XCTAssertEqual(window.commandBar?.isOpen, true, "a click on the pill outside the cell opens the launcher")
    }

    // Rows should look like Arc's, measured from a picture of its sidebar at 2x: a 16 pt icon 18 pt from the sidebar's
    // edge, 14 pt words 44.5 pt from it, and a row every 41 pt.
    func testRowsHaveArcsIconSizeGapWordsAndSpacing() throws {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: try XCTUnwrap(URL(string: "https://mail.example.com/inbox")), title: "Inbox",
                                         at: Location(.kept(window.spaceID)))])
        window.window?.layoutIfNeeded()
        let row = window.sidebar.row(of: id)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeCellView)
        cell.layoutSubtreeIfNeeded()
        // A kept row of a site with no saved artwork: its icon is the site's 16 pt letter, a bitmap, not a symbol.
        let icon = cell.icon.alignmentRect(forFrame: cell.icon.frame)
        XCTAssertEqual(icon.size, NSSize(width: 16, height: 16))
        let title = cell.titleLabel
        let words = title.alignmentRect(forFrame: title.frame)
        XCTAssertEqual(outlineX(of: cell.icon), 18, accuracy: 0.5, "the icon starts 18 pt from the sidebar's edge")
        XCTAssertEqual(outlineX(of: title), 44.5, accuracy: 0.5, "the words start 44.5 pt from it")
        XCTAssertEqual(title.font?.pointSize, 14)
        XCTAssertEqual(words.midY, icon.midY, accuracy: 0.5, "the words sit level with the icon")
        XCTAssertEqual(outline.rect(ofRow: row).height, 41, "one row every 41 pt, the outline's 2 pt between rows included")
    }

    func testTheNewTabRowsWordsLineUpWithTabTitles() throws {
        window.window?.layoutIfNeeded()
        let tab = try XCTUnwrap(window.selectedTab, "the test's blank tab")
        let row = window.sidebar.row(of: tab.nodeID)
        XCTAssertEqual(outline.level(forRow: row), 1, "a top-level tab")
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeCellView)
        cell.layoutSubtreeIfNeeded()
        let title = cell.titleLabel
        let titleX = cell.convert(title.alignmentRect(forFrame: title.frame), to: outline).minX

        let newTab = try newTabRow()
        newTab.layoutSubtreeIfNeeded()
        let label = newTab.label
        let labelX = newTab.convert(label.alignmentRect(forFrame: label.frame), to: outline).minX
        XCTAssertEqual(labelX, titleX, accuracy: 0.5, "New Tab starts where the tab titles do")
    }
}
