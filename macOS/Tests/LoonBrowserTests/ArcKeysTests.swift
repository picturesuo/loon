// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The keys an Arc user's hands already know do the same in Loon. Where Loon used one of them for something
/// else, Arc's meaning won and Loon's command moved: Move Up and Down and the folder moves to ⌃⌥⌘ with an arrow.
/// Of the keys below only ⌥⌘S is reserved in browser windows. Web app windows keep it too.
@MainActor
final class ArcKeysTests: ShortcutTestCase {
    let sKey: CGKeyCode = 1, jKey: CGKeyCode = 38, vKey: CGKeyCode = 9, twoKey: CGKeyCode = 19, oneKey: CGKeyCode = 18
    let minusKey: CGKeyCode = 27, leftKey: CGKeyCode = 123, rightKey: CGKeyCode = 124, downKey: CGKeyCode = 125, upKey: CGKeyCode = 126
    let optionCommand: CGEventFlags = [.maskCommand, .maskAlternate]
    let controlOptionCommand: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl]

    static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
    static let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))

    static func allItems(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) } }

    /// A key as AppKit matches it: an upper-case key equivalent implies Shift, and only the four modifiers count.
    static func shortcut(of item: NSMenuItem) -> String {
        var modifiers = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
        if item.keyEquivalent != item.keyEquivalent.lowercased() { modifiers.insert(.shift) }
        let names: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key = [up: "↑", down: "↓", left: "←", right: "→", "\t": "⇥", " ": "Space"][item.keyEquivalent] ?? item.keyEquivalent.uppercased()
        return names.filter { modifiers.contains($0.0) }.map(\.1).joined() + key
    }

    // MARK: The table

    /// Every key of the menu bar, shown or not, runs one command: no two items share a key.
    func testNoTwoMenuItemsShareAKey() {
        var owners: [String: [String]] = [:]
        for item in Self.allItems(MainMenu.make()) where !item.keyEquivalent.isEmpty {
            owners[Self.shortcut(of: item), default: []].append(item.title)
        }
        for (key, titles) in owners where titles.count > 1 {
            XCTFail("\(key) belongs to \(titles.joined(separator: " and "))")
        }
    }

    /// Arc's keys, and the keys Loon's commands kept or moved to, as the brief for this change names them.
    func testArcKeysAndMovedCommandsAreInTheMenuBar() {
        var titles: [String: String] = [:]
        for item in Self.allItems(MainMenu.make()) where !item.keyEquivalent.isEmpty { titles[Self.shortcut(of: item)] = item.title }
        let expected: [(String, String)] = [
            // Focus Sidebar has a reserved shortcut and a page-first alternate.
            ("⌥⌘S", "Focus Sidebar"), ("⌃Space", "Focus Sidebar"),
            // Arc's meanings.
            ("⌘S", "Toggle Sidebar"), ("⌥⌘↓", "Select Next Tab"), ("⌥⌘↑", "Select Previous Tab"),
            ("⌥⌘→", "Next Space"), ("⌥⌘←", "Previous Space"), ("⌥⌘V", "Paste as New Tab"), ("⇧⌘2", "Capture Page"),
            ("⇧⌘J", "Show Downloads"), ("⌃⇧-", "Remove from Split View"),
            ("⌃⇧1", "Focus Pane 1"), ("⌃⇧2", "Focus Pane 2"), ("⌃⇧3", "Focus Pane 3"), ("⌃⇧4", "Focus Pane 4"),
            ("⇧⌘C", "Copy Link"),
            // Loon's commands that moved.
            ("⌃⌥⌘↑", "Move Tab Up"), ("⌃⌥⌘↓", "Move Tab Down"), ("⌃⌥⌘←", "Move out of Folder"), ("⌃⌥⌘→", "Move into Folder Above"),
            // ⌃⇥ walks the tabs shown most recently, as in Arc (RecentTabsTests).
            ("⌃⇥", "Recent Tabs Forward"), ("⌃⇧⇥", "Recent Tabs Backward"), ("⌃`", "Recent Tabs Backward"),
            // Loon's keys that stay.
            ("⌃⌘S", "Toggle Sidebar"), ("⌃⌘→", "Next Space"),
            ("⌃⌘←", "Previous Space"), ("⇧⌘S", "Capture Page"), ("⌥⌘L", "Show File Library"), ("⌃⌘N", "New Space"),
            ("⌃⌥⌘N", "New Folder"), ("⌥⌘G", "New Folder with Item"),
        ]
        for (key, title) in expected { XCTAssertEqual(titles[key], title, key) }
    }

    /// The launcher shows the same key the menu bar shows for each command it lists.
    func testTheLauncherShowsTheMenuBarsKeys() {
        let shown = Dictionary(Self.allItems(MainMenu.make()).filter { !$0.isHidden && !$0.keyEquivalent.isEmpty }
            .map { ($0.title, Self.shortcut(of: $0)) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(LauncherCommand.toggleSidebar.shortcut, shown["Toggle Sidebar"])
        XCTAssertEqual(LauncherCommand.fileLibrary.shortcut, shown["Show File Library"])
        XCTAssertEqual(LauncherCommand.downloads.shortcut, shown["Show Downloads"])
        XCTAssertEqual(LauncherCommand.capturePage.shortcut, shown["Capture Page"])
        XCTAssertEqual(LauncherCommand.copyLink.shortcut, shown["Copy Link"])
        XCTAssertEqual(LauncherCommand.closeTab.shortcut, shown["Close Tab"])
        XCTAssertEqual(LauncherCommand.newPrivateWindow.shortcut, shown["New Private Window"])
        XCTAssertEqual(LauncherCommand.newLittleWindow.shortcut, shown["New Little Window"])
    }

    // MARK: Pages first

    /// Opens a page that reports every key with a modifier it sees to the fixture server and, when `cancels`,
    /// cancels it, as a web editor does with its own ⌘S. The page has the keyboard.
    func openKeyPage(_ name: String, cancels: Bool) async throws -> BrowserTab {
        let tab = try await openTab("/page/\(name)", title: "Page \(name)")
        try await js("""
            addEventListener('keydown', e => {
                if (!(e.metaKey || e.ctrlKey)) return;
                fetch('/keyseen/\(name)/' + encodeURIComponent(e.code), { keepalive: true });
                if (\(cancels)) e.preventDefault();
            }, true);
            """, in: tab)
        focusPage(tab)
        return tab
    }

    func focusPage(_ tab: BrowserTab) {
        XCTAssertTrue(window.window?.makeFirstResponder(tab.webView) == true)
    }

    func keysSeen(by name: String) async throws -> [String] {
        try await Task.sleep(for: .milliseconds(300))
        return server.requests.map(\.path).filter { $0.hasPrefix("/keyseen/\(name)/") }.map { String($0.dropFirst("/keyseen/\(name)/".count)) }
    }

    func testAPageThatUsesTheNewKeysKeepsThem() async throws {
        installMenu(for: window)
        let editor = try await openKeyPage("editor", cancels: true)
        let other = try await openTabAlone("/page/other", title: "Page other")
        window.select(node: editor.nodeID)
        window.openSplitView(with: other.nodeID)
        XCTAssertNotNil(window.shownSplit, "a split, so the pane keys would have something to do")
        let order = window.tabOrder, collapsed = window.sidebarItem.isCollapsed, space = window.spaceID
        let keys: [(CGKeyCode, CGEventFlags)] = [
            (sKey, .maskCommand), (downKey, optionCommand), (upKey, optionCommand), (rightKey, optionCommand), (leftKey, optionCommand),
            (upKey, controlOptionCommand), (vKey, optionCommand), (twoKey, [.maskCommand, .maskShift]), (jKey, [.maskCommand, .maskShift]),
            (minusKey, [.maskControl, .maskShift]), (oneKey, [.maskControl, .maskShift]),
        ]
        for (key, flags) in keys {
            focusPage(editor)
            try await expectPress(key, flags, performs: [], "the page keeps key \(key) with flags \(flags.rawValue)")
        }
        let seen = try await keysSeen(by: "editor")
        XCTAssertEqual(seen, ["KeyS", "ArrowDown", "ArrowUp", "ArrowRight", "ArrowLeft", "ArrowUp", "KeyV", "Digit2", "KeyJ", "Minus", "Digit1"])
        XCTAssertEqual(window.tabOrder, order)
        XCTAssertEqual(window.sidebarItem.isCollapsed, collapsed)
        XCTAssertEqual(window.spaceID, space)
        XCTAssertTrue(window.selectedTab === editor)
    }

    // MARK: Each key does its command

    func testSidebarTabAndSpaceKeys() async throws {
        installMenu(for: window)
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let order = window.tabOrder
        XCTAssertEqual(order.prefix(2), [b.nodeID, a.nodeID], "new tabs open at the top")

        // ⌘S hides and shows the sidebar. AppKit titles the item for what it will do as it validates it.
        focusPage(b)
        try await expectPress(sKey, performs: ["Hide Sidebar"])
        try await wait("hidden by ⌘S") { self.window.sidebarItem.isCollapsed }
        try await expectPress(sKey, performs: ["Show Sidebar"])
        try await wait("shown by ⌘S") { !self.window.sidebarItem.isCollapsed }

        // ⌥⌘↓ and ⌥⌘↑ walk the tabs in sidebar order.
        focusPage(b)
        try await expectPress(downKey, optionCommand, performs: ["Select Next Tab"])
        XCTAssertTrue(window.selectedTab === a)
        try await expectPress(upKey, optionCommand, performs: ["Select Previous Tab"])
        XCTAssertTrue(window.selectedTab === b)

        // Move Tab Down and Up moved to ⌃⌥⌘↓ and ⌃⌥⌘↑.
        try await expectPress(downKey, controlOptionCommand, performs: ["Move Tab Down"])
        XCTAssertEqual(window.tabOrder.prefix(2), [a.nodeID, b.nodeID])
        try await expectPress(upKey, controlOptionCommand, performs: ["Move Tab Up"])
        XCTAssertEqual(window.tabOrder.prefix(2), [b.nodeID, a.nodeID])
        XCTAssertTrue(window.selectedTab === b, "moving keeps the selection")

        // ⌃⌥⌘→ moves the tab into the folder above it, ⌃⌥⌘← takes it out again.
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: "Research", at: Location(.kept(window.profileID), index: 0)),
                                .keepTab(b.nodeID, at: Location(.kept(window.profileID), index: 1))])
        window.select(node: b.nodeID)
        try await expectPress(rightKey, controlOptionCommand, performs: ["Move into Folder Above"])
        XCTAssertEqual(browser.state.nodes[b.nodeID]?.parentID, folder)
        try await expectPress(leftKey, controlOptionCommand, performs: ["Move out of Folder"])
        XCTAssertNil(browser.state.nodes[b.nodeID]?.parentID)

        // ⌥⌘→ and ⌥⌘← go to the next and previous space.
        let first = window.spaceID, second = SpaceID()
        try browser.tryPerform([.createSpace(id: second, profileID: window.profileID, name: "Second")])
        try await expectPress(rightKey, optionCommand, performs: ["Next Space"])
        XCTAssertEqual(window.spaceID, second)
        try await expectPress(leftKey, optionCommand, performs: ["Previous Space"])
        XCTAssertEqual(window.spaceID, first)
    }

    /// ⌘S hides and shows the sidebar (the Arc key). The menu bar's Toggle Sidebar has no target, so AppKit sends
    /// it along the responder chain from wherever the keyboard is: from the window itself as well as from the page,
    /// that chain must reach the split view controller both ways.
    func testToggleSidebarReachesTheSidebarFromTheWindowItself() async throws {
        let tab = try await openTab("/page/a", title: "Page a")
        let nsWindow = try XCTUnwrap(window.window)
        let item = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Toggle Sidebar"))
        XCTAssertNil(item.target, "the real item relies on the responder chain")
        let action = try XCTUnwrap(item.action)

        let places: [(String, () -> Void)] = [("the window", { _ = nsWindow.makeFirstResponder(nil) }), ("the page", { self.focusPage(tab) })]
        for (place, focus) in places {
            focus()
            let responder = try XCTUnwrap(nsWindow.firstResponder)
            XCTAssertTrue(responder.tryToPerform(action, with: item), "⌘S hides the sidebar from \(place)")
            try await wait("hidden from \(place)") { self.window.sidebarItem.isCollapsed }
            focus()
            XCTAssertTrue(try XCTUnwrap(nsWindow.firstResponder).tryToPerform(action, with: item), "⌘S shows it again from \(place)")
            try await wait("shown from \(place)") { !self.window.sidebarItem.isCollapsed }
        }
    }

    func testCaptureAndFileLibraryKeys() async throws {
        installMenu(for: window)
        let tab = try await openTab("/page/capture", title: "Page capture")
        focusPage(tab)
        try await expectPress(twoKey, [.maskCommand, .maskShift], performs: ["Capture Page"])
        focusPage(tab)
        try await expectPress(jKey, [.maskCommand, .maskShift], performs: ["Show Downloads"])
        XCTAssertEqual(window.shelf?.isOpen, true, "⇧⌘J opens the Library")
        XCTAssertEqual(window.shelf?.section, .downloads)
    }

    func testSplitPaneKeys() async throws {
        installMenu(for: window)
        let left = try await openTab("/page/left", title: "Page left")
        let right = try await openTab("/page/right", title: "Page right")
        window.select(node: left.nodeID)
        window.openSplitView(with: right.nodeID)
        XCTAssertEqual(window.shownSplit?.members, [left.nodeID, right.nodeID])

        try await expectPress(CGKeyCode(19), [.maskControl, .maskShift], performs: ["Focus Pane 2"])
        XCTAssertTrue(window.selectedTab === right)
        XCTAssertTrue(window.window?.firstResponder === right.webView, "the page in pane 2 has the keyboard")
        try await expectPress(oneKey, [.maskControl, .maskShift], performs: ["Focus Pane 1"])
        XCTAssertTrue(window.selectedTab === left)
        XCTAssertTrue(window.window?.firstResponder === left.webView)
        try await expectPress(CGKeyCode(20), [.maskControl, .maskShift], performs: [], "there is no pane 3")

        // ⌃⇧- takes the focused pane out of the split; its tab stays open.
        try await expectPress(minusKey, [.maskControl, .maskShift], performs: ["Remove from Split View"])
        XCTAssertNil(window.shownSplit)
        XCTAssertFalse(left.isClosed)
        XCTAssertNotNil(browser.state.nodes[left.nodeID])
    }

    // MARK: Paste as New Tab

    func pasteboard(_ text: String?) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        board.clearContents()
        if let text { board.setString(text, forType: .string) }
        return board
    }

    func testPasteAsNewTabOpensACopiedAddressOrSearchesCopiedText() async throws {
        installMenu(for: window)
        let start = try await openTab("/page/start", title: "Page start")
        var count = temporaryNodes.count

        // A copied address opens as it is.
        window.sidebar.addressField.pasteboard = pasteboard(server.url("/page/pasted").absoluteString)
        focusPage(start)
        try await expectPress(vKey, optionCommand, performs: ["Paste as New Tab"])
        let pasted = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(pasted === start)
        try await waitForLoad(pasted, title: "Page pasted")
        XCTAssertEqual(pasted.url, server.url("/page/pasted"))
        XCTAssertEqual(temporaryNodes.count, count + 1)
        XCTAssertTrue(window.window?.firstResponder === pasted.webView, "the new page has the keyboard")

        // Copied words are searched with the profile's search engine.
        count = temporaryNodes.count
        window.sidebar.addressField.pasteboard = pasteboard("  loon browser shortcuts\n")
        try await expectPress(vKey, optionCommand, performs: ["Paste as New Tab"])
        let search = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(search, title: "Page search")
        XCTAssertEqual(search.url?.query(), "q=loon%20browser%20shortcuts")
        XCTAssertEqual(temporaryNodes.count, count + 1)

        // Nothing copied: the command is off and the key opens nothing.
        count = temporaryNodes.count
        window.sidebar.addressField.pasteboard = pasteboard(nil)
        XCTAssertFalse(window.validateMenuItem(try XCTUnwrap(MainMenu.make().item(withTitle: "Edit")?.submenu?.item(withTitle: "Paste as New Tab"))))
        try await expectPress(vKey, optionCommand, performs: [])
        XCTAssertEqual(temporaryNodes.count, count)
        XCTAssertTrue(window.selectedTab === search)
    }

    // MARK: Copy Link

    func testCopyLinkAndItsMarkdownLeaveOutTrackingButTheAddressFieldAndPageKeepThem() async throws {
        let path = "/page/shared?id=7&utm_source=newsletter&utm_medium=email&fbclid=IwAR0abc"
        let tab = try await openTab(path, title: "Page shared")
        let board = pasteboard(nil)
        window.sidebar.addressField.pasteboard = board
        try performMenu("Edit", "Copy Link")
        XCTAssertEqual(board.string(forType: .string), server.url("/page/shared?id=7").absoluteString)
        XCTAssertEqual(board.string(forType: .URL), server.url("/page/shared?id=7").absoluteString)
        XCTAssertEqual(tab.url, server.url(path), "the page keeps its address")
        XCTAssertEqual(window.sidebar.addressField.display.link, server.url(path).absoluteString, "and the field shows it whole")

        // Copy Link as Markdown leaves out the same parameters.
        let markdownBoard = pasteboard(nil)
        browser.pasteboard = markdownBoard
        focusPage(tab)
        try performMenu("Edit", "Copy Link as Markdown")
        XCTAssertEqual(markdownBoard.string(forType: .string), "[Page shared](\(server.url("/page/shared?id=7").absoluteString))")
        XCTAssertEqual(tab.url, server.url(path), "the page still keeps its address")
    }

    /// Arc's command bar copies the URL and closes the tab by name. Typing "copy" leads with the clean link rather
    /// than its Markdown, and "close tab" leads with Close Tab rather than Clear Tabs, which archives the other tabs.
    func testTheLauncherCopiesTheLinkAndClosesTheTabByName() async throws {
        let path = "/page/shared?id=7&utm_source=newsletter"
        let others = [try await openTab("/page/one", title: "Page one"), try await openTab("/page/two", title: "Page two")]
        let tab = try await openTab(path, title: "Page shared")
        let board = pasteboard(nil)
        window.sidebar.addressField.pasteboard = board
        window.showCommandBar(nil)
        let launcher = try XCTUnwrap(window.commandBar)

        launcher.setQuery("copy")
        XCTAssertEqual(launcher.results.prefix(2).map(\.title), ["Copy Link", "Copy Link as Markdown"])
        XCTAssertEqual(launcher.selectedEntry?.title, "Copy Link")
        XCTAssertEqual(launcher.selectedEntry.map(launcher.actionLabel(for:)), "Run")
        launcher.activateSelection()
        XCTAssertFalse(launcher.isOpen)
        XCTAssertEqual(board.string(forType: .string), server.url("/page/shared?id=7").absoluteString,
                       "the link the menu bar's Copy Link gives, without tracking")

        window.showCommandBar(nil)
        launcher.setQuery("close tab")
        XCTAssertEqual(launcher.selectedEntry?.title, "Close Tab")
        launcher.activateSelection()
        XCTAssertFalse(launcher.isOpen)
        let open = temporaryNodes.map(\.id)
        XCTAssertFalse(open.contains(tab.nodeID), "the shown tab closed")
        for other in others { XCTAssertTrue(open.contains(other.nodeID), "\(other.title) stays open, nothing archived") }
    }

    /// Arc's command bar opens an incognito window and Little Arc; the launcher finds Loon's twins by those words.
    func testTheLauncherOpensAPrivateWindowAndALittleWindowByArcsWords() throws {
        window.showCommandBar(nil)
        let launcher = try XCTUnwrap(window.commandBar)
        launcher.setQuery("incognito")
        XCTAssertEqual(launcher.selectedEntry?.title, "New Private Window")
        launcher.activateSelection()
        XCTAssertEqual(browser.privateBrowsers.count, 1, "a private window opened")

        window.showCommandBar(nil)
        launcher.setQuery("little arc")
        XCTAssertEqual(launcher.selectedEntry?.title, "New Little Window")
        launcher.activateSelection()
        XCTAssertEqual(browser.littleWindows.count, 1, "a little window opened, as ⌥⌘N does")
    }

    // MARK: Back and Forward lists

    func testBackAndForwardListThePagesHistoryAndGoOrOpenInANewTab() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        for name in ["two", "three", "four"] {
            tab.load(server.url("/page/\(name)"))
            try await waitForLoad(tab, title: "Page \(name)")
        }
        let back = window.sidebar.backButton, forward = window.sidebar.forwardButton
        let list = try XCTUnwrap(tab.webView?.backForwardList)
        XCTAssertEqual(back.historyMenu()?.items.map(\.title), list.backList.reversed().map { $0.title ?? "" })
        XCTAssertEqual(back.historyMenu()?.items.map(\.title), ["Page three", "Page two", "Page one"])
        XCTAssertNil(forward.historyMenu(), "nothing ahead")
        let rightClick = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: try XCTUnwrap(window.window).windowNumber, context: nil,
                                                          eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertEqual(back.menu(for: rightClick)?.items.map(\.title), ["Page three", "Page two", "Page one"], "a right-click shows the list")

        // Choosing the oldest page goes straight there, in one navigation.
        let requests = server.count("/page/two") + server.count("/page/three")
        back.open(try XCTUnwrap(back.entries.last), inNewTab: false)
        try await wait("back to page one") { tab.title == "Page one" && !tab.isLoading }
        XCTAssertEqual(server.count("/page/two") + server.count("/page/three"), requests, "the pages between were not shown")
        XCTAssertEqual(forward.historyMenu()?.items.map(\.title), ["Page two", "Page three", "Page four"])
        XCTAssertNil(back.historyMenu())

        // A ⌘-click on a listed page opens it in a new tab behind this one, which stays where it was.
        let before = Set(temporaryNodes.map(\.id))
        forward.open(try XCTUnwrap(forward.entries.last), inNewTab: true)
        let added = temporaryNodes.filter { !before.contains($0.id) }
        XCTAssertEqual(added.map(\.url), [server.url("/page/four")])
        XCTAssertTrue(window.selectedTab === tab, "the new tab opens behind")
        XCTAssertEqual(tab.title, "Page one")
        XCTAssertEqual(forward.historyMenu()?.items.count, 3, "the tab's own history is untouched")
    }

    /// VoiceOver presses Back without a click, and right after a shortcut that still goes back in this tab (bug fix: the
    /// press took the shortcut's ⌘ for a ⌘-click and opened the page before in a new tab instead).
    func testBackPressedWithoutAClickAfterAShortcutGoesBack() async throws {
        installMenu(for: window)
        let tab = try await openTab("/page/one", title: "Page one")
        tab.load(server.url("/page/two"))
        try await waitForLoad(tab, title: "Page two")
        focusPage(tab)
        try await expectPress(equalsKey, performs: ["Zoom In"])
        XCTAssertEqual(NSApp.currentEvent?.modifierFlags.contains(.command), true, "the shortcut is still the last event")

        let tabs = temporaryNodes.map(\.id)
        // The answer says nothing here: AppKit gives false for this button even as the press acts.
        _ = window.sidebar.backButton.accessibilityPerformPress()
        XCTAssertEqual(temporaryNodes.map(\.id), tabs, "no new tab opens")
        try await wait("back to page one") { tab.title == "Page one" && !tab.isLoading }
    }
}

