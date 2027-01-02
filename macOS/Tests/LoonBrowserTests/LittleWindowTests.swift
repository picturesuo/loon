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

    /// Clearing Site suggestions takes back a site completed in a little window's field, as in a browser window's, so
    /// the field reads what was typed and Return cannot open a forgotten site.
    func testClearingSiteSuggestionsTakesBackALittleWindowsCompletion() async throws {
        let port = try XCTUnwrap(server.base.port)
        let shown = try XCTUnwrap(window.selectedTab)
        window.navigate(to: URL(string: "http://localhost:\(port)/page/one")!)
        try await waitForLoad(shown, title: "Page one")
        delegate().application(NSApp, open: [server.url("/page/handed")])
        let little = try onlyLittleWindow()
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page handed")
        let field = little.addressField
        XCTAssertTrue(try XCTUnwrap(little.window).makeFirstResponder(field.textField))
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("loc", replacementRange: editor.selectedRange())
        XCTAssertEqual(field.stringValue, "localhost:\(port)", "the visited site completes")
        try await clearSiteSuggestions()
        XCTAssertEqual(field.stringValue, "loc", "the completion is taken back")
        XCTAssertNil(field.completedSite)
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
        XCTAssertEqual(little.openInSpacePlate.openButton.title, "Open in \(window.space.name)")
        try await saveLittleWindowScreenshot(little, "little-window")
        try await saveScreenshot("little-window-row-in-sidebar")
    }

    /// The close, minimize and zoom buttons sat 6 pt above Back, Forward and the address field here, and 3 pt above
    /// them in a web app's window. They share one center line in both, and stay on it when AppKit lays the title bar
    /// out again: after a resize, a title change and full screen, whose own title bar is left to macOS.
    func testTheWindowButtonsShareTheBarsCenterLineHereAndInAWebAppsWindow() throws {
        delegate().newLittleWindow(nil)
        let little = try onlyLittleWindow()
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/app"), title: "App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        clickRow(of: app)
        let webApp = try XCTUnwrap(browser.appWindows[app])

        for (controller, beside) in [(little, [little.addressField]), (webApp, [])] as [(PageWindowController, [NSView])] {
            let nsWindow = try XCTUnwrap(controller.window)
            let name = "\(type(of: controller))"
            let root = try XCTUnwrap(nsWindow.contentView)
            let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
            func lines(_ views: [NSView]) -> [CGFloat] {
                views.map { root.bounds.maxY - $0.convert($0.bounds, to: root).midY }
            }
            func assertOneLine(_ moment: String, line: UInt = #line) {
                let bar = lines([controller.backButton, controller.forwardButton] + beside)
                XCTAssertEqual(Set(lines(lights) + bar).count, 1, "\(name) \(moment): \(lines(lights)) beside \(bar)", line: line)
            }
            root.layoutSubtreeIfNeeded()
            assertOneLine("as it opens")
            // Each is drawn as a 12 pt circle; a click at its top, middle or bottom reaches it.
            for light in lights {
                let middle = light.convert(NSPoint(x: light.bounds.midX, y: light.bounds.midY), to: root)
                for offset in [-5.5, 0, 5.5] {
                    let hit = root.superview?.hitTest(NSPoint(x: middle.x, y: middle.y + offset))
                    XCTAssertTrue(hit === light, "\(name): a click \(offset) pt from \(middle) reaches \(String(describing: hit))")
                }
            }

            nsWindow.setContentSize(NSSize(width: root.bounds.width - 40, height: root.bounds.height - 30))
            root.layoutSubtreeIfNeeded()
            assertOneLine("after a resize")
            nsWindow.title = "Another page"
            assertOneLine("right after a title change")

            nsWindow.delegate?.windowWillEnterFullScreen?(Notification(name: NSWindow.willEnterFullScreenNotification, object: nsWindow))
            nsWindow.title = "A page in full screen"
            root.layoutSubtreeIfNeeded()
            XCTAssertNotEqual(lines([lights[0]]), lines([controller.backButton]), "\(name): macOS lays out full screen's title bar")
            nsWindow.delegate?.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
            assertOneLine("back from full screen")
        }
    }

    // "copy link buttons doesn't show that you copied the URL": here the button that was clicked shows it.
    func testCopyLinkCopiesTheAddressAndShowsItOnTheButton() async throws {
        let url = server.url("/page/handed")
        delegate().application(NSApp, open: [url])
        let little = try onlyLittleWindow()
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page handed")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        little.addressField.pasteboard = pasteboard

        little.copyLinkButton.performClick(nil)
        XCTAssertTrue(showsCopied(little.copyLinkButton), "a checkmark says the address was copied")
        XCTAssertFalse(showsCopied(little.addressField.copyButton), "and only on the button clicked")
        try await saveLittleWindowScreenshot(little, "little-window-copied")
        XCTAssertEqual(pasteboard.string(forType: .string), url.absoluteString)
        try await wait("the link icon to come back") { !self.showsCopied(little.copyLinkButton) }
        XCTAssertEqual(little.copyLinkButton.image?.accessibilityDescription, "Copy Link")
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

    /// Down to its minimum width the bar keeps every control inside the window. The address field gives up its room
    /// first, then Open in <space> its shortcut, then the end of a long space name; widening brings them back.
    func testANarrowLittleWindowKeepsItsBarInside() async throws {
        delegate().application(NSApp, open: [server.url("/page/narrow")])
        let little = try onlyLittleWindow()
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page narrow")
        let nsWindow = try XCTUnwrap(little.window)
        let root = try XCTUnwrap(nsWindow.contentView)
        let plate = little.openInSpacePlate, button = plate.openButton

        for (name, fitsAtMinimum) in [("Space 3", true), ("Research and Reading", false)] {
            try browser.tryPerform([.renameSpace(window.spaceID, name: name)])
            XCTAssertEqual(button.title, "Open in \(name)")
            for width in Array(stride(from: 900.0, through: 480, by: -7)) + [480, 900] {
                let context = "\(name) at \(width)"
                nsWindow.setContentSize(NSSize(width: width, height: 400))
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(little.bar.frame.width, width, accuracy: 0.5, "the bar is as wide as the window: \(context)")
                let shown = plate.convert(plate.plate, to: little.bar)
                XCTAssertEqual(shown.maxX, width - 10, accuracy: 0.5, context)
                XCTAssertGreaterThanOrEqual(shown.minX, little.copyLinkButton.frame.maxX + 8 - 0.5, context)
                XCTAssertEqual(shown.height, little.addressField.frame.height, "as tall as the address field: \(context)")
                XCTAssertGreaterThanOrEqual(little.addressField.frame.width, 120 - 0.5, context)
                if !button.showsShortcut {
                    XCTAssertEqual(little.addressField.frame.width, 120, accuracy: 0.5, "the address field gave way first: \(context)")
                }
                let wholeName = button.frame.width >= button.width(showingShortcut: false)
                XCTAssertTrue(wholeName || !button.showsShortcut, "the shortcut goes before the name is cut: \(context)")
                if width == 900 {
                    XCTAssertTrue(button.showsShortcut, context)
                    if fitsAtMinimum { XCTAssertEqual(little.addressField.frame.width, 460, accuracy: 0.5, context) }
                }
                if width == 480 {
                    XCTAssertFalse(button.showsShortcut, context)
                    XCTAssertEqual(wholeName, fitsAtMinimum, context)
                }
            }
            nsWindow.setContentSize(NSSize(width: 480, height: 400))
            try await saveLittleWindowScreenshot(little, "little-window-narrow-\(name)")
        }
    }

    // "Command-O, Option-Command-O and Option-click keep working", and the arrow opens the same menu.
    func testThePlatesHalvesOpenThePageAndTheListOfSpaces() async throws {
        delegate().application(NSApp, open: [server.url("/page/plate")])
        let little = try onlyLittleWindow()
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page plate")
        let root = try XCTUnwrap(little.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let plate = little.openInSpacePlate
        func hit(_ x: CGFloat) -> NSView? {
            root.hitTest(root.superview!.convert(NSPoint(x: x, y: plate.plate.midY), from: plate))
        }
        XCTAssertEqual(hit(plate.plate.minX + 3)?.identifier?.rawValue, "little.openInSpace")
        XCTAssertEqual(hit(plate.otherSpacesButton.frame.minX - 3)?.identifier?.rawValue, "little.openInSpace", "the shortcut is part of the button")
        let arrow = try XCTUnwrap(hit(plate.plate.maxX - 3) as? NSButton)
        XCTAssertEqual(arrow.accessibilityLabel(), "Open in Other Space")
        XCTAssertTrue(arrow.target === little)
        XCTAssertEqual(arrow.action, #selector(LittleWindowController.chooseSpace(_:)))

        plate.openButton.performClick(nil)
        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertTrue(window.selectedTab === tab)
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

        let tick = SettingsWindowController.show(for: browser, pane: .general).general.littleWindowSwitch
        XCTAssertEqual(tick.state, .on)
        tick.performClick(nil)
        XCTAssertFalse(browser.opensLinksInLittleWindow, "Settings > General turns little windows for links off")
        XCTAssertEqual(tick.state, .off)
    }
}
