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

/// The link menu item brief: right-clicking a link in a page offers Open Link in New Tab, in a Background Tab, in
/// Split View and in Peek, as a tab browser should, in place of WebKit's Open Link in New Window; the link comes from
/// Loon's own script world; and extensions' right-click items appear and work.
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
        XCTAssertEqual(transcript(proposed), before)
    }

    // MARK: The places

    func testARightClickedLinkOffersTabsSplitViewAndPeekInPlaceOfANewWindow() async throws {
        let tab = try await openTab("/context-menu", title: "Context Menu")
        let (menu, event) = try await rightClickMenu(on: "link", in: tab)
        let before = transcript(menu)
        try pageView(tab).willOpenMenu(menu, with: event)
        let after = transcript(menu)
        try save(before: before, after: after, name: "link-menu")

        let titles = menu.items.map(\.title)
        XCTAssertFalse(titles.contains("Open Link in New Window"), after.joined(separator: "\n"))
        XCTAssertFalse(menu.items.contains { $0.identifier == PageContextMenu.openLinkInNewWindow })
        let first = try XCTUnwrap(titles.firstIndex(of: "Open Link in New Tab"), after.joined(separator: "\n"))
        XCTAssertEqual(Array(titles[first..<first + 4]), ["Open Link in New Tab", "Open Link in Background Tab",
                                                         "Open Link in Split View", "Open Link in Peek"])
        // The places stand where WebKit's item stood; the rest of WebKit's menu is as it was.
        let replaced = try XCTUnwrap(before.firstIndex(of: "Open Link in New Window"))
        XCTAssertEqual(first, replaced)
        var expected = before
        expected.replaceSubrange(replaced...replaced, with: Array(titles[first..<first + 4]))
        XCTAssertEqual(after, expected)
    }

    func testEachPlaceOpensTheLinkInThisSpaceAndProfile() async throws {
        let source = try await openTab("/context-menu", title: "Context Menu")
        let linked = server.url("/page/linked")

        // Background Tab: a new tab in this space and profile, the page staying in front.
        var opened = try await choose("Open Link in Background Tab", on: "link", in: source)
        XCTAssertTrue(window.selectedTab === source)
        assertOpened(opened, linked, beside: source)

        // New Tab: a new tab in this space and profile, in front.
        opened = try await choose("Open Link in New Tab", on: "link", in: source)
        XCTAssertEqual(window.selectedTab?.nodeID, opened)
        assertOpened(opened, linked, beside: source)
        try await waitForLoad(try XCTUnwrap(window.selectedTab), title: "Page linked")

        // Split View: the link beside the page.
        clickRow(of: source)
        XCTAssertTrue(window.selectedTab === source)
        opened = try await choose("Open Link in Split View", on: "link", in: source)
        try await wait("a split") { self.window.shownSplit?.members.count == 2 }
        XCTAssertEqual(window.shownSplit?.members, [source.nodeID, opened])
        assertOpened(opened, linked, beside: source)

        // Peek: the link over the page, and the Peek's own page offers only tabs.
        let menu = try await openedMenu(on: "link", in: source)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Open Link in Peek" }))
        try await wait("a Peek of the link") {
            self.window.linkPeek?.tab.map { !$0.isLoading && $0.title == "Page linked" } ?? false
        }
        let peek = try XCTUnwrap(window.linkPeek?.tab)
        XCTAssertEqual(peek.url, linked)
        XCTAssertEqual(peek.context.profile.id, source.context.profile.id)
        XCTAssertEqual(try pageView(peek).linkMenuPlaces?(), [.newTab, .backgroundTab])
        window.linkPeek?.close(remembering: false)
    }

    /// The brief: the link comes from a listener in Loon's own script world, not the page's, so the page cannot make
    /// the menu open another link.
    func testThePageCannotChooseTheLinkTheMenuOpens() async throws {
        let tab = try await openTab("/context-menu-spoof", title: "Context Menu Spoof")
        let spoofed = try await js("return document.getElementById('link').href", in: tab) as? String
        XCTAssertEqual(spoofed, server.url("/page/elsewhere").absoluteString, "the page's world sees the rewritten href")
        let opened = try await choose("Open Link in Background Tab", on: "link", in: tab)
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
        XCTAssertEqual(transcript(copy), before, "a menu after the close offers no link")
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
        try await settle(settings)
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
        try await settle(settings)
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
        try await settle(settings)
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

    /// Right-clicks the link, chooses `title` from the menu as Loon offers it, and returns the tab it opened.
    private func choose(_ title: String, on elementID: String, in tab: BrowserTab) async throws -> NodeID {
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
            try XCTUnwrap(settings.reviewCheckboxes[name], "review offers \(name)").performClick(nil)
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

    /// Closes an Extensions settings window and lets its last refresh finish (see KnownDefectTests).
    private func settle(_ settings: ExtensionsSettingsController) async throws {
        ExtensionsSettingsController.forget(browser)
        try await Task.sleep(for: .milliseconds(300))
        await settings.refreshTask?.value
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
