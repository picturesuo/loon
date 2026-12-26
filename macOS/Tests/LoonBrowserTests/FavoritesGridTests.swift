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
        XCTAssertEqual(formTile.accessibilityHelp(), "Form\n\(server.url("/form").absoluteString)")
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

    /// Arc badges mail and chat favorites with their unread counts; a tile shows the count its open page puts in its
    /// title, says it to VoiceOver, and drops it when the count goes or the page closes.
    func testATileBadgesTheUnreadCountItsPageTitleGives() async throws {
        let mail = try await openTab("/page/mail", title: "Page mail")
        try performMenu("Tabs", "Add to Favorites")
        _ = try await openTab("/page/other", title: "Page other")
        func state() throws -> FavoritesGridView.TileState { try XCTUnwrap(grid.tileStates().first { $0.id == mail.nodeID }) }
        XCTAssertNil(try state().badge)

        try await js("document.title = 'Inbox (3) - someone@example.com - Gmail'", in: mail)
        try await wait("the badge shows the count") { (try? state().badge) == "3" }
        XCTAssertEqual(try state().accessibilityLabel, "Inbox (3) - someone@example.com - Gmail, favorite, 3 unread")
        let badge = try tile(mail.nodeID).unreadBadge
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let icon = try tile(mail.nodeID).icon.frame
        XCTAssertTrue(badge.frame.intersects(icon) && badge.frame.midX > icon.maxX && badge.frame.midY > icon.maxY,
                      "on the icon's top right corner")
        XCTAssertTrue(try tile(mail.nodeID).bounds.contains(badge.frame), "inside the tile")
        try await saveScreenshot("favorites-unread-badge")

        try await js("document.title = '(140) Home / X'", in: mail)
        try await wait("a large count") { (try? state().badge) == "99+" }

        try await js("document.title = 'Inbox - someone@example.com - Gmail'", in: mail)
        try await wait("the badge goes with the count") { (try? state().badge) == nil }

        try await js("document.title = '(2) WhatsApp'", in: mail)
        try await wait("a count again") { (try? state().badge) == "2" }
        window.closeNode(mail.nodeID)
        XCTAssertNil(browser.liveTabs[mail.nodeID])
        XCTAssertNil(try state().badge, "a closed favorite has no page to count")
    }

    /// Arc sends a favorite that navigated away back to its address (its pinned tabs reset on a click of their icon); a
    /// click on the tile of a shown favorite away from its home page takes it back there, with the page it left one
    /// Back away. A click on it while another page is shown only shows it, where it was left. The tile looks the same
    /// away as at home (the request to remove the sidebar's little arrows); only VoiceOver says it is away.
    func testAClickOnTheShownFavoriteAwayFromHomeTakesItBack() async throws {
        let mail = try await openTab("/page/home", title: "Page home")
        try performMenu("Tabs", "Add to Favorites")
        func state() throws -> FavoritesGridView.TileState { try XCTUnwrap(grid.tileStates().first { $0.id == mail.nodeID }) }
        func pictures() throws -> Set<NSView> {
            Set(try tile(mail.nodeID).subviews.filter { !$0.isHidden && ($0 as? NSImageView)?.image != nil })
        }
        XCTAssertFalse(try state().isAway)

        try await js("location.href = '/page/next'", in: mail)
        try await waitForLoad(mail, title: "Page next")
        try await wait("it is away") { (try? state().isAway) == true }
        XCTAssertEqual(try pictures(), [try tile(mail.nodeID).icon], "the site's icon and nothing else")
        XCTAssertEqual(try state().accessibilityLabel, "Page next, favorite, away from its home page")
        let home = server.url("/page/home").absoluteString
        XCTAssertEqual(try tile(mail.nodeID).accessibilityHelp(), "Page next\n\(server.url("/page/next").absoluteString)\n"
                       + "Away from its home page, \(home): click it while shown to go back")
        XCTAssertTrue(window.contextMenuItems(for: mail.nodeID).contains { $0.title == "Go to Home Page" })

        // Shown elsewhere first: the click only shows it, still away.
        let other = try await openTab("/page/other", title: "Page other")
        try await saveScreenshot("favorite-away-from-home")
        grid.activate(try tile(mail.nodeID))
        XCTAssertTrue(window.selectedTab === mail)
        XCTAssertEqual(mail.url, server.url("/page/next"), "a click on a favorite not shown keeps its place")

        // Shown: the click takes it home.
        grid.activate(try tile(mail.nodeID))
        try await waitForLoad(mail, title: "Page home")
        XCTAssertEqual(mail.url, server.url("/page/home"))
        try await wait("it is home") { (try? state().isAway) == false }
        XCTAssertEqual(mail.webView?.backForwardList.backItem?.url, server.url("/page/next"), "the page it left is one Back away")

        // At home a click on the shown tile does nothing more.
        grid.activate(try tile(mail.nodeID))
        XCTAssertFalse(mail.isLoading)
        _ = other
    }

    func testTilesMoveByDragAndTakeDropsButRefuseFolders() async throws {
        let space = window.spaceID
        let a = NodeID(), b = NodeID(), c = NodeID(), folder = NodeID()
        try browser.tryPerform([
            .openTab(id: a, url: server.url("/page/a"), title: "Page a", at: Location(.favorites(window.profileID))),
            .openTab(id: b, url: server.url("/page/b"), title: "Page b", at: Location(.favorites(window.profileID))),
            .openTab(id: c, url: server.url("/page/c"), title: "Page c", at: Location(.temporary(space), index: 0)),
            .createFolder(id: folder, title: "Folder", at: Location(.kept(window.profileID))),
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
        XCTAssertEqual(state.nodes[a]?.container, .kept(window.profileID))
        XCTAssertEqual(grid.tiles.map(\.nodeID), [b, c])

        // Every space of the profile shows the favorites, so a tile dropped on another space's chip is refused.
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let chip = try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == work })
        let toChip = try tileDrag(b)
        let beforeChip = state
        XCTAssertEqual(chip.draggingEntered(toChip), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "Already in every space.")
        XCTAssertFalse(chip.performDragOperation(toChip))
        XCTAssertEqual(state, beforeChip)
        try await saveScreenshot("favorites-tiles-after-moves")
    }

    /// A bug fix: dragging a tab from the list onto the favorites crashed Loon 0.1.1 (504) as the drag ended, with an
    /// unrecognized selector raised from the list's draggingEnded:. The destination messages go through the
    /// Objective-C runtime, as AppKit's drag manager sends them, so they reach the same entry points. The test is
    /// synchronous so that XCTest records an exception raised there as this test's failure, with its reason.
    func testATabDraggedFromTheListToTheFavoritesEndsTheDragWithoutCrashing() throws {
        let id = NodeID()
        try browser.tryPerform([
            .openTab(id: id, url: server.url("/page/one"), title: "Page one", at: Location(.temporary(window.spaceID))),
        ])
        let outline = window.sidebar.outlineView
        window.sidebar.sidebarDragDidBegin()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let row = outline.rect(ofRow: window.sidebar.row(of: id))
        let gridCenter = NSPoint(x: grid.bounds.midX, y: grid.bounds.midY)
        let pasteboard = try dragPasteboard(for: [id]).draggingPasteboard
        let overList = FakeDrag(pasteboard: pasteboard, source: outline,
                                location: outline.convert(NSPoint(x: row.midX, y: row.midY), to: nil))
        let overGrid = FakeDrag(pasteboard: pasteboard, source: outline, location: grid.convert(gridCenter, to: nil))

        _ = outline.perform(#selector(NSDraggingDestination.draggingEntered(_:)), with: overList)
        _ = outline.perform(#selector(NSDraggingDestination.draggingExited(_:)), with: overGrid)
        XCTAssertEqual(grid.draggingEntered(overGrid), .move)
        XCTAssertTrue(grid.performDragOperation(overGrid))
        // At the end of a drag AppKit sends draggingEnded: to each destination it entered that answers to it.
        for destination in [outline, grid] as [NSView]
        where destination.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            _ = destination.perform(#selector(NSDraggingDestination.draggingEnded(_:)), with: overGrid)
        }
        window.sidebar.sidebarDragDidEnd()

        XCTAssertEqual(favorites, [id])
        XCTAssertEqual(grid.tiles.map(\.nodeID), [id])
        XCTAssertTrue(outline.dropMark.isHidden)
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
            nsWindow.firstResponder?.keyDown(with: event)
        }
        XCTAssertEqual(grid.focusedIndex, 0)
        XCTAssertTrue(grid.tiles[0].hasKeyboardFocus)
        try key(.rightArrow, code: 124)
        XCTAssertEqual(grid.focusedIndex, 1)
        try key(.downArrow, code: 125)
        XCTAssertEqual(grid.focusedIndex, 4, "down moves a whole row of three")
        try key(.downArrow, code: 125)
        // Focus Sidebar: continue into the list, then back to the last tile.
        XCTAssertTrue(nsWindow.firstResponder === window.sidebar.outlineView)
        try key(.upArrow, code: 126)
        XCTAssertTrue(nsWindow.firstResponder === grid)
        XCTAssertEqual(grid.focusedIndex, 4)
        try key(.carriageReturn, code: 36)
        XCTAssertEqual(window.selectedNodeID, ids[4], "Return shows the page")
        try await saveScreenshot("favorites-keyboard-focus")

        let menu = try XCTUnwrap(grid.menu(for: grid.tiles[2]))
        XCTAssertEqual(menu.items.map(\.title), window.contextMenuItems(for: ids[2]).map(\.title))
        XCTAssertTrue(menu.items.contains { $0.title == "Remove from Favorites" })
        // A bug fix: a favorite's menu also offered Unkeep Tab, a second way out of the favorites (to the space's
        // tabs) beside Remove from Favorites (to its kept tabs), with a name the tiles never use.
        XCTAssertEqual(menu.items.first?.title, "Remove from Favorites")
        XCTAssertFalse(menu.items.contains { $0.title == "Unkeep Tab" || $0.title == "Keep Tab" })
    }

    func testTilesFollowTheSidebarWidthAndAppearance() async throws {
        let ids = (0..<7).map { _ in NodeID() }
        try browser.tryPerform(ids.enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/w\(index)"), title: "Page w\(index)", at: Location(.favorites(window.profileID)))
        })
        window.select(node: ids[1])
        // Three tiles to a row at every width, as in Arc; a wider sidebar makes them wider.
        for (width, columns) in [(180.0, 3), (250, 3), (320, 3)] {
            browser.perform([.setSidebarWidth(width)], in: window)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(Set(grid.tiles.map { $0.frame.minX }).count, columns, "\(width) pt")
            let rows = Set(grid.tiles.map { $0.frame.minY }).count
            XCTAssertEqual(rows, (ids.count + columns - 1) / columns)
            XCTAssertEqual(grid.frame.height, FavoritesGridView.height(count: ids.count, compact: false), accuracy: 0.5)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                try await saveScreenshot("favorites-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            }
        }
        window.window?.appearance = nil
    }
}
