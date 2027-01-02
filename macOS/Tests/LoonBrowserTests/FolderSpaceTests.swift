// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// A folder kept to one space from its menu: the request to be able to open folders that are specific to each space. It
/// asks for "Only in This Space", ticked, under Move to; the folder below the shared kept items and above the line, only
/// in its space; and moves, windows and the launcher that follow it. Hidden windows, WebKit.
@MainActor
final class FolderSpaceTests: ShellTestCase {
    private var home: SpaceID!, trip: SpaceID!
    private let recipes = NodeID(), plans = NodeID(), essays = NodeID(), hotels = NodeID(), notes = NodeID()

    private var state: BrowserState { browser.state }
    private var kept: Container { .kept(window.profileID) }

    /// Home and Lisbon share Recipes, Plans (with Hotels inside, open), Essays and the kept tab Notes, in that order.
    override func setUp() async throws {
        try await super.setUp()
        home = window.spaceID
        trip = SpaceID()
        try browser.tryPerform([
            .createSpace(id: trip, profileID: window.profileID, name: "Lisbon", icon: "airplane"),
            .createFolder(id: recipes, title: "Recipes", at: Location(kept)),
            .createFolder(id: plans, title: "Plans", at: Location(kept)),
            .openTab(id: hotels, url: server.url("/page/hotels"), title: "Page hotels", at: Location(kept, parent: plans)),
            .createFolder(id: essays, title: "Essays", at: Location(kept)),
            .openTab(id: notes, url: server.url("/page/notes"), title: "Page notes", at: Location(kept)),
            .setFolderExpanded(plans, true),
        ])
        for space in [trip!, home!] {
            window.show(space: space)
            _ = try await openTab("/page/\(space == home ? "home" : "lisbon")", title: "Page \(space == home ? "home" : "lisbon")")
        }
    }

    /// The titles of the sidebar's rows, a row inside a folder after a dash.
    private func rows(of target: BrowserWindowController? = nil) -> [String] {
        let sidebar = (target ?? window).sidebar, outline = sidebar.outlineView
        return (0..<outline.numberOfRows).compactMap { row in
            guard let item = outline.item(atRow: row) as? SidebarItem else { return nil }
            guard let id = item.nodeID else { return item === sidebar.item(.section(.temporary)) ? "New Tab" : nil }
            return String(repeating: "- ", count: max(0, outline.level(forRow: row) - 1)) + state.nodes[id]!.displayTitle
        }
    }

    private func item(_ title: String, for id: NodeID, in target: BrowserWindowController? = nil) -> NSMenuItem? {
        (target ?? window).contextMenuItems(for: id).first { $0.title == title }
    }

    private func submenu(_ title: String, for id: NodeID) -> [String] {
        item(title, for: id)?.submenu?.items.map(\.title) ?? []
    }

    /// Drops `ids` in the kept rows at `index`, checking first where the drop line shows.
    private func drop(_ ids: [NodeID], at index: Int, shownAt shown: Int, from source: BrowserWindowController? = nil,
                      in target: BrowserWindowController? = nil, line: UInt = #line) throws {
        let target = target ?? window!, section = target.sidebar.item(.section(.kept))
        let drag = try dragPasteboard(for: ids, from: source)
        target.sidebar.outlineView.dropTarget = nil
        XCTAssertEqual(validateDrop(drag, item: section, index: index, in: target), .move, line: line)
        XCTAssertEqual(target.sidebar.outlineView.dropTarget?.index, shown, "where the drop line shows", line: line)
        XCTAssertTrue(acceptDrop(drag, item: section, index: shown, in: target), line: line)
    }

    private let shared = ["Recipes", "Plans", "- Page hotels", "Essays", "Page notes", "New Tab"]
    private let others = ["Recipes", "Essays", "Page notes", "New Tab"]
    private let own = ["Recipes", "Essays", "Page notes", "Plans", "- Page hotels", "New Tab"]

