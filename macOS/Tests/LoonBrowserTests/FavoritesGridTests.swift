// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The favorites as tiles: they show the same live pages their rows did, move by drag, take drops of tabs
/// and apps (refusing folders, with the reason), keep the row menu, work from the keyboard and read to
/// VoiceOver, and take no room while there are none.
@MainActor
final class FavoritesGridTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var grid: FavoritesGridView { window.sidebar.favoritesGrid }
    var favorites: [NodeID] { state.children(of: .favorites(window.profileID)).map(\.id) }

    func tile(_ id: NodeID) throws -> FavoriteTile { try XCTUnwrap(grid.tiles.first { $0.nodeID == id }) }

    /// A drag of a favorite's tile, through the grid's own pasteboard writer.
    func tileDrag(_ id: NodeID) throws -> FakeDrag {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([try XCTUnwrap(grid.pasteboardWriter(for: try tile(id)))]))
        return FakeDrag(pasteboard: pasteboard, source: grid)
    }

    func testTilesShowTheSameLivePageAndReadToVoiceOver() async throws {
        let form = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(form, title: "Form")
        try await js("document.getElementById('field').value = 'kept typing'", in: form)
        try performMenu("Tabs", "Add to Favorites")
        XCTAssertEqual(favorites, [form.nodeID])
        XCTAssertFalse(grid.isHidden)
        let formTile = try tile(form.nodeID)
        XCTAssertTrue(formTile.isSelected, "the shown favorite's tile is filled")
        XCTAssertEqual(formTile.accessibilityRole(), .button)
        XCTAssertEqual(formTile.accessibilityLabel(), "Form, favorite")
        XCTAssertEqual(formTile.toolTip, "Form\n\(server.url("/form").absoluteString)")
        XCTAssertEqual(grid.accessibilityLabel(), "Favorites")

        let other = try await openTab("/page/other", title: "Page other")
        XCTAssertFalse(formTile.isSelected)
        let webView = try XCTUnwrap(form.webView)
        let requests = server.count("/form")
        XCTAssertTrue(formTile.accessibilityPerformPress(), "VoiceOver presses it like a button")
        XCTAssertTrue(window.selectedTab === form, "the same live page")
        XCTAssertTrue(form.webView === webView)
        XCTAssertEqual(server.count("/form"), requests, "no reload")
        let value = try await js("return document.getElementById('field').value", in: form) as? String
        XCTAssertEqual(value, "kept typing")
        XCTAssertTrue(formTile.isSelected)

        // Closing a favorite keeps its tile, quieter, and says so; a click reopens it.
        try performMenu("File", "Close Tab")
        XCTAssertNil(browser.liveTabs[form.nodeID])
        XCTAssertEqual(try tile(form.nodeID).accessibilityLabel(), "Form, favorite, closed")
        XCTAssertEqual(try tile(form.nodeID).icon.alphaValue, 0.6, accuracy: 0.01)
        grid.activate(try tile(form.nodeID))
        XCTAssertEqual(window.selectedNodeID, form.nodeID)
        XCTAssertNotNil(browser.liveTabs[form.nodeID])
        _ = other
    }

    func testTilesMoveByDragAndTakeDropsButRefuseFolders() async throws {
        let space = window.spaceID
        let a = NodeID(), b = NodeID(), c = NodeID(), folder = NodeID()
        try browser.tryPerform([
            .openTab(id: a, url: server.url("/page/a"), title: "Page a", at: Location(.favorites(window.profileID))),
            .openTab(id: b, url: server.url("/page/b"), title: "Page b", at: Location(.favorites(window.profileID))),
            .openTab(id: c, url: server.url("/page/c"), title: "Page c", at: Location(.temporary(space), index: 0)),
            .createFolder(id: folder, title: "Folder", at: Location(.kept(space))),
        ])
        XCTAssertEqual(grid.tiles.map(\.nodeID), [a, b])

        // Reorder: drop b before a.
        let drag = try tileDrag(b)
        XCTAssertEqual(grid.validateDrop(drag, at: 0), .move)
        XCTAssertTrue(grid.acceptDrop(drag, at: 0))
        XCTAssertEqual(favorites, [b, a])
        XCTAssertEqual(grid.tiles.map(\.nodeID), [b, a])

        // A temporary tab dragged from the list becomes a favorite where it is dropped, with its live page.
        window.select(node: c)
        let live = try XCTUnwrap(window.selectedTab)
        let tabDrag = try dragPasteboard(for: [c])
        XCTAssertEqual(grid.validateDrop(tabDrag, at: 1), .move)
        XCTAssertTrue(grid.acceptDrop(tabDrag, at: 1))
        XCTAssertEqual(favorites, [b, c, a])
        XCTAssertTrue(browser.liveTabs[c] === live, "the page kept running")

        // A folder cannot be a favorite: the drop is refused with the reason and nothing changes.
        let before = state
        let folderDrag = try dragPasteboard(for: [folder])
        XCTAssertEqual(grid.validateDrop(folderDrag, at: 0), [])
        XCTAssertNotNil(window.sidebar.noticeView.text, "the refusal says why")
        XCTAssertEqual(state, before)

        // A tile dragged into the list leaves the favorites, as a row did.
        let out = try tileDrag(a)
        let kept = window.sidebar.item(.section(.kept))
        XCTAssertEqual(validateDrop(out, item: kept, index: 0), .move)
        XCTAssertTrue(acceptDrop(out, item: kept, index: 0))
        XCTAssertEqual(state.nodes[a]?.container, .kept(space))
        XCTAssertEqual(grid.tiles.map(\.nodeID), [b, c])

        // A tile dropped on another space's chip moves to that space's kept items.
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let chip = try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == work })
        let toChip = try tileDrag(b)
        XCTAssertEqual(chip.draggingEntered(toChip), .move)
        XCTAssertTrue(chip.performDragOperation(toChip))
        XCTAssertEqual(state.nodes[b]?.container, .kept(work))
        try await saveScreenshot("favorites-tiles-after-moves")
    }

    func testAnEmptyGridTakesNoRoomButOffersAPlaceDuringADrag() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        XCTAssertTrue(grid.isHidden)
        XCTAssertEqual(grid.frame.height, 0, accuracy: 0.5)
        window.sidebar.sidebarDragDidBegin()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(grid.isHidden, "a drag shows where a favorite can go")
        XCTAssertFalse(grid.placeholder.isHidden)
        XCTAssertGreaterThan(grid.frame.height, 30)
        try await saveScreenshot("favorites-empty-during-drag")
        let drag = try dragPasteboard(for: [tab.nodeID])
        XCTAssertEqual(grid.validateDrop(drag, at: 0), .move)
        XCTAssertTrue(grid.acceptDrop(drag, at: 0))
        window.sidebar.sidebarDragDidEnd()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(favorites, [tab.nodeID])
        XCTAssertTrue(grid.placeholder.isHidden)
        XCTAssertEqual(grid.tiles.count, 1)
        XCTAssertGreaterThan(grid.frame.height, 30)
    }

    func testTheKeyboardMovesThroughTilesAndTheMenuIsTheRowMenu() async throws {
        let ids = (0..<5).map { _ in NodeID() }
        try browser.tryPerform(ids.enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/f\(index)"), title: "Page f\(index)", at: Location(.favorites(window.profileID)))
        })
        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(window.sidebar.addressField.textField.nextKeyView === grid, "Tab goes from the address field to the tiles")
        XCTAssertTrue(grid.nextKeyView === window.sidebar.outlineView, "and on to the list")
        XCTAssertTrue(nsWindow.makeFirstResponder(grid))
        func key(_ special: NSEvent.SpecialKey, code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: nsWindow.windowNumber, context: nil,
                                                       characters: String(Character(UnicodeScalar(special.rawValue)!)),
                                                       charactersIgnoringModifiers: String(Character(UnicodeScalar(special.rawValue)!)),
                                                       isARepeat: false, keyCode: code))
            grid.keyDown(with: event)
        }
        XCTAssertEqual(grid.focusedIndex, 0)
        XCTAssertTrue(grid.tiles[0].hasKeyboardFocus)
        try key(.rightArrow, code: 124)
        XCTAssertEqual(grid.focusedIndex, 1)
        try key(.downArrow, code: 125)
        XCTAssertEqual(grid.focusedIndex, 4, "down moves a whole row of three")
        try key(.downArrow, code: 125)
        XCTAssertEqual(grid.focusedIndex, 4, "and stops at the last tile")
        try key(.carriageReturn, code: 36)
        XCTAssertEqual(window.selectedNodeID, ids[4], "Return shows the page")
        try await saveScreenshot("favorites-keyboard-focus")

        let menu = try XCTUnwrap(grid.menu(for: grid.tiles[2]))
        XCTAssertEqual(menu.items.map(\.title), window.contextMenuItems(for: ids[2]).map(\.title))
        XCTAssertTrue(menu.items.contains { $0.title == "Remove from Favorites" })
    }

    func testTilesFollowTheSidebarWidthAndAppearance() async throws {
        let ids = (0..<7).map { _ in NodeID() }
        try browser.tryPerform(ids.enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/w\(index)"), title: "Page w\(index)", at: Location(.favorites(window.profileID)))
        })
        window.select(node: ids[1])
        // The sidebar stops at 320 pt, where a row still holds three tiles.
        for (width, columns) in [(180.0, 3), (260, 3), (320, 3)] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(FavoritesGridView.columns(forWidth: grid.bounds.width), columns, "\(width) pt")
            let rows = Set(grid.tiles.map { $0.frame.minY }).count
            XCTAssertEqual(rows, (ids.count + columns - 1) / columns)
            XCTAssertEqual(grid.frame.height, FavoritesGridView.height(count: ids.count, width: grid.bounds.width, compact: false), accuracy: 0.5)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                try await saveScreenshot("favorites-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            }
        }
        window.window?.appearance = nil
    }
}
