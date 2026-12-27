// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Making a split as in Arc, hidden: a sidebar tab, kept tab or favorite dragged onto the left or right third of the
/// page, or onto a pane's edge in a split, takes that place as the same live page; a link dragged from a page opens
/// there as a new temporary tab; ⌥-click on a row or a link opens it beside the page; and a drop that cannot make a
/// split says why and changes nothing.
@MainActor
final class SplitDropTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var space: SpaceID { window.spaceID }
    var pageArea: PageAreaController { window.pageArea }

    /// A page with a text field holding `typed`, and a script token that a reload would replace.
    func livePage(_ name: String, typed: String) async throws -> (tab: BrowserTab, token: String) {
        let tab = try await openTabAlone("/form?\(name)", title: "Form")
        try await js("document.getElementById('field').value = \(String(reflecting: typed))", in: tab)
        let raw = try await js("return window.__token", in: tab)
        return (tab, try XCTUnwrap(raw as? String))
    }

    func assertUnreloaded(_ pages: [(tab: BrowserTab, token: String)], file: StaticString = #filePath, line: UInt = #line) async throws {
        for page in pages {
            let token = try await js("return window.__token", in: page.tab) as? String
            XCTAssertEqual(token, page.token, "same page, no reload", file: file, line: line)
            XCTAssertEqual(page.tab.committedNavigationCount, 1, file: file, line: line)
        }
    }

    /// The split's pages in order, each pane showing that very web view, and the one with the keyboard.
    func assertPanes(_ tabs: [BrowserTab], focused: BrowserTab, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.splitViews[space]?.members, tabs.map(\.nodeID), "the split's pages in order", file: file, line: line)
        let panes = pageArea.panes
        XCTAssertEqual(panes.count, tabs.count, file: file, line: line)
        for (pane, tab) in zip(panes, tabs) {
            XCTAssertTrue(pane.shownTab === tab, "pane shows \(tab.url?.query() ?? tab.displayTitle)", file: file, line: line)
            XCTAssertTrue(tab.webView.map { $0.isDescendant(of: pane.view) } == true, "its web view is in the pane", file: file, line: line)
        }
        XCTAssertTrue(window.selectedTab === focused, "the dropped page has the keyboard", file: file, line: line)
    }

    /// A point in the page area, as fractions of the grid's width and height, in window coordinates.
    func point(x: CGFloat, y: CGFloat = 0.5) -> NSPoint {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let grid = pageArea.grid
        return grid.convert(NSPoint(x: grid.bounds.width * x, y: grid.bounds.height * y), to: nil)
    }

    /// A point in `pane`, as fractions of its width, in window coordinates.
    func point(in pane: ContentViewController, x: CGFloat) -> NSPoint {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let frame = pane.view.frame
        return pageArea.grid.convert(NSPoint(x: frame.minX + frame.width * x, y: frame.midY), to: nil)
    }

    /// The pane at `index` in reading order; a failure rather than a crash when the split has fewer.
    func pane(_ index: Int, file: StaticString = #filePath, line: UInt = #line) throws -> ContentViewController {
        let panes = pageArea.panes
        return try XCTUnwrap(panes.indices.contains(index) ? panes[index] : nil, "pane \(index) of \(panes.count)", file: file, line: line)
    }

    /// The same drag, at another place.
    func moved(_ drag: FakeDrag, to location: NSPoint) -> FakeDrag {
        FakeDrag(pasteboard: drag.draggingPasteboard, source: drag.draggingSource, location: location)
    }

    /// A drag of a link out of a page (or another app): a web address and nothing else.
    func linkDrag(_ url: URL) -> FakeDrag {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .URL)
        return FakeDrag(pasteboard: pasteboard, source: nil)
    }

    /// The drop is refused with `reason` over the page, nothing lights up, and dropping changes nothing.
    func assertRefused(_ drag: FakeDrag, at location: NSPoint, _ reason: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let split = state.splitViews[space]
        let selected = window.selectedNodeID
        let nodes = state.nodes.count
        let drag = moved(drag, to: location)
        XCTAssertEqual(pageArea.dragUpdated(drag), [], "refused", file: file, line: line)
        XCTAssertTrue(pageArea.dropPlaceView.isHidden, "no drop place lights up", file: file, line: line)
        XCTAssertEqual(pageArea.sizeNotice.text, reason, file: file, line: line)
        XCTAssertFalse(pageArea.performDrop(drag), file: file, line: line)
        XCTAssertEqual(state.splitViews[space], split, "the split is unchanged", file: file, line: line)
        XCTAssertEqual(window.selectedNodeID, selected, file: file, line: line)
        XCTAssertEqual(state.nodes.count, nodes, "nothing was opened", file: file, line: line)
        pageArea.endDropFeedback()
    }

    // MARK: Drops

    /// A tab dragged onto the left third goes on the left, onto the right third on the right; the middle third is
    /// no drop place. The web view hands the drag to the page area, and every page is the same live page.
    func testATabDroppedOnEitherThirdOfThePageSplitsWithTheSameLivePages() async throws {
        let a = try await livePage("a", typed: "left draft")
        let b = try await livePage("b", typed: "right draft")
        window.select(a.tab)
        let aView = try XCTUnwrap(a.tab.webView)
        let bView = try XCTUnwrap(b.tab.webView)
        let drag = try dragPasteboard(for: [b.tab.nodeID])
        let width = pageArea.grid.bounds.width

        XCTAssertNil(pageArea.dropPlace(at: pageArea.grid.convert(point(x: 0.5), from: nil)), "the middle third is no drop place")
        XCTAssertEqual(pageArea.dragUpdated(moved(drag, to: point(x: 0.5))), [], "a sidebar page never drops into the page itself")
        XCTAssertTrue(pageArea.dropPlaceView.isHidden)

        XCTAssertEqual(pageArea.dragUpdated(moved(drag, to: point(x: 0.1))), .move)
        XCTAssertFalse(pageArea.dropPlaceView.isHidden, "the left third lights up")
        XCTAssertEqual(pageArea.dropPlaceView.frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(pageArea.dropPlaceView.frame.width, (width / 3).rounded(), accuracy: 0.5)
        try await saveScreenshot("split-drop-left-third")
        XCTAssertTrue(pageArea.performDrop(moved(drag, to: point(x: 0.1))))
        XCTAssertTrue(pageArea.dropPlaceView.isHidden, "nothing stays lit after the drop")
        assertPanes([b.tab, a.tab], focused: b.tab)
        XCTAssertTrue(a.tab.webView === aView && b.tab.webView === bView, "the same web views")
        try await saveScreenshot("split-drop-left-result")

        // Through the page's own web view, onto the right third of a page shown alone.
        try performMenu("Tabs", "Close Split View")
        window.select(a.tab)
        XCTAssertNil(state.splitViews[space])
        let page = try XCTUnwrap(a.tab.webView as? PageWebView)
        let right = moved(drag, to: point(x: 0.9))
        XCTAssertEqual(page.draggingEntered(right), .move)
        XCTAssertEqual(pageArea.dropPlaceView.frame.maxX, width, accuracy: 0.5, "the right third lights up")
        XCTAssertTrue(page.prepareForDragOperation(right))
        XCTAssertTrue(page.performDragOperation(right))
        page.concludeDragOperation(right)
        assertPanes([a.tab, b.tab], focused: b.tab)
        XCTAssertTrue(a.tab.webView === aView && b.tab.webView === bView, "the same web views")
        try await assertUnreloaded([a, b])
        let typed = try await js("return document.getElementById('field').value", in: a.tab) as? String
        XCTAssertEqual(typed, "left draft", "typed text survived")
    }

    /// With a split on screen, each pane's left and right thirds are drop places: a kept tab and a favorite go in
    /// before or after that pane's page, up to four in two rows, and a page of the split dropped elsewhere in it moves
    /// there. The grid takes drags over the panes' headers too.
    func testDropsOnAPanesEdgesAddAKeptTabAndAFavoriteInPlace() async throws {
        let a = try await livePage("a", typed: "a")
        let b = try await livePage("b", typed: "b")
        let c = try await livePage("c", typed: "c")
        let d = try await livePage("d", typed: "d")
        XCTAssertTrue(window.moveNodes([c.tab.nodeID], to: Location(.kept(window.profileID)), takeSelection: false))
        XCTAssertTrue(window.moveNodes([d.tab.nodeID], to: Location(.favorites(window.profileID)), takeSelection: false))
        XCTAssertEqual(state.nodes[c.tab.nodeID]?.container, .kept(window.profileID))
        XCTAssertEqual(state.nodes[d.tab.nodeID]?.container, .favorites(window.profileID))
        window.select(a.tab)
        XCTAssertTrue(pageArea.performDrop(moved(try dragPasteboard(for: [b.tab.nodeID]), to: point(x: 0.9))))
        assertPanes([a.tab, b.tab], focused: b.tab)

        // The kept tab onto the left edge of the right page: between the two.
        let keptDrag = try dragPasteboard(for: [c.tab.nodeID])
        let rightPane = try pane(1)
        XCTAssertNil(pageArea.dropPlace(at: pageArea.grid.convert(point(in: rightPane, x: 0.5), from: nil)), "a pane's middle is no drop place")
        XCTAssertEqual(pageArea.dragUpdated(moved(keptDrag, to: point(in: rightPane, x: 0.1))), .move)
        XCTAssertEqual(pageArea.dropPlaceView.frame.minX, rightPane.view.frame.minX, accuracy: 0.5, "the right pane's left edge lights up")
        try await saveScreenshot("split-drop-pane-edge")
        XCTAssertTrue(pageArea.grid.performDragOperation(moved(keptDrag, to: point(in: rightPane, x: 0.1))))
        assertPanes([a.tab, c.tab, b.tab], focused: c.tab)

        // The favorite, from its tile, onto the left edge of the first page: four pages, two rows.
        let grid = window.sidebar.favoritesGrid
        let tile = try XCTUnwrap(grid.tiles.first { $0.nodeID == d.tab.nodeID })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([try XCTUnwrap(grid.pasteboardWriter(for: tile))]))
        let favoriteDrag = FakeDrag(pasteboard: pasteboard, source: grid, location: point(in: try pane(0), x: 0.1))
        XCTAssertEqual(pageArea.dragUpdated(favoriteDrag), .move)
        XCTAssertTrue(pageArea.performDrop(favoriteDrag))
        assertPanes([d.tab, a.tab, c.tab, b.tab], focused: d.tab)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let frames = pageArea.panes.map(\.view.frame)
        XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 0.5)
        XCTAssertGreaterThan(frames[2].minY, frames[0].maxY, "four pages are two rows of two")
        try await saveScreenshot("split-drop-four")

        // A page of the split dropped on another place in it moves there.
        let move = try dragPasteboard(for: [b.tab.nodeID])
        XCTAssertTrue(pageArea.performDrop(moved(move, to: point(in: try pane(0), x: 0.1))))
        assertPanes([b.tab, d.tab, a.tab, c.tab], focused: b.tab)
        XCTAssertEqual(pageArea.dragUpdated(moved(move, to: point(in: try pane(1), x: 0.1))), [],
                       "dropping a page where it already is does nothing")
        XCTAssertNil(pageArea.sizeNotice.text, "and says nothing")
        try await assertUnreloaded([a, b, c, d])
    }

    /// A link dragged out of a page and dropped on an edge opens there as a new temporary tab; over the middle of a
    /// page it is left to the page.
    func testADraggedLinkOpensAtItsDropPlaceAsANewTemporaryTab() async throws {
        let a = try await livePage("a", typed: "kept")
        window.select(a.tab)
        let url = server.url("/page/dragged")
        let drag = linkDrag(url)
        XCTAssertNil(pageArea.dragUpdated(moved(drag, to: point(x: 0.5))), "the page takes a link over its middle")
        let page = try XCTUnwrap(a.tab.webView as? PageWebView)
        let left = moved(drag, to: point(x: 0.1))
        XCTAssertNotEqual(page.draggingEntered(left), [])
        XCTAssertTrue(page.performDragOperation(left))
        page.concludeDragOperation(left)
        let split = try XCTUnwrap(state.splitViews[space])
        XCTAssertEqual(split.members.count, 2)
        XCTAssertEqual(split.members[1], a.tab.nodeID, "the page on screen moves right")
        let linked = try XCTUnwrap(browser.liveTabs[split.members[0]])
        XCTAssertEqual(state.nodes[linked.nodeID]?.container, .temporary(space), "a new temporary tab")
        try await waitForLoad(linked, title: "Page dragged")
        assertPanes([linked, a.tab], focused: linked)
        try await assertUnreloaded([a])
    }

    /// A folder, an easel, a page of another profile, a fifth page and a window that cannot grow are refused with
    /// their reasons, and nothing changes.
    func testRefusedDropsSayWhyAndChangeNothing() async throws {
        let a = try await livePage("a", typed: "a")
        var others: [(tab: BrowserTab, token: String)] = []
        for name in ["b", "c", "d"] { others.append(try await livePage(name, typed: name)) }
        let e = try await livePage("e", typed: "e")
        let folder = NodeID(), easel = NodeID()
        let profile = ProfileID(), otherSpace = SpaceID(), foreign = NodeID()
        browser.perform([.createFolder(id: folder, title: "Reading", at: Location(.kept(window.profileID))),
                         .createEasel(id: easel, title: "Board", at: Location(.kept(window.profileID))),
                         .createProfile(id: profile, name: "Work", firstSpaceID: otherSpace),
                         .openTab(id: foreign, url: server.url("/page/work"), title: "Work", at: Location(.temporary(otherSpace)))],
                        in: window)
        window.select(a.tab)
        let left = point(x: 0.1)
        assertRefused(try dragPasteboard(for: [folder]), at: left, "A folder can’t be in a split view.")
        assertRefused(try dragPasteboard(for: [easel]), at: left, "An easel can’t be in a split view.")
        // A tab dragged from a window of another profile carries only its identity.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(foreign.rawValue.uuidString, forType: .loonNode)
        assertRefused(FakeDrag(pasteboard: pasteboard, source: nil), at: left, "A page from another profile can’t join this split view.")

        // A window too small for two pages that cannot grow.
        let nsWindow = try XCTUnwrap(window.window)
        let frame = nsWindow.frame
        nsWindow.maxSize = NSSize(width: 800, height: 2000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 760, height: 700), display: false)
        assertRefused(try dragPasteboard(for: [others[0].tab.nodeID]), at: point(x: 0.1), BrowserWindowController.addPaneSizeNotice)
        nsWindow.maxSize = NSSize(width: 10_000, height: 10_000)
        nsWindow.setFrame(frame, display: false)

        // Four pages, then a fifth.
        for (index, page) in others.enumerated() {
            XCTAssertTrue(pageArea.performDrop(moved(try dragPasteboard(for: [page.tab.nodeID]), to: point(in: try pane(index), x: 0.9))))
        }
        assertPanes([a.tab] + others.map(\.tab), focused: others[2].tab)
        try await saveScreenshot("split-drop-refused-before")
        let fifth = try dragPasteboard(for: [e.tab.nodeID])
        _ = pageArea.dragUpdated(moved(fifth, to: point(in: try pane(3), x: 0.9)))
        try await saveScreenshot("split-drop-refused-fifth")
        assertRefused(fifth, at: point(in: try pane(3), x: 0.9), BrowserWindowController.splitFullNotice)
        assertPanes([a.tab] + others.map(\.tab), focused: others[2].tab)
        try await assertUnreloaded([a] + others + [e])
    }

    // MARK: ⌥-click

    /// ⌥-click on a sidebar row puts its page beside the page on screen, and ⌥-click on a link in a page opens the link
    /// in a new temporary tab just after that page; neither selects the row's page alone or downloads the link.
    func testOptionClickOnARowAndOnALinkOpensItInASplit() async throws {
        let docs = try await openTabAlone("/split-docs", title: "Project Notes")
        let other = try await livePage("o", typed: "o")
        window.select(docs)
        let rawToken = try await js("return window.__token", in: docs)
        let docsToken = try XCTUnwrap(rawToken as? String)

        // ⌥-click on the other page's row, as a real mouse-down on the outline.
        let sidebar = window.sidebar
        let outline = sidebar.outlineView
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let row = sidebar.row(of: other.tab.nodeID)
        XCTAssertGreaterThanOrEqual(row, 0)
        let rect = outline.rect(ofRow: row)
        let location = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: .option,
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: try XCTUnwrap(window.window?.windowNumber), context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        outline.mouseDown(with: event)
        assertPanes([docs, other.tab], focused: other.tab)

        // ⌥-click on a link in the left page: the linked page opens between the two.
        window.select(docs)
        // The click goes where the link is once the page has taken its pane's width.
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let paneWidth = try XCTUnwrap(docs.webView).bounds.width
        try await waitAsync("the page laid out at its pane's width") {
            let width = try? await js("return window.innerWidth", in: docs) as? Double
            return width.map { abs(CGFloat($0) - paneWidth) < 2 } ?? false
        }
        try await click(elementID: "link", in: docs, modifiers: [.option])
        try await wait("the link's split") { state.splitViews[space]?.members.count == 3 }
        let split = try XCTUnwrap(state.splitViews[space])
        XCTAssertEqual(split.members[0], docs.nodeID)
        XCTAssertEqual(split.members[2], other.tab.nodeID)
        let linked = try XCTUnwrap(browser.liveTabs[split.members[1]])
        XCTAssertEqual(state.nodes[linked.nodeID]?.container, .temporary(space))
        try await waitForLoad(linked, title: "Page linked")
        assertPanes([docs, linked, other.tab], focused: linked)
        XCTAssertEqual(docs.url?.path(), "/split-docs", "the clicked page stayed where it was")
        let tokenAfter = try await js("return window.__token", in: docs) as? String
        XCTAssertEqual(tokenAfter, docsToken, "and was not reloaded")
        XCTAssertTrue(browser.downloads.items.isEmpty, "nothing was downloaded")
        try await assertUnreloaded([other])
    }
}
