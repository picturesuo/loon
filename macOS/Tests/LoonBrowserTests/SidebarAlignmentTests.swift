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
        let folder = NodeID(), nested = NodeID(), inner = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research", at: Location(.kept(window.profileID))),
            .createFolder(id: nested, title: "Archive", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: inner, url: server.url("/page/inner"), title: "Inner", at: Location(.kept(window.profileID), parent: nested)),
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
            // Arc sets a folder's name in bold and a tab's in regular (the approved Arc comparison), chosen or not.
            for selected in [false, true] {
                cell.setSelected(selected)
                XCTAssertEqual(cell.titleLabel.font?.fontDescriptor.symbolicTraits.contains(.bold), id != inner,
                               "level \(level), selected \(selected)")
            }
        }
    }

    /// The sidebar from its top down, as Arc lays it out (measured from pictures of it at 2x, after the report that the
    /// sidebar's spacing looked strange): 32 pt toolbar buttons, reload's center 22 pt from the right edge and Forward and
    /// Back 34 pt apart to its left; a 36 pt address field 6 pt under them, 8 pt from each edge; three 47 pt tiles to a row, 8 pt under
    /// it, 8 pt apart and 8 pt in, which fill it exactly; the space heading's center 26 pt below the tiles; the first
    /// row's icon one 41 pt row below the heading's; and the line above New Tab 18 pt from both edges, 28.5 pt below
    /// the last kept row's center, with New Tab's plus 58 pt below it. The toolbar's row is Loon's own: the person asked
    /// for the sidebar button "farther left underneath" the window buttons, so the row starts with it, 8 pt in, and is
    /// centered 58 pt below the top, 34 pt under those buttons.
    func testTheToolbarAddressFieldTilesHeadingAndLineSitWhereArcsDo() throws {
        let sidebar = window.sidebar
        let ids = (0..<4).map { _ in NodeID() }, kept = NodeID()
        try browser.tryPerform(ids.enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/f\(index)"), title: "Pinned \(index)", at: Location(.favorites(window.profileID)))
        } + [.openTab(id: kept, url: server.url("/page/kept"), title: "Kept", at: Location(.kept(window.profileID)))])
        window.window?.layoutIfNeeded()
        let root = sidebar.contentView!
        XCTAssertEqual(root.bounds.width, 250, accuracy: 0.01, "a new space's sidebar, the width Arc was measured at")
        func frame(_ view: NSView) -> NSRect {
            let rect = view.convert(view.bounds, to: root)
            // From the top, whichever way the root counts.
            return root.isFlipped ? rect : NSRect(x: rect.minX, y: root.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let width = root.bounds.width

        let back = frame(sidebar.backButton), forward = frame(sidebar.forwardButton), reload = frame(sidebar.reloadButton)
        for button in [back, forward, reload] {
            XCTAssertEqual(button.size, NSSize(width: 32, height: 32))
            XCTAssertEqual(button.midY, 58, accuracy: 0.01, "toolbar buttons centered 58 pt below the top")
        }
        XCTAssertEqual(width - reload.midX, 22, accuracy: 0.5)
        XCTAssertEqual(reload.midX - forward.midX, 34, accuracy: 0.5)
        XCTAssertEqual(forward.midX - back.midX, 34, accuracy: 0.5)

        XCTAssertEqual(frame(sidebar.sidebarButton), NSRect(x: 8, y: 42, width: 32, height: 32))

        let address = frame(sidebar.addressField)
        XCTAssertEqual(address.minY, 80, accuracy: 0.5)
        XCTAssertEqual(address.height, 36)
        XCTAssertEqual(address.minX, 8)
        XCTAssertEqual(width - address.maxX, 8, accuracy: 0.5)

        let tiles = sidebar.favoritesGrid.tiles.map(frame)
        XCTAssertEqual(tiles.count, 4)
        XCTAssertEqual(tiles[0].minX, 8)
        XCTAssertEqual(tiles[0].minY - address.maxY, 8, accuracy: 0.01, "the tiles start 8 pt under the address field")
        XCTAssertEqual(tiles[0].height, 47)
        XCTAssertEqual(tiles[1].minX - tiles[0].maxX, 8, accuracy: 0.5, "8 pt between tiles")
        XCTAssertEqual(tiles[3].minY - tiles[0].maxY, 8, accuracy: 0.5, "8 pt between rows, three to a row")
        XCTAssertEqual(tiles[0].width, 72.67, accuracy: 0.01, "a third of what 250 pt leaves")
        XCTAssertEqual(width - tiles[2].maxX, 8, accuracy: 0.01, "the third tile ends 8 pt from the edge")
        XCTAssertEqual(frame(sidebar.spaceHeading).midY - tiles[3].maxY, 26, accuracy: 0.5)
        let heading = sidebar.spaceHeading
        XCTAssertEqual(outlineX(of: heading.iconView, in: root), 18, accuracy: 0.5, "the heading's icon in the rows' icon column")
        XCTAssertEqual(outlineX(of: heading.nameField, in: root), 44.5, accuracy: 0.5, "its name where the titles start")

        // The one kept row is both the first under the heading and the last above the line.
        let keptCell = try XCTUnwrap(cell(of: kept))
        keptCell.layoutSubtreeIfNeeded()
        let keptIcon = frame(keptCell.icon).midY
        XCTAssertEqual(keptIcon - frame(heading.iconView).midY, 41, accuracy: halfPointAccuracy, "the first row's icon one row below the heading's")

        let newTab = try newTabRow()
        newTab.layoutSubtreeIfNeeded()
        XCTAssertTrue(newTab.showsLine, "a kept tab is set apart from the tabs")
        let lineFrame = frame(newTab.line)
        XCTAssertEqual(lineFrame.minX, 18, accuracy: 0.5)
        XCTAssertEqual(width - lineFrame.maxX, 18, accuracy: 0.5)
        XCTAssertEqual(lineFrame.height, 1)
        XCTAssertEqual(lineFrame.minY - keptIcon, 28.5, accuracy: halfPointAccuracy, "the line 28.5 pt below the last kept row's center")
        XCTAssertEqual(frame(newTab.plus).midY - keptIcon, 58, accuracy: halfPointAccuracy, "New Tab's plus 58 pt below it")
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
                                         at: Location(.kept(window.profileID)))])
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
