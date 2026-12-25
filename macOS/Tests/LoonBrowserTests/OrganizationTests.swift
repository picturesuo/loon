// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Spaces, folders, kept items and favorites driven through the real sidebar: outline drag
/// validation and drops, space chips, context menus and menu-bar commands. Same-profile moves must
/// keep the very same web view and extension tab, with no reload.
@MainActor
final class OrganizationTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var keptRoots: [Node] { state.children(of: .kept(window.spaceID)) }

    /// Types into the inline rename field the sidebar just opened and presses Return.
    func typeRename(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "rename field is editing", file: file, line: line)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Loads the form fixture with typed input and returns what must survive a move.
    func liveFormTab() async throws -> (tab: BrowserTab, token: String, webView: WKWebView) {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: tab)
        let raw = try await js("return window.__token", in: tab)
        let token = try XCTUnwrap(raw as? String)
        return (tab, token, try XCTUnwrap(tab.webView))
    }

    func assertSamePage(_ tab: BrowserTab, token: String, webView: WKWebView,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertTrue(browser.liveTabs[tab.nodeID] === tab, "same live tab", file: file, line: line)
        XCTAssertTrue(tab.webView === webView, "same web view", file: file, line: line)
        let value = try await js("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(value, "still here", "form input survived", file: file, line: line)
        let now = try await js("return window.__token", in: tab) as? String
        XCTAssertEqual(now, token, "same JS heap", file: file, line: line)
        XCTAssertEqual(server.count("/form"), 1, "no second request", file: file, line: line)
        XCTAssertEqual(tab.committedNavigationCount, 1, "no extra committed navigation", file: file, line: line)
    }

    func rowTitles() -> [String] {
        window.sidebar.rowSummaries().compactMap { row in
            guard let title = row["title"] as? String, let depth = row["depth"] as? Int else { return nil }
            return String(repeating: "  ", count: depth) + title
        }
    }

    // MARK: Folders

    func testNestedFoldersDragAndKeyboardKeepTheLivePage() async throws {
        let (tab, token, webView) = try await liveFormTab()
        let extensionTab = try XCTUnwrap(tab.extensionTab)

        // The kept items' place has the New Folder its heading used to have.
        let keptMenu = window.contextMenuItems(for: .kept)
        let newFolder = try XCTUnwrap(keptMenu.first { $0.title == "New Folder" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(newFolder.action), to: newFolder.target, from: newFolder))
        try typeRename("Research")
        let folder = try XCTUnwrap(keptRoots.first)
        XCTAssertEqual(folder.kind, .folder)
        XCTAssertEqual(folder.title, "Research")
        try performContextMenu("New Folder Inside", for: folder.id)
        try typeRename("Papers")
        let papers = try XCTUnwrap(state.children(ofFolder: folder.id).first)
        XCTAssertEqual(papers.title, "Papers")

        // Drag the temporary tab onto the nested folder.
        let drag = try dragPasteboard(for: [tab.nodeID])
        let papersItem = window.sidebar.item(.node(papers.id))
        XCTAssertEqual(validateDrop(drag, item: papersItem, index: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertTrue(acceptDrop(drag, item: papersItem, index: NSOutlineViewDropOnItemIndex))
        let moved = try XCTUnwrap(state.nodes[tab.nodeID])
        XCTAssertEqual(moved.container, .kept(window.spaceID))
        XCTAssertEqual(moved.parentID, papers.id)
        XCTAssertEqual(moved.homeURL, server.url("/form"), "keeping records the page as its home")
        XCTAssertEqual(rowTitles(), ["Research", "  Papers", "    Form"])
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(tab.extensionTab === extensionTab, "extensions see the same tab")
        try await assertSamePage(tab, token: token, webView: webView)
        try await saveScreenshot("10-nested-folders")

        // A folder cannot go inside itself: refused while dragging, with a reason, and nothing changes.
        let before = state
        let folderDrag = try dragPasteboard(for: [folder.id])
        XCTAssertEqual(validateDrop(folderDrag, item: papersItem, index: NSOutlineViewDropOnItemIndex), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "A folder can’t go inside itself.")
        XCTAssertFalse(acceptDrop(folderDrag, item: papersItem, index: NSOutlineViewDropOnItemIndex))
        try await saveScreenshot("11-refused-drop")
        XCTAssertEqual(validateDrop(folderDrag, item: window.sidebar.item(.section(.temporary)), index: 0), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "Only tabs can go in the Tabs list.")
        XCTAssertEqual(validateDrop(folderDrag, item: window.sidebar.item(.section(.favorites)), index: 0), [])
        XCTAssertEqual(window.sidebar.noticeView.text, "Folders can’t be favorites.")
        XCTAssertEqual(validateDrop(folderDrag, item: window.sidebar.item(.section(.kept)), index: 0), .move)
        XCTAssertNil(window.sidebar.noticeView.text, "the refusal clears once the drag is over a valid place")
        XCTAssertEqual(state, before, "refused drops change nothing")
        // Move to Folder lists only places an item can go, and checks where it is. Research sits at the top level and
        // its one other folder is inside it, so it has no Move to Folder at all (the Arc comparison of folders).
        XCTAssertFalse(window.contextMenuItems(for: folder.id).contains { $0.title == "Move to Folder" },
                       "neither where the folder already is nor its own descendants are places to move it")
        let places = try XCTUnwrap(window.contextMenuItems(for: tab.nodeID).first { $0.title == "Move to Folder" }?.submenu)
        XCTAssertEqual(places.items.map { $0.title + ($0.state == .on ? " (here)" : "") },
                       ["Kept (top level)", "Research", "Papers (here)"])

        // Keyboard twins: out of the folder, then back into the folder above.
        try performMenu("Tabs", "Move out of Folder")
        XCTAssertEqual(rowTitles(), ["Research", "  Papers", "  Form"])
        try performMenu("Tabs", "Move into Folder Above")
        XCTAssertEqual(rowTitles(), ["Research", "  Papers", "    Form"])

        // Collapse persists through the core; ungroup keeps the contents.
        try performContextMenu("Collapse Folder", for: folder.id)
        XCTAssertEqual(state.nodes[folder.id]?.isExpanded, false)
        XCTAssertEqual(rowTitles(), ["Research"])
        window.sidebar.outlineView.expandItem(window.sidebar.item(.node(folder.id)))
        XCTAssertEqual(state.nodes[folder.id]?.isExpanded, true, "opening it in the outline writes through the core")
        try performContextMenu("Ungroup", for: papers.id)
        XCTAssertEqual(rowTitles(), ["Research", "  Form"])
        try await assertSamePage(tab, token: token, webView: webView)

        // Drop above a sibling to reorder within the folder.
        let other = try await openTab("/page/other", title: "Page other")
        let otherDrag = try dragPasteboard(for: [other.nodeID])
        let formItem = window.sidebar.item(.node(tab.nodeID))
        XCTAssertEqual(validateDrop(otherDrag, item: formItem, index: NSOutlineViewDropOnItemIndex), .move,
                       "dropping on a tab places the item just above it")
        XCTAssertTrue(acceptDrop(otherDrag, item: window.sidebar.item(.node(folder.id)), index: 0))
        XCTAssertEqual(rowTitles(), ["Research", "  Page other", "  Form"])

        // Deleting a folder that holds kept tabs asks first; refusing changes nothing.
        browser.confirmationHandler = { _ in false }
        try performContextMenu("Delete…", for: folder.id)
        XCTAssertEqual(browser.confirmationsAsked.last?.kind, .discardKeptItems)
        XCTAssertNotNil(state.nodes[folder.id])
        browser.confirmationHandler = { $0.kind == .discardKeptItems }
        try performContextMenu("Delete…", for: folder.id)
        XCTAssertNil(state.nodes[folder.id])
        XCTAssertTrue(tab.isClosed, "deleted kept tabs close their pages")
    }

    // MARK: Kept, temporary and favorites

    func testDropBelowAnEmptySectionsHintLandsInThatSection() async throws {
        let tab = try await openTab("/page/a", title: "Page a")
        XCTAssertTrue(keptRoots.isEmpty)
        let drag = try dragPasteboard(for: [tab.nodeID])
        let kept = window.sidebar.item(.section(.kept))
        XCTAssertEqual(validateDrop(drag, item: kept, index: 1), .move, "just below the hint row is still the section")
        XCTAssertTrue(acceptDrop(drag, item: kept, index: 1))
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, .kept(window.spaceID))
        XCTAssertEqual(keptRoots.map(\.id), [tab.nodeID])
        XCTAssertTrue(window.selectedTab === tab)
    }

    func testKeepFavoriteAndCloseSemantics() async throws {
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")

        window.select(a)
        try performMenu("Tabs", "Keep Tab")
        XCTAssertEqual(state.nodes[a.nodeID]?.container, .kept(window.spaceID))
        XCTAssertEqual(state.nodes[a.nodeID]?.homeURL, server.url("/page/a"))
        try typeAddress(server.url("/page/a2").absoluteString)
        try await waitForLoad(a, title: "Page a2")
        try await wait("page recorded") { self.state.nodes[a.nodeID]?.url == self.server.url("/page/a2") }
        XCTAssertEqual(state.nodes[a.nodeID]?.homeURL, server.url("/page/a"), "browsing away keeps the home page")

        // Closing a kept tab unloads it and keeps its row (KeptTabHomeTests own where it reopens).
        try performMenu("File", "Close Tab")
        XCTAssertNotNil(state.nodes[a.nodeID])
        XCTAssertNil(browser.liveTabs[a.nodeID])
        XCTAssertTrue(a.isClosed)
        XCTAssertNil(state.archive[a.nodeID], "kept tabs are not archived")
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: a.nodeID), 0)
        clickRow(of: a.nodeID)
        let reopened = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(reopened.nodeID, a.nodeID)
        try await wait("reopened") { reopened.url == self.server.url("/page/a") && !reopened.isLoading }
        try typeAddress(server.url("/page/a3").absoluteString)
        try await waitForLoad(reopened, title: "Page a3")
        try performContextMenu("Go to Home Page", for: a.nodeID)
        try await waitForLoad(reopened, title: "Page a")

        // Favorites belong to the profile and show in every space.
        window.select(b)
        try performMenu("Tabs", "Add to Favorites")
        XCTAssertEqual(state.nodes[b.nodeID]?.container, .favorites(window.profileID))
        let second = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Second"))
        window.show(space: second)
        XCTAssertTrue(window.leafOrder.contains(b.nodeID), "a favorite shows in another space of the profile")
        XCTAssertFalse(window.leafOrder.contains(a.nodeID))
        clickRow(of: b.nodeID)
        XCTAssertTrue(window.selectedTab === b, "the same live page shows in the other space")

        // Unkeep puts a kept tab back at the top of the temporary tabs.
        window.show(space: try XCTUnwrap(state.spaces.values.first { $0.name == "Home" }?.id))
        window.select(node: a.nodeID)
        try performMenu("Tabs", "Keep Tab")  // titled "Unkeep Tab" for a kept tab; same toggle
        XCTAssertEqual(temporaryNodes.first?.id, a.nodeID)
        try performMenu("File", "Close Tab")
        XCTAssertNotNil(state.archive[a.nodeID], "closing a temporary tab archives it")
    }

    // MARK: Spaces

    func testSpacesAndMovingTabsBetweenThemKeepsThePage() async throws {
        let (tab, token, webView) = try await liveFormTab()
        let extensionTab = try XCTUnwrap(tab.extensionTab)
        let home = window.spaceID

        try performMenu("File", "New Space")
        let work = window.spaceID
        XCTAssertNotEqual(work, home)
        let panel = try XCTUnwrap(window.customization)
        panel.nameField.stringValue = "Work"
        panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: panel.nameField))
        XCTAssertEqual(state.spaces[work]?.name, "Work")
        XCTAssertEqual(window.sidebar.spaceBar.chips.map(\.spaceID), [home, work])
        XCTAssertTrue(window.sidebar.spaceBar.chips[1].isSelectedSpace)

        // Back to Home with its chip: the remembered tab is shown again, live.
        window.sidebar.spaceBar.chips[0].performClick(nil)
        XCTAssertEqual(window.spaceID, home)
        XCTAssertTrue(window.selectedTab === tab)

        // Drop the tab on the Work chip.
        let drag = try dragPasteboard(for: [tab.nodeID])
        let workChip = window.sidebar.spaceBar.chips[1]
        XCTAssertEqual(workChip.draggingEntered(drag), .move)
        XCTAssertTrue(workChip.performDragOperation(drag))
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, .temporary(work))
        XCTAssertFalse(window.leafOrder.contains(tab.nodeID))
        XCTAssertTrue(browser.liveTabs[tab.nodeID] === tab, "the page stays loaded while it is in the other space")

        workChip.performClick(nil)
        clickRow(of: tab)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(tab.extensionTab === extensionTab)
        try await assertSamePage(tab, token: token, webView: webView)

        // Menu twin: Move to Space.
        try performContextMenu("Home", for: tab.nodeID)
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, .temporary(home))
        try await assertSamePage(tab, token: token, webView: webView)

        // Reorder spaces and pick one by number.
        let homeMenu = window.spaceMenu(for: home)
        let moveRight = try XCTUnwrap(homeMenu.item(withTitle: "Move Right"))
        NSApp.sendAction(try XCTUnwrap(moveRight.action), to: moveRight.target, from: moveRight)
        XCTAssertEqual(state.spaces(in: window.profileID).map(\.name), ["Work", "Home"])
        try performMenu("Spaces", "Space 2")
        XCTAssertEqual(window.spaceID, home)
        try performMenu("Spaces", "Previous Space")
        XCTAssertEqual(window.spaceID, work)

        // Deleting a space with kept items asks first.
        let kept = try await openTab("/page/kept", title: "Page kept")
        try performMenu("Tabs", "Keep Tab")
        browser.confirmationHandler = { _ in false }
        window.deleteSpace(work)
        XCTAssertNotNil(state.spaces[work])
        XCTAssertEqual(browser.confirmationsAsked.last?.kind, .discardKeptItems)
        XCTAssertTrue(browser.confirmationsAsked.last?.message.contains("1 kept tab") ?? false)
        browser.confirmationHandler = { _ in true }
        window.deleteSpace(work)
        XCTAssertNil(state.spaces[work])
        XCTAssertEqual(window.spaceID, home, "the window falls back to a space of the same profile")
        XCTAssertTrue(kept.isClosed)
    }

    // MARK: Profiles

    func testCrossProfileMoveAsksAndDoesNotCarrySignInOrHistory() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/xfo").absoluteString)
        try await waitForLoad(tab, title: "Framing Forbidden")
        try typeAddress(server.url("/cookie").absoluteString)
        try await waitForLoad(tab, title: "Cookie loon_session=xfo-ok")
        try await wait("saved") { self.state.nodes[tab.nodeID]?.url == self.server.url("/cookie") }
        browser.saveSessionNow(tab.nodeID)
        XCTAssertNotNil(try browser.store.sessionState(for: tab.nodeID))
        let personal = window.profileID

        let other = browser.openWindow(space: window.spaceID)
        other.newProfile(nil)
        let work = other.profileID
        // The test deletes this profile at the end, so teardown must know to remove its store.
        profileIDs.insert(work.rawValue)
        XCTAssertNotEqual(work, personal)
        XCTAssertEqual(state.orderedProfiles.map(\.name), ["Personal", "Profile 2"])
        XCTAssertFalse(browser.requireContext(for: work).profile.dataStore === browser.requireContext(for: personal).profile.dataStore)
        XCTAssertEqual(browser.requireContext(for: work).profile.dataStore.identifier, work.rawValue)
        XCTAssertFalse(browser.requireContext(for: work).profile.extensions === browser.requireContext(for: personal).profile.extensions)

        let drag = try dragPasteboard(for: [tab.nodeID])
        let section = other.sidebar.item(.section(.temporary))
        XCTAssertEqual(validateDrop(drag, item: section, index: 0, in: other), .move)
        XCTAssertEqual(other.sidebar.noticeView.text, "Moves to the “Profile 2” profile and reloads there.")

        // Declining changes nothing and leaves the page alone.
        browser.confirmationHandler = { _ in false }
        XCTAssertFalse(acceptDrop(drag, item: section, index: 0, in: other))
        let asked = try XCTUnwrap(browser.confirmationsAsked.last)
        XCTAssertEqual(asked.kind, .crossProfileMove)
        XCTAssertEqual(asked.message, "1 page will reload using “Profile 2” sign-ins and site data. Sign-ins, history and form data from “Personal” are not carried over.")
        XCTAssertEqual(state.profileID(ofNode: tab.nodeID), personal)
        XCTAssertFalse(tab.isClosed)

        browser.confirmationHandler = { $0.kind == .crossProfileMove }
        XCTAssertTrue(acceptDrop(drag, item: section, index: 0, in: other))
        XCTAssertEqual(state.profileID(ofNode: tab.nodeID), work)
        XCTAssertTrue(tab.isClosed, "the old page closed with its profile's data")
        XCTAssertNil(try browser.store.sessionState(for: tab.nodeID), "saved history is discarded")
        let recreated = try XCTUnwrap(other.selectedTab)
        XCTAssertEqual(recreated.nodeID, tab.nodeID, "the node keeps its identity")
        XCTAssertNotEqual(recreated.id, tab.id)
        try await waitForLoad(recreated, title: "Cookie none")
        XCTAssertTrue(recreated.webView?.configuration.websiteDataStore === browser.requireContext(for: work).profile.dataStore)
        XCTAssertFalse(recreated.canGoBack, "no history from the other profile")
        try await saveScreenshot("30-cross-profile-source")

        // Profiles are listed and switched from the profile menu.
        let items = window.profileMenuItems()
        XCTAssertEqual(items.prefix(2).map(\.title), ["Personal", "Profile 2"])
        NSApp.sendAction(#selector(BrowserWindowController.selectProfileAction(_:)), to: window, from: items[1])
        XCTAssertEqual(window.profileID, work)
        window.moveProfile(work, by: -1)
        XCTAssertEqual(state.orderedProfiles.map(\.name), ["Profile 2", "Personal"])

        // Deleting a profile asks, then removes it everywhere.
        browser.confirmationHandler = { _ in true }
        window.deleteProfile(work)
        XCTAssertNil(state.profiles[work])
        XCTAssertEqual(window.profileID, personal)
        XCTAssertEqual(other.profileID, personal)
        XCTAssertTrue(recreated.isClosed)
    }

    // MARK: Restart

    func testOrganizationSelectionAndSettingsSurviveRelaunch() async throws {
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")
        window.newFolder(nil)
        try typeRename("Reading")
        let folder = try XCTUnwrap(keptRoots.first)
        XCTAssertTrue(window.moveNodes([b.nodeID], to: Location(.kept(window.spaceID), parent: folder.id), takeSelection: false))
        window.toggleFavorite(c.nodeID)
        var settings = window.space.settings
        settings.accent = Theme.accentPresets[3]
        settings.sidebarWidth = 312
        settings.compactMode = true
        browser.perform([.updateSpaceSettings(window.spaceID, settings), .setSpaceIcon(window.spaceID, icon: "leaf")], in: window)
        window.select(b)
        try typeAddress(server.url("/page/b2").absoluteString)
        try await waitForLoad(b, title: "Page b2")
        let spaceID = window.spaceID

        func comparable(_ rows: [[String: Any]]) -> [String] {
            rows.map { row in ["row", "section", "title", "depth", "selected", "expanded", "id"].map { "\(row[$0] ?? "-")" }.joined(separator: "|") }
        }
        let before = comparable(window.sidebar.rowSummaries())
        try relaunch()

        XCTAssertEqual(window.spaceID, spaceID)
        XCTAssertEqual(comparable(window.sidebar.rowSummaries()), before, "same rows, order, nesting and selection")
        let restored = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(restored.nodeID, b.nodeID)
        try await wait("selected tab restored") { restored.url == self.server.url("/page/b2") && !restored.isLoading }
        XCTAssertTrue(restored.canGoBack, "its back list came back")
        XCTAssertNil(browser.liveTabs[a.nodeID], "other tabs load lazily")
        XCTAssertEqual(window.space.settings, settings)
        XCTAssertEqual(window.space.icon, "leaf")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebarWidth, 312, accuracy: 1, "the saved sidebar width is applied")
        XCTAssertTrue(window.space.settings.compactMode, "compact mode is applied")
        XCTAssertEqual(window.sidebar.outlineView.rect(ofRow: window.sidebar.row(of: b.nodeID)).height,
                       Theme.compactRowHeight + window.sidebar.outlineView.intercellSpacing.height)
    }
}
