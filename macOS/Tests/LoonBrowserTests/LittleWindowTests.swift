// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The little window, as in Arc's Little Arc: a link another app hands over opens in a small window with no sidebar,
/// as a temporary tab of the most recently used space, and moves into a browser window as the same live page.
@MainActor
final class LittleWindowTests: ShellTestCase {
    func delegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        return delegate
    }

    /// Saves the little window as it would draw: its chrome offscreen, with WebKit's snapshot of the page in place.
    func saveLittleWindowScreenshot(_ little: LittleWindowController, _ name: String) async throws {
        guard let directory = artifactsDirectory() else { return }
        let window = try XCTUnwrap(little.window)
        let root = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        bitmap.size = root.bounds.size
        root.cacheDisplay(in: root.bounds, to: bitmap)
        if let webView = little.tab?.webView, webView.window === window {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            let page = try await webView.takeSnapshot(configuration: configuration)
            var rect = webView.convert(webView.bounds, to: root)
            if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            page.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(name).png"))
    }

    /// The one little window open, after a link arrived.
    func onlyLittleWindow(file: StaticString = #filePath, line: UInt = #line) throws -> LittleWindowController {
        XCTAssertEqual(browser.littleWindows.count, 1, file: file, line: line)
        return try XCTUnwrap(browser.littleWindows.values.first, file: file, line: line)
    }

    func testLinkFromAnotherAppOpensOneLittleWindowWithANewTemporaryTab() async throws {
        XCTAssertTrue(browser.opensLinksInLittleWindow, "on by default, as in Arc")
        let shown = try await openTabAlone("/page/shown", title: "Page shown")
        let before = temporaryNodes.map(\.id)
        let url = server.url("/page/handed")

        delegate().application(NSApp, open: [url])

        let little = try onlyLittleWindow()
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page handed")
        XCTAssertEqual(temporaryNodes.map(\.id), [little.nodeID] + before, "one new temporary tab, at the top of Tabs")
        XCTAssertEqual(temporaryNodes.first?.url, url)
        XCTAssertEqual(little.spaceID, browser.state.selectedSpaceID, "in the most recently used space")
        XCTAssertEqual(browser.windows.count, 1, "no browser window opens")
        XCTAssertTrue(window.selectedTab === shown, "the browser window keeps its page")
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: little.nodeID), 0, "the page is listed in the space's sidebar")
        let frame = try XCTUnwrap(little.window?.frame)
        XCTAssertEqual(frame.size, NSSize(width: 900, height: 640))
        XCTAssertEqual(little.window?.frameAutosaveName, "", "the frame is not saved")
        XCTAssertEqual(little.addressField.display.site, "127.0.0.1:\(server.base.port!)")
        XCTAssertEqual(little.openInSpaceButton.title, "Open in \(window.space.name)")
        try await saveLittleWindowScreenshot(little, "little-window")
        try await saveScreenshot("little-window-row-in-sidebar")
    }

    func testTheSameLinkWhileItsWindowIsOpenGivesOneWindow() async throws {
        let url = server.url("/page/twice")
        delegate().application(NSApp, open: [url])
        let first = try onlyLittleWindow()
        let count = temporaryNodes.count
        delegate().application(NSApp, open: [url])
        XCTAssertTrue(try onlyLittleWindow() === first)
        XCTAssertEqual(temporaryNodes.count, count, "no second tab")

        delegate().application(NSApp, open: [server.url("/page/other")])
        XCTAssertEqual(browser.littleWindows.count, 2, "another link gets its own window")
    }

    func testWithTheTickOffLinksOpenAsTabsAndTheChoiceSurvivesARelaunch() async throws {
        browser.setOpensLinksInLittleWindow(false)
        try relaunch()
        XCTAssertFalse(browser.opensLinksInLittleWindow)
        let url = server.url("/page/as-tab")
        delegate().application(NSApp, open: [url])
        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertEqual(window.selectedTab.flatMap { browser.state.nodes[$0.nodeID]?.url }, url, "a new tab in the front window")
        try await waitForLoad(try XCTUnwrap(window.selectedTab))
        try await saveScreenshot("links-as-tab")
    }

    func testOpenInSpaceShowsTheSameLivePageInTheBrowserWindowAndClosesTheLittleWindow() async throws {
        delegate().application(NSApp, open: [server.url("/page/moved")])
        let little = try onlyLittleWindow()
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page moved")
        let webView = try XCTUnwrap(tab.webView)
        try await js("window.__mark = 'kept'", in: tab)

        little.openInSpace(nil)

        XCTAssertTrue(browser.littleWindows.isEmpty, "the little window closed")
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(tab.webView === webView, "the same web view, not a reload")
        let mark = try await js("return window.__mark", in: tab) as? String
        XCTAssertEqual(mark, "kept")
        XCTAssertNotNil(browser.state.nodes[tab.nodeID], "the tab stays, not archived")
        XCTAssertTrue(browser.state.archiveEntries(in: window.profileID).isEmpty)
    }

    func testClickingItsRowInTheSidebarMovesThePageThere() async throws {
        delegate().application(NSApp, open: [server.url("/page/row")])
        let little = try onlyLittleWindow()
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page row")
        let webView = tab.webView
        clickRow(of: tab)
        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(tab.webView === webView)
    }

    func testOptionCommandOAsksWhichSpaceAndMovesThePageThere() async throws {
        let home = window.spaceID
        let page = try await openTabAlone("/page/home", title: "Page home")
        let other = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Reading"))
        window.show(space: home)
        window.select(node: page.nodeID)
        XCTAssertEqual(browser.state.selectedSpaceID, home)
        delegate().application(NSApp, open: [server.url("/page/chosen")])
        let little = try onlyLittleWindow()
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page chosen")
        let webView = tab.webView

        let menu = little.spaceMenu()
        XCTAssertEqual(menu.items.map(\.title), browser.state.spaces(in: window.profileID).map(\.name))
        XCTAssertEqual(menu.items.first { $0.state == .on }?.representedObject as? SpaceID, home, "its own space is ticked")
        let reading = try XCTUnwrap(menu.items.first { $0.representedObject as? SpaceID == other })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(reading.action), to: reading.target, from: reading))

        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertEqual(browser.state.children(of: .temporary(other)).first?.id, tab.nodeID, "at the top of that space's Tabs")
        XCTAssertEqual(window.spaceID, other)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertTrue(tab.webView === webView)
    }

    func testClosingArchivesTheTabAndReopenClosedTabBringsItBack() async throws {
        let url = server.url("/page/closed")
        delegate().application(NSApp, open: [url])
        let little = try onlyLittleWindow()
        let id = little.nodeID
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page closed")

        little.window?.performClose(nil)

        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertNil(browser.state.nodes[id])
        XCTAssertNil(browser.liveTabs[id], "its page is released")
        XCTAssertEqual(browser.state.archiveEntries(in: window.profileID).first?.id, id, "archived like any temporary tab")
        XCTAssertEqual(browser.state.archiveEntries(in: window.profileID).first?.url, url)

        // ⇧⌘T in a little window brings it back in one.
        delegate().application(NSApp, open: [server.url("/page/next")])
        try onlyLittleWindow().reopenClosedTab(nil)
        let reopened = try XCTUnwrap(browser.littleWindows[id])
        XCTAssertEqual(browser.state.nodes[id]?.url, url)
        try await waitForLoad(try XCTUnwrap(reopened.tab), title: "Page closed")

        // Closed again, ⇧⌘T in the browser window brings it back there.
        reopened.window?.performClose(nil)
        window.reopenClosedTab()
        XCTAssertEqual(window.selectedNodeID, id)
        XCTAssertEqual(browser.state.nodes[id]?.url, url)
    }

    func testNewLittleWindowIsEmptyWithTheAddressFieldReady() async throws {
        let before = temporaryNodes.count
        delegate().newLittleWindow(nil)
        let little = try onlyLittleWindow()
        XCTAssertEqual(temporaryNodes.count, before + 1)
        let field = little.addressField
        XCTAssertTrue(field.isEditing, "the address field has the keyboard")

        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.insertText(server.url("/page/typed").absoluteString, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page typed")
        XCTAssertEqual(browser.state.nodes[little.nodeID]?.url, server.url("/page/typed"))
    }

    func testAnEmptyLittleWindowClosedUntouchedLeavesNoArchiveEntry() throws {
        let before = temporaryNodes.map(\.id)
        delegate().newLittleWindow(nil)
        try onlyLittleWindow().window?.performClose(nil)
        XCTAssertEqual(temporaryNodes.map(\.id), before)
        XCTAssertTrue(browser.state.archiveEntries(in: window.profileID).isEmpty)
    }

    func testOptionCommandClickOpensTheLinkInALittleWindow() async throws {
        let page = try await openTabAlone("/download-link", title: "Download Link")
        try await js("document.getElementById('dl').href = '/page/clicked'", in: page)
        try await click(elementID: "dl", in: page, modifiers: [.command, .option])
        try await wait("little window") { self.browser.littleWindows.count == 1 }
        let little = try onlyLittleWindow()
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page clicked")
        XCTAssertTrue(window.selectedTab === page)
        XCTAssertEqual(page.url, server.url("/download-link"), "the page clicked in stays where it was")
    }

    func testMenusOfferTheLittleWindowAndMoveNewFolder() throws {
        let menu = MainMenu.make()
        let file = try XCTUnwrap(menu.item(withTitle: "File")?.submenu)
        let little = try XCTUnwrap(file.item(withTitle: "New Little Window"))
        XCTAssertEqual(little.keyEquivalent, "n")
        XCTAssertEqual(little.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(little.action, #selector(AppDelegate.newLittleWindow(_:)))
        let folder = try XCTUnwrap(file.item(withTitle: "New Folder"))
        XCTAssertEqual(folder.keyEquivalent, "n")
        XCTAssertEqual(folder.keyEquivalentModifierMask, [.control, .option, .command])
        let open = try XCTUnwrap(file.item(withTitle: "Open in Space"))
        XCTAssertEqual(open.keyEquivalent, "o")
        XCTAssertEqual(open.keyEquivalentModifierMask, [.command])
        let choose = try XCTUnwrap(file.item(withTitle: "Open in Other Space…"))
        XCTAssertEqual(choose.keyEquivalentModifierMask, [.command, .option])

        let links = try XCTUnwrap(menu.item(withTitle: "Loon")?.submenu?.item(withTitle: "Links")?.submenu)
        let tick = try XCTUnwrap(links.item(withTitle: "Open Links from Other Apps in a Little Window"))
        let delegate = delegate()
        XCTAssertTrue(delegate.validateMenuItem(tick))
        XCTAssertEqual(tick.state, .on)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tick.action), to: delegate, from: tick))
        XCTAssertFalse(browser.opensLinksInLittleWindow)
        XCTAssertTrue(delegate.validateMenuItem(tick))
        XCTAssertEqual(tick.state, .off)
    }
}