/// Copy Link leaves out the parameters that only say where a click came from, as Arc's Copy Link does.
final class CleanLinkTests: XCTestCase {
    func testSharedLinksLoseOnlyTheirTrackingParameters() {
        let cases: [(String, String)] = [
            // A video shared out of Facebook keeps its video and start time.
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw&t=10s&fbclid=IwAR2F4-dbP0l7Mn1IawQQGCINEz7PYXQvwjNwB_6ZXF6QGPtnBX6Y9oYJyKk",
             "https://www.youtube.com/watch?v=jNQXAC9IVRw&t=10s"),
            // An Instagram post's share link.
            ("https://www.instagram.com/p/C1a2b3c4d5e/?igshid=MzRlODBiNWFlZA==", "https://www.instagram.com/p/C1a2b3c4d5e/"),
            // A Mailchimp newsletter link.
            ("https://blog.example.com/2026/spring-update?utm_source=newsletter&utm_medium=email&utm_campaign=spring_2026&mc_cid=4f1a2b3c4d&mc_eid=9e8d7c6b5a",
             "https://blog.example.com/2026/spring-update"),
            // A HubSpot email link with its anchor.
            ("https://www.example.org/pricing?plan=team&_hsenc=p2ANqtz-8Kx&_hsmi=289412345#compare",
             "https://www.example.org/pricing?plan=team#compare"),
            // Ad clicks from Google, Microsoft and Yandex, and a capitalised campaign tag.
            ("https://shop.example.com/item/42?color=red&gclid=Cj0KCQiA&gbraid=0AAAAA&wbraid=CkQKC&dclid=CJ7x&msclkid=a1b2&yclid=123&UTM_Source=x",
             "https://shop.example.com/item/42?color=red"),
        ]
        for (shared, clean) in cases { XCTAssertEqual(CleanLink.cleaned(shared), clean, shared) }
    }

    func testALinkWithoutTrackingIsUnchanged() {
        for link in ["https://en.wikipedia.org/wiki/Common_loon?oldid=1234567#Taxonomy", "https://example.com/search?q=a%26b&utm=keep",
                     "https://example.com/", "http://localhost:8080/?a=&b"] {
            XCTAssertEqual(CleanLink.cleaned(link), link)
        }
    }
}
