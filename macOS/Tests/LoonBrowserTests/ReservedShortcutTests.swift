// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import PDFKit
import WebKit
import XCTest
@testable import LoonBrowser

/// ⌘W, ⌘T, ⌘L, ⇧⌘A and ⌥⌘S belong to the browser: a page that cancels Command keys cannot keep them.
/// Web app windows have none of these commands. SidebarShortcutTests exercises Focus Sidebar in
/// both engines. The other four commands here take WebKit's real path: the
/// window's key equivalents first (a focused page's web view shows the key to the page and re-sends
/// it if the page does not handle it), then the menu bar, installed as the application's main menu so
/// that WebKit's re-send reaches it too.
@MainActor
final class ReservedShortcutTests: ShortcutTestCase {
    func testCapturePageShortcutIsDiscoverableAndUnique() throws {
        func allItems(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) }
        }
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let users = allItems(MainMenu.make()).filter {
            $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask.intersection(modifiers) == [.command, .shift]
        }
        XCTAssertEqual(users.map(\.title), ["Capture Page"])
        XCTAssertEqual(users.first?.action, #selector(BrowserWindowController.capturePage(_:)))
    }

    /// Opens a page whose script reports each Command key it sees to the fixture server (so the record
    /// outlives the page) and, when `cancels`, cancels it, as a web editor or a hostile page does. The
    /// page then has keyboard focus, in a text field.
    func openKeyPage(_ name: String, cancels: Bool, in controller: BrowserWindowController? = nil) async throws -> BrowserTab {
        let tab = try await openTab("/page/\(name)", title: "Page \(name)", in: controller)
        try await watchKeys(on: tab, name: name, cancels: cancels)
        try focusPage(tab, in: controller)
        return tab
    }

    func watchKeys(on tab: BrowserTab, name: String, cancels: Bool) async throws {
        try await js("""
            document.body.insertAdjacentHTML('afterbegin', '<input id="field">');
            addEventListener('keydown', e => {
                if (!e.metaKey) return;
                const key = (e.shiftKey ? 'S' : '') + e.key.toLowerCase();
                fetch('/keyseen/\(name)/' + encodeURIComponent(key), { keepalive: true });
                if (\(cancels)) e.preventDefault();
            }, true);
            document.getElementById('field').focus();
            """, in: tab)
    }

    func focusPage(_ tab: BrowserTab, in controller: NSWindowController? = nil) throws {
        let nsWindow = try XCTUnwrap((controller ?? window).window)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(tab.webView)))
    }

    /// The Command keys the page called `name` reported, in order, after giving its reports time to arrive.
    func keysSeen(by name: String) async throws -> [String] {
        try await Task.sleep(for: .milliseconds(300))
        return server.requests.map(\.path).filter { $0.hasPrefix("/keyseen/\(name)/") }.map { String($0.dropFirst("/keyseen/\(name)/".count)) }
    }

    var temporaryCount: Int { browser.state.children(of: .temporary(window.spaceID)).count }

    func focusIsInside(_ view: NSView, of controller: NSWindowController? = nil) -> Bool {
        let responder = (controller ?? window).window?.firstResponder
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        return (owner ?? (responder as? NSView)).map { $0 === view || $0.isDescendant(of: view) } ?? false
    }

    // MARK: Closing, opening and finding tabs and editing the address

    func testBrowserShortcutsRunOnceEvenWhenThePageCancelsThem() async throws {
        installMenu(for: window)
        for cancels in [false, true] {
            let label = cancels ? "page cancels Command keys" : "ordinary page"
            let tab = try await openKeyPage(cancels ? "cancels" : "ordinary", cancels: cancels)

            try await expectPress(lKey, performs: ["Open Location…"], "⌘L, \(label)")
            XCTAssertTrue(focusIsInside(window.sidebar.addressField.textField), "⌘L focuses the address field, \(label)")

            try focusPage(tab)
            try await expectPress(aKey, [.maskCommand, .maskShift], performs: ["Search Tabs and Spaces…"], "⇧⌘A, \(label)")
            XCTAssertEqual(window.commandBar?.isOpen, true, "the command bar opened once and stayed open, \(label)")
            window.commandBar?.close(restoringFocus: false)

            try focusPage(tab)
            let before = temporaryCount
            try await expectPress(tKey, performs: ["New Tab"], "⌘T, \(label)")
            XCTAssertEqual(window.commandBar?.isOpen, true, "the launcher opened once and stayed open, \(label)")
            window.commandBar?.activateSelection()
            XCTAssertEqual(temporaryCount, before + 1, "exactly one new tab, \(label)")
            XCTAssertEqual(window.selectedTab?.isBlank, true)

            window.select(tab)
            try focusPage(tab)
            let open = temporaryCount
            try await expectPress(wKey, performs: ["Close Tab"], "⌘W, \(label)")
            XCTAssertTrue(tab.isClosed, "⌘W closed the page's tab, \(label)")
            XCTAssertEqual(temporaryCount, open - 1, "and only that tab, \(label)")
            let seen = try await keysSeen(by: cancels ? "cancels" : "ordinary")
            XCTAssertEqual(seen, [], "the page never saw the browser's keys, \(label)")
        }
    }

    // MARK: Everything else stays with the page

    func testOtherShortcutsStillGoToThePageFirst() async throws {
        installMenu(for: window)
        // A closed tab to reopen, so Reopen Closed Tab (⇧⌘T) is available.
        let closed = try await openTab("/page/closed", title: "Page closed")
        window.close(closed)

        let cancelling = try await openKeyPage("editor", cancels: true)
        let before = temporaryCount
        let pageShortcuts: [(CGKeyCode, CGEventFlags)] = [(fKey, .maskCommand), (equalsKey, .maskCommand), (tKey, [.maskCommand, .maskShift]),
                                                          (cKey, .maskCommand), (zKey, .maskCommand), (aKey, .maskCommand),
                                                          (wKey, [.maskCommand, .maskAlternate]), (tKey, [.maskCommand, .maskControl])]
        for (key, flags) in pageShortcuts {
            try focusPage(cancelling)
            try await expectPress(key, flags, performs: [], "a page may keep key \(key) with flags \(flags.rawValue)")
        }
        XCTAssertFalse(window.content.isFindOpen, "the page kept ⌘F")
        XCTAssertEqual(Double(cancelling.webView?.pageZoom ?? 0), 1, "the page kept ⌘=")
        XCTAssertEqual(temporaryCount, before, "nothing opened or reopened")
        XCTAssertFalse(cancelling.isClosed)
        let seen = try await keysSeen(by: "editor")
        XCTAssertEqual(seen.count, 8, "the page saw each of its shortcuts once: \(seen)")
        XCTAssertEqual(Array(seen.prefix(6)), ["f", "=", "St", "c", "z", "a"])

        // On a page that does not use them, the same shortcuts reach the menu bar once, as before.
        let ordinary = try await openKeyPage("plain", cancels: false)
        try await expectPress(fKey, performs: ["Find…"])
        XCTAssertTrue(window.content.isFindOpen)
        window.content.dismissFind()
        try focusPage(ordinary)
        try await expectPress(equalsKey, performs: ["Zoom In"])
        XCTAssertEqual(Double(ordinary.webView?.pageZoom ?? 0), 1.1, accuracy: 1e-12)
        try focusPage(ordinary)
        let count = temporaryCount
        try await expectPress(tKey, [.maskCommand, .maskShift], performs: ["Reopen Closed Tab"])
        XCTAssertEqual(temporaryCount, count + 1)
    }

    /// ⌘P is the page's first, like find and zoom, so a web app's own print still works; a page that leaves it
    /// prints through File › Print….
    func testPrintGoesToThePageFirst() async throws {
        installMenu(for: window)
        var printed = 0
        let pdf = try XCTUnwrap(dataDirectory).appending(path: "printed.pdf")
        browser.printPanelAnswer = { operation in
            printed += 1
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.printInfo.jobDisposition = .save
            operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = pdf
        }
        _ = try await openKeyPage("docs", cancels: true)
        try await expectPress(pKey, performs: [], "a page may keep ⌘P for its own print")
        XCTAssertEqual(printed, 0)
        let seen = try await keysSeen(by: "docs")
        XCTAssertEqual(seen, ["p"], "the page saw ⌘P once")

        _ = try await openKeyPage("article", cancels: false)
        try await expectPress(pKey, performs: ["Print…"])
        XCTAssertEqual(printed, 1)
        try await wait("the page is printed") { (PDFDocument(url: pdf)?.pageCount ?? 0) > 0 }
        let seenByArticle = try await keysSeen(by: "article")
        XCTAssertEqual(seenByArticle, ["p"], "the page saw it first")
    }

    func testTypingAndCapsLockKeepTheirMeaning() async throws {
        installMenu(for: window)
        let tab = try await openKeyPage("typing", cancels: true)
        // Plain letters are typing, whatever they spell.
        for (character, code) in [("w", wKey), ("t", tKey), ("l", lKey), ("a", aKey)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: try XCTUnwrap(window.window).windowNumber, context: nil,
                                                       characters: character, charactersIgnoringModifiers: character,
                                                       isARepeat: false, keyCode: UInt16(code)))
            try XCTUnwrap(window.window).sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(400))
        let typed = try await js("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(typed, "wtla")

        // Caps lock does not change a shortcut.
        let open = temporaryCount
        try await expectPress(wKey, [.maskCommand, .maskAlphaShift], performs: ["Close Tab"])
        XCTAssertTrue(tab.isClosed)
        XCTAssertEqual(temporaryCount, open - 1)
    }

    // MARK: Split view

    /// Each split view shortcut belongs to one menu item only (⌃⇧= is "+" with Control, so a layout with its
    /// own + key matches too), and pressed from a page that does not use it, it reaches the menu bar once.
    func testSplitViewShortcutsAreFreeAndReachTheMenuBar() async throws {
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        let keyed = items(MainMenu.make()).filter { !$0.keyEquivalent.isEmpty }
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        for (key, mask, title) in [("+", [.control], "Open in Split View"), (left, [.control, .shift, .command], "Focus Left Side"),
                                   (right, [.control, .shift, .command], "Focus Right Side")]
            as [(String, NSEvent.ModifierFlags, String)] {
            let users = keyed.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask.intersection(modifiers) == mask }
            XCTAssertEqual(users.map(\.title), [title], "only \(title) uses its shortcut")
        }
        XCTAssertTrue(keyed.filter { $0.keyEquivalent == "=" && $0.keyEquivalentModifierMask.contains(.control) }.isEmpty)
        // Control-Option is VoiceOver's modifier: no split shortcut uses it.
        XCTAssertTrue(keyed.filter { $0.action?.description.contains("Split") == true }
            .allSatisfy { !$0.keyEquivalentModifierMask.isSuperset(of: [.control, .option]) })

        installMenu(for: window)
        let tab = try await openKeyPage("split", cancels: false)
        try await expectPress(equalsKey, [.maskControl, .maskShift], performs: ["Open in Split View"], "⌃⇧=")
        let chooser = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(focusIsInside(chooser.overlay.field))
        XCTAssertNotNil(window.waitingPane, "⌃⇧= adds the empty pane before anything is chosen")
        XCTAssertNil(window.shownSplit)
        chooser.setQuery(server.url("/page/right").absoluteString)
        chooser.activateSelection()
        let rightTab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(rightTab, title: "Page right")
        let leftKey: CGKeyCode = 123, rightKey: CGKeyCode = 124
        try await expectPress(leftKey, [.maskControl, .maskShift, .maskCommand], performs: ["Focus Left Side"], "⌃⇧⌘←")
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(window.window?.firstResponder === tab.webView)
        try await expectPress(rightKey, [.maskControl, .maskShift, .maskCommand], performs: ["Focus Right Side"], "⌃⇧⌘→")
        XCTAssertTrue(window.selectedTab === rightTab)
        XCTAssertTrue(window.window?.firstResponder === rightTab.webView)
    }

    // MARK: From the browser's own fields

    func testBrowserShortcutsRunOnceFromTheAddressFieldFindBarAndCommandBar() async throws {
        installMenu(for: window)
        let tab = try await openKeyPage("fields", cancels: true)

        try await expectPress(lKey, performs: ["Open Location…"])
        let before = temporaryCount
        try await expectPress(tKey, performs: ["New Tab"], "⌘T from the address field")
        XCTAssertEqual(window.commandBar?.isOpen, true)
        window.commandBar?.activateSelection()
        XCTAssertEqual(temporaryCount, before + 1)

        window.select(tab)
        window.content.showFind()
        XCTAssertTrue(focusIsInside(window.content.findBar.field))
        try await expectPress(aKey, [.maskCommand, .maskShift], performs: ["Search Tabs and Spaces…"], "⇧⌘A from the find field")
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(bar.isOpen)
        try await expectPress(aKey, [.maskCommand, .maskShift], performs: ["Search Tabs and Spaces…"], "⇧⌘A again closes it")
        XCTAssertFalse(bar.isOpen)

        try await press(aKey, [.maskCommand, .maskShift])
        XCTAssertTrue(bar.isOpen)
        let open = temporaryCount
        try await expectPress(wKey, performs: ["Close Tab"], "⌘W from the command bar's field")
        XCTAssertTrue(tab.isClosed)
        XCTAssertEqual(temporaryCount, open - 1)
        let seen = try await keysSeen(by: "fields")
        XCTAssertEqual(seen, [])
    }

    // MARK: Windows and profiles

    func testWebAppWindowsLeaveAllFourKeysToThePage() async throws {
        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: server.url("/app?\(server.port)"), title: "Fixture App",
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(appID))
        let app = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(app, title: "Fixture App")
        try await watchKeys(on: app, name: "app", cancels: false)
        installMenu(for: appWindow)
        let browserTabs = browser.liveTabs.count, windows = browser.windows.count
        let reserved: [(CGKeyCode, CGEventFlags)] = [(wKey, .maskCommand), (tKey, .maskCommand), (lKey, .maskCommand), (aKey, [.maskCommand, .maskShift])]
        for (key, flags) in reserved {
            try focusPage(app, in: appWindow)
            try await expectPress(key, flags, in: appWindow, performs: [], "no browser command runs in a web app window")
        }
        let seen = try await keysSeen(by: "app")
        XCTAssertEqual(seen, ["w", "t", "l", "Sa"], "the app's page got each key, once")
        XCTAssertEqual(browser.liveTabs.count, browserTabs)
        XCTAssertEqual(browser.windows.count, windows)
        XCTAssertNotNil(browser.appWindows[appID], "the app window is still open")
    }

    func testTheShortcutActsOnTheWindowShowingThePage() async throws {
        let first = try await openKeyPage("first", cancels: true)
        let other = browser.openWindow(space: window.spaceID)
        other.newProfile(nil)
        profileIDs.insert(other.profileID.rawValue)
        let second = try await openKeyPage("second", cancels: true, in: other)
        installMenu(for: other)
        let firstWindowTabs = temporaryCount
        let otherTabs = browser.state.children(of: .temporary(other.spaceID)).count
        try await expectPress(tKey, in: other, performs: ["New Tab"])
        XCTAssertEqual(other.commandBar?.isOpen, true, "the launcher opens in that window")
        XCTAssertNil(window.commandBar.flatMap { $0.isOpen ? $0 : nil }, "and not in the other one")
        other.commandBar?.activateSelection()
        XCTAssertEqual(browser.state.children(of: .temporary(other.spaceID)).count, otherTabs + 1, "the new tab is in that window's space")
        XCTAssertEqual(browser.state.profileID(ofNode: try XCTUnwrap(other.selectedNodeID)), other.profileID, "and its profile")
        XCTAssertEqual(temporaryCount, firstWindowTabs, "the other window is untouched")
        other.select(second)
        try focusPage(second, in: other)
        try await expectPress(wKey, in: other, performs: ["Close Tab"])
        XCTAssertTrue(second.isClosed)
        XCTAssertFalse(first.isClosed)
    }

    // MARK: Which keys are reserved, with the menu bar as shipped

    /// Focus Sidebar must resolve through the shipped menu’s responder chain too, without explicit test targets.
    func testReservedShortcutsResolveOnlyWhereTheyApply() async throws {
        let tab = try await openTab("/page/resolve", title: "Page resolve")
        let webView = try XCTUnwrap(tab.webView as? PageWebView, "pages use the browser's web view")
        let menu = MainMenu.make()
        func command(_ keyCode: CGKeyCode, _ flags: CGEventFlags = .maskCommand, in view: NSView? = nil) throws -> String? {
            PageWebView.browserCommand(for: try hardwareKey(keyCode, flags), in: view ?? webView, menu: menu)?.title
        }
        XCTAssertEqual(try command(wKey), "Close Tab")
        XCTAssertEqual(try command(tKey), "New Tab")
        XCTAssertEqual(try command(lKey), "Open Location…")
        XCTAssertEqual(try command(aKey, [.maskCommand, .maskShift]), "Search Tabs and Spaces…")
        XCTAssertEqual(try command(1, [.maskCommand, .maskAlternate]), "Focus Sidebar")
        XCTAssertNil(try command(49, .maskControl), "the page gets Control-Space first")
        XCTAssertEqual(try command(wKey, [.maskCommand, .maskAlphaShift]), "Close Tab", "caps lock does not matter")
        let others: [(CGKeyCode, CGEventFlags)] = [
            (fKey, .maskCommand), (equalsKey, .maskCommand), (cKey, .maskCommand), (zKey, .maskCommand), (aKey, .maskCommand),
            (wKey, [.maskCommand, .maskShift]), (tKey, [.maskCommand, .maskShift]), (lKey, [.maskCommand, .maskShift]),
            (wKey, [.maskCommand, .maskAlternate]), (tKey, [.maskCommand, .maskControl]), (wKey, []), (tKey, .maskShift),
        ]
        for (key, flags) in others {
            XCTAssertNil(try command(key, flags), "key \(key) with flags \(flags.rawValue) stays the page's")
        }
        XCTAssertNil(PageWebView.browserCommand(for: try hardwareKey(wKey, .maskCommand), in: webView, menu: nil),
                     "nothing is reserved without a menu bar")
        XCTAssertTrue(PageWebView.responder(to: #selector(BrowserWindowController.newTab(_:)), from: webView) === window,
                      "the command goes to the window showing the page")

        // An upper-case key equivalent implies Shift, as in the menu bar.
        let upper = NSMenu()
        upper.addItem(NSMenuItem(title: "Search", action: #selector(BrowserWindowController.showCommandBar(_:)), keyEquivalent: "A"))
        XCTAssertEqual(PageWebView.browserCommand(for: try hardwareKey(aKey, [.maskCommand, .maskShift]), in: webView, menu: upper)?.title, "Search")
        XCTAssertNil(PageWebView.browserCommand(for: try hardwareKey(aKey, .maskCommand), in: webView, menu: upper))

        // A page in another window resolves to that window.
        let other = browser.openWindow(space: window.spaceID)
        let page = try await openTab("/page/other", title: "Page other", in: other)
        XCTAssertTrue(PageWebView.responder(to: #selector(BrowserWindowController.closeTab(_:)), from: try XCTUnwrap(page.webView)) === other)

        // A web app window must leave the same keys to its page.
        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: server.url("/app?\(server.port)"), title: "Fixture App",
                                           at: Location(.kept(window.profileID)))])
        let app = try XCTUnwrap(browser.openAppWindow(appID)?.tab)
        try await waitForLoad(app, title: "Fixture App")
        let appView = try XCTUnwrap(app.webView)
        XCTAssertNil(try command(wKey, in: appView))
        XCTAssertNil(try command(tKey, in: appView))
        XCTAssertNil(try command(lKey, in: appView))
        XCTAssertNil(try command(aKey, [.maskCommand, .maskShift], in: appView))
        XCTAssertNil(try command(1, [.maskCommand, .maskAlternate], in: appView))
    }

    /// A Command key whose typed character is not Latin (as on a Cyrillic layout) is either performed
    /// by the menu bar or left to the page: declining it changes only who sees it first, never loses it.
    func testACommandKeyWithANonLatinCharacterIsNeverLost() async throws {
        installMenu(for: window)
        let tab = try await openKeyPage("cyrillic", cancels: false)
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                                   context: nil, characters: "\u{0446}", charactersIgnoringModifiers: "\u{0446}",
                                                   isARepeat: false, keyCode: UInt16(wKey)))
        let reserved = PageWebView.browserCommand(for: event, in: try XCTUnwrap(tab.webView), menu: NSApp.mainMenu)?.title
        if !nsWindow.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            nsWindow.firstResponder?.keyDown(with: event)
        }
        try await Task.sleep(for: .milliseconds(600))
        let seen = try await keysSeen(by: "cyrillic")
        XCTAssertTrue(tab.isClosed || !seen.isEmpty, "the key reached the menu bar or the page (reserved: \(reserved ?? "no"), page saw \(seen))")
    }
}
