// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Where the sidebar's rows put their parts, read from the real views of a hidden window: a folder's
/// disclosure triangle sits just before its icon at every depth, and the New Tab row's words line up with
/// the tab titles under it.
@MainActor
final class SidebarAlignmentTests: ShellTestCase {
    var outline: SidebarOutlineView { window.sidebar.outlineView }

    func testDisclosureTrianglesSitBeforeTheirFolderAtEveryDepth() throws {
        let space = window.spaceID
        let folder = NodeID(), nested = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research", at: Location(.kept(space))),
            .createFolder(id: nested, title: "Archive", at: Location(.kept(space), parent: folder)),
            .openTab(url: server.url("/page/inner"), title: "Inner", at: Location(.kept(space), parent: nested)),
        ])
        window.setFolder(folder, expanded: true)
        window.setFolder(nested, expanded: true)
        window.window?.layoutIfNeeded()
        for (id, level) in [(folder, 1), (nested, 2)] {
            let row = window.sidebar.row(of: id)
            XCTAssertGreaterThanOrEqual(row, 0)
            XCTAssertEqual(outline.level(forRow: row), level)
            let triangle = outline.frameOfOutlineCell(atRow: row)
            XCTAssertFalse(triangle.isEmpty, "a folder at level \(level) has a triangle")
            XCTAssertEqual(triangle.minX, outline.frameOfCell(atColumn: 0, row: row).minX - 10,
                           "the triangle at level \(level) sits just before the folder's icon")
        }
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

    // Rows should look like Arc's, measured from a picture of its sidebar at 2x: a 16 pt icon, its words starting
    // 11 to 12 pt after it (10 pt of room plus the label's own inset), words about 14 pt, and a row every 41 pt.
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
        XCTAssertEqual(words.minX - icon.maxX, 10, "room between the icon and its words")
        XCTAssertEqual(title.font?.pointSize, 14)
        XCTAssertEqual(words.midY, icon.midY, accuracy: 0.5, "the words sit level with the icon")
        XCTAssertEqual(outline.rect(ofRow: row).height, 40, "one row every 40 pt, the outline's 2 pt between rows included")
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
