// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

@MainActor
final class SidebarKeyboardTests: ShortcutTestCase {
    var sidebar: SidebarViewController { window.sidebar }
    var list: SidebarOutlineView { sidebar.outlineView }
    let folder = NodeID(), favorite = NodeID(), blank = NodeID(), saved = NodeID()
    let focus: CGEventFlags = [.maskCommand, .maskAlternate]

    @discardableResult
    func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) throws -> [String] {
        let host = try XCTUnwrap(window.window)
        let event = try hardwareKey(code, flags)
        recorder.performed = []
        if flags.isEmpty || flags == .maskShift {
            // AppKit's field editor needs a key event belonging to its own window.
            let local = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: event.modifierFlags,
                                                        timestamp: event.timestamp, windowNumber: host.windowNumber, context: nil,
                                                        characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                                        isARepeat: false, keyCode: code))
            host.sendEvent(local)
        } else if !host.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            host.firstResponder?.keyDown(with: event)
        }
        return recorder.performed
    }

    @discardableResult
    func prepare() async throws -> BrowserTab {
        installMenu(for: window)
        let page = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/reports").absoluteString)
        try await waitForLoad(page, title: "Page reports")
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research", at: Location(.kept(window.profileID))),
            .openTab(id: saved, url: server.url("/page/archive"), title: "Archive", at: Location(.kept(window.profileID))),
            .openTab(id: favorite, url: server.url("/page/maps"), title: "Maps", at: Location(.favorites(window.profileID))),
            .openTab(id: blank, url: URL(string: "about:blank")!, at: Location(.temporary(window.spaceID)))
        ])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        window.focusShownPage()
        return page
    }

    // Focus Sidebar: landing on a blank tab must not start editing its address.
    func testOnlyTheRingMoves() async throws {
        let page = try await prepare()
        var spoken: [String] = []
        sidebar.announce = { spoken.append($0) }
        func order() -> [RecentTabCard] {
            RecentTabs.cards(in: browser.state, space: window.spaceID, profile: window.profileID, shown: window.selectedNodeID)
        }
        let before = order(), reloads = list.reloadDataCount
        XCTAssertTrue(window.window!.makeFirstResponder(list))
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, blank)
        XCTAssertEqual(spoken.last, "New Tab")
        XCTAssertTrue(window.window?.firstResponder === list)
        XCTAssertTrue(window.selectedTab === page)
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, blank)
        try key(115)
        XCTAssertEqual(sidebar.ringTarget, favorite)
        try key(126)
        XCTAssertEqual(sidebar.ringTarget, favorite)
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, folder)
        XCTAssertEqual(spoken.last, "Research")
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, saved)
        try key(125)
        XCTAssertEqual(sidebar.ring?.section, .temporary)
        try key(15)
        try key(14)
        XCTAssertEqual(sidebar.ringTarget, folder)
        try key(119)
        XCTAssertEqual(sidebar.ringTarget, blank)
        XCTAssertEqual(order(), before)
        XCTAssertEqual(list.reloadDataCount, reloads)
        XCTAssertTrue(window.selectedTab === page)
        XCTAssertNil(browser.liveTabs[saved])
        XCTAssertEqual(server.count("/page/archive"), 0)
    }

    // Focus Sidebar: Escape and Return return to the page, but Space keeps focus in the list.
    func testFoldersPreviewReturnAndEscape() async throws {
        let page = try await prepare()
        let child = NodeID()
        try browser.tryPerform([
            .openTab(id: child, url: server.url("/page/paper"), title: "Paper", at: Location(.kept(window.profileID), parent: folder)),
            .setFolderExpanded(folder, false)
        ])
        window.focusAddressField(revealingSidebar: false)
        XCTAssertEqual(try key(1, focus), ["Focus Sidebar"])
        XCTAssertEqual(sidebar.ringTarget, page.nodeID)
        try key(15)
        try key(124)
        XCTAssertEqual(browser.state.nodes[folder]?.isExpanded, true)
        XCTAssertEqual(sidebar.ringTarget, folder)
        try key(124)
        XCTAssertEqual(sidebar.ringTarget, child)
        try key(123)
        XCTAssertEqual(sidebar.ringTarget, folder)
        try key(123)
        XCTAssertEqual(browser.state.nodes[folder]?.isExpanded, false)
        try key(36)
        XCTAssertEqual(browser.state.nodes[folder]?.isExpanded, true)
        try key(53)
        XCTAssertTrue(window.window?.firstResponder === page.webView)
        XCTAssertTrue(window.selectedTab === page)
        try key(1, focus)
        try key(0)
        try key(49)
        XCTAssertEqual(window.selectedNodeID, saved)
        XCTAssertTrue(window.window?.firstResponder === list)
        try key(35)
        XCTAssertEqual(sidebar.ringTarget, page.nodeID)
        try key(36)
        XCTAssertTrue(window.window?.firstResponder === page.webView)
        try key(1, focus)
        try key(126)
        try key(36)
        XCTAssertEqual(window.commandBar?.isOpen, true)
        XCTAssertFalse(window.sidebarItem.isCollapsed)
    }

    // Focus Sidebar: a favorite, a web app and a split occupy their actual places.
    func testTilesAndSplit() async throws {
        let page = try await prepare()
        let app = NodeID(), second = NodeID(), other = NodeID()
        try browser.tryPerform([
            .addWebApp(id: app, url: server.url("/app"), title: "Reader", at: Location(.kept(window.profileID))),
            .openTab(id: second, url: server.url("/page/docs"), title: "Docs", at: Location(.favorites(window.profileID))),
            .openTab(id: other, url: server.url("/page/data"), title: "Data", at: Location(.temporary(window.spaceID))),
            .setSplitView(window.spaceID, SplitView(leading: page.nodeID, trailing: other))
        ])
        window.select(node: favorite)
        window.focusShownPage()
        try key(1, focus)
        XCTAssertEqual(sidebar.ringTarget, favorite)
        try key(124)
        XCTAssertEqual(sidebar.ringTarget, second)
        try key(123)
        XCTAssertEqual(sidebar.ringTarget, favorite)
        try key(125)
        try key(125)
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, app)
        try key(125)
        XCTAssertEqual(sidebar.ring?.section, .temporary)
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, page.nodeID)
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, blank)
        try key(126)
        try key(36)
        XCTAssertEqual(window.selectedNodeID, page.nodeID)
        XCTAssertTrue(window.window?.firstResponder === page.webView)
    }

    // Focus Sidebar: a range starts away from the shown page and crosses New Tab.
    func testRange() async throws {
        let page = try await prepare()
        try key(1, focus)
        try key(119)
        try key(126, .maskShift)
        XCTAssertEqual(sidebar.chosenNodes, [page.nodeID, blank])
        try key(126, .maskShift)
        XCTAssertEqual(sidebar.chosenNodes, [saved, page.nodeID, blank])
        try key(125, .maskShift)
        XCTAssertEqual(sidebar.chosenNodes, [page.nodeID, blank])
        XCTAssertTrue(window.selectedTab === page)
        try key(13, .maskCommand)
        XCTAssertNil(browser.state.nodes[blank])
        XCTAssertNil(browser.state.nodes[page.nodeID])
        XCTAssertNotNil(browser.state.nodes[saved])
    }

    // Focus Sidebar: validation and dispatch agree, even when the ring is on a closed tab.
    func testKeepFavoriteCopyAndClose() async throws {
        let page = try await prepare()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        sidebar.addressField.pasteboard = board
        browser.pasteboard = board
        try key(1, focus)
        try key(0)
        try key(cKey, [.maskShift, .maskCommand])
        XCTAssertEqual(board.string(forType: .URL), server.url("/page/archive").absoluteString)
        XCTAssertNil(browser.liveTabs[saved])
        XCTAssertEqual(try key(2, .maskCommand), ["Unkeep Tab"])
        XCTAssertEqual(browser.state.nodes[saved]?.container, .temporary(window.spaceID))
        try key(2, [.maskShift, .maskCommand])
        XCTAssertEqual(browser.state.nodes[saved]?.container, .favorites(window.profileID))
        XCTAssertEqual(sidebar.ringTarget, saved)
        try key(2, [.maskShift, .maskCommand])
        XCTAssertEqual(browser.state.nodes[saved]?.container, .kept(window.profileID))
        XCTAssertEqual(sidebar.ringTarget, saved)
        try key(2, .maskCommand)
        try key(wKey, .maskCommand)
        XCTAssertNil(browser.state.nodes[saved])
        XCTAssertTrue(window.selectedTab === page)
        try key(53)
        try await expectPress(2, performs: ["Keep Tab"])
        XCTAssertEqual(browser.state.nodes[page.nodeID]?.container, .kept(window.profileID))
    }

    // Focus Sidebar: Command-Delete must use the row's confirmation, never the page or a text editor's selection.
    func testDeleteAsksAboutOnlyTheRingedKeptItem() async throws {
        let page = try await prepare()
        let host = try XCTUnwrap(window.window)
        let delete = try hardwareKey(51, .maskCommand)
        try key(1, focus)
        XCTAssertFalse(host.performKeyEquivalent(with: delete), "temporary tabs have Close, not Delete")
        try key(0)
        XCTAssertTrue(host.performKeyEquivalent(with: delete))
        XCTAssertEqual(browser.confirmationsAsked.map(\.title), ["Delete “Archive”?"])
        XCTAssertNotNil(browser.state.nodes[saved], "cancelling keeps the row")
        try key(115)
        browser.confirmationHandler = { _ in true }
        XCTAssertTrue(host.performKeyEquivalent(with: delete))
        XCTAssertNil(browser.state.nodes[favorite])
        XCTAssertTrue(window.selectedTab === page)
        window.focusAddressField(revealingSidebar: false)
        XCTAssertNil(sidebar.ring)
        _ = host.performKeyEquivalent(with: delete)
        XCTAssertEqual(browser.confirmationsAsked.count, 2)
        XCTAssertNotNil(browser.state.nodes[saved])
    }

    // Focus Sidebar: a tile click ends keyboard targeting, like a click on an outline row.
    func testTileClickReleasesThePreviousKeyboardTarget() async throws {
        try await prepare()
        try key(1, focus)
        try key(0)
        XCTAssertEqual(sidebar.ringTarget, saved)
        clickRow(of: favorite)
        XCTAssertEqual(window.selectedNodeID, favorite)
        XCTAssertNil(sidebar.ring)
        XCTAssertFalse(window.peek.holds.contains("keyboard"))
        try key(2, [.maskShift, .maskCommand])
        XCTAssertEqual(browser.state.nodes[favorite]?.container, .kept(window.profileID))
        XCTAssertEqual(browser.state.nodes[saved]?.container, .kept(window.profileID))
    }

    // Focus Sidebar: the first Escape cancels a rename, the second leaves the list.
    func testFolderCommands() async throws {
        let page = try await prepare()
        let parent = NodeID()
        try browser.tryPerform([
            .createFolder(id: parent, title: "Papers", at: Location(.kept(window.profileID), index: 0)),
            .setFolderExpanded(parent, false)
        ])
        try key(1, focus)
        try key(15)
        let move: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        try key(125, move)
        XCTAssertEqual(browser.state.nodes[folder]?.position, 2)
        try key(126, move)
        XCTAssertEqual(browser.state.nodes[folder]?.position, 1)
        try key(124, move)
        XCTAssertEqual(browser.state.nodes[folder]?.parentID, parent)
        XCTAssertEqual(sidebar.ringTarget, folder)
        try key(123, move)
        XCTAssertNil(browser.state.nodes[folder]?.parentID)
        try key(eKey, focus)
        XCTAssertEqual(sidebar.renamingNodeID, folder)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        try key(0)
        XCTAssertEqual(editor.string, "a")
        try key(53)
        XCTAssertEqual(browser.state.nodes[folder]?.title, "Research")
        XCTAssertNil(sidebar.renamingNodeID)
        XCTAssertEqual(sidebar.ringTarget, folder)
        try key(53)
        XCTAssertTrue(window.window?.firstResponder === page.webView)
    }

    // Focus Sidebar: a favorite has no outline cell; the tile hosts its editor.
    func testRenameFavorite() async throws {
        let page = try await prepare()
        window.window?.appearance = NSAppearance(named: .aqua)
        sidebar.accessibilityDisplayOptions = { (true, false) }
        sidebar.apply(window.space.settings, space: window.space)
        sidebar.reload()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        try key(1, focus)
        try key(115)
        try key(eKey, focus)
        XCTAssertEqual(sidebar.renamingNodeID, favorite)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Atlas", replacementRange: editor.selectedRange())
        try saveViewScreenshot("tile-rename", view: sidebar.view)
        try key(36)
        XCTAssertEqual(browser.state.nodes[favorite]?.customTitle, "Atlas")
        XCTAssertTrue(window.selectedTab === page)
    }

    // Focus Sidebar: grouping an unselected row cannot move the shown page instead.
    func testGroup() async throws {
        let page = try await prepare()
        try key(1, focus)
        try key(0)
        try key(5, focus)
        let created = try XCTUnwrap(sidebar.renamingNodeID)
        XCTAssertEqual(browser.state.nodes[saved]?.parentID, created)
        XCTAssertNil(browser.state.nodes[page.nodeID]?.parentID)
        XCTAssertTrue(window.selectedTab === page)
        try key(53)
    }

    // Focus Sidebar: a keyboard event has no clicked row, but must not offer the empty-area menu.
    func testKeyboardMenu() async throws {
        try await prepare()
        var opened: [(NSMenu, NSView)] = []
        sidebar.presentKeyboardMenu = { opened.append(($0, $1)) }
        try key(1, focus)
        try key(0)
        try key(36, .maskControl)
        try key(126)
        try key(36, .maskControl)
        try key(115)
        try key(36, .maskControl)
        XCTAssertEqual(opened.count, 3)
        guard opened.count == 3 else { return }
        for (index, id) in [saved, folder].enumerated() {
            let row = sidebar.row(of: id)
            XCTAssertTrue(opened[index].1 === list.rowView(atRow: row, makeIfNecessary: false))
            list.clickedRowForTesting = row
            let pointer = try XCTUnwrap(list.menu)
            sidebar.menuNeedsUpdate(pointer)
            XCTAssertEqual(opened[index].0.items.map(\.title), pointer.items.map(\.title))
            list.clickedRowForTesting = nil
        }
        XCTAssertEqual(opened[0].0.items.first?.title, "Unkeep Tab")
        XCTAssertEqual(opened[1].0.items[1].title, "Rename Folder…")
        XCTAssertTrue(opened[2].1 === sidebar.favoritesGrid.tiles.first)
        XCTAssertNotNil(opened[2].0.item(withTitle: "Remove from Favorites"))
    }

    // Focus Sidebar: a row can have a visible title even when its stored title is empty.
    func testTitlePrefixesReachUnnamedPages() async throws {
        let page = try await prepare()
        let host = NodeID()
        try browser.tryPerform([.openTab(id: host, url: try XCTUnwrap(URL(string: "http://localhost:\(server.port)/page/notes")),
                                         at: Location(.kept(window.profileID)))])
        var spoken: [String] = []
        sidebar.announce = { spoken.append($0) }
        try key(1, focus)
        try key(37)
        XCTAssertEqual(sidebar.ringTarget, host)
        XCTAssertEqual(spoken.last, "localhost")
        XCTAssertTrue(window.selectedTab === page)
        XCTAssertEqual(server.count("/page/notes"), 0)
    }

    // Focus Sidebar: a second ⌘W must close the row after the first, never the page being read.
    func testClosingTheRingedRowStepsToTheNextRow() async throws {
        let page = try await prepare()
        let first = NodeID(), second = NodeID(), third = NodeID(), child = NodeID()
        try browser.tryPerform([first, second, third].enumerated().map { index, id in
            .openTab(id: id, url: server.url("/page/t\(index)"), title: "Tab \(index)", at: Location(.temporary(window.spaceID)))
        } + [.openTab(id: child, url: server.url("/page/paper"), title: "Paper", at: Location(.kept(window.profileID), parent: folder))])
        var spoken: [String] = []
        sidebar.announce = { spoken.append($0) }
        try key(1, focus)
        try key(119)
        try key(126)
        try key(126)
        XCTAssertEqual(sidebar.ringTarget, first)
        try key(wKey, .maskCommand)
        XCTAssertNil(browser.state.nodes[first])
        XCTAssertEqual(sidebar.ringTarget, second)
        XCTAssertEqual(spoken.last, "Tab 1")
        try saveViewScreenshot("after-close", view: sidebar.view)
        try key(125, .maskShift)
        XCTAssertEqual(sidebar.chosenNodes, [second, third])
        try key(wKey, .maskCommand)
        XCTAssertNil(browser.state.nodes[second])
        XCTAssertNil(browser.state.nodes[third])
        XCTAssertEqual(sidebar.ringTarget, blank, "the last rows gone, the ring steps back")

        browser.confirmationHandler = { _ in true }
        try key(15)
        XCTAssertEqual(sidebar.ringTarget, folder)
        XCTAssertTrue(window.window!.performKeyEquivalent(with: try hardwareKey(51, .maskCommand)))
        XCTAssertNil(browser.state.nodes[child])
        XCTAssertEqual(sidebar.ringTarget, saved, "a deleted folder's own rows go with it")
        XCTAssertTrue(window.selectedTab === page)
    }

    // Focus Sidebar: ↓ goes over every row, so it may not skip a last row of tiles shorter than the one above.
    func testDownReachesAShortLastRowOfTiles() async throws {
        try await prepare()
        let more = [NodeID(), NodeID(), NodeID()]
        try browser.tryPerform(more.map { .openTab(id: $0, url: server.url("/page/docs"), title: "Docs", at: Location(.favorites(window.profileID))) })
        try key(1, focus)
        try key(115)
        try key(124)
        try key(124)
        XCTAssertEqual(sidebar.ringTarget, more[1])
        try key(125)
        try saveViewScreenshot("short-tile-row", view: sidebar.view)
        XCTAssertEqual(sidebar.ringTarget, more[2])
        try key(125)
        XCTAssertEqual(sidebar.ringTarget, folder)
    }

    // Focus Sidebar: pointer use stays as it was, so naming the space with a double-click may not pin a peek open.
    func testNamingTheSpaceStartsNoRing() async throws {
        try await prepare()
        window.sidebarItem.isCollapsed = true
        window.window?.contentView?.layoutSubtreeIfNeeded()
        window.peek.pressedMouseButtons = { 0 }
        window.peek.pointerLocation = { NSPoint(x: 2, y: 300) }
        for end: CGKeyCode in [36, 53] {
            window.peek.show()
            try await wait("peek") { self.window.peek.phase == .shown }
            sidebar.spaceHeading.beginRename()
            XCTAssertTrue(window.peek.holds.contains("rename"))
            try key(end)
            XCTAssertFalse(sidebar.spaceHeading.isRenaming)
            XCTAssertNil(sidebar.ring)
            XCTAssertEqual(window.peek.holds, [])
        }
    }

    // Focus Sidebar: the launcher and the menu enter the same ring in the active space's accent.
    func testLauncherAndAccent() async throws {
        let page = try await prepare()
        var edges: [NSColor] = []
        for accent in Theme.accentPresets.prefix(2) {
            var settings = window.space.settings
            settings.accent = accent
            try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
            window.focusShownPage()
            try key(tKey, .maskCommand)
            let bar = try XCTUnwrap(window.commandBar)
            bar.setQuery("focus sidebar")
            XCTAssertEqual(bar.selectedEntry?.title, "Focus Sidebar")
            try key(36)
            XCTAssertEqual(sidebar.ringTarget, page.nodeID)
            let row = try XCTUnwrap(list.rowView(atRow: sidebar.row(of: page.nodeID), makeIfNecessary: true) as? TabRowView)
            XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(row.selectionStyle.edge, sidebar.chrome.background), 3)
            edges.append(row.selectionStyle.edge)
        }
        XCTAssertNotEqual(edges.first, edges.last)
    }

    // Focus Sidebar: a hidden sidebar must not dock, even while it holds the keyboard.
    func testRingGallery() async throws {
        let page = try await prepare()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua), ("contrast", .accessibilityHighContrastAqua)] {
            window.window?.appearance = NSAppearance(named: appearance)
            sidebar.accessibilityDisplayOptions = { (true, name == "contrast") }
            sidebar.apply(window.space.settings, space: window.space)
            sidebar.reload()
            window.window?.contentView?.layoutSubtreeIfNeeded()
            window.focusShownPage()
            try key(1, focus)
            XCTAssertEqual(sidebar.ringTarget, page.nodeID)
            let row = try XCTUnwrap(list.rowView(atRow: sidebar.row(of: page.nodeID), makeIfNecessary: true) as? TabRowView)
            XCTAssertTrue(row.hasKeyboardFocus)
            XCTAssertEqual(row.selectionStyle.edgeWidth, 1.5)
            try saveViewScreenshot("tab-" + name, view: sidebar.view)
            try key(15)
            XCTAssertEqual(sidebar.ringTarget, folder)
            XCTAssertFalse(row.hasKeyboardFocus)
            try saveViewScreenshot("folder-" + name, view: sidebar.view)
            try key(115)
            XCTAssertEqual(sidebar.favoritesGrid.tiles.first?.hasKeyboardFocus, true)
            try saveViewScreenshot("tile-" + name, view: sidebar.view)
            try key(49, .maskControl)
            XCTAssertTrue(window.window?.firstResponder === page.webView)
        }
        window.window?.appearance = NSAppearance(named: .aqua)
        sidebar.accessibilityDisplayOptions = { (true, false) }
        sidebar.apply(window.space.settings, space: window.space)
        sidebar.reload()
        window.focusShownPage()
        window.sidebarItem.isCollapsed = true
        window.window?.contentView?.layoutSubtreeIfNeeded()
        window.peek.pressedMouseButtons = { 0 }
        try key(1, focus)
        try await wait("keyboard peek") { self.window.peek.phase == .shown }
        XCTAssertTrue(window.peek.holds.contains("keyboard"))
        try await saveScreenshot("peek", appearance: .aqua)
        try key(1, focus)
        try await wait("peek closed") { self.window.peek.phase == .hidden }
        XCTAssertTrue(window.window?.firstResponder === page.webView)
        XCTAssertTrue(window.sidebarItem.isCollapsed)
    }
}