    // MARK: The menu and the rows

    func testTheMenuItemKeepsAFolderToTheSpaceAndClickedAgainPutsItBack() async throws {
        XCTAssertEqual(rows(), shared + ["Page home"])
        let titles = window.contextMenuItems(for: plans).map(\.title)
        let place = try XCTUnwrap(titles.firstIndex(of: "Only in This Space"))
        XCTAssertEqual(titles[place - 1], "Move to Folder", "right under the moves")
        XCTAssertEqual(item("Only in This Space", for: plans)?.state, .off)
        try await saveScreenshot("one-space-folder-off", appearance: .aqua)
        let before = state

        try performContextMenu("Only in This Space", for: plans)
        XCTAssertEqual(item("Only in This Space", for: plans)?.state, .on)
        XCTAssertEqual(rows(), own + ["Page home"], "under the shared rows and above the line")
        try await saveScreenshot("one-space-folder-home-light", appearance: .aqua)
        try await saveScreenshot("one-space-folder-home-dark", appearance: .darkAqua)
        window.show(space: trip)
        XCTAssertEqual(rows(), others + ["Page lisbon"], "not in the other space")
        try await saveScreenshot("one-space-folder-lisbon-light", appearance: .aqua)
        window.show(space: home)

        try performContextMenu("Only in This Space", for: plans)
        XCTAssertEqual(rows(), shared + ["Page home"], "back in its old place")
        XCTAssertEqual(state, before)
    }

    func testTheMenuItemShowsOnlyWhereItCanAct() throws {
        for id in [notes, hotels, try XCTUnwrap(window.selectedNodeID)] {
            XCTAssertNil(item("Only in This Space", for: id), "only a folder has it")
        }
        let inner = NodeID()
        try browser.tryPerform([.createFolder(id: inner, title: "Museums", at: Location(kept, parent: plans))])
        XCTAssertNil(item("Only in This Space", for: inner), "a folder inside a folder follows the one it is in")
        try browser.tryPerform([.setFolderSpace(plans, home), .deleteSpace(trip)])
        XCTAssertEqual(item("Only in This Space", for: plans)?.state, .on, "a ticked one can always be turned off")
        XCTAssertNil(item("Only in This Space", for: recipes), "with one space there is nothing to choose")
    }

    func testDeletingTheFoldersSpaceShowsItInEverySpace() throws {
        try browser.tryPerform([.setFolderSpace(plans, home)])
        window.deleteSpace(home)
        XCTAssertEqual(window.spaceID, trip)
        XCTAssertEqual(rows(), shared + ["Page lisbon"])
    }

    /// With nothing kept but another space's folder, a space shows no line, as with nothing kept.
    func testASpaceWithOnlyAnotherSpacesFolderHasNoKeptItems() throws {
        try browser.tryPerform([.setFolderSpace(plans, home)] + [recipes, essays, notes].map { .deleteNode($0, discardKeptItems: true) })
        XCTAssertTrue(window.sidebar.hasKeptItems)
        XCTAssertTrue(try newTabRow().showsLine)
        window.show(space: trip)
        XCTAssertFalse(window.sidebar.hasKeptItems)
        XCTAssertFalse(try newTabRow().showsLine)
        XCTAssertEqual(rows(), ["New Tab", "Page lisbon"])
        window.show(space: home)
        window.sidebar.setHidesKeptItems(true)
        XCTAssertEqual(rows(), ["New Tab", "Page home"], "hiding the kept items hides these too")
    }

    // MARK: Drops and moves

