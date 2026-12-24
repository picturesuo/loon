// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Split view as a person uses it, hidden: a Docs-like editor on one side and a chat on the other,
/// both the same live pages as their tabs, each with its own address, history, find and zoom; the
/// divider, swapping, closing either side, leaving and coming back, restoring after a relaunch, a
/// narrow window, two windows on one space, and what VoiceOver hears.
@MainActor
final class SplitViewTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var trailing: ContentViewController { window.pageArea.trailing! }

    /// The chat is on `localhost`, a different site from the editor's 127.0.0.1, so zoom stays per page.
    var chatURL: URL { URL(string: "http://localhost:\(server.port)/split-chat")! }

    /// Opens the editor, then Tabs > Open in Split View and types the chat's address into the new right side.
    func openDocsAndChat(file: StaticString = #filePath, line: UInt = #line) async throws -> (docs: BrowserTab, chat: BrowserTab) {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        try performMenu("Tabs", "Open in Split View", file: file, line: line)
        let chooser = try XCTUnwrap(window.commandBar, file: file, line: line)
        XCTAssertTrue(focusIsInside(chooser.overlay.field), file: file, line: line)
        chooser.setQuery(chatURL.absoluteString)
        chooser.activateSelection()
        let chat = try XCTUnwrap(window.selectedTab, file: file, line: line)
        try await waitForLoad(chat, title: "Team Chat", file: file, line: line)
        return (docs, chat)
    }

    func focusIsInside(_ view: NSView) -> Bool {
        let responder = window.window?.firstResponder
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        return (owner ?? (responder as? NSView)).map { $0 === view || $0.isDescendant(of: view) } ?? false
    }

    /// Types into a page's field the way an input method does, so the page sees ordinary input.
    func type(_ text: String, into id: String, in tab: BrowserTab) async throws {
        try await js("""
            const field = document.getElementById('\(id)');
            field.focus();
            field.setSelectionRange(field.value.length, field.value.length);
            document.execCommand('insertText', false, \(String(reflecting: text)));
            """, in: tab)
    }

    func value(of id: String, in tab: BrowserTab) async throws -> String? {
        try await js("return document.getElementById('\(id)').value", in: tab) as? String
    }

    func token(_ tab: BrowserTab) async throws -> String? { try await js("return window.__token", in: tab) as? String }

    func menuItem(_ menuTitle: String, _ itemTitle: String) throws -> NSMenuItem {
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: menuTitle)?.submenu)
        return try XCTUnwrap(menu.item(withTitle: itemTitle))
    }

    func isEnabled(_ itemTitle: String) throws -> Bool { window.validateMenuItem(try menuItem("Tabs", itemTitle)) }

    func assertShowsSplit(leading: BrowserTab, trailing right: BrowserTab, focused: BrowserTab,
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(window.shownSplit, "a split view is on screen", file: file, line: line)
        XCTAssertTrue(window.pageArea.isSplit, file: file, line: line)
        XCTAssertTrue(window.content.shownTab === leading, "left side", file: file, line: line)
        XCTAssertTrue(trailing.shownTab === right, "right side", file: file, line: line)
        XCTAssertTrue(window.selectedTab === focused, "the focused side is the selected page", file: file, line: line)
        XCTAssertEqual(window.content.isFocusedPane, focused === leading, file: file, line: line)
        XCTAssertEqual(trailing.isFocusedPane, focused === right, file: file, line: line)
        for tab in [leading, right] where !tab.isBlank {
            XCTAssertTrue(tab.webView?.window === window.window, "both pages are live in the window", file: file, line: line)
            XCTAssertFalse(tab.webView?.isHidden ?? true, file: file, line: line)
        }
        XCTAssertTrue(leading.webView.map { $0.isDescendant(of: window.content.view) } ?? leading.isBlank, file: file, line: line)
        XCTAssertTrue(right.webView.map { $0.isDescendant(of: trailing.view) } ?? right.isBlank, file: file, line: line)
    }

    // MARK: The journey

    func testTwoPagesSideBySideEachBrowseOnTheirOwn() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let space = window.spaceID
        XCTAssertEqual(state.splitViews[space], SplitView(leading: docs.nodeID, trailing: chat.nodeID, leadingFraction: 0.5))
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        XCTAssertEqual(docs.committedNavigationCount, 1, "the editor did not reload to join the split")
        let left = window.content.view.frame.width, right = trailing.view.frame.width
        XCTAssertEqual(left, right, accuracy: 2, "the sides start balanced")
        XCTAssertGreaterThanOrEqual(min(left, right), PageAreaController.minimumPaneWidth)
        XCTAssertTrue(window.sidebar.addressField.stringValue.contains("localhost"), "the address field shows the focused side")
        XCTAssertEqual(window.content.shownTab?.displayTitle, "Project Notes")
        XCTAssertEqual(trailing.shownTab?.displayTitle, "Team Chat")
        XCTAssertEqual(window.window?.title, "Team Chat", "the window is named for the focused side")

        // A click into the editor focuses the left side: its address, and every page command, follow.
        try await click(elementID: "doc", in: docs)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        XCTAssertTrue(window.sidebar.addressField.stringValue.contains("split-docs"))
        XCTAssertEqual(state.spaces[space]?.selectedNodeID, docs.nodeID, "the focused side is remembered")
        XCTAssertEqual(window.sidebar.outlineView.selectedRow, window.sidebar.row(of: docs.nodeID))

        // Typing an address goes to the focused side only.
        let chatCommits = chat.committedNavigationCount
        try typeAddress(server.url("/page/left").absoluteString)
        try await waitForLoad(docs, title: "Page left")
        XCTAssertEqual(chat.committedNavigationCount, chatCommits)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        try performMenu("History", "Back")
        try await waitForLoad(docs, title: "Project Notes")
        XCTAssertFalse(chat.canGoBack, "the chat's history is its own")
        XCTAssertEqual(chat.committedNavigationCount, chatCommits)

        // The keyboard twin of a click: Focus Right Side, then reload, zoom and find act on the chat.
        try performMenu("Tabs", "Focus Right Side")
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        XCTAssertTrue(window.window?.firstResponder === chat.webView, "the chat page has the keyboard")
        let docsCommits = docs.committedNavigationCount
        try performMenu("View", "Reload Page")
        try await wait("chat reloaded") { chat.committedNavigationCount == chatCommits + 1 && !chat.isLoading }
        XCTAssertEqual(docs.committedNavigationCount, docsCommits)
        try performMenu("View", "Zoom In")
        XCTAssertEqual(Double(chat.webView?.pageZoom ?? 0), 1.1, accuracy: 1e-9)
        XCTAssertEqual(Double(docs.webView?.pageZoom ?? 0), 1, "only the focused side's site zoomed")
        window.findInPage(nil)
        XCTAssertTrue(trailing.isFindOpen)
        XCTAssertFalse(window.content.isFindOpen)
        trailing.dismissFind()
        // The launcher shades the whole window, both sides with it, not one.
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(bar.overlay.isDescendant(of: window.splitController.splitView) && !bar.overlay.isDescendant(of: window.pageArea.view))
        XCTAssertEqual(bar.overlay.frame.width, window.splitController.splitView.bounds.width, accuracy: 1)
        bar.close(restoringFocus: false)
        try performMenu("View", "Actual Size")
        try await saveScreenshot("split-view-light", appearance: .aqua)
        try await saveScreenshot("split-view-dark", appearance: .darkAqua)
    }

    /// The right side starts blank; clicking back and forth keeps it, and a click on its start view focuses it.
    func testABlankSideStaysUntilLeftAndAClickAnywhereInASideFocusesIt() async throws {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        // An explicit ordinary New Tab can still become a split member.
        let blank = try XCTUnwrap(window.newTab(activate: false))
        window.openSplitView(with: blank.nodeID)
        try await click(elementID: "doc", in: docs)
        XCTAssertTrue(window.selectedTab === docs)
        XCTAssertNotNil(state.nodes[blank.nodeID], "moving to the other side keeps the blank side")
        assertShowsSplit(leading: docs, trailing: blank, focused: docs)

        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.window?.windowNumber ?? 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        trailing.startView.mouseDown(with: event)
        assertShowsSplit(leading: docs, trailing: blank, focused: blank)
        XCTAssertTrue(focusIsInside(window.sidebar.addressField.textField), "a blank side's address can be typed")

        // Leaving the split for another tab removes the untouched blank side, and the split with it.
        let other = try await openTabAlone("/page/other", title: "Page other")
        XCTAssertNil(state.nodes[blank.nodeID])
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertTrue(window.selectedTab === other)
        XCTAssertFalse(window.pageArea.isSplit)
    }

    func testTypedTextSurvivesSwappingAndClosingTheSplitWithoutAReload() async throws {
        let (docs, chat) = try await openDocsAndChat()
        try await type(" for Monday", into: "doc", in: docs)
        try await type("Sounds good", into: "message", in: chat)
        let docsToken = try await token(docs), chatToken = try await token(chat)
        let docsView = docs.webView, chatView = chat.webView
        let space = window.spaceID

        try performMenu("Tabs", "Swap Split Sides")
        assertShowsSplit(leading: chat, trailing: docs, focused: chat)
        XCTAssertEqual(state.splitViews[space], SplitView(leading: chat.nodeID, trailing: docs.nodeID, leadingFraction: 0.5))
        XCTAssertEqual(window.splitPosition(of: docs.nodeID), SplitPosition(index: 1, count: 2))
        XCTAssertTrue(cell(of: docs)?.accessibilityLabel()?.contains("in split view on the right") ?? false)
        XCTAssertTrue(docs.webView === docsView && chat.webView === chatView, "the same web views moved")
        let swappedDocs = try await value(of: "doc", in: docs), swappedToken = try await token(docs)
        XCTAssertEqual(swappedDocs, "Weekly plan for Monday")
        XCTAssertEqual(swappedToken, docsToken)
        let swappedChat = try await value(of: "message", in: chat), swappedChatToken = try await token(chat)
        XCTAssertEqual(swappedChat, "Sounds good")
        XCTAssertEqual(swappedChatToken, chatToken)
        XCTAssertEqual(docs.committedNavigationCount, 1)
        XCTAssertEqual(chat.committedNavigationCount, 1)

        // Swapping back from the strip's menu; then Close Split View keeps both tabs.
        try performMenu("Tabs", "Swap Split Sides")
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        try performMenu("Tabs", "Close Split View")
        XCTAssertNil(state.splitViews[space])
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(window.content.shownTab === chat, "the focused page stays on screen, alone")
        XCTAssertNil(docs.webView?.window, "the other page goes back to being a tab in the background")
        XCTAssertTrue(browser.liveTabs[docs.nodeID] === docs, "still live, with its typing")
        XCTAssertNil(window.splitPosition(of: docs.nodeID))
        clickRow(of: docs)
        XCTAssertTrue(window.content.shownTab === docs)
        let closedDocs = try await value(of: "doc", in: docs), closedToken = try await token(docs)
        XCTAssertEqual(closedDocs, "Weekly plan for Monday")
        XCTAssertEqual(closedToken, docsToken)
        XCTAssertEqual(docs.committedNavigationCount, 1)
    }

    func testSplitChooserDistinguishesDuplicateTabNamesAndLocations() async throws {
        let first = try await openTab("/split-docs", title: "Project Notes")
        let second = try await openTab("/split-chat?filter=fixture#message", title: "Team Chat")
        let third = try await openTab("/split-chat?filter=fixture#message", title: "Team Chat")
        let source = try await openTab("/page/source", title: "Page source")
        let sharedTitle = "Fieldwork planning for the valley survey and the winter observation schedule"
        try browser.tryPerform([first, second, third].map { .setCustomTitle($0.nodeID, sharedTitle) })
        func choices() throws -> NSMenu {
            try XCTUnwrap(window.sidebarSplitMenu().items.first { $0.identifier?.rawValue == "split.chooseTab" }?.submenu)
        }
        let items = try choices().items
        let details = [first, second, third].compactMap { tab in items.first { $0.representedObject as? NodeID == tab.nodeID }?.subtitle }
        XCTAssertEqual(Set(details).count, 3, "visibly distinct even for two copies of the same URL")
        XCTAssertTrue(details.first?.contains("/split-docs") == true)
        XCTAssertTrue(details.allSatisfy { !$0.contains("?") && !$0.contains("#") })
        XCTAssertEqual(try choices().items.map(\.subtitle), items.map(\.subtitle), "stable order and copy numbers")
        let menu = try choices()
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.representedObject as? NodeID == third.nodeID }))
        assertShowsSplit(leading: source, trailing: third, focused: third)
    }

    func testSidebarChooserAndCloseSplitViewKeepBothLivePages() async throws {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        let docsView = try XCTUnwrap(docs.webView), chatView = try XCTUnwrap(chat.webView)
        window.select(docs)
        for width in [180.0, 260, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let row = try newTabRow()
            XCTAssertFalse(row.subviews.contains { $0.identifier?.rawValue == "split.menu" })
            let hit = row.hitTest(row.label.convert(NSPoint(x: 1, y: 1), to: row.superview))
            XCTAssertTrue(hit === window.sidebar.newTabButton)
        }
        let picker = try XCTUnwrap(MainMenu.make().item(withTitle: "Tabs")?.submenu?.item(withTitle: "Split With Open Tab")?.submenu as? WindowMenu)
        picker.rebuild(for: window)
        XCTAssertTrue(picker.items.contains { $0.representedObject as? NodeID == chat.nodeID })
        // The native button presents this menu. Invoke its real items without entering AppKit's
        // blocking menu tracker, which would order a menu window onto the user's screen.
        func item(_ id: String, in menu: NSMenu) throws -> NSMenuItem {
            try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == id })
        }
        let menu = window.sidebarSplitMenu()
        let chooser = try item("split.chooseTab", in: menu)
        XCTAssertTrue(chooser.isEnabled)
        let choices = try XCTUnwrap(chooser.submenu)
        XCTAssertFalse(choices.items.contains { $0.representedObject as? NodeID == docs.nodeID })
        let index = try XCTUnwrap(choices.items.firstIndex { $0.representedObject as? NodeID == chat.nodeID })
        choices.performActionForItem(at: index)
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        let grid = window.pageArea.grid
        grid.layoutSubtreeIfNeeded()
        let divider = try XCTUnwrap(grid.dividers.first)
        let before = divider.line
        func dragEvent(_ type: NSEvent.EventType, by delta: CGFloat) throws -> NSEvent {
            let point = grid.convert(NSPoint(x: before.midX + delta, y: before.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        NSApp.postEvent(try dragEvent(.leftMouseDragged, by: 24), atStart: false)
        NSApp.postEvent(try dragEvent(.leftMouseUp, by: 24), atStart: false)
        divider.mouseDown(with: try dragEvent(.leftMouseDown, by: 0))
        XCTAssertEqual(divider.line.minX, before.minX + 24, accuracy: 1, "the grip tracks the grab point")
        let active = window.sidebarSplitMenu()
        let remaining = try XCTUnwrap(try item("split.chooseTab", in: active).submenu)
        XCTAssertFalse(remaining.items.contains { $0.representedObject as? NodeID == docs.nodeID })
        try performMenu("Tabs", "Close Split View")
        XCTAssertNil(window.shownSplit)
        XCTAssertTrue(window.content.shownTab === chat)
        XCTAssertTrue(browser.liveTabs[docs.nodeID]?.webView === docsView)
        XCTAssertTrue(browser.liveTabs[chat.nodeID]?.webView === chatView)
        XCTAssertEqual([docs.committedNavigationCount, chat.committedNavigationCount], [1, 1])
    }

    /// Review of the landing: the selected row's menu offered Leave Split View, enabled, with no split on screen,
    /// where it did nothing, and beside Close Split View when a split was on screen. In the menu bar, likewise, Tabs >
    /// Close Split View alone ends a split; the Split With Open Tab chooser beside it only adds pages.
    func testOnlyOneRowMenuItemEndsTheSplitAndOnlyWhenOneIsOnScreen() async throws {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        XCTAssertTrue(window.selectedTab === chat)
        /// A row's menu as AppKit shows it: each item validated by its target first.
        func rowMenu(_ tab: BrowserTab) -> NSMenu {
            let menu = NSMenu()
            window.contextMenuItems(for: tab.nodeID).forEach(menu.addItem)
            menu.update()
            return menu
        }
        func enabledEnders(_ menu: NSMenu) -> [String] {
            menu.items.filter { ["Leave Split View", "Close Split View", "Separate Split"].contains($0.title) && $0.isEnabled }.map(\.title)
        }
        XCTAssertEqual(enabledEnders(rowMenu(chat)), [], "with no split on screen, nothing in the selected row's menu offers to end one")
        window.openSplitView(with: docs.nodeID)
        assertShowsSplit(leading: chat, trailing: docs, focused: docs)
        let menu = rowMenu(docs)
        // Both pages are tabs in one list, so the split is one sidebar row, whose menu calls it Separate Split.
        XCTAssertEqual(enabledEnders(menu), ["Separate Split"], "one item ends the split on screen")
        let chooser = try XCTUnwrap(MainMenu.make().item(withTitle: "Tabs")?.submenu?.item(withTitle: "Split With Open Tab")?.submenu as? WindowMenu)
        chooser.rebuild(for: window)
        XCTAssertEqual(chooser.items.filter { ["Leave Split View", "Close Split View", "Separate Split"].contains($0.title) }.map(\.title), [],
                       "Tabs > Split With Open Tab only lists pages to add; Tabs > Close Split View ends the split")
        let close = try XCTUnwrap(menu.items.first { $0.title == "Separate Split" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(close.action), to: close.target, from: close))
        XCTAssertNil(window.shownSplit)
        XCTAssertTrue(window.content.shownTab === docs, "the focused page stays on screen")
    }

    func testTheDividerSharePersistsAndTheSplitComesBackAfterARelaunchAndANewWindow() async throws {
        let (docs, chat) = try await openDocsAndChat()
        try await click(elementID: "doc", in: docs)
        let grid = window.pageArea.grid
        let available = grid.bounds.width - PaneGridView.dividerWidth
        let position = (available * 0.62).rounded()
        drag(grid.dividers[0], toX: position)
        let space = window.spaceID
        try await wait("share saved") { abs((self.state.splitViews[space]?.leadingFraction ?? 0) - Double(position / available)) < 0.002 }
        let saved = try XCTUnwrap(state.splitViews[space])
        // A drag can't make a side narrower than its minimum.
        drag(grid.dividers[0], toX: 40)
        XCTAssertGreaterThanOrEqual(window.content.view.frame.width, PageAreaController.minimumPaneWidth)
        drag(grid.dividers[0], toX: position)

        try relaunch()
        let restoredDocs = try XCTUnwrap(browser.liveTabs[docs.nodeID]), restoredChat = try XCTUnwrap(browser.liveTabs[chat.nodeID])
        try await waitForLoad(restoredDocs, title: "Project Notes")
        try await waitForLoad(restoredChat, title: "Team Chat")
        XCTAssertEqual(state.splitViews[window.spaceID], saved)
        assertShowsSplit(leading: restoredDocs, trailing: restoredChat, focused: restoredDocs)
        let width = window.pageArea.grid.bounds.width - PaneGridView.dividerWidth
        XCTAssertEqual(Double(window.content.view.frame.width / width), saved.leadingFraction, accuracy: 0.01)

        // A window closed and opened again shows the same split.
        window.window?.close()
        window = browser.openWindow()
        let again = try XCTUnwrap(browser.liveTabs[docs.nodeID]), againChat = try XCTUnwrap(browser.liveTabs[chat.nodeID])
        try await waitForLoad(again, title: "Project Notes")
        try await waitForLoad(againChat, title: "Team Chat")
        assertShowsSplit(leading: again, trailing: againChat, focused: again)
    }

    /// A divider dragged just before the split leaves the screen keeps its new share: selecting another tab
    /// within the save's short delay saves it rather than dropping it.
    func testADraggedShareIsKeptWhenTheSplitLeavesTheScreenAtOnce() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let third = try await openTabAlone("/page/third", title: "Page third")
        clickRow(of: docs)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        let grid = window.pageArea.grid
        let available = grid.bounds.width - PaneGridView.dividerWidth
        drag(grid.dividers[0], toX: (available * 0.4).rounded())
        let dragged = Double(window.content.view.frame.width / available)  // as the divider settled
        XCTAssertNotEqual(dragged, 0.5, accuracy: 0.01)
        clickRow(of: third)  // at once, well inside the 0.4 s save delay
        XCTAssertFalse(window.pageArea.isSplit)
        let saved = try XCTUnwrap(state.splitViews[window.spaceID]?.leadingFraction)
        XCTAssertEqual(saved, dragged, accuracy: 0.002, "the dragged share was saved")
        clickRow(of: chat)
        XCTAssertEqual(Double(window.content.view.frame.width / available), saved, accuracy: 0.01, "and it comes back with the split")
    }

    /// A share dragged in one space belongs to that space's split: switching at once to another space with a
    /// split of its own saves it to the first and shows the second at its own share.
    func testADraggedShareStaysWithItsSpaceAcrossAQuickSwitch() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let home = window.spaceID
        let other = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Other"))
        window.show(space: other)
        let left = try await openTab("/page/left", title: "Page left")
        let right = try await openTab("/page/right", title: "Page right")
        clickRow(of: left)
        try performContextMenu("Open in Split View", for: right.nodeID)
        let otherShare = try XCTUnwrap(state.splitViews[other]?.leadingFraction)
        XCTAssertEqual(otherShare, 0.5)

        window.show(space: home)
        clickRow(of: docs)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        let grid = window.pageArea.grid
        let available = grid.bounds.width - PaneGridView.dividerWidth
        drag(grid.dividers[0], toX: (available * 0.4).rounded())
        let dragged = Double(window.content.view.frame.width / available)
        window.show(space: other)  // at once, inside the save delay
        XCTAssertNotNil(window.shownSplit)
        XCTAssertEqual(state.splitViews[other]?.leadingFraction, otherShare, "the other space's split keeps its own share")
        XCTAssertEqual(Double(window.content.view.frame.width / available), otherShare, accuracy: 0.01, "and shows at it")
        XCTAssertEqual(state.splitViews[home]?.leadingFraction ?? 0, dragged, accuracy: 0.002, "the drag was saved to its own space")
        try await Task.sleep(for: .milliseconds(600))  // past the save delay: nothing more is written anywhere
        XCTAssertEqual(state.splitViews[other]?.leadingFraction, otherShare)
        XCTAssertEqual(state.splitViews[home]?.leadingFraction ?? 0, dragged, accuracy: 0.002)
    }

    /// Quitting without saving (a crash) still restores the split: it is written when it changes.
    func testTheSplitSurvivesACrash() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let crashed = browser!
        crashed.store.close()
        profileIDs.formUnion(crashed.state.profiles.keys.map(\.rawValue))
        try openBrowser()
        window = browser.openWindow()
        let restoredChat = try XCTUnwrap(browser.liveTabs[chat.nodeID]), restoredDocs = try XCTUnwrap(browser.liveTabs[docs.nodeID])
        try await waitForLoad(restoredChat, title: "Team Chat")
        try await waitForLoad(restoredDocs, title: "Project Notes")
        assertShowsSplit(leading: restoredDocs, trailing: restoredChat, focused: restoredChat)
        crashed.closeAll()
    }

    /// Selecting the first page of a split again takes the keyboard from the other page, which would otherwise take
    /// the selection back the next time it became first responder; a crash then restores the split focused there.
    func testTheFocusedSideSurvivesACrash() async throws {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        window.select(node: docs.nodeID)
        window.openSplitView(with: chat.nodeID)
        let chatView = try XCTUnwrap(chat.pageView)
        XCTAssertTrue(focusIsInside(chatView), "the added page takes the keyboard")
        window.select(node: docs.nodeID)
        XCTAssertTrue(window.selectedTab === docs, "the first page is selected again")
        XCTAssertFalse(focusIsInside(chatView), "and the keyboard left the other page")
        let space = window.spaceID
        XCTAssertEqual(browser.state.spaces[space]?.selectedNodeID, docs.nodeID)
        let crashed = browser!
        crashed.store.close()
        profileIDs.formUnion(crashed.state.profiles.keys.map(\.rawValue))
        try openBrowser()
        XCTAssertEqual(browser.state.spaces[space]?.selectedNodeID, docs.nodeID, "the library holds the first page as the space's selection")
        window = browser.openWindow()
        let restoredDocs = try XCTUnwrap(browser.liveTabs[docs.nodeID]), restoredChat = try XCTUnwrap(browser.liveTabs[chat.nodeID])
        try await waitForLoad(restoredDocs, title: "Project Notes")
        try await waitForLoad(restoredChat, title: "Team Chat")
        assertShowsSplit(leading: restoredDocs, trailing: restoredChat, focused: restoredDocs)
        crashed.closeAll()
    }

    func testClosingEitherSideLeavesTheOtherUsable() async throws {
        var (docs, chat) = try await openDocsAndChat()
        // ⌘W on the focused right side: the editor stays, alone and focused.
        try performMenu("File", "Close Tab")
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertTrue(window.selectedTab === docs)
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(docs.webView?.window === window.window)
        XCTAssertNotNil(state.archive[chat.nodeID])
        try performMenu("File", "Reopen Closed Tab")
        chat = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(chat, title: "Team Chat")
        XCTAssertFalse(window.pageArea.isSplit, "a reopened tab is shown alone, not back in the split")

        // An existing tab joins from its row's menu; closing the other side's row leaves it.
        clickRow(of: docs)
        try performContextMenu("Open in Split View", for: chat.nodeID)
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        try XCTUnwrap(cell(of: docs)).closeButton.performClick(nil)
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertTrue(window.selectedTab === chat)
        XCTAssertTrue(window.content.shownTab === chat)
        XCTAssertTrue(chat.webView?.window === window.window)

        // A kept page closed from the split keeps its row; the split ends and the other page stays.
        try performMenu("File", "Reopen Closed Tab")
        docs = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(docs, title: "Project Notes")
        try performMenu("Tabs", "Keep Tab")
        try performContextMenu("Open in Split View", for: chat.nodeID)
        clickRow(of: docs)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        try performMenu("File", "Close Tab")
        XCTAssertNotNil(state.nodes[docs.nodeID], "the kept row stays")
        XCTAssertNil(state.splitViews[window.spaceID])
        XCTAssertTrue(window.selectedTab === chat)
    }

    func testSelectingMovingAndDeletingPagesKeepWhoShowsWhereClear() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let space = window.spaceID
        let split = try XCTUnwrap(state.splitViews[space])

        // Another tab shows alone; the split is remembered and comes back, unreloaded, with either page.
        let third = try await openTabAlone("/page/third", title: "Page third")
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(window.content.shownTab === third)
        XCTAssertEqual(state.splitViews[space], split)
        XCTAssertNil(docs.webView?.window)
        XCTAssertEqual(window.splitPosition(of: docs.nodeID), SplitPosition(index: 0, count: 2), "its rows still say they are in the split")
        XCTAssertTrue(try isEnabled("Open in Split View"))
        XCTAssertFalse(try isEnabled("Swap Split Sides"))
        clickRow(of: docs)
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        XCTAssertEqual(docs.committedNavigationCount, 1)
        XCTAssertEqual(chat.committedNavigationCount, 1)
        XCTAssertTrue(try isEnabled("Open in Split View"), "a split takes up to four pages")
        XCTAssertTrue(try isEnabled("Swap Split Sides"))

        // A background link opens a tab and keeps the split; a popup opens a tab of its own.
        let before = temporaryNodes.count
        try await click(elementID: "link", in: docs, modifiers: [.command])
        try await wait("background tab") { self.temporaryNodes.count == before + 1 }
        assertShowsSplit(leading: docs, trailing: chat, focused: docs)
        try await click(elementID: "open", in: chat)
        try await wait("popup") { self.window.selectedTab?.title.hasPrefix("Popup") == true }
        XCTAssertFalse(window.pageArea.isSplit, "the popup shows alone; the split waits")
        XCTAssertEqual(state.splitViews[space], split)

        // Another tab from a row's menu joins the split on screen as its third page.
        clickRow(of: docs)
        try performContextMenu("Add to Split View", for: third.nodeID)
        XCTAssertEqual(state.splitViews[space]?.members, [docs.nodeID, chat.nodeID, third.nodeID])
        XCTAssertTrue(window.selectedTab === third)
        XCTAssertEqual(window.pageArea.panes.map(\.shownTab).map { $0?.nodeID }, [docs.nodeID, chat.nodeID, third.nodeID])
        XCTAssertEqual(docs.committedNavigationCount, 1, "joining reloads nothing")

        // Moving a page to another space takes it out; the pages that stay keep showing, and the keyboard goes
        // to the one taking its place.
        let elsewhere = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Elsewhere"))
        func move(_ tab: BrowserTab) {
            let item = NSMenuItem(title: "Elsewhere", action: nil, keyEquivalent: "")
            item.representedObject = MoveTarget(node: tab.nodeID, space: elsewhere)
            window.moveToSpaceAction(item)
        }
        move(third)
        XCTAssertEqual(state.splitViews[space], SplitView(leading: docs.nodeID, trailing: chat.nodeID))
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        // With two left, moving one ends the split; the page that stays is shown alone.
        move(chat)
        XCTAssertNil(state.splitViews[space])
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(window.selectedTab === docs && window.content.shownTab === docs,
                      "the page that stays is on screen and focused, as when the other is closed")
        XCTAssertEqual(state.spaces[space]?.selectedNodeID, docs.nodeID)

        // Deleting a kept page of the split ends it too.
        let kept = try await openTab("/page/kept", title: "Page kept")
        try performMenu("Tabs", "Keep Tab")
        try performContextMenu("Open in Split View", for: docs.nodeID)
        assertShowsSplit(leading: kept, trailing: docs, focused: docs)
        browser.confirmationHandler = { $0.kind == .discardKeptItems }
        window.deleteNode(kept.nodeID)
        XCTAssertNil(state.nodes[kept.nodeID])
        XCTAssertNil(state.splitViews[space])
        XCTAssertTrue(window.content.shownTab === docs)
        XCTAssertFalse(window.pageArea.isSplit)
    }

    /// A window that cannot fit both sides shows the focused page alone and says why; wide enough again,
    /// it shows both. While a split shows the window cannot be made narrower than both sides need.
    func testANarrowWindowShowsTheFocusedPageAloneAndSaysWhy() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let (docs, chat) = try await openDocsAndChat()
        let needed = window.sidebarWidth + window.splitController.splitView.dividerThickness
            + PageAreaController.minimumSplitWidth + 8 + 10
        XCTAssertEqual(nsWindow.minSize.width, max(BrowserWindowController.minimumWindowSize.width, needed), accuracy: 1)
        try performMenu("Tabs", "Close Split View")
        XCTAssertEqual(nsWindow.minSize.width, BrowserWindowController.minimumWindowSize.width,
                       "the usual minimum includes the page reveal")

        // Too narrow and not allowed to grow.
        nsWindow.maxSize = NSSize(width: 800, height: 2000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 760, height: 700), display: false)
        clickRow(of: docs)
        try performContextMenu("Open in Split View", for: chat.nodeID)
        XCTAssertNotNil(state.splitViews[window.spaceID], "the split is kept")
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(window.content.shownTab === chat, "the focused page shows alone")
        XCTAssertTrue(window.isSplitTooNarrow)
        XCTAssertTrue(window.sidebar.noticeView.label.stringValue.contains("too narrow"), window.sidebar.noticeView.label.stringValue)
        XCTAssertNotNil(docs.webView, "no page was closed")

        // Wider again: both sides show.
        nsWindow.maxSize = NSSize(width: 10_000, height: 10_000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 700), display: false)
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        XCTAssertFalse(window.isSplitTooNarrow)
        XCTAssertNil(window.sidebar.noticeView.text, "the notice goes once both pages show")

        // A window that can grow is widened to fit, rather than squeezing the pages.
        try performMenu("Tabs", "Close Split View")
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 760, height: 700), display: false)
        try performContextMenu("Open in Split View", for: docs.nodeID)
        XCTAssertGreaterThanOrEqual(nsWindow.frame.width, needed - 1)
        assertShowsSplit(leading: chat, trailing: docs, focused: docs)
        XCTAssertGreaterThanOrEqual(min(window.content.view.frame.width, trailing.view.frame.width), PageAreaController.minimumPaneWidth)
        try await saveScreenshot("split-view-narrow")
    }

    /// A second window on the space shows nothing taken from the first; choosing a page of the split
    /// there moves both pages over, unreloaded, and the first window lets go of both.
    func testASecondWindowOnTheSpaceTakesTheWholeSplit() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let first = window!
        let second = browser.openWindow(space: first.spaceID)
        XCTAssertNil(second.content.shownTab, "a new window does not take pages another window shows")
        XCTAssertNotNil(first.shownSplit)
        clickRow(of: docs, in: second)
        XCTAssertNotNil(second.shownSplit)
        XCTAssertTrue(second.content.shownTab === docs && second.pageArea.trailing?.shownTab === chat)
        XCTAssertTrue(docs.host === second && chat.host === second)
        XCTAssertTrue(docs.webView?.window === second.window && chat.webView?.window === second.window)
        XCTAssertNil(first.shownSplit, "the first window no longer shows either page")
        XCTAssertNil(first.content.shownTab)
        XCTAssertFalse(first.pageArea.isSplit)
        XCTAssertEqual(docs.committedNavigationCount, 1)
        XCTAssertEqual(chat.committedNavigationCount, 1)
        // Back in the first window, the other page of the split comes along again.
        clickRow(of: chat, in: first)
        XCTAssertNotNil(first.shownSplit)
        XCTAssertTrue(docs.host === first && chat.host === first)
        XCTAssertNil(second.shownSplit)
        second.window?.close()

        // Dragging the focused page into a window on another space ends the split: that window shows the
        // page, unreloaded, and this one keeps the other page on screen.
        let elsewhere = try XCTUnwrap(first.createSpace(in: first.profileID, name: "Elsewhere"))
        let third = browser.openWindow(space: elsewhere)
        let drag = try dragPasteboard(for: [chat.nodeID], from: first)
        XCTAssertTrue(acceptDrop(drag, item: third.sidebar.item(.section(.temporary)), index: 0, in: third))
        XCTAssertNil(state.splitViews[first.spaceID])
        XCTAssertTrue(third.selectedTab === chat && chat.host === third)
        XCTAssertTrue(first.selectedTab === docs && first.content.shownTab === docs)
        XCTAssertFalse(first.pageArea.isSplit)
        XCTAssertTrue(docs.webView?.window === first.window && chat.webView?.window === third.window)
        XCTAssertEqual(chat.committedNavigationCount, 1)
        third.window?.close()
    }

    /// A dialog from the side without the keyboard waits on its own side and leaves the keyboard alone.
    func testADialogOnTheOtherSideStaysWithItsPage() async throws {
        let (docs, chat) = try await openDocsAndChat()
        try await click(elementID: "doc", in: docs)
        XCTAssertTrue(window.window?.makeFirstResponder(docs.webView) ?? false)
        _ = try await js("setTimeout(() => alert('New message from Ana'), 10); return 1", in: chat)
        try await wait("dialog") { !self.trailing.promptBar.isHidden }
        XCTAssertEqual(trailing.promptBar.bodyLabel.stringValue, "New message from Ana")
        XCTAssertTrue(window.content.promptBar.isHidden, "the editor shows no dialog")
        XCTAssertTrue(window.window?.firstResponder === docs.webView, "the editor keeps the keyboard")
        XCTAssertTrue(window.selectedTab === docs)
        try performMenu("Tabs", "Focus Right Side")
        trailing.promptBar.primaryButton.performClick(nil)
        try await wait("answered") { self.trailing.promptBar.isHidden }
    }

    // MARK: What it says

    func testVoiceOverNamesTheSidesTheDividerAndTheRows() async throws {
        XCTAssertTrue(try isEnabled("Open in Split View"), "the Tabs menu offers split view")
        XCTAssertFalse(try isEnabled("Swap Split Sides"))
        XCTAssertFalse(try isEnabled("Close Split View"))
        XCTAssertFalse(try isEnabled("Focus Left Side"))
        let (docs, chat) = try await openDocsAndChat()
        XCTAssertEqual(window.content.view.accessibilityRole(), .group)
        XCTAssertEqual(window.content.view.accessibilityLabel(), "Left page")
        XCTAssertEqual(trailing.view.accessibilityLabel(), "Right page, focused")
        try await click(elementID: "doc", in: docs)
        XCTAssertEqual(window.content.view.accessibilityLabel(), "Left page, focused")
        XCTAssertEqual(trailing.view.accessibilityLabel(), "Right page")
        XCTAssertFalse(window.content.focusRing.isHidden)
        XCTAssertTrue(trailing.focusRing.isHidden)
        let splitView = window.pageArea.grid
        XCTAssertEqual(splitView.accessibilityRole(), .splitGroup)
        XCTAssertEqual(splitView.accessibilityLabel(), "Split view")
        let splitters = splitView.accessibilitySplitters() ?? []
        XCTAssertEqual(splitters.count, 1, "one divider")
        XCTAssertEqual((splitters.first as? NSView)?.accessibilityLabel(), "Divider between the left and right pages")
        XCTAssertEqual((splitters.first as? NSView)?.accessibilityRole(), .splitter)
        XCTAssertTrue(cell(of: docs)?.accessibilityLabel()?.hasSuffix("in split view on the left") ?? false, cell(of: docs)?.accessibilityLabel() ?? "")
        XCTAssertTrue(cell(of: chat)?.accessibilityLabel()?.contains("in split view on the right") ?? false)
        XCTAssertTrue(try isEnabled("Swap Split Sides"))
        XCTAssertTrue(try isEnabled("Close Split View"))
        XCTAssertFalse(try isEnabled("Focus Left Side"), "nothing is left of the focused left side")
        XCTAssertTrue(try isEnabled("Focus Right Side"))

        // Both cards retain local navigation in compact mode.
        var settings = window.space.settings
        settings.compactMode = true
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        XCTAssertTrue(window.peek.edge.isHidden)
        try await saveScreenshot("split-view-compact")
        settings.compactMode = false
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)

        // The Tabs menu opens the split from a page shown alone.
        try performMenu("Tabs", "Close Split View")
        try performMenu("Tabs", "Open in Split View")
        XCTAssertNil(window.shownSplit)
        let chooser = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(chooser.isOpen)
        chooser.setQuery("Team Chat")
        chooser.activateSelection()
        assertShowsSplit(leading: docs, trailing: chat, focused: chat)
    }

    /// Hiding the sidebar and docking it from its peek with ⌘S, with a split on screen and after
    /// it is closed, in compact mode and not: the page area always ends up beside the sidebar, never under
    /// it, and the two sides never overlap. A page shown alone is laid out by constraints and a split by the
    /// split view, so moving between the two must leave no stale layout behind.
    func testHidingAndShowingTheSidebarNeverLeavesThePagesUnderIt() async throws {
        let (docs, chat) = try await openDocsAndChat()
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }
        // Each step below is a separate action of a person, so each one ends its run-loop turn before the next begins.
        func hideAndShowSidebar(_ label: String, hiddenInset: CGFloat) async throws {
            finishRunLoopTurn()
            // What the window looks like before: the sidebar's column and where the pages end, as measured,
            // so the check below assumes no particular width.
            root.layoutSubtreeIfNeeded()
            let columnBefore = window.sidebarWidth
            let pagesBefore = window.pageArea.panes.map { frame($0.view) }
            XCTAssertGreaterThan(columnBefore, 0, label)
            XCTAssertGreaterThanOrEqual(pagesBefore.first?.minX ?? 0, columnBefore - 0.5, "beside the sidebar before, \(label)")
            window.sidebarItem.isCollapsed = true
            try await wait("sidebar hidden, \(label)") { self.window.sidebarItem.isCollapsed }
            root.layoutSubtreeIfNeeded()
            // Arc keeps a split 10 pt in from the window's edges and lets a page shown alone reach them.
            XCTAssertEqual(frame(window.content.view).minX, hiddenInset, accuracy: 1,
                           "the pages take the sidebar's room, \(label)")
            window.peek.show()
            XCTAssertTrue(window.peek.isShown, "the hidden sidebar peeks out, \(label)")
            finishRunLoopTurn()
            window.splitController.toggleSidebar(nil)
            // Settled: the sidebar's column back at its width (the split view may animate it in), and every
            // page beside it, not under it, side by side and ending where they ended before.
            func settled() -> Bool {
                root.layoutSubtreeIfNeeded()
                let column = window.sidebarWidth
                let pages = window.pageArea.panes.map { frame($0.view) }
                guard !window.sidebarItem.isCollapsed, abs(column - columnBefore) < 0.5, let first = pages.first else { return false }
                return first.minX >= column - 0.5 && (pages.count < 2 || pages[1].minX >= first.maxX)
                    && abs((pages.last?.maxX ?? 0) - (pagesBefore.last?.maxX ?? 0)) < 0.5
            }
            do {
                try await wait("pages beside the sidebar again, \(label)") { settled() }
            } catch {
                print("STUCK \(label): column=\(window.sidebarWidth) before=\(columnBefore) collapsed=\(window.sidebarItem.isCollapsed) outer=\(window.splitController.splitView.arrangedSubviews.map(\.frame)) pages=\(window.pageArea.panes.map { frame($0.view) }) pagesBefore=\(pagesBefore) root=\(root.bounds.width) win=\(window.window!.frame) minSize=\(window.window!.minSize) thickness=\(window.pageAreaItem.minimumThickness)")
                try? await saveScreenshot("split-sidebar-stuck-\(label.filter { $0.isLetter || $0.isNumber })")
                throw error
            }
            for page in window.pageArea.panes.map({ frame($0.view) }) {
                XCTAssertGreaterThanOrEqual(page.width, PageAreaController.minimumPaneWidth, label)
            }
        }

        for compact in [false, true] {
            var settings = window.space.settings
            settings.compactMode = compact
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            root.layoutSubtreeIfNeeded()
            assertShowsSplit(leading: docs, trailing: chat, focused: chat)
            try await hideAndShowSidebar("split, compact \(compact)", hiddenInset: 10)
            assertShowsSplit(leading: docs, trailing: chat, focused: chat)

            try performMenu("Tabs", "Close Split View")
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.pageArea.panes.count, 1)
            try await hideAndShowSidebar("after closing the split, compact \(compact)", hiddenInset: 0)

            clickRow(of: docs)
            try performContextMenu("Open in Split View", for: chat.nodeID)
            root.layoutSubtreeIfNeeded()
            assertShowsSplit(leading: docs, trailing: chat, focused: chat)
        }
    }

    /// Web app windows have no split view.
    func testWebAppWindowsOfferNoSplit() async throws {
        let tab = try await openTab("/app", title: "Fixture App")
        let id = NodeID()
        browser.perform([.addWebApp(id: id, url: try XCTUnwrap(tab.url), title: "Fixture App", displayMode: .window,
                                    at: Location(.kept(window.spaceID)))], in: window)
        let app = try XCTUnwrap(browser.openAppWindow(id))
        app.content.loadViewIfNeeded()
        XCTAssertFalse(window.validateMenuItem({
            let item = NSMenuItem(title: "Open in Split View", action: #selector(BrowserWindowController.openInSplitView(_:)), keyEquivalent: "")
            item.representedObject = id
            return item
        }()), "a web app in its own window can't join a split")
        app.window?.close()
    }
}
