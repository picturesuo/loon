// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// The link menu item brief: right-clicking a link in a page offers Open Link in New Tab, in Split View and in Peek, as
/// a tab browser should, in place of WebKit's Open Link in New Window; Open Link in New Tab is the menu's first item,
/// not Open Link (the link menu order request), and opens behind the page, which stays on screen (requested: opening a
/// link in a new tab keeps the person where they are); the link comes from Loon's own script world; and extensions'
/// right-click items appear and work.
///
/// A real right-click goes to the page, and WebKit builds its real menu. The menu is caught before it would pop up
/// (WebKit asks the web view's UI delegate for the final menu first), so no menu is ever on screen, then given to the
/// view's `willOpenMenu`, as AppKit does when the menu opens.
@MainActor
final class PageContextMenuTests: ShellTestCase {

    // MARK: WebKit's item

    /// The brief: a test pins the identifier of the WebKit item Loon replaces, so a WebKit that renames it fails here.
    func testWebKitStillNamesTheItemLoonReplaces() async throws {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_WKMenuItemIdentifierOpenLinkInNewWindow") else {
            return XCTFail("WebKit no longer exports _WKMenuItemIdentifierOpenLinkInNewWindow")
        }
        let name = Unmanaged<NSString>.fromOpaque(symbol.load(as: UnsafeRawPointer.self)).takeUnretainedValue() as String
        XCTAssertEqual(name, PageContextMenu.openLinkInNewWindow.rawValue)

