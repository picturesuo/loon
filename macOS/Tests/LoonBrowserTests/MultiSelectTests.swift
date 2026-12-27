// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Choosing several sidebar rows, the plan's multi-select piece for an Arc switcher: ⌘-click adds or removes a row,
/// ⇧-click chooses a range, within the profile's kept items and one space's Tabs; then close, keep, move, a new
/// folder, a split and Copy Links act on all of them, each in one store commit, and dragging one moves them all.
@MainActor
final class MultiSelectTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }

    private var state: BrowserState { browser.state }
    private var sidebar: SidebarViewController { window.sidebar }
    private var announced: [String] = []

    /// Kept: folder A (k1, k2), folder B (k3); Tabs: t1, t2, t3, each page on the fixture server.
    private struct Library { var folderA, folderB, k1, k2, k3, t1, t2, t3: NodeID }

    private func makeLibrary() throws -> Library {
        let lib = Library(folderA: NodeID(), folderB: NodeID(), k1: NodeID(), k2: NodeID(), k3: NodeID(),
                          t1: NodeID(), t2: NodeID(), t3: NodeID())
        let space = window.spaceID
        func page(_ id: NodeID, _ name: String, _ location: Location) -> Command {
            .openTab(id: id, url: server.url("/page/\(name)"), title: "Page \(name)", at: location)
        }
        try browser.tryPerform([
            .createFolder(id: lib.folderA, title: "A", at: Location(.kept(window.profileID))),
            .createFolder(id: lib.folderB, title: "B", at: Location(.kept(window.profileID))),
            page(lib.k1, "k1", Location(.kept(window.profileID), parent: lib.folderA)),
            page(lib.k2, "k2", Location(.kept(window.profileID), parent: lib.folderA)),
            page(lib.k3, "k3", Location(.kept(window.profileID), parent: lib.folderB)),
            page(lib.t1, "t1", Location(.temporary(space))),
            page(lib.t2, "t2", Location(.temporary(space))),
            page(lib.t3, "t3", Location(.temporary(space))),
        ])
        sidebar.announce = { [unowned self] in self.announced.append($0) }
        window.select(node: lib.k1)
        layout()
        return lib
    }

    /// Shows a page and waits for it to load, so it is a live page with its title.
    private func load(_ id: NodeID) async throws {
        window.select(node: id)
        try await wait("a page to load", timeout: 30) {
            guard let tab = self.browser.liveTabs[id] else { return false }
            // WebKit may report the title after the load ends.
            return !tab.isLoading && tab.committedNavigationCount > 0 && tab.title.hasPrefix("Page ")
        }
    }

    private func layout() { window.window?.contentView?.superview?.layoutSubtreeIfNeeded() }

    /// How many store transactions `action` committed.
    private func commits(_ action: () throws -> Void) rethrows -> Int {
        var count = 0
        FlowTrace.sink = { event in if event.kind == .end, event.name == "StoreCommit" { count += 1 } }
        defer { FlowTrace.sink = nil }
        try action()
        return count
    }

    /// A press on a row's title with modifiers, through the outline's own mouse handling.
    private func click(_ id: NodeID, _ modifiers: NSEvent.ModifierFlags) throws {
        let outline = sidebar.outlineView
        let row = sidebar.row(of: id)
        XCTAssertGreaterThanOrEqual(row, 0, "the node has a row")
        let rect = outline.rect(ofRow: row)
        let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers,
                                                     timestamp: 0, windowNumber: window.window!.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        outline.mouseDown(with: event)
    }

    /// The nodes of the rows the outline draws selected, top to bottom.
    private var selectedRows: [NodeID] {
        sidebar.outlineView.selectedRowIndexes.compactMap { (sidebar.outlineView.item(atRow: $0) as? SidebarItem)?.nodeID }
    }

    /// The menu a right click on a row opens, through the sidebar's menu delegate.
    private func rowMenu(_ id: NodeID) -> NSMenu {
        let menu = NSMenu()
        sidebar.outlineView.clickedRowForTesting = sidebar.row(of: id)
        defer { sidebar.outlineView.clickedRowForTesting = nil }
        sidebar.menuNeedsUpdate(menu)
        return menu
    }

    private func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
        for item in items {
            if item.title == title { return item }
            if let found = item.submenu.flatMap({ find(title, in: $0.items) }) { return found }
        }
        return nil
    }

    private func run(_ item: NSMenuItem?, file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(item, file: file, line: line)
        XCTAssertTrue(window.validateMenuItem(item), "\(item.title) is enabled", file: file, line: line)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target ?? window, from: item), file: file, line: line)
    }

    private func children(_ container: Container, parent: NodeID? = nil) -> [NodeID] {
        state.children(of: container, parent: parent).map(\.id)
    }

    // MARK: Choosing

    /// ⌘-click adds and removes rows, ⇧-click chooses a range across both folders and from the kept items into the
    /// Tabs, skipping folder rows and the New Tab row; the page shown is the last one clicked; VoiceOver hears the
    /// count; a click without a modifier goes back to one row.
    func testCommandAndShiftClickChooseRowsAcrossFolders() async throws {
        window.window?.setContentSize(NSSize(width: 1000, height: 640))
        let lib = try makeLibrary()
        XCTAssertEqual(selectedRows, [lib.k1])
        try await saveScreenshot("before-one-row")

        try click(lib.t2, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k1, lib.t2])
        XCTAssertEqual(selectedRows, [lib.k1, lib.t2], "both rows draw selected")
        XCTAssertEqual(window.selectedNodeID, lib.t2, "the page shown is the one last clicked")
        XCTAssertEqual(announced.last, "2 tabs selected")
        XCTAssertEqual(sidebar.outlineView.accessibilityLabel(), "Tabs and folders, 2 selected")

        // The range runs from the row last added (t2) up to k2, across folder B and the line above the Tabs.
        try click(lib.k2, .shift)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.k3, lib.t1, lib.t2])
        XCTAssertEqual(selectedRows, [lib.k2, lib.k3, lib.t1, lib.t2])
        XCTAssertEqual(window.selectedNodeID, lib.k2)
        XCTAssertEqual(announced.last, "4 tabs selected")
        try await saveScreenshot("after-range")
        try await saveScreenshot("after-range-dark", appearance: .darkAqua)

        try click(lib.k3, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.t1, lib.t2], "⌘-click takes a chosen row out")
        XCTAssertEqual(window.selectedNodeID, lib.k2)

        // A modifier click on a folder row chooses nothing.
        try click(lib.folderB, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.t1, lib.t2])

        clickRow(of: lib.t3)
        XCTAssertEqual(sidebar.chosenNodes, [], "a plain click goes back to one row")
        XCTAssertEqual(selectedRows, [lib.t3])
        XCTAssertEqual(window.selectedNodeID, lib.t3)
        XCTAssertEqual(sidebar.outlineView.accessibilityLabel(), "Tabs and folders")
    }

    // MARK: Close and Undo

    /// ⌘W on kept and temporary rows: one commit archives the temporary ones and unloads the kept one, keeping its
    /// row; the notice is Clear's, and its Undo puts the same rows back in their order in one commit. A second ⌘W
    /// and a relaunch leave what the store kept.
    func testCloseArchivesTemporaryUnloadsKeptAndUndoRestoresTheRowsInOrder() async throws {
        let lib = try makeLibrary()
        for id in [lib.k2, lib.t1, lib.t3] { try await load(id) }
        try click(lib.k2, .command)
        try click(lib.t1, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.t1, lib.t3])
        let before = children(.temporary(window.spaceID))

        let menu = rowMenu(lib.t1)
        XCTAssertNotNil(find("Close 3 Tabs", in: menu.items), "the row menu says how many")
        let committed = try commits { try performMenu("File", "Close Tab") }
        XCTAssertEqual(committed, 1, "closing all three is one store commit")
        XCTAssertEqual(children(.temporary(window.spaceID)), [lib.t2])
        XCTAssertNotNil(state.nodes[lib.k2], "the kept tab keeps its row")
        XCTAssertNil(browser.liveTabs[lib.k2]?.webView, "and its page is released")
        XCTAssertEqual(Set(state.archiveEntries(in: window.profileID).map(\.id)), [lib.t1, lib.t3])
        XCTAssertEqual(sidebar.noticeView.text, "Archived 2 tabs")
        try await saveScreenshot("after-close-notice")
        XCTAssertEqual(sidebar.chosenNodes, [], "one row is selected afterwards")
        XCTAssertNotNil(window.selectedNodeID.flatMap { state.nodes[$0] }, "a page that stayed is shown")

        XCTAssertEqual(commits { sidebar.noticeView.actionButton.performClick(nil) }, 1, "Undo is one commit")
        XCTAssertEqual(children(.temporary(window.spaceID)), before, "the same tabs, by id, in the same order")
        XCTAssertTrue(state.archiveEntries(in: window.profileID).isEmpty)

        try relaunch()
        XCTAssertEqual(children(.temporary(window.spaceID)), before, "after a relaunch the store has them in order")
        XCTAssertEqual(children(.kept(window.profileID), parent: lib.folderA), [lib.k1, lib.k2])
    }

    // MARK: Keep, move and folders

    /// ⌘D, Move to Folder, Move to Space and New Folder with Selection on a mixed choice of kept and temporary rows:
    /// each is one commit, moves the rows together in their order, and a relaunch reads the same library.
    func testKeepMoveAndNewFolderActOnAllChosenRowsInOneCommitEach() throws {
        let lib = try makeLibrary()
        let space = window.spaceID
        try click(lib.t1, .command)
        try click(lib.t3, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k1, lib.t1, lib.t3])

        // Any temporary tab among them: ⌘D keeps the temporary ones, at the end of the kept items in order.
        XCTAssertNotNil(find("Keep 2 Tabs", in: rowMenu(lib.t3).items))
        XCTAssertEqual(try commits { try performMenu("Tabs", "Keep Tab") }, 1)
        XCTAssertEqual(children(.kept(window.profileID)), [lib.folderA, lib.folderB, lib.t1, lib.t3])
        XCTAssertEqual(sidebar.chosenNodes, [lib.k1, lib.t1, lib.t3], "the rows stay chosen where they went")

        // All kept: ⌘D unkeeps them to the top of the Tabs list, in order.
        XCTAssertNotNil(find("Unkeep 3 Tabs", in: rowMenu(lib.t1).items))
        XCTAssertEqual(try commits { try performMenu("Tabs", "Keep Tab") }, 1)
        XCTAssertEqual(children(.temporary(space)), [lib.k1, lib.t1, lib.t3, lib.t2])

        // Move to Folder: a kept row and two temporary ones go to the end of folder B, in order.
        clickRow(of: lib.k2)
        try click(lib.t1, .command)
        try click(lib.t2, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.t1, lib.t2])
        XCTAssertEqual(try commits { try run(find("B", in: rowMenu(lib.t2).items.filter { $0.title == "Move 3 Tabs to Folder" })) }, 1)
        XCTAssertEqual(children(.kept(window.profileID), parent: lib.folderB), [lib.k3, lib.k2, lib.t1, lib.t2])
        XCTAssertEqual(state.nodes[lib.t1]?.homeURL, server.url("/page/t1"), "a tab moved into a folder is kept there")

        // New Folder with Selection (⌥⌘G): a new folder at the first one's place holds them in order.
        clickRow(of: lib.k3)
        try click(lib.t1, .command)
        try click(lib.t3, .command)
        let kept = children(.kept(window.profileID), parent: lib.folderB)
        XCTAssertEqual(try commits { try performMenu("Tabs", "New Folder with Item") }, 1)
        let folder = try XCTUnwrap(children(.kept(window.profileID), parent: lib.folderB).first { state.nodes[$0]?.kind == .folder })
        XCTAssertEqual(children(.kept(window.profileID), parent: folder), [lib.k3, lib.t1, lib.t3])
        XCTAssertEqual(children(.kept(window.profileID), parent: lib.folderB), [folder] + kept.filter { ![lib.k3, lib.t1].contains($0) })
        window.window?.makeFirstResponder(sidebar.outlineView)

        // Move to Space: kept rows are in every space of their profile already, so with one chosen only another
        // profile's spaces are listed. There kept ones go to the end of its kept items, tabs to the top of its Tabs.
        let other = SpaceID(), otherProfile = ProfileID()
        try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Sibling"),
                                .createProfile(id: otherProfile, name: "Job", firstSpaceID: other, firstSpaceName: "Work")])
        profileIDs.insert(otherProfile.rawValue)
        browser.confirmationHandler = { _ in true }
        clickRow(of: lib.k1)
        try click(lib.t1, .command)
        try click(lib.t2, .command)
        XCTAssertEqual(sidebar.chosenNodes, [lib.t1, lib.t2, lib.k1], "two kept rows in folders, then a tab")
        XCTAssertNil(find("Sibling", in: rowMenu(lib.k1).items))
        XCTAssertEqual(try commits { try run(find("Work", in: rowMenu(lib.k1).items)) }, 2, "one refused until confirmed, then all three")
        XCTAssertEqual(children(.kept(otherProfile)), [lib.t1, lib.t2])
        XCTAssertEqual(children(.temporary(other)), [lib.k1])

        let library = (children(.kept(window.profileID)), children(.kept(window.profileID), parent: lib.folderB), children(.kept(window.profileID), parent: folder),
                       children(.kept(otherProfile)), children(.temporary(other)))
        try relaunch()
        XCTAssertEqual(children(.kept(window.profileID)), library.0)
        XCTAssertEqual(children(.kept(window.profileID), parent: lib.folderB), library.1)
        XCTAssertEqual(children(.kept(window.profileID), parent: folder), library.2)
        XCTAssertEqual(children(.kept(otherProfile)), library.3)
        XCTAssertEqual(children(.temporary(other)), library.4)
    }

    // MARK: Split view and links

    /// Copy Links on chosen rows leaves out each address's tracking parameters, as Copy Link does for one page
    /// (Arc's Copy Link, which the approved plan matches); other parameters and anchors stay.
    func testCopyLinksOfChosenRowsLeaveOutTrackingParameters() throws {
        let space = window.spaceID
        let shared = NodeID(), plain = NodeID()
        try browser.tryPerform([
            .openTab(id: shared, url: server.url("/page/shared?utm_source=news&utm_medium=email&id=7#part"), title: "Page shared",
                     at: Location(.temporary(space))),
            .openTab(id: plain, url: server.url("/page/plain?id=8"), title: "Page plain", at: Location(.temporary(space))),
        ])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        browser.pasteboard = pasteboard
        window.copyChosenLinks([shared, plain], markdown: false)
        XCTAssertEqual(pasteboard.string(forType: .string),
                       [server.url("/page/shared?id=7#part"), server.url("/page/plain?id=8")].map(\.absoluteString).joined(separator: "\n"))
    }

    /// Open in Split View makes the chosen pages a split in sidebar order, in one commit, the shown page keeping the
    /// keyboard; Copy Links copies their addresses one per line, and its ⌥ twin Markdown links.
    func testSplitAndCopyLinksOfChosenRows() async throws {
        window.window?.setContentSize(NSSize(width: 1400, height: 820))
        let lib = try makeLibrary()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        browser.pasteboard = pasteboard
        for id in [lib.t1, lib.t3] { try await load(id) }
        window.select(node: lib.k1)
        try click(lib.t1, .command)
        try click(lib.t3, .command)

        let menu = rowMenu(lib.t1)
        let copy = try XCTUnwrap(find("Copy 3 Links", in: menu.items))
        let markdown = try XCTUnwrap(find("Copy 3 Links as Markdown", in: menu.items))
        XCTAssertTrue(markdown.isAlternate)
        XCTAssertEqual(markdown.keyEquivalentModifierMask, .option, "⌥ shows the Markdown twin")
        try run(copy)
        XCTAssertEqual(pasteboard.string(forType: .string),
                       ["k1", "t1", "t3"].map { server.url("/page/\($0)").absoluteString }.joined(separator: "\n"))
        try run(markdown)
        XCTAssertEqual(pasteboard.string(forType: .string),
                       ["k1", "t1", "t3"].map { "[Page \($0)](\(server.url("/page/\($0)").absoluteString))" }.joined(separator: "\n"))

        XCTAssertEqual(try commits { try performMenu("Tabs", "Open in Split View") }, 1)
        XCTAssertEqual(state.splitViews[window.spaceID]?.members, [lib.k1, lib.t1, lib.t3])
        XCTAssertEqual(window.selectedNodeID, lib.t3, "the page last clicked keeps the keyboard")
        XCTAssertEqual(sidebar.chosenNodes, [])
    }

    // MARK: Dragging

    /// Three chosen rows draw selected, so a drag of one carries the three from the outline's selection, and they
    /// land together in their order.
    func testDraggingOneOfThreeChosenRowsLandsThemInOrder() throws {
        let lib = try makeLibrary()
        clickRow(of: lib.t3)
        try click(lib.k2, .command)
        try click(lib.t1, .command)
        let dragged = selectedRows
        XCTAssertEqual(dragged, [lib.k2, lib.t1, lib.t3], "AppKit drags the selected rows, top to bottom")
        let drag = try dragPasteboard(for: dragged)
        let target = sidebar.item(.node(lib.folderB))
        XCTAssertEqual(validateDrop(drag, item: target, index: 0), .move)
        XCTAssertEqual(commits { XCTAssertTrue(acceptDrop(drag, item: target, index: 0)) }, 1)
        XCTAssertEqual(children(.kept(window.profileID), parent: lib.folderB), [lib.k2, lib.t1, lib.t3, lib.k3])
        XCTAssertEqual(window.selectedNodeID, lib.t1, "the shown page stays shown")
        XCTAssertEqual(sidebar.chosenNodes, [lib.k2, lib.t1, lib.t3], "and the rows stay chosen")
    }
}