    func testDropsLandInTheirOwnGroup() throws {
        let packing = NodeID(), page = try XCTUnwrap(window.selectedNodeID)
        try browser.tryPerform([.createFolder(id: packing, title: "Packing", at: Location(kept)),
                                .setFolderSpace(plans, home), .setFolderSpace(packing, home), .setFolderExpanded(plans, false)])
        XCTAssertEqual(rows(), ["Recipes", "Essays", "Page notes", "Plans", "Packing", "New Tab", "Page home"])
        // The rows' places: Recipes 0, Essays 1, Notes 2, Plans 3, Packing 4, the end 5.
        try drop([recipes], at: 5, shownAt: 3)
        XCTAssertEqual(rows(), ["Essays", "Page notes", "Recipes", "Plans", "Packing", "New Tab", "Page home"], "the end of the shared rows")
        try drop([packing], at: 0, shownAt: 3)
        XCTAssertEqual(rows(), ["Essays", "Page notes", "Recipes", "Packing", "Plans", "New Tab", "Page home"], "the top of its own group")
        XCTAssertEqual(state.folderSpaces, [plans: home, packing: home])

        // On a shared tab, which stands for the place above it.
        let drag = try dragPasteboard(for: [plans]), onNotes = window.sidebar.item(.node(notes))
        XCTAssertEqual(validateDrop(drag, item: onNotes, index: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertEqual(window.sidebar.outlineView.dropTarget?.index, 3)
        XCTAssertTrue(acceptDrop(drag, item: onNotes, index: NSOutlineViewDropOnItemIndex))
        XCTAssertEqual(rows(), ["Essays", "Page notes", "Recipes", "Plans", "Packing", "New Tab", "Page home"])

        // A tab of the space's own dropped among the folders is kept, for every space.
        try drop([page], at: 4, shownAt: 3)
        XCTAssertEqual(rows(), ["Essays", "Page notes", "Recipes", "Page home", "Plans", "Packing", "New Tab"])
        window.show(space: trip)
        XCTAssertEqual(rows(), ["Essays", "Page notes", "Recipes", "Page home", "New Tab", "Page lisbon"])
    }

    func testWhatIsDraggedInOrOutFollowsTheFolderItIsIn() throws {
        try browser.tryPerform([.setFolderSpace(plans, home)])
        let into = try dragPasteboard(for: [notes]), folder = window.sidebar.item(.node(plans))
        XCTAssertEqual(validateDrop(into, item: folder, index: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertTrue(acceptDrop(into, item: folder, index: NSOutlineViewDropOnItemIndex))
        window.show(space: trip)
        XCTAssertEqual(rows(), ["Recipes", "Essays", "New Tab", "Page lisbon"], "a tab dragged in shows only there")
        window.show(space: home)
        try drop([notes], at: 0, shownAt: 0)
        window.show(space: trip)
        XCTAssertEqual(rows(), ["Page notes", "Recipes", "Essays", "New Tab", "Page lisbon"], "dragged out, in every space")
        window.show(space: home)
        // The folder itself, dragged into a shared folder, shows where that one shows.
        let shared = window.sidebar.item(.node(essays)), out = try dragPasteboard(for: [plans])
        XCTAssertEqual(validateDrop(out, item: shared, index: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertTrue(acceptDrop(out, item: shared, index: NSOutlineViewDropOnItemIndex))
        XCTAssertEqual(state.folderSpaces, [:])
        XCTAssertEqual(state.nodes[plans]?.parentID, essays)
    }

    func testASpacesButtonAndMoveToSpaceGiveTheFolderToThatSpace() throws {
        try browser.tryPerform([.setFolderSpace(plans, home)])
        func chip(_ space: SpaceID) throws -> SpaceChip { try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == space }) }
        let drag = try dragPasteboard(for: [plans])
        XCTAssertEqual(try chip(home).draggingEntered(drag), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "Already in this space.")
        XCTAssertEqual(try chip(home).draggingEntered(try dragPasteboard(for: [recipes])), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "Already in every space.")

        let places = state.nodes
        XCTAssertEqual(try chip(trip).draggingEntered(drag), .move)
        XCTAssertTrue(try chip(trip).performDragOperation(drag))
        XCTAssertEqual(state.folderSpaces, [plans: trip])
        XCTAssertEqual(state.nodes, places, "it keeps its place for when it shows in every space again")
        XCTAssertEqual(rows(), others + ["Page home"])
        XCTAssertEqual(window.sidebar.noticeView.text, "“Plans” moved to Lisbon.")

        window.show(space: trip)
        XCTAssertEqual(submenu("Move to Space", for: plans), ["Home"], "the profile's other spaces")
        XCTAssertEqual(submenu("Move to Space", for: recipes), [], "a shared folder is in both")
        try performContextMenu("Home", for: plans)
        XCTAssertEqual(state.folderSpaces, [plans: home])

        // What is inside goes to the shared rows, for a space that does not show the folder.
        XCTAssertFalse(submenu("Move to Folder", for: notes).contains("Plans"), "a folder this space does not show is no place to move to")
        window.show(space: home)
        XCTAssertTrue(submenu("Move to Folder", for: notes).contains("Plans"))
        XCTAssertEqual(submenu("Move to Space", for: hotels), ["Lisbon"])
        try performContextMenu("Lisbon", for: hotels)
        XCTAssertNil(state.nodes[hotels]?.parentID)
        window.show(space: trip)
        XCTAssertEqual(rows(), ["Recipes", "Essays", "Page notes", "Page hotels", "New Tab", "Page lisbon"])
    }

    func testAFolderSentToAnotherProfilesSpaceAsksOnceAndShowsOnlyThere() throws {
        let work = ProfileID(), desk = SpaceID(), hall = SpaceID()
        profileIDs.insert(work.rawValue)
        try browser.tryPerform([.createProfile(id: work, name: "Work", firstSpaceID: desk, firstSpaceName: "Desk"),
                                .createSpace(id: hall, profileID: work, name: "Hall"), .setFolderSpace(plans, home)])
        let asked = browser.confirmationsAsked.count
        browser.confirmationHandler = { _ in false }
        let before = state
        try performContextMenu("Desk", for: plans)
        XCTAssertEqual(state, before, "a no changes nothing")
        browser.confirmationHandler = { _ in true }
        try performContextMenu("Desk", for: plans)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 2, "one question each time")
        XCTAssertEqual(state.nodes[plans]?.container, .kept(work))
        XCTAssertEqual(state.nodes[hotels]?.container, .kept(work))
        XCTAssertEqual(state.folderSpaces, [plans: desk])
    }

    func testMoveUpDownAndOutStayInTheGroup() throws {
        try browser.tryPerform([.setFolderSpace(plans, home)])
        let places = state.nodes
        window.moveNode(plans, by: -1)
        window.moveNode(notes, by: 1)
        XCTAssertEqual(state.nodes, places, "nor loses the place it has when the folder shows in every space")
        XCTAssertEqual(rows(), own + ["Page home"], "neither crosses into the other group")
        window.moveNode(notes, by: -1)
        XCTAssertEqual(rows(), ["Recipes", "Page notes", "Essays", "Plans", "- Page hotels", "New Tab", "Page home"])
        window.outdentNode(hotels)
        XCTAssertEqual(rows(), ["Recipes", "Page notes", "Essays", "Page hotels", "Plans", "New Tab", "Page home"])
    }

    // MARK: Windows and the launcher

    func testAWindowInAnotherSpaceLetsGoOfThePageAndItKeepsRunning() async throws {
        let other = browser.openWindow(space: trip)
        other.select(node: hotels)
        let tab = try XCTUnwrap(other.selectedTab)
        try await waitForLoad(tab, title: "Page hotels")
        try performContextMenu("Only in This Space", for: plans)
        XCTAssertNotEqual(other.selectedNodeID, hotels)
        XCTAssertFalse(other.leafOrder.contains(hotels))
        XCTAssertEqual(rows(of: other), others + ["Page lisbon"])
        XCTAssertTrue(browser.liveTabs[hotels] === tab, "the page is still open")
        XCTAssertEqual(server.count("/page/hotels"), 1)
        clickRow(of: hotels)
        XCTAssertTrue(window.selectedTab === tab)
        let title = try await js("return document.title", in: tab) as? String
        XCTAssertEqual(title, "Page hotels")
        XCTAssertEqual(server.count("/page/hotels"), 1, "shown without loading again")

        // Dropped at the top level of the other window's list, it is that window's space's.
        try drop([plans], at: 0, shownAt: 3, in: other)
        XCTAssertEqual(state.folderSpaces, [plans: trip])
        XCTAssertEqual(rows(of: other), own + ["Page lisbon"])
        XCTAssertEqual(rows(), others + ["Page home"])
    }

    /// Open as Tab in Browser shows the app from any space, as it did when every space showed every kept app.
    func testOpenAsTabGoesToTheSpaceThatShowsTheApp() async throws {
        let maps = NodeID()
        try browser.tryPerform([.addWebApp(id: maps, url: server.url("/page/maps"), title: "Maps", at: Location(kept, parent: plans)),
                                .setDisplayMode(maps, .window), .setFolderSpace(plans, home), .setFolderExpanded(plans, false)])
        let app = try XCTUnwrap(browser.openAppWindow(maps)), tab = try XCTUnwrap(app.tab)
        try await waitForLoad(tab, title: "Page maps")
        window.show(space: trip)
        app.openInBrowserButton.performClick(nil)
        XCTAssertNil(browser.appWindows[maps])
        XCTAssertEqual(window.spaceID, home)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: maps), 0, "its folder opened to show it")
        XCTAssertEqual(server.count("/page/maps"), 1, "shown without loading again")
    }

    func testTheLauncherFindsTheFolderAndItsPagesFromAnotherSpace() async throws {
        try browser.tryPerform([.setFolderSpace(plans, home), .setFolderExpanded(plans, false)])
        window.show(space: trip)
        let bar = try XCTUnwrap(window.commandBar)
        func choose(_ title: String) throws -> CommandBarEntry {
            try performMenu("File", "New Tab")
            bar.setQuery(title)
            return try XCTUnwrap(bar.results.first { $0.title == title }, title)
        }
        func press(_ key: String, _ keyCode: UInt16) throws {
            let host = try XCTUnwrap(window.window)
            host.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                                                          context: nil, characters: key, charactersIgnoringModifiers: key,
                                                          isARepeat: false, keyCode: keyCode)))
        }
        /// Goes down to the row of `title` and presses Return on it.
        func pressReturn(on title: String) throws {
            for _ in bar.results where bar.selectedEntry?.title != title { try press("\u{F701}", 125) }
            XCTAssertEqual(bar.selectedEntry?.title, title)
            try press("\r", 36)
            XCTAssertFalse(bar.isOpen)
        }
        let page = try choose("Page hotels")
        XCTAssertEqual(page.detail, "Kept tab · Home › Plans")
        XCTAssertTrue(page.isInOtherSpace)
        try pressReturn(on: "Page hotels")
        XCTAssertEqual(window.spaceID, home)
        XCTAssertEqual(window.selectedNodeID, hotels)
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: hotels), 0, "its folder opened to show it")

        window.show(space: trip)
        let shown = window.selectedNodeID
        let folder = try choose("Plans")
        XCTAssertEqual(folder.detail, "Folder · Home")
        try pressReturn(on: "Plans")
        XCTAssertEqual(window.spaceID, home)
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: plans), 0)
        XCTAssertNotEqual(window.selectedNodeID, plans, "a folder is shown, not opened as a page")
        window.show(space: trip)
        XCTAssertEqual(window.selectedNodeID, shown)
        XCTAssertEqual(try choose("Page notes").detail, "Kept tab", "a shared one is named as before")
        bar.close(restoringFocus: false)
    }
}