        let tab = try await openTab("/context-menu", title: "Context Menu")
        let (proposed, _) = try await rightClickMenu(on: "link", in: tab)
        XCTAssertTrue(proposed.items.contains { $0.identifier == PageContextMenu.openLinkInNewWindow },
                      "WebKit's link menu has the item, under that identifier: \(transcript(proposed))")
    }

    /// The brief: if WebKit renames the item, Loon leaves WebKit's items as they are.
    func testWithoutWebKitsItemTheMenuStaysAsWebKitMadeIt() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let (proposed, event) = try await rightClickMenu(on: "link", in: tab)
        let item = try XCTUnwrap(proposed.items.first { $0.identifier == PageContextMenu.openLinkInNewWindow })
        item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindowRenamed")
        let before = transcript(proposed)
        try pageView(tab).willOpenMenu(proposed, with: event)
        XCTAssertEqual(transcript(proposed), withoutEmptyLines(before), "only WebKit's empty lines go")
    }

    // MARK: The places

    func testARightClickedLinkOffersANewTabSplitViewAndPeekInPlaceOfANewWindow() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let (menu, event) = try await rightClickMenu(on: "link", in: tab)
        let before = transcript(menu)
        try pageView(tab).willOpenMenu(menu, with: event)
        let after = transcript(menu)
        try save(before: before, after: after, name: "link-menu")

        let titles = menu.items.map(\.title)
        XCTAssertFalse(titles.contains("Open Link in New Window"), after.joined(separator: "\n"))
        XCTAssertFalse(menu.items.contains { $0.identifier == PageContextMenu.openLinkInNewWindow })
        // The places open the menu, Open Link right below them; the rest of WebKit's menu is as it was.
        XCTAssertEqual(Array(titles.prefix(4)), ["Open Link in New Tab", "Open Link in Split View", "Open Link in Peek",
                                                 "Open Link"])
        XCTAssertEqual(Array(after.dropFirst(3)), withoutEmptyLines(before.filter { $0 != "Open Link in New Window" }))
    }

    /// The link menu order request: a picture that is a link has the new tab first too, its picture items below.
    func testNewTabComesFirstOnALinkedPicture() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        try await addMenuTargets(to: tab)
        try await js("""
            const link = document.createElement('a');
            link.href = '/page/linked';
            const picture = document.getElementById('picture');
            picture.replaceWith(link);
            link.append(picture);
            """, in: tab)
        let menu = try await openedMenu(on: "picture", in: tab)
        try saveMenu(menu, name: "linked-picture-menu")
        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles.first, "Open Link in New Tab")
        XCTAssertTrue(titles.contains("Open Image in New Tab"), "the picture's own items stay: \(titles)")
    }

    func testEachPlaceOpensTheLinkInThisSpaceAndProfile() async throws {
        let source = try await openTab("/context-menu", title: "Context Menu")
        let linked = server.url("/page/linked")

        // New Tab: a new tab in this space and profile, loaded behind the page.
        var opened = try await choose("Open Link in New Tab", on: "link", in: source)
        XCTAssertTrue(window.selectedTab === source)
        assertOpened(opened, linked, beside: source)
        try await waitForLoad(try XCTUnwrap(browser.liveTabs[opened]), title: "Page linked")

        // Split View: the link beside the page.
        opened = try await choose("Open Link in Split View", on: "link", in: source)
        try await wait("a split") { self.window.shownSplit?.members.count == 2 }
        XCTAssertEqual(window.shownSplit?.members, [source.nodeID, opened])
        assertOpened(opened, linked, beside: source)

        // Peek: the link over the page, and the Peek's own page offers only a new tab, which opens behind the Peek.
        let menu = try await openedMenu(on: "link", in: source)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Open Link in Peek" }))
        try await wait("a Peek of the link") {
            self.window.linkPeek?.tab.map { !$0.isLoading && $0.title == "Page linked" } ?? false
        }
        let peek = try XCTUnwrap(window.linkPeek?.tab)
        XCTAssertEqual(peek.url, linked)
        XCTAssertEqual(peek.context.profile.id, source.context.profile.id)
        let shown = window.selectedTab
        opened = try await choose("Open Link in New Tab", on: "link", in: peek, setUp: Self.addLink)
        assertOpened(opened, server.url("/page/further"), beside: source)
        XCTAssertTrue(window.linkPeek?.tab === peek, "the Peek stays open")
        XCTAssertTrue(window.selectedTab === shown)
        XCTAssertEqual(try pageView(peek).linkMenuPlaces?(), [.newTab])
        window.linkPeek?.close(remembering: false)
    }

    /// Requested: a link opened in a new tab leaves the person on the page they are on. The page neither moves nor loses
    /// what was typed in it, and the new tab's row is in sight in the sidebar.
    func testOpenLinkInNewTabKeepsThePagesPlaceAndTypingAndShowsItsRow() async throws {
        let source = try await openTab("/context-menu", title: "Context Menu")
        try await js("""
            document.body.insertAdjacentHTML('afterbegin', '<div style="height:3000px"></div>');
            document.body.insertAdjacentHTML('beforeend', '<input id="note"><div style="height:3000px"></div>');
            const note = document.getElementById('note');
            note.focus({ preventScroll: true });
            document.execCommand('insertText', false, 'half a sentence');
            window.scrollTo(0, 2900);
            """, in: source)
        let place = "return [window.scrollY, document.getElementById('note').value].join()"
        let before = try await js(place, in: source) as? String
        XCTAssertEqual(before, "2900,half a sentence")

        let opened = try await choose("Open Link in New Tab", on: "link", in: source)
        XCTAssertTrue(window.sidebar.rowStates().contains { $0.id == opened && !$0.isSelected }, "its row shows, not picked")
        XCTAssertTrue(window.sidebar.rowStates().contains { $0.id == source.nodeID && $0.isSelected })
        try await waitForLoad(try XCTUnwrap(browser.liveTabs[opened]), title: "Page linked")
        XCTAssertTrue(window.selectedTab === source)
        XCTAssertTrue(source.webView?.superview === window.content.webContainer, "the page never left the screen")
        let after = try await js(place, in: source) as? String
        XCTAssertEqual(after, before)
        XCTAssertEqual(source.committedNavigationCount, 1)
    }

    /// Requested: the item is the same in a web app's window and a little window. The tab opens in the browser window,
    /// behind the page shown there, and the window with the link keeps its page.
    func testOpenLinkInNewTabFromAWebAppOrLittleWindowOpensBehindTheBrowserWindowsPage() async throws {
        let shown = try await openTab("/page/shown", title: "Page shown")
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/context-menu"), title: "App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/context-menu")))
        defer { little.close(); appWindow.close() }
        for tab in [appWindow.tab, little.tab] {
            let tab = try XCTUnwrap(tab)
            try await waitForLoad(tab, title: "Context Menu")
            XCTAssertEqual(try pageView(tab).linkMenuPlaces?(), [.newTab])
            let opened = try await choose("Open Link in New Tab", on: "link", in: tab)
            assertOpened(opened, server.url("/page/linked"), beside: tab)
            XCTAssertTrue(window.selectedTab === shown)
            XCTAssertEqual(tab.url, server.url("/context-menu"))
            try await waitForLoad(try XCTUnwrap(browser.liveTabs[opened]), title: "Page linked")
        }
    }

    /// The brief: the link comes from a listener in Loon's own script world, not the page's, so the page cannot make
    /// the menu open another link.
    func testThePageCannotChooseTheLinkTheMenuOpens() async throws {
        let tab = try await openTab("/context-menu-spoof", title: "Context Menu Spoof")
        let spoofed = try await js("return document.getElementById('link').href", in: tab) as? String
        XCTAssertEqual(spoofed, server.url("/page/elsewhere").absoluteString, "the page's world sees the rewritten href")
        let opened = try await choose("Open Link in New Tab", on: "link", in: tab)
        XCTAssertEqual(browser.state.nodes[opened]?.url, server.url("/page/linked"))
    }

    /// The brief: the link is forgotten after the menu closes, so a later menu never offers it.
    func testTheMenuForgetsTheLinkWhenItCloses() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let view = try pageView(tab)
        let (menu, event) = try await rightClickMenu(on: "link", in: tab)
        let copy = try XCTUnwrap(menu.copy() as? NSMenu)
        XCTAssertTrue(copy.items.contains { $0.identifier == PageContextMenu.openLinkInNewWindow }, "the copy is a link menu")
        view.willOpenMenu(menu, with: event)
        view.didCloseMenu(menu, with: event)
        XCTAssertNil(view.contextMenuLink)
        let before = transcript(copy)
        view.willOpenMenu(copy, with: event)
        XCTAssertEqual(transcript(copy), withoutEmptyLines(before), "a menu after the close offers no link")
    }

    // MARK: Search, pictures and tidy lines

    /// The brief: a test pins the identifiers of WebKit's Search with Google and its image and video items, so a
    /// WebKit that renames them fails here.
    func testWebKitStillNamesTheSearchAndPictureItems() throws {
        for (symbol, identifier) in [("_WKMenuItemIdentifierSearchWeb", PageContextMenu.searchWeb),
                                     ("_WKMenuItemIdentifierOpenImageInNewWindow", PageContextMenu.opensInNewWindow[0]),
                                     ("_WKMenuItemIdentifierOpenMediaInNewWindow", PageContextMenu.opensInNewWindow[1])] {
            guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol) else {
                XCTFail("WebKit no longer exports \(symbol)")
                continue
            }
            let name = Unmanaged<NSString>.fromOpaque(pointer.load(as: UnsafeRawPointer.self)).takeUnretainedValue() as String
            XCTAssertEqual(name, identifier.rawValue)
        }
    }

    /// WebKit's Search with Google hands the words to Safari (the system's Search With service). Loon's item searches
    /// with the profile's engine instead, in a new tab in front beside the page, and names that engine.
    func testSelectedWordsSearchWithTheProfilesEngineInANewTab() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        try await addMenuTargets(to: tab)
        let (proposed, _) = try await rightClickMenu(on: "word", in: tab)
        XCTAssertTrue(proposed.items.contains { $0.identifier == PageContextMenu.searchWeb },
                      "WebKit offers its search for the word: \(transcript(proposed))")

        tab.context.addressInput = AddressInput(engine: .duckDuckGo)
        var menu = try await openedMenu(on: "word", in: tab)
        try saveMenu(menu, name: "selected-word-menu")
        XCTAssertFalse(menu.items.contains { $0.identifier == PageContextMenu.searchWeb }, transcript(menu).joined(separator: "\n"))
        let titles = menu.items.map(\.title)
        XCTAssertFalse(titles.contains("Search with Google"), "the profile searches with DuckDuckGo")
        XCTAssertTrue(titles.contains("Search with DuckDuckGo"), titles.joined(separator: "\n"))

        // Chosen, it searches the fixture's own search page, as every test search does, never leaving this Mac.
        tab.context.addressInput = AddressInput(searchTemplate: try XCTUnwrap(searchTemplate), searchEngineName: "Fixture")
        let before = Set(temporaryNodes.map(\.id))
        menu = try await openedMenu(on: "word", in: tab)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Search with Fixture" }))
        try await wait("a search tab") { self.temporaryNodes.contains { !before.contains($0.id) } }
        let opened = try XCTUnwrap(temporaryNodes.first { !before.contains($0.id) })
        assertOpened(opened.id, server.url("/page/search?q=quixotic"), beside: tab)
        XCTAssertEqual(window.selectedTab?.nodeID, opened.id, "the search opens in front")
        XCTAssertEqual(temporaryNodes.map(\.id).firstIndex(of: opened.id),
                       try XCTUnwrap(temporaryNodes.map(\.id).firstIndex(of: tab.nodeID)) + 1, "just after the page")
    }

    /// A password field's text is never sent anywhere, even if WebKit offered a search for it.
    func testAPasswordFieldsTextIsNeverSearched() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        try await addMenuTargets(to: tab)
        try await js("const p = document.getElementById('password'); p.focus(); p.select();", in: tab)
        let menu = try await openedMenu(on: "password", in: tab)
        try saveMenu(menu, name: "password-menu")
        XCTAssertFalse(menu.items.contains { $0.identifier == PageContextMenu.searchWeb || $0.identifier == PageContextMenu.searchIdentifier },
                       transcript(menu).joined(separator: "\n"))
        XCTAssertNil(try pageView(tab).contextMenuText)
    }

    /// WebKit opens a right-clicked picture as a popup, which Loon shows as a tab, so the item says New Tab; and the
    /// empty lines WebKit leaves at the menu's ends go.
    func testPictureItemsSayNewTabAndTheMenuHasNoEmptyLines() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        try await addMenuTargets(to: tab)
        for target in ["picture", "blank", "word", "link"] {
            let (menu, event) = try await rightClickMenu(on: target, in: tab)
            let before = transcript(menu)
            try pageView(tab).willOpenMenu(menu, with: event)
            let after = transcript(menu)
            try save(before: before, after: after, name: "\(target)-menu")
            XCTAssertNotEqual(after.first, "---", "\(target): \(after)")
            XCTAssertNotEqual(after.last, "---", "\(target): \(after)")
            XCTAssertFalse(zip(after, after.dropFirst()).contains { $0 == "---" && $1 == "---" }, "\(target): \(after)")
            XCTAssertEqual(after.filter { $0 != "---" }.count,
                           before.filter { $0 != "---" }.count + (target == "link" ? 2 : 0), "only lines go: \(after)")
            if target == "picture" {
                XCTAssertTrue(before.contains("Open Image in New Window"), before.joined(separator: "\n"))
                XCTAssertTrue(after.contains("Open Image in New Tab"), after.joined(separator: "\n"))
                XCTAssertFalse(after.contains { $0.contains("New Window") })
            }
        }
    }

    /// A word, a picture, an empty stretch of page and a password field, added to the fixture page.
    private func addMenuTargets(to tab: BrowserTab) async throws {
        try await js("""
            document.body.insertAdjacentHTML('beforeend',
              '<p>A <span id="word">quixotic</span> word.</p>' +
              '<img id="picture" src="/picture" width="64" height="40">' +
              '<div id="blank" style="height:80px"></div>' +
              '<input id="password" type="password" value="hunter two">');
            await new Promise((done) => {
              const picture = document.getElementById('picture');
              if (picture.complete) done(); else picture.onload = picture.onerror = done;
            });
            """, in: tab)
    }

    // MARK: Typing corrections

    /// The brief: macOS changed "suoben" to "Suoben" in a sign-in page's Username box, in every window, space and private
    /// window. A page's field starts with WebKit's automatic spelling correction (which also capitalizes the field's
    /// first word), smart quotes and smart dashes off, and its menu still offers each, so a person can turn one back on;
    /// Check Document Now stays. macOS gives a test process no corrections at all, so this reads the switch WebKit's
    /// typing reads, as its menu shows it, instead of typing.
    func testAFieldsMenuShowsCorrectionsOffAndStillOffersThem() async throws {
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        defer { privateWindow.window?.performClose(nil) }
        for (name, target) in [("window", window!), ("private window", privateWindow)] {
            let tab = try await openTab("/form", title: "Form", in: target)
            try await click(elementID: "field", in: tab)
            let (menu, _) = try await rightClickMenu(on: "field", in: tab)
            func item(_ title: String) -> NSMenuItem? {
                func find(_ items: [NSMenuItem]) -> NSMenuItem? {
                    for item in items {
                        if item.title == title { return item }
                        if let found = item.submenu.flatMap({ find($0.items) }) { return found }
                    }
                    return nil
                }
                return find(menu.items)
            }
            // WebKit ticks these items from the switches its typing reads.
            for title in ["Correct Spelling Automatically", "Smart Quotes", "Smart Dashes"] {
                let offered = try XCTUnwrap(item(title), "\(name): \(title) in \(transcript(menu))")
                XCTAssertTrue(offered.isEnabled, "\(name): \(title) can be chosen")
                XCTAssertEqual(offered.state, .off, "\(name): \(title)")
            }
            XCTAssertNotNil(item("Check Document Now"), "\(name): \(transcript(menu))")
        }
    }

    // MARK: Extensions' items

    /// Extensions' link items: WebKit adds them to the page's own menu, below a separator, and Loon leaves them there.
    /// Choosing one fires the extension's `contextMenus.onClicked` with the link.
    func testAnExtensionsLinkItemAppearsAndFiresOnClicked() async throws {
        let (id, settings) = try await installContextMenus()
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let menu = try await openedMenu(on: "link", in: tab)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "Save Link with Fixture" }, transcript(menu).joined(separator: "\n"))
        XCTAssertTrue(menu.items[index - 1].isSeparatorItem)
        XCTAssertEqual(menu.items.filter { $0.title == "Save Link with Fixture" }.count, 1)
        XCTAssertFalse(menu.items.contains { $0.title == "Note Tab with Fixture" }, "tab items belong to the tab's menu")
        try saveMenu(menu, name: "link-menu-with-extension")

        menu.performActionForItem(at: index)
        let clicked = try await waitForClick(id)
        XCTAssertEqual(clicked["menuItemId"] as? String, "fixture-link")
        XCTAssertEqual(clicked["linkUrl"] as? String, server.url("/page/linked").absoluteString)
        try await settleExtensionsSettings(settings)
    }

    /// Extensions' tab items (`contexts: ["tab"]`): the tab's row menu shows them below a separator, and choosing one
    /// fires the extension's `contextMenus.onClicked` with the tab.
    func testAnExtensionsTabItemAppearsInTheTabsMenuAndFiresOnClicked() async throws {
        let (id, settings) = try await installContextMenus()
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let items = window.contextMenuItems(for: tab.nodeID)
        let index = try XCTUnwrap(items.firstIndex { $0.title == "Note Tab with Fixture" }, items.map(\.title).joined(separator: "\n"))
        XCTAssertTrue(items[index - 1].isSeparatorItem)
        XCTAssertFalse(items.contains { $0.title == "Save Link with Fixture" }, "link items belong to the page's menu")

        let item = items[index]
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let clicked = try await waitForClick(id)
        XCTAssertEqual(clicked["menuItemId"] as? String, "fixture-tab")
        XCTAssertEqual(clicked["tabUrl"] as? String, server.url("/context-menu").absoluteString)
        try await settleExtensionsSettings(settings)
    }

    /// The private-windows brief: an extension not opted into private windows adds nothing to a private tab's menu.
    func testOnlyExtensionsOptedIntoPrivateWindowsAddToAPrivateTabsMenu() async throws {
        let (id, settings) = try await installContextMenus()
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.first?.windows.first)
        let tab = try await openTab("/context-menu", title: "Context Menu", in: privateWindow)
        XCTAssertFalse(privateWindow.contextMenuItems(for: tab.nodeID).contains { $0.title == "Note Tab with Fixture" })

        await settings.setPrivateAccess(true, for: id)
        try await wait("the opted-in extension's item in the private tab's menu") {
            privateWindow.contextMenuItems(for: tab.nodeID).contains { $0.title == "Note Tab with Fixture" }
        }
        privateWindow.window?.close()
        try await settleExtensionsSettings(settings)
    }

    // MARK: Helpers

    /// Catches the menu WebKit would pop up and keeps it off screen.
    private final class ProposedMenuCatcher: NSObject, WKUIDelegate {
        var menu: NSMenu?

        @objc(_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:)
        func webView(_ webView: WKWebView, getContextMenuFromProposedMenu menu: NSMenu, forElement element: AnyObject,
                     userInfo: AnyObject?, completionHandler: @escaping (NSMenu?) -> Void) {
            self.menu = menu
            completionHandler(nil)
        }
    }

    @MainActor private final class Flag { var isSet = false }

    private func pageView(_ tab: BrowserTab) throws -> PageWebView {
        try XCTUnwrap(tab.webView as? PageWebView)
    }

    /// Right-clicks the element with `id` and returns the menu WebKit made for it, which never opens, with the right
    /// mouse down that asked for it.
    private func rightClickMenu(on elementID: String, in tab: BrowserTab) async throws -> (menu: NSMenu, event: NSEvent) {
        // The catcher answers WebKit's private request for the final menu, which names the element as a
        // `_WKContextMenuElementInfo`. A WebKit without that class no longer asks, so its menu would open on screen.
        guard NSClassFromString("_WKContextMenuElementInfo") != nil else {
            XCTFail("WebKit no longer asks its UI delegate for the menu before it opens, so the test could show one")
            throw CancellationError()
        }
        let webView = try pageView(tab)
        let rect = try await js("""
            const r = document.getElementById('\(elementID)').getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab)
        let center = try XCTUnwrap(rect as? [Double])
        let zoom = Double(webView.pageZoom)
        let pointInView = NSPoint(x: center[0] * zoom, y: webView.isFlipped ? center[1] * zoom : webView.bounds.height - center[1] * zoom)
        let windowNumber = try XCTUnwrap(webView.window?.windowNumber)
        let events = try [NSEvent.EventType.rightMouseDown, .rightMouseUp].map { type in
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: webView.convert(pointInView, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0))
        }

        let catcher = ProposedMenuCatcher()
        let delegate = webView.uiDelegate
        webView.uiDelegate = catcher
        defer { webView.uiDelegate = delegate }
        let opened = Flag()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                                              queue: nil) { note in
            // Posted synchronously on the main thread by the menu that began tracking.
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated {
                (note.object as? NSMenu)?.cancelTrackingWithoutAnimation()
                opened.isSet = true
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        webView.rightMouseDown(with: events[0])
        webView.rightMouseUp(with: events[1])
        try await wait("WebKit's menu for #\(elementID)") { catcher.menu != nil || opened.isSet }
        XCTAssertFalse(opened.isSet, "no menu opens on screen")
        return (try XCTUnwrap(catcher.menu), events[0])
    }

    /// Right-clicks the element with `id` and returns its menu as it opens, Loon's items in it.
    private func openedMenu(on elementID: String, in tab: BrowserTab) async throws -> NSMenu {
        let (menu, event) = try await rightClickMenu(on: elementID, in: tab)
        try pageView(tab).willOpenMenu(menu, with: event)
        return menu
    }

    /// A link to right-click, for a page without one.
    private static let addLink = "document.body.insertAdjacentHTML('beforeend', '<a id=\"link\" href=\"/page/further\">Further</a>')"

    /// Right-clicks the link, chooses `title` from the menu as Loon offers it, and returns the tab it opened.
    private func choose(_ title: String, on elementID: String, in tab: BrowserTab, setUp: String = "") async throws -> NodeID {
        if !setUp.isEmpty { try await js(setUp, in: tab) }
        let before = Set(temporaryNodes.map(\.id))
        let menu = try await openedMenu(on: elementID, in: tab)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, transcript(menu).joined(separator: "\n"))
        menu.performActionForItem(at: index)
        try await wait("a tab from \(title)") { self.temporaryNodes.contains { !before.contains($0.id) } }
        let opened = temporaryNodes.filter { !before.contains($0.id) }
        XCTAssertEqual(opened.count, 1)
        return try XCTUnwrap(opened.first?.id)
    }

    private func assertOpened(_ id: NodeID, _ url: URL, beside source: BrowserTab,
                              file: StaticString = #filePath, line: UInt = #line) {
        let node = browser.state.nodes[id]
        XCTAssertEqual(node?.url, url, file: file, line: line)
        XCTAssertEqual(node?.container, .temporary(window.spaceID), "in this space", file: file, line: line)
        XCTAssertEqual(browser.state.profileID(ofNode: id), source.context.profile.id, "in this profile", file: file, line: line)
    }

    /// Each item as one line: its title, `---` for a separator, and its submenu's titles indented.
    private func transcript(_ menu: NSMenu, indent: String = "") -> [String] {
        menu.items.flatMap { item -> [String] in
            let line = indent + (item.isSeparatorItem ? "---" : item.title)
            return [line] + (item.submenu.map { transcript($0, indent: indent + "    ") } ?? [])
        }
    }

    /// A transcript without separators at its ends or doubled, as Loon tidies WebKit's menu.
    private func withoutEmptyLines(_ lines: [String]) -> [String] {
        var kept: [String] = []
        for line in lines where !(line == "---" && (kept.isEmpty || kept.last == "---")) { kept.append(line) }
        if kept.last == "---" { kept.removeLast() }
        return kept
    }

    private func save(before: [String], after: [String], name: String) throws {
        guard let directory = artifactsDirectory() else { return }
        try before.joined(separator: "\n").write(to: directory.appending(path: "\(name)-webkit.txt"), atomically: true, encoding: .utf8)
        try after.joined(separator: "\n").write(to: directory.appending(path: "\(name)-loon.txt"), atomically: true, encoding: .utf8)
    }

    private func saveMenu(_ menu: NSMenu, name: String) throws {
        guard let directory = artifactsDirectory() else { return }
        try transcript(menu).joined(separator: "\n").write(to: directory.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
    }

    // MARK: The fixture extension

    private var extensionPages: [WKWebView] = []
    private var pageWindow: NSWindow?

    override func tearDown() async throws {
        extensionPages.forEach { $0.removeFromSuperview() }
        extensionPages.removeAll()
        pageWindow?.close()
        pageWindow = nil
        try await super.tearDown()
    }

    /// Installs the context-menus fixture through Extensions settings and waits for its items.
    private func installContextMenus() async throws -> (ExtensionID, ExtensionsSettingsController) {
        let settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        let installed = await settings.installPackage(at: ExtensionIntegrationTests.fixtures.appending(path: "context-menus", directoryHint: .isDirectory))
        let id = try XCTUnwrap(installed)
        for name in ["contextMenus", "storage", "http://127.0.0.1/*"] {
            try XCTUnwrap(settings.reviewSwitches[name], "review offers \(name)").performClick(nil)
        }
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        try await waitAsync("the fixture's items") { (try? await self.storage(id))?["ready"] as? Bool == true }
        return (id, settings)
    }

    private func waitForClick(_ id: ExtensionID) async throws -> [String: Any] {
        var clicked: [String: Any]?
        try await waitAsync("the extension's onClicked") {
            clicked = (try? await self.storage(id))?["clicked"] as? [String: Any]
            return clicked != nil
        }
        return try XCTUnwrap(clicked)
    }

    private func storage(_ id: ExtensionID) async throws -> [String: Any] {
        let host = try XCTUnwrap(window.context.profile.extensions)
        let context = try XCTUnwrap(host.controller.extensionContexts.first { $0.uniqueIdentifier == id.rawValue })
        let configuration = try XCTUnwrap(context.webViewConfiguration)
        let window = pageWindow ?? NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                                            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        pageWindow = window
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        window.contentView?.addSubview(webView)
        extensionPages.append(webView)
        webView.load(URLRequest(url: context.baseURL.appending(path: "probe.html")))
        try await wait("extension page") { !webView.isLoading && webView.url != nil }
        let json = try await webView.callAsyncJavaScript("return JSON.stringify(await chrome.storage.local.get(null));",
                                                        contentWorld: .page) as? String
        webView.removeFromSuperview()
        extensionPages.removeAll { $0 === webView }
        return (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8)) as? [String: Any]) ?? [:]
    }
}
