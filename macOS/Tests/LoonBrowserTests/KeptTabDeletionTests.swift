// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The asks these answer: "Delete a kept tab without a warning, with Undo and a copy in the archive", and the report that a
/// kept tab could not be closed out with its ×, answered by "Second × removes it". What Undo puts back for every shape of
/// folder is `KeptDeletionTests`' in LoonCore; these drive the sidebar and real pages.
@MainActor
final class KeptTabDeletionTests: ShellTestCase {
    private var state: BrowserState { browser.state }
    private var notice: NoticeView { window.sidebar.noticeView }
    private var kept: Container { .kept(window.profileID) }

    /// A kept tab with a name of its own, kept at Page home and then taken to Page away.
    private func keptTabAwayFromHome() async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/home").absoluteString)
        try await waitForLoad(tab, title: "Page home")
        try performMenu("Tabs", "Keep Tab")
        window.rename(tab.nodeID, to: "My page")
        try typeAddress(server.url("/page/away").absoluteString)
        try await waitForLoad(tab, title: "Page away")
        try await wait("page recorded") { self.state.nodes[tab.nodeID]?.url == self.server.url("/page/away") }
        return tab
    }

    /// Fails unless `tab` shows its home page, with the page it was deleted on one Back away.
    private func assertAtHomeWithItsHistory(_ tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitForLoad(tab, title: "Page home", file: file, line: line)
        XCTAssertEqual(tab.webView?.backForwardList.backList.last?.url, server.url("/page/away"), file: file, line: line)
    }

    func testDeletingAFolderAsksNothingAndUndoBringsItsTabBackWithItsHistory() async throws {
        let tab = try await keptTabAwayFromHome()
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: "Trip", at: Location(kept)),
                                .move([tab.nodeID], to: Location(kept, parent: folder))])
        try performContextMenu("Delete", for: folder)

        XCTAssertEqual(browser.confirmationsAsked, [])
        XCTAssertNil(state.nodes[folder])
        XCTAssertTrue(tab.isClosed)
        XCTAssertEqual(state.archive[tab.nodeID]?.url, server.url("/page/home"))
        XCTAssertEqual(state.archive[tab.nodeID]?.title, "Page home", "the archive names the page the tab was kept for")
        XCTAssertEqual(notice.text, "Archived 1 tab")
        XCTAssertEqual(try XCTUnwrap(notice.hideDate).timeIntervalSinceNow, 10, accuracy: 1, "Undo is offered for ten seconds")

        XCTAssertEqual(notice.actionTitle, "Undo")
        notice.actionButton.performClick(nil)
        XCTAssertEqual(state.nodes[folder]?.title, "Trip")
        XCTAssertEqual(state.nodes[tab.nodeID]?.parentID, folder)
        XCTAssertEqual(state.nodes[tab.nodeID]?.customTitle, "My page")
        XCTAssertNil(state.archive[tab.nodeID])
        XCTAssertNil(notice.text, "the notice goes with its Undo")
        window.select(node: tab.nodeID)
        try await assertAtHomeWithItsHistory(try XCTUnwrap(window.selectedTab))
    }

    /// Clicks the × a kept row shows under the pointer.
    private func clickTheX(of id: NodeID, named label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let row = try XCTUnwrap(cell(of: id), file: file, line: line)
        row.setHover(true)
        XCTAssertFalse(row.closeButton.isHidden, "the row under the pointer offers its ×", file: file, line: line)
        XCTAssertEqual(row.closeButton.accessibilityLabel(), label, file: file, line: line)
        row.closeButton.performClick(nil)
    }

    func testASecondXRemovesAKeptTabWhosePageIsClosedAndUndoPutsItBack() async throws {
        let tab = try await keptTabAwayFromHome(), id = tab.nodeID
        try browser.tryPerform(["Before", "After"].map {
            .openTab(id: NodeID(), url: server.url("/page/\($0)"), title: $0, at: Location(kept))
        })
        try browser.tryPerform([.move([id], to: Location(kept, index: 2))])
        let rows = state.children(of: kept).map(\.id)
        XCTAssertEqual(rows.firstIndex(of: id), 1, "the tab sits between the other two")

        try clickTheX(of: id, named: "Close (keeps the row)")
        XCTAssertTrue(tab.isClosed)
        XCTAssertEqual(state.children(of: kept).map(\.id), rows, "the first × closes the page and leaves the row")
        XCTAssertNil(notice.text)
        window.closeNode(id)
        XCTAssertEqual(state.children(of: kept).map(\.id), rows, "closing it any other way leaves the row")

        try clickTheX(of: id, named: "Delete")
        XCTAssertEqual(state.children(of: kept).map(\.id), [rows[0], rows[2]], "the second × removes the row")
        XCTAssertEqual(browser.confirmationsAsked, [])
        XCTAssertEqual(state.archive[id]?.url, server.url("/page/home"))
        XCTAssertEqual(notice.text, "Archived 1 tab")

        notice.actionButton.performClick(nil)
        XCTAssertEqual(state.children(of: kept).map(\.id), rows, "Undo puts it back in its place")
        XCTAssertEqual(state.nodes[id]?.customTitle, "My page")
        XCTAssertEqual(state.nodes[id]?.homeURL, server.url("/page/home"))
        window.select(node: id)
        try await assertAtHomeWithItsHistory(try XCTUnwrap(window.selectedTab))
    }

    /// The × of a page in a split takes it out of the split, also once the page is closed.
    func testTheXOfAClosedKeptTabInASplitTakesItOutAndKeepsItsRow() throws {
        let ids = [NodeID(), NodeID()]
        try browser.tryPerform(ids.map { .openTab(id: $0, url: server.url("/page/\($0)"), title: "Half", at: Location(kept)) }
            + [.setSplitView(window.spaceID, SplitView(members: ids))])
        try clickTheX(of: ids[1], named: "Close (keeps the row)")
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertEqual(state.children(of: kept).map(\.id), ids)
        try clickTheX(of: ids[1], named: "Delete")
        XCTAssertEqual(state.children(of: kept).map(\.id), [ids[0]])
    }

    func testReopenClosedTabPutsADeletedTabBackAndTheArchiveOpensItsHomePage() async throws {
        let tab = try await keptTabAwayFromHome()
        try performContextMenu("Delete", for: tab.nodeID)
        window.reopenClosedTab()
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, kept)
        XCTAssertEqual(state.nodes[tab.nodeID]?.customTitle, "My page")
        XCTAssertNil(notice.text, "the notice goes, as its Undo has nothing left to do")
        XCTAssertFalse(window.changedSinceClose, "putting its name back is no rename that would dim ⌘Z")
        let reopened = try XCTUnwrap(window.selectedTab)
        try await assertAtHomeWithItsHistory(reopened)

        // Away again: the history of a page left at home would open the home page by itself.
        try typeAddress(server.url("/page/away").absoluteString)
        try await waitForLoad(reopened, title: "Page away")
        try performContextMenu("Delete", for: tab.nodeID)
        XCTAssertEqual(state.archive[tab.nodeID]?.url, server.url("/page/home"))
        XCTAssertEqual(state.archive[tab.nodeID]?.spaceID, window.spaceID)
        try browser.tryPerform([.restoreArchived(tab.nodeID)])
        XCTAssertFalse(window.hasClosedTabs, "nothing is left to bring back")
        window.select(node: tab.nodeID)
        try await assertAtHomeWithItsHistory(try XCTUnwrap(window.selectedTab))
    }

    func testUndoPutsADeletedFavoriteBackInItsPlace() throws {
        let favorites = [NodeID(), NodeID(), NodeID()]
        try browser.tryPerform(favorites.map {
            .openTab(id: $0, url: server.url("/page/\($0)"), title: "Favorite", at: Location(.favorites(window.profileID)))
        })
        window.deleteNode(favorites[1])
        XCTAssertEqual(state.children(of: .favorites(window.profileID)).map(\.id), [favorites[0], favorites[2]])
        notice.actionButton.performClick(nil)
        XCTAssertEqual(state.children(of: .favorites(window.profileID)).map(\.id), favorites)
    }

    /// The archive cannot hold a web app, so a folder with one still asks, and Cancel changes nothing.
    func testAFolderWithAWebAppAsksAndOnlyAYesDeletesIt() async throws {
        let tab = try await keptTabAwayFromHome()
        let folder = NodeID(), app = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Work", at: Location(kept)),
            .move([tab.nodeID], to: Location(kept, parent: folder)),
            .addWebApp(id: app, url: server.url("/page/app"), title: "Mail", at: Location(kept, parent: folder)),
        ])
        let before = state
        browser.confirmationHandler = { _ in false }
        try performContextMenu("Delete…", for: folder)
        let asked = try XCTUnwrap(browser.confirmationsAsked.last)
        XCTAssertEqual(asked.title, "Delete “Work”?")
        XCTAssertEqual(asked.message, "It holds 1 web app, which can’t be restored. Its kept tabs go to the archive.")
        XCTAssertEqual(state, before)
        XCTAssertFalse(tab.isClosed)
        XCTAssertNil(notice.text)

        browser.confirmationHandler = { _ in true }
        try performContextMenu("Delete…", for: folder)
        XCTAssertNil(state.nodes[app])
        XCTAssertNotNil(state.archive[tab.nodeID])
        notice.actionButton.performClick(nil)
        XCTAssertEqual(state.children(ofFolder: folder).map(\.id), [tab.nodeID], "Undo brings back the folder and its tab")
    }
}
