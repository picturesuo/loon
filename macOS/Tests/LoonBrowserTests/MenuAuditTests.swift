// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Every menu read the way AppKit shows it, with each kind of window in front. Each part stands for bugs that shipped:
/// an empty File > Profiles while Settings was in front, Leave Split View enabled with no split, a + entry retitled by
/// validation, a menu with one grey row, and a launcher shortcut the menu bar had moved off.
@MainActor
final class MenuAuditTests: ShellTestCase {
    /// Hidden test windows never become key, so `NSApp.target(forAction:to:from:)` cannot be asked. This walks what it
    /// walks with `window` key: the responder chain from the first responder (the window controller follows the window),
    /// the window's delegate, then the application and its delegate.
    func target(for action: Selector, in window: NSWindow, appDelegate: AppDelegate) -> AnyObject? {
        var responder: NSResponder? = window.firstResponder
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        if let delegate = window.delegate, delegate.responds(to: action) { return delegate }
        if NSApp.responds(to: action) { return NSApp }
        return appDelegate.responds(to: action) ? appDelegate : nil
    }

    /// Whether AppKit would enable `item` with `window` key, and the object that decides.
    func validate(_ item: NSMenuItem, in window: NSWindow, appDelegate: AppDelegate) -> (enabled: Bool, target: AnyObject?) {
        guard let action = item.action else { return (item.isEnabled, nil) }
        guard let target = item.target ?? target(for: action, in: window, appDelegate: appDelegate),
              target.responds(to: action) else { return (false, nil) }
        if let validating = target as? NSMenuItemValidation { return (validating.validateMenuItem(item), target) }
        if let validating = target as? NSUserInterfaceValidations { return (validating.validateUserInterfaceItem(item), target) }
        return (true, target)
    }

    /// The item, then every item of its submenu, filled in as AppKit fills a menu that opens.
    func flattened(_ menu: NSMenu) -> [NSMenuItem] {
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.flatMap { item in [item] + (item.submenu.map(flattened) ?? []) }
    }

