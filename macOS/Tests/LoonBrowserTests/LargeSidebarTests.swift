// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The sidebar of a large library stays correct where it now skips work: a reload expands and collapses
/// folders in one update and leaves alone the ones already right, a tab switch confirms the outline is
/// current without rebuilding it, the empty-page check counts tabs without building the sidebar order, and
/// selecting a section's first tab shows the heading above it. These came out of measuring a
/// 5,000-tab library, where each of those passes grew with the library. Hidden window.
@MainActor
final class LargeSidebarTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var sidebar: SidebarViewController { window.sidebar }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    override func setUp() async throws {
        try await super.setUp()
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        layout()
    }

    struct Library {
        var folders: [NodeID] = []
        var subfolders: [NodeID] = []
        var kept: [NodeID] = []
        var temporary: [NodeID] = []
    }

    /// In the window's space: `folders` folders of `tabsPerFolder` kept tabs, every third folder closed and
    /// each folder holding one subfolder of two tabs, every other subfolder closed; then `temporary` temporary
    /// tabs. None is loaded.
    private func makeLibrary(folders: Int, tabsPerFolder: Int, temporary: Int) throws -> Library {
        let space = window.spaceID
        var library = Library()
        var commands: [Command] = []
        for index in 0..<folders {
            let folder = NodeID()
            commands.append(.createFolder(id: folder, title: "Folder \(index + 1)", at: Location(.kept(window.profileID))))
            library.folders.append(folder)
            for tab in 0..<tabsPerFolder {
                let id = NodeID()
                commands.append(.openTab(id: id, url: server.url("/page/kept-\(index)-\(tab)"), title: "Kept \(index)-\(tab)",
                                         at: Location(.kept(window.profileID), parent: folder)))
                library.kept.append(id)
            }
            let subfolder = NodeID()
            commands.append(.createFolder(id: subfolder, title: "Folder \(index + 1).1", at: Location(.kept(window.profileID), parent: folder)))
            library.subfolders.append(subfolder)
            for tab in 0..<2 {
                let id = NodeID()
                commands.append(.openTab(id: id, url: server.url("/page/sub-\(index)-\(tab)"), title: "Sub \(index)-\(tab)",
                                         at: Location(.kept(window.profileID), parent: subfolder)))
                library.kept.append(id)
            }
            if index % 3 == 2 { commands.append(.setFolderExpanded(folder, false)) }
            if index % 2 == 1 { commands.append(.setFolderExpanded(subfolder, false)) }
        }
        for index in 0..<temporary {
            let id = NodeID()
            commands.append(.openTab(id: id, url: server.url("/page/temporary-\(index)"), title: "Temporary \(index)",
                                     at: Location(.temporary(space))))
            library.temporary.append(id)
        }
        try browser.tryPerform(commands)
        return library
    }

    /// Every folder the outline lists is open in the outline exactly when it is open in the library, and the
    /// outline lists exactly the folders whose parents are all open.
    private func assertExpansionFollowsTheStore(_ library: Library, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        for id in library.folders + library.subfolders {
            let node = state.nodes[id]!
            let parentOpen = node.parentID.map { state.nodes[$0]!.isExpanded } ?? true
            let row = sidebar.row(of: id)
            XCTAssertEqual(row >= 0, parentOpen, "\(what): \(node.title) is listed exactly when its parent is open", file: file, line: line)
            guard row >= 0 else { continue }
            XCTAssertEqual(sidebar.outlineView.isItemExpanded(sidebar.outlineView.item(atRow: row)), node.isExpanded,
                           "\(what): \(node.title) is open in the outline as in the library", file: file, line: line)
        }
    }

    /// Every row view on screen sits where its row is: none is left part of the way to another row's place.
    private func assertRowViewsSitOnTheirRows(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let outline = sidebar.outlineView
        let visible = outline.rows(in: outline.visibleRect)
        XCTAssertGreaterThan(visible.length, 0, "\(what): rows are on screen", file: file, line: line)
        for row in visible.location..<NSMaxRange(visible) {
            guard let view = outline.rowView(atRow: row, makeIfNecessary: false) else { continue }
            XCTAssertEqual(view.frame, outline.rect(ofRow: row), "\(what): row \(row)'s view sits on its row", file: file, line: line)
        }
    }

    /// Whether the whole row is inside the outline's visible area; rows sit on fractional points, so a
    /// hundredth of a point past the edge still counts.
    private func isOnScreen(_ row: Int) -> Bool {
        let outline = sidebar.outlineView
        return outline.visibleRect.insetBy(dx: 0, dy: -0.5).contains(outline.rect(ofRow: row))
    }

    func testReloadsOpenAndCloseEachFolderAsTheLibraryHasIt() throws {
        let library = try makeLibrary(folders: 30, tabsPerFolder: 3, temporary: 3)
        window.syncWithState()
        layout()
        assertExpansionFollowsTheStore(library, "the first reload")
        assertRowViewsSitOnTheirRows("the first reload")

        // Changes made without a redraw: the next reload finds folders the outline still has open or closed.
        var commands: [Command] = []
        for (index, folder) in library.folders.enumerated() where index % 4 == 0 {
            commands.append(.setFolderExpanded(folder, !state.nodes[folder]!.isExpanded))
        }
        for (index, subfolder) in library.subfolders.enumerated() where index % 3 == 0 {
            commands.append(.setFolderExpanded(subfolder, !state.nodes[subfolder]!.isExpanded))
        }
        browser.perform(commands, in: nil, refresh: false)
        sidebar.reload()
        layout()
        assertExpansionFollowsTheStore(library, "a reload after silent opens and closes")
        assertRowViewsSitOnTheirRows("a reload after silent opens and closes")

        sidebar.reload()
        layout()
        assertExpansionFollowsTheStore(library, "a reload with nothing changed")
    }

    func testATabSwitchRestatesRowsOnlyWhileTheOutlineIsCurrent() throws {
        let library = try makeLibrary(folders: 40, tabsPerFolder: 5, temporary: 4)
        window.select(node: library.temporary[0])
        layout()
        let reloads = sidebar.outlineView.reloadDataCount
        window.select(node: library.temporary[1])
        window.select(node: library.temporary[2])
        XCTAssertEqual(sidebar.outlineView.reloadDataCount, reloads, "a plain switch keeps the outline")

        // Each silent change alters what the outline should list; the switch after it must notice.
        let space = window.spaceID
        let silentChanges: [(String, Command)] = [
            ("reordering two temporary tabs", .move([library.temporary[3]], to: Location(.temporary(space), index: 0))),
            ("moving a kept tab to another folder", .move([library.kept[0]], to: Location(.kept(window.profileID), parent: library.folders[5]))),
            ("closing a folder", .setFolderExpanded(library.folders[0], false)),
            ("deleting the last tab of a subfolder", .deleteNode(library.kept[13], discardKeptItems: true)),
            ("adding a favorite", .openTab(url: server.url("/page/favorite"), title: "Favorite", at: Location(.favorites(window.profileID)))),
        ]
        for (index, (what, command)) in silentChanges.enumerated() {
            browser.perform([command], in: nil, refresh: false)
            let before = sidebar.reloadCount
            window.select(node: library.temporary[index % 2])
            XCTAssertGreaterThan(sidebar.reloadCount, before, "the switch after \(what) reloads the sidebar")
            assertExpansionFollowsTheStore(library, "after \(what)")
            let selected = sidebar.row(of: library.temporary[index % 2])
            XCTAssertEqual(sidebar.outlineView.selectedRowIndexes, IndexSet(integer: selected), "after \(what): the switched-to row is selected")
        }
    }

    func testTheEmptyPageCountsTheTabsTheSidebarOrderLists() throws {
        let space = window.spaceID
        func check(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            let count = window.leafOrder.count
            for asked in 1...3 {
                XCTAssertEqual(window.hasLeaves(atLeast: asked), count >= asked,
                               "\(what): at least \(asked) of the \(count) listed tabs", file: file, line: line)
            }
        }
        let empty = SpaceID()
        try browser.tryPerform([.createSpace(id: empty, profileID: window.profileID, name: "Empty")])
        window.show(space: empty)
        check("a space with nothing in it")

        let folder = NodeID(), inner = NodeID(), tab = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Outer", at: Location(.kept(window.profileID))),
            .createFolder(id: inner, title: "Inner", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: tab, url: server.url("/page/deep"), title: "Deep", at: Location(.kept(window.profileID), parent: inner)),
            .setFolderExpanded(folder, false),
        ])
        check("a kept tab inside a closed folder")
        XCTAssertEqual(window.placeholder, .emptySpace("Empty"), "a space whose only tab is in a closed folder reads as empty")
        try browser.tryPerform([.setFolderExpanded(folder, true), .setFolderExpanded(inner, false)])
        check("a kept tab inside a closed folder inside an open one")
        try browser.tryPerform([.setFolderExpanded(inner, true)])
        check("a kept tab inside two open folders")
        XCTAssertEqual(window.placeholder, .nothingSelected, "a listed tab with none selected reads as nothing selected")
        try browser.tryPerform([.openTab(url: server.url("/page/t"), title: "T", at: Location(.temporary(empty)))])
        check("one kept and one temporary tab")
        window.show(space: space)
        check("the first space, with its blank tab and favorites")
    }

    func testSelectingTheFirstTabShowsTheRowsAboveIt() throws {
        let space = window.spaceID
        var commands: [Command] = []
        for index in 0..<30 {
            commands.append(.openTab(url: server.url("/page/many-\(index)"), title: "Page \(index)", at: Location(.temporary(space))))
        }
        try browser.tryPerform(commands)
        let tabs = state.children(of: .temporary(space)).map(\.id)
        // The last tab scrolls the sidebar down; going back to the first must bring the space's heading and
        // the New Tab row back with it, not stop with the first tab at the top edge.
        window.select(node: try XCTUnwrap(tabs.last))
        layout()
        XCTAssertFalse(isOnScreen(0), "the last tab scrolled the heading away")
        // Leaving the untouched blank tab the window started with removed it, so the first tab is read now.
        let first = try XCTUnwrap(state.children(of: .temporary(space)).first?.id)
        window.select(node: first)
        layout()
        let row = sidebar.row(of: first)
        XCTAssertGreaterThan(row, 0)
        guard row > 0 else { return }
        for above in 0...row {
            XCTAssertTrue(isOnScreen(above), "row \(above), the first tab or a row above it that is part of no node, is on screen")
        }
    }
}
