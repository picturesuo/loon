// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The user's ask: "there is a lot of lag in loom between button clicks that needs to be fast". Each test covers one
/// click that was slow, moved the list from under the pointer or gave no sign of the press.
@MainActor
final class ClickResponseTests: ShellTestCase {
    private var sidebar: SidebarViewController { window.sidebar }
    private var outline: SidebarOutlineView { window.sidebar.outlineView }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    override func setUp() async throws {
        try await super.setUp()
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        layout()
    }

    /// Clicks a row as AppKit reports it: the outline's action with the row clicked.
    private func click(_ id: NodeID) {
        outline.clickedRowForTesting = sidebar.row(of: id)
        defer { outline.clickedRowForTesting = nil }
        sidebar.outlineClicked()
        layout()
    }

    /// The row views on screen, by the node each shows.
    private func rowViews() -> [NodeID: NSView] {
        var views: [NodeID: NSView] = [:]
        outline.enumerateAvailableRowViews { view, row in
            if let id = (self.outline.item(atRow: row) as? SidebarItem)?.nodeID { views[id] = view }
        }
        return views
    }

    private func isInSight(_ id: NodeID) -> Bool {
        let row = outline.rect(ofRow: sidebar.row(of: id)), sight = outline.visibleRect
        return row.height > 0 && row.minY >= sight.minY - 1 && row.maxY <= sight.maxY + 1
    }

    // MARK: The list stays where it is

    func testAFolderClickLeavesTheListWhereItIsAndChoosingATabStillScrollsToIt() throws {
        let library = try ResponsivenessTests.makeLibrary(
            .init(name: "list", folders: 4, tabsPerFolder: 3, temporaryTabs: 30, unrelated: 0), in: self)
        window.show(space: library.alpha)
        let last = try XCTUnwrap(library.openTabs[library.alpha]?.last), folder = try XCTUnwrap(library.folders[library.alpha]?.first)
        window.select(node: last)
        layout()
        XCTAssertTrue(isInSight(last), "choosing a tab scrolls to its row")
        outline.scrollRowToVisible(0)
        XCTAssertEqual(outline.visibleRect.minY, 0)

        for open in [false, true] {
            click(folder)
            XCTAssertEqual(browser.state.nodes[folder]?.isExpanded, open)
            XCTAssertEqual(outline.visibleRect.minY, 0, accuracy: 0.5, "the folder stays under the pointer once it is \(open ? "open" : "closed")")
        }

        window.moveNode(last, by: -1)
        layout()
        XCTAssertTrue(isInSight(last), "moving the shown tab follows its row")
    }

    // MARK: Rows that stay are not made again

    func testFolderAndCloseClicksKeepTheRowsThatStay() throws {
        let library = try ResponsivenessTests.makeLibrary(
            .init(name: "rows", folders: 3, tabsPerFolder: 2, temporaryTabs: 4, unrelated: 0), in: self)
        window.show(space: library.alpha)
        let open = library.openTabs[library.alpha]!, folder = library.folders[library.alpha]![0]
        window.select(node: open[0])
        layout()
        // The library's favorites just made the list shorter, after which it makes its rows again once.
        sidebar.reload()
        layout()

        func assertRowsStay(_ what: String, gone: Set<NodeID>, _ act: () -> Void) {
            let before = rowViews()
            XCTAssertGreaterThan(before.count, 5, "\(what): rows are on screen")
            act()
            layout()
            let after = rowViews()
            // Closing the tab shown scrolls to the next one, which takes some rows out of sight.
            let stayed = before.filter { !gone.contains($0.key) && after[$0.key] != nil }
            XCTAssertGreaterThan(stayed.count, 3, "\(what): rows stay on screen")
            for (id, view) in stayed {
                XCTAssertTrue(after[id] === view, "\(what): the row of \(browser.state.nodes[id]?.title ?? "?") was made again")
            }
        }
        let inside = Set(browser.state.subtree(of: folder).map(\.id)).subtracting([folder])
        assertRowsStay("closing a folder", gone: inside) { click(folder) }
        assertRowsStay("opening a folder", gone: []) { click(folder) }
        assertRowsStay("closing a tab behind the one shown", gone: [open[1]]) { window.closeNode(open[1]) }
        assertRowsStay("closing the tab shown", gone: [open[0]]) { window.closeNode(open[0]) }
    }