    func appDelegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        return delegate
    }

    /// Each kind of window that can be in front, opened in this test's browser and named.
    func openEveryKindOfWindow() async throws -> [(name: String, window: NSWindow)] {
        let browserWindow = try XCTUnwrap(window.window)
        let split = browser.openWindow()
        let docs = try await openTab("/split-docs", title: "Project Notes", in: split)
        _ = try await openTab("/split-chat", title: "Team Chat", in: split)
        split.openSplitView(with: docs.nodeID)
        XCTAssertNotNil(split.shownSplit)
        let settings = SettingsWindowController.show(for: browser, pane: .general)
        try performMenu("History", "Show History")
        let history = try XCTUnwrap(browser.historyWindow)
        await history.settled()
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/little")))
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/app"), title: "App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        clickRow(of: app)
        let webApp = try XCTUnwrap(browser.appWindows[app])
        return [("browser window", browserWindow), ("browser window with a split", try XCTUnwrap(split.window)),
                ("Settings", try XCTUnwrap(settings.window)), ("History", try XCTUnwrap(history.window)),
                ("little window", try XCTUnwrap(little.window)), ("web app window", try XCTUnwrap(webApp.window))]
    }

    /// f6295e0: File > Profiles and Tabs > Split With Open Tab opened empty while Settings was in front. No test window
    /// is key, as when Settings or another window that is not a browser window is.
    func testEveryMenuBarMenuHasItemsWhileNoBrowserWindowIsKey() async throws {
        _ = try await openEveryKindOfWindow()
        XCTAssertFalse(NSApp.keyWindow?.windowController is BrowserWindowController)
        let menus = MainMenu.make()
        for item in flattened(menus) {
            // macOS fills Services, and a Mac with no services installed leaves it empty. Matched by title because
            // NSApp.servicesMenu need not hand back the menu MainMenu gave it.
            guard let submenu = item.submenu, submenu !== NSApp.servicesMenu, item.title != "Services" else { continue }
            submenu.update()
            XCTAssertGreaterThan(submenu.numberOfItems, 0, "\(item.title) opens with items")
        }
    }

    /// 38542c6: Leave Split View fell through validation's catch-all, so it stayed enabled with no split. Every menu
    /// bar item, and every item of the menus the sidebar's rows build, has a case in the validation of the window
    /// controller (or app delegate) it reaches.
    func testEveryMenuItemHasACaseInTheValidationOfTheObjectItReaches() async throws {
        let delegate = appDelegate()
        let fronts = try await openEveryKindOfWindow()
        let menuBar = flattened(MainMenu.make())
        for (name, front) in fronts {
            var items = menuBar
            if let browserWindow = front.windowController as? BrowserWindowController {
                items += browserWindow.tabOrder.flatMap { browserWindow.contextMenuItems(for: $0) }
            }
            for item in items {
                guard let action = item.action,
                      let decider = validate(item, in: front, appDelegate: delegate).target as? MenuDeciding else { continue }
                XCTAssertNotNil(decider.menuDecision(item),
                                "with the \(name) in front, \(item.title) (\(action)) has no case in \(type(of: decider))")
            }
        }
    }

    /// bc26e9d: the site controls button opened a menu whose only row was grey. 3431b80: validation retitled the + menu's
    /// New Split. Each menu a button or row builds offers something, and validation keeps each title it was built with.
    func testEveryButtonAndRowMenuOffersSomethingAndKeepsItsTitles() async throws {
        let delegate = appDelegate()
        let fronts = try await openEveryKindOfWindow()
        for (name, front) in fronts {
            var menus: [(String, [NSMenuItem])] = []
            if let browserWindow = front.windowController as? BrowserWindowController {
                let bar = browserWindow.sidebar.spaceBar
                let panel = CreationPanel(entries: bar.creationEntries(), browser: browserWindow, accent: .controlAccentColor)
                menus.append(("the + menu", panel.entries.map(panel.menuItem(for:))))
                for id in browserWindow.tabOrder {
                    menus.append(("the menu of row \(browserWindow.state.nodes[id]?.url?.path() ?? "")",
                                  browserWindow.contextMenuItems(for: id)))
                }
            }
            if let little = front.windowController as? LittleWindowController {
                menus.append(("Open in Other Space", little.spaceMenu().items))
            }
            // The address field at rest, which a secondary click and the site controls button once opened.
            if let field = front.contentView.flatMap(addressField(in:)),
               let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: front.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1),
               let menu = field.menu(for: event) {
                menus.append(("the address field's menu", menu.items))
            }
            for (menuName, items) in menus {
                var enabled = 0
                for item in items where !item.isSeparatorItem {
                    let built = item.title
                    if validate(item, in: front, appDelegate: delegate).enabled { enabled += 1 }
                    XCTAssertEqual(item.title, built, "with the \(name) in front, validation retitled an item of \(menuName)")
                }
                XCTAssertGreaterThan(enabled, 0, "with the \(name) in front, \(menuName) offers an item that can be chosen")
            }
        }
    }

    /// The sidebar looks review found two separators in a row in a favorite's menu, whose Move to Space group is empty
    /// with one profile. No row's menu, of any kind of row or section, starts or ends with a separator or has two in a row.
    func testNoRowMenuHasASeparatorAtAnEndOrTwoInARow() async throws {
        let profile = window.profileID
        let favorite = NodeID(), kept = NodeID(), folder = NodeID(), inFolder = NodeID(), app = NodeID()
        try browser.tryPerform([
            .openTab(id: favorite, url: server.url("/page/mail"), title: "Mail", at: Location(.favorites(profile))),
            .openTab(id: kept, url: server.url("/page/notes"), title: "Notes", at: Location(.kept(profile))),
            .createFolder(id: folder, title: "Research", at: Location(.kept(profile))),
            .openTab(id: inFolder, url: server.url("/page/field"), title: "Field notes", at: Location(.kept(profile), parent: folder)),
            .addWebApp(id: app, url: server.url("/page/app"), title: "Tracker", displayMode: .tab, at: Location(.kept(profile))),
        ])
        let open = try await openTab("/page/open", title: "Page open")
        // A live favorite also offers Mute Tab and the split entries, as the review's did.
        window.select(node: favorite)
        try await wait("the favorite's page to load") { self.browser.liveTabs[favorite]?.hasPageView == true }
        var menus: [(String, [NSMenuItem])] = [favorite, kept, folder, inFolder, app, open.nodeID].map { id in
            ("the menu of \(browser.state.nodes[id]?.title ?? "")", window.contextMenuItems(for: id))
        }
        for section in [SidebarItem.Section.favorites, .kept, .temporary] {
            menus.append(("the \(section) section's menu", window.contextMenuItems(for: section)))
        }
        menus.append(("the menu below the rows", window.contextMenuItems(for: nil)))
        menus.append(("the menu of two chosen rows", window.contextMenuItems(forChosen: [kept, inFolder])))
        for (name, items) in menus where !items.isEmpty {
            XCTAssertFalse(items.first!.isSeparatorItem, "\(name) starts with a separator")
            XCTAssertFalse(items.last!.isSeparatorItem, "\(name) ends with a separator")
            for (a, b) in zip(items, items.dropFirst()) {
                XCTAssertFalse(a.isSeparatorItem && b.isSeparatorItem,
                               "\(name) has two separators in a row: \(items.map { $0.isSeparatorItem ? "—" : $0.title })")
            }
        }
    }

    func addressField(in view: NSView) -> AddressField? {
        if let field = view as? AddressField { return field }
        return view.subviews.lazy.compactMap(addressField(in:)).first
    }

    /// 255883a: the launcher showed ⌥⌘N for New Folder after the menu bar moved it to ⌃⌥⌘N. Each command shows the key of
    /// the menu bar item that does the same, and no key where that item has none.
    func testEachLauncherCommandShowsTheKeyOfItsMenuBarItem() throws {
        let items = flattened(MainMenu.make()).filter { !$0.isHidden }
        for command in LauncherCommand.allCases {
            guard let action = command.menuAction else {
                XCTAssertNil(command.shortcut, "\(command.title) has no menu bar item to take a key from")
                continue
            }
            let item = try XCTUnwrap(items.first { $0.action == action }, "\(command.title) has a menu bar item")
            XCTAssertEqual(command.shortcut, Self.shownKey(of: item), "\(command.title) shows the key of \(item.title)")
        }
    }

    /// A menu item's key as a US keyboard types it, in Apple's order for modifier symbols: Control, Option, Shift, Command.
    static func shownKey(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        var key = item.keyEquivalent
        var modifiers = item.keyEquivalentModifierMask
        if key != key.lowercased() { modifiers.insert(.shift) }
        if key == "+" { key = "="; modifiers.insert(.shift) }
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key.uppercased()
    }
}