    /// The approved plan keeps the list where it is on a switch, since the kept rows are the same in every space.
    func testASpaceSwitchMakesEachRowOnceAndLeavesTheListWhereItIs() throws {
        let library = try ResponsivenessTests.makeLibrary(
            .init(name: "spaces", folders: 6, tabsPerFolder: 3, temporaryTabs: 30, unrelated: 0), in: self)
        for space in [library.alpha, library.beta] {
            window.show(space: space)
            window.select(node: try XCTUnwrap(library.openTabs[space]?.last))
            layout()
        }
        for space in [library.alpha, library.beta, library.alpha] {
            outline.scrollRowToVisible(0)
            layout()
            let before = sidebar.rowsMade
            window.show(space: space)
            layout()
            XCTAssertEqual(outline.visibleRect.minY, 0, accuracy: 0.5, "the list stays where it was")
            let inSight = outline.rows(in: outline.visibleRect).length
            XCTAssertGreaterThan(inSight, 5)
            XCTAssertLessThanOrEqual(sidebar.rowsMade - before, inSight + 4, "rows made to show \(inSight)")
        }
    }

    // MARK: Menus

    /// Building the menu once took about 0.7 s here: folders times items. It now takes a few milliseconds, so the limit
    /// leaves room for a busy Mac and still fails when the cost grows with the folders again.
    func testAFoldersAndAKeptTabsMenusOpenAtOnceInALargeLibrary() throws {
        let library = try ResponsivenessTests.makeLibrary(
            .init(name: "large", folders: 100, tabsPerFolder: 15, temporaryTabs: 200, unrelated: 0), in: self)
        window.show(space: library.alpha)
        let folder = library.folders[library.alpha]![0], kept = library.keptTabs[library.alpha]![0]
        for (what, id) in [("a folder", folder), ("a kept tab", kept)] {
            var items: [NSMenuItem] = []
            let took = ContinuousClock().measure { items = window.contextMenuItems(for: id) }
            XCTAssertLessThan(took, .milliseconds(150), "building \(what)'s menu")
            let places = try XCTUnwrap(items.first { $0.title == "Move to Folder" }?.submenu, "\(what)'s menu")
            // Two lots of 100 folders of two subfolders each, less the folder and its two, and the top level.
            XCTAssertEqual(places.items.count, id == folder ? 598 : 601, "\(what)'s menu lists every folder it can go to")
            XCTAssertEqual(places.items.suffix(3).map(\.title), ["Beta folder 99", "Beta folder 99.0", "Beta folder 99.1"])
            XCTAssertEqual(places.items.suffix(3).map(\.indentationLevel), [1, 2, 2])
        }
    }

    // MARK: The press shows

    private func picture(of view: NSView) throws -> Data {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return Data(bytes: try XCTUnwrap(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// Presses the middle of `target`, holds the button for 50 ms, and fails unless `drawn` looks different by then.
    private func assertPressShows(_ what: String, on target: NSView, in drawn: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window), content = try XCTUnwrap(nsWindow.contentView)
        target.scrollToVisible(target.bounds)
        layout()
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point), file: file, line: line)
        let before = try picture(of: drawn)
        var held: Data?
        let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
        holding = {
            held = try? self.picture(of: drawn)
            NSApp.postEvent(up, atStart: false)
        }
        defer { holding = nil }
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(heldLongEnough), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        hit.mouseDown(with: down)
        timer.invalidate()
        // A press that ended on its own leaves its release queued, which would end the next one at once.
        while NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
        XCTAssertNotNil(held, "\(what): the press is tracked until the button is let go", file: file, line: line)
        XCTAssertNotEqual(held, before, "\(what) looks pressed while the button is down", file: file, line: line)
    }

    /// What to do while the button is held, run by a timer that also fires while AppKit tracks the press.
    private var holding: (() -> Void)?
    @objc private func heldLongEnough() { holding?() }

    func testRowsTilesAndArrowsLookPressedWhileTheButtonIsDown() throws {
        let library = try ResponsivenessTests.makeLibrary(
            .init(name: "press", folders: 2, tabsPerFolder: 2, temporaryTabs: 3, unrelated: 0), in: self)
        window.show(space: library.alpha)
        window.select(node: library.openTabs[library.alpha]![0])
        layout()
        func row(_ id: NodeID) throws -> NSView {
            try XCTUnwrap(outline.rowView(atRow: sidebar.row(of: id), makeIfNecessary: true))
        }
        let folder = try row(library.folders[library.alpha]![0])
        try assertPressShows("a folder", on: folder, in: folder)
        let tab = try row(library.openTabs[library.alpha]![2])
        try assertPressShows("a tab", on: tab, in: tab)
        let newTab = try XCTUnwrap(outline.rowView(atRow: outline.row(forItem: sidebar.item(.section(.temporary))), makeIfNecessary: true))
        try assertPressShows("New Tab", on: sidebar.newTabButton, in: newTab)
        window.commandBar?.close(restoringFocus: false)
        let tile = try XCTUnwrap(sidebar.favoritesGrid.tiles.last)
        try assertPressShows("a favorite", on: tile, in: tile)
        sidebar.backButton.isEnabled = true
        try assertPressShows("Back", on: sidebar.backButton, in: sidebar.backButton)
    }
}
