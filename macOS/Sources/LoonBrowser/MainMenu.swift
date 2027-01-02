// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The menu bar. Every command has a menu item, so every pointer action has a keyboard path.
@MainActor
enum MainMenu {
    static func make(appIcon: AppIconController = .shared) -> NSMenu {
        let main = NSMenu()
        let services = submenu("Services", [])
        NSApp.servicesMenu = services.submenu

        // About shows the icon the app shows now, so the icon's owner opens it.
        let about = item("About Loon", #selector(AppIconController.showAboutPanel(_:)))
        about.target = appIcon
        main.addItem(submenu("Loon", [
            about,
            appIcon.makeMenuItem(),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))),
            item("Make Loon the Default Browser…", #selector(AppDelegate.makeDefaultBrowser(_:))),
            .separator(),
            services,
            .separator(),
            item("Hide Loon", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Loon", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(submenu("File", [
            item("New Tab", #selector(BrowserWindowController.newTab(_:)), .newTab),
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n"),
            item("New Little Window", #selector(AppDelegate.newLittleWindow(_:)), "n", [.command, .option]),
            item("New Private Window", #selector(BrowserWindowController.newPrivateWindow(_:)), "n", [.command, .shift]),
            item("New Folder", #selector(BrowserWindowController.newFolder(_:)), .newFolder),
            item("New Web App…", #selector(BrowserWindowController.newWebApp(_:))),
            item("New Space", #selector(BrowserWindowController.newSpace(_:)), .newSpace),
            windowSubmenu("Profiles", .profiles),
            .separator(),
            item("Open Location…", #selector(BrowserWindowController.openLocation(_:)), "l"),
            // A little window's page, shown in a browser window.
            item("Open in Space", #selector(LittleWindowController.openInSpace(_:)), "o"),
            item("Open in Other Space…", #selector(LittleWindowController.chooseSpace(_:)), "o", [.command, .option]),
            item("Search Tabs and Spaces…", #selector(BrowserWindowController.showCommandBar(_:)), "a", [.command, .shift]),
            .separator(),
            item("Import from Arc", #selector(BrowserWindowController.importArcFolder(_:))),
            item("Import Arc Export File…", #selector(BrowserWindowController.importFromArc(_:))),
            item("Import Bookmarks…", #selector(BrowserWindowController.importBookmarks(_:))),
            item("Capture Page", #selector(BrowserWindowController.capturePage(_:)), "2", [.command, .shift]),
            hidden(item("Capture Page", #selector(BrowserWindowController.capturePage(_:)), "s", [.command, .shift])),
            item("Share…", #selector(BrowserWindowController.sharePage(_:))),
            item("Print…", #selector(BrowserWindowController.printPage(_:)), "p"),
            .separator(),
            // ⌘O belongs to a little window's Open in Space, which the menu bar matches first even where it is
            // disabled; an open Peek takes ⌘O itself before the menu bar sees it (LinkPeekView).
            item("Open Peek as Tab", #selector(BrowserWindowController.openPeekAsTab(_:))),
            item("Open Peek in Split View", #selector(BrowserWindowController.openPeekInSplitView(_:))),
            .separator(),
            item("Reopen Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "t", [.command, .shift]),
            item("Close Tab", #selector(BrowserWindowController.closeTab(_:)), "w"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ]))

        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Copy Link", #selector(BrowserWindowController.copyLink(_:)), "c", [.command, .shift]),
            item("Copy Link as Markdown", #selector(BrowserWindowController.copyLinkAsMarkdown(_:)), "c", [.command, .option, .shift]),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            item("Paste as New Tab", #selector(BrowserWindowController.pasteAsNewTab(_:)), "v", [.command, .option]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            submenu("Find", [
                item("Find…", #selector(BrowserWindowController.findInPage(_:)), "f"),
                item("Find Next", #selector(BrowserWindowController.findNextMatch(_:)), "g"),
                item("Find Previous", #selector(BrowserWindowController.findPreviousMatch(_:)), "g", [.command, .shift]),
            ]),
        ]))

        main.addItem(submenu("View", [
            item("Reload Page", #selector(BrowserWindowController.reloadPage(_:)), "r"),
            item("Stop", #selector(BrowserWindowController.stopLoading(_:)), "."),
            .separator(),
            item("Actual Size", #selector(BrowserWindowController.actualSizePage(_:)), "0"),
            item("Zoom In", #selector(BrowserWindowController.zoomInPage(_:)), "+"),
            // ⌘= without Shift, as in other Mac browsers; "+" alone needs Shift on many layouts.
            hidden(item("Zoom In", #selector(BrowserWindowController.zoomInPage(_:)), "=")),
            item("Zoom Out", #selector(BrowserWindowController.zoomOutPage(_:)), "-"),
            .separator(),
            item("Block Ads and Trackers", #selector(BrowserWindowController.toggleContentBlocking(_:))),
            .separator(),
            item("Focus Sidebar", #selector(BrowserWindowController.focusSidebar(_:)), "s", [.command, .option]),
            hidden(item("Focus Sidebar", #selector(BrowserWindowController.focusSidebar(_:)), " ", [.control])),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s"),
            hidden(item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])),
            item("Show File Library", #selector(BrowserWindowController.toggleLibrary(_:)), "l", [.command, .option]),
            item("Show Downloads", #selector(BrowserWindowController.showDownloads(_:)), "j", [.command, .shift]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        main.addItem(submenu("History", [
            item("Back", #selector(BrowserWindowController.goBack(_:)), "["),
            item("Forward", #selector(BrowserWindowController.goForward(_:)), "]"),
            .separator(),
            item("Show History", #selector(BrowserWindowController.showHistory(_:)), "y"),
            item("Show Library", #selector(BrowserWindowController.showLibrary(_:)), "l", [.command, .shift]),
            .separator(),
            // One item clears everything a profile keeps, by time range: history, site data, cached files, archived
            // tabs and site suggestions; the History window keeps its own Clear History… button.
            item("Clear Browsing Data…", #selector(BrowserWindowController.clearBrowsingData(_:)),
                 String(Character(UnicodeScalar(NSBackspaceCharacter)!)), [.command, .shift]),
        ]))

        // Arc's keys win where Arc and Loon differ: ⌥⌘ with an arrow walks tabs and spaces, and Loon's own
        // moves of a sidebar item take ⌃⌥⌘ with the same arrow.
        var tabItems: [NSMenuItem] = [
            item("Select Next Tab", #selector(BrowserWindowController.selectNextTab(_:)), down, [.command, .option]),
            item("Select Previous Tab", #selector(BrowserWindowController.selectPreviousTab(_:)), up, [.command, .option]),
            // As in Arc, ⌃⇥ goes back through the tabs shown most recently; the window takes these keys before the
            // page (`BrowserWindow`), so the items act only when chosen from the menu.
            item("Recent Tabs Forward", #selector(BrowserWindowController.showRecentTabForward(_:)), "\t", [.control]),
            item("Recent Tabs Backward", #selector(BrowserWindowController.showRecentTabBackward(_:)), "\t", [.control, .shift]),
            hidden(item("Recent Tabs Backward", #selector(BrowserWindowController.showRecentTabBackward(_:)), "`", [.control])),
            item("Move Tab Up", #selector(BrowserWindowController.moveTabUp(_:)), up, [.command, .option, .control]),
            item("Move Tab Down", #selector(BrowserWindowController.moveTabDown(_:)), down, [.command, .option, .control]),
            item("Move into Folder Above", #selector(BrowserWindowController.indentNodeAction(_:)), right, [.command, .option, .control]),
            item("Move out of Folder", #selector(BrowserWindowController.outdentNodeAction(_:)), left, [.command, .option, .control]),
            .separator(),
            item("Duplicate Tab", #selector(BrowserWindowController.duplicateTab(_:))),
            item("Keep Tab", #selector(BrowserWindowController.toggleKeepAction(_:)), "d"),
            item("Add to Favorites", #selector(BrowserWindowController.toggleFavoriteAction(_:)), "d", [.command, .shift]),
            item("New Folder with Item", #selector(BrowserWindowController.groupAction(_:)), "g", [.command, .option]),
            item("Rename…", #selector(BrowserWindowController.renameAction(_:)), "e", [.command, .option]),
            item("Add Page as Web App", #selector(BrowserWindowController.addAsWebAppAction(_:))),
            item("Clear Tabs", #selector(BrowserWindowController.clearTabs(_:)), "k", [.command, .shift]),
            .separator(),
            item("Open in Split View", #selector(BrowserWindowController.openInSplitView(_:)), .openInSplitView),
            windowSubmenu("Split With Open Tab", .split),
            // Arrows are the same on every layout, and Control-Option stays VoiceOver's.
            item("Focus Left Side", #selector(BrowserWindowController.focusLeftSplitSide(_:)), left, [.control, .shift, .command]),
            item("Focus Right Side", #selector(BrowserWindowController.focusRightSplitSide(_:)), right, [.control, .shift, .command]),
            item("Focus Pane Above", #selector(BrowserWindowController.focusSplitPaneAbove(_:)), up, [.control, .shift, .command]),
            item("Focus Pane Below", #selector(BrowserWindowController.focusSplitPaneBelow(_:)), down, [.control, .shift, .command]),
            item("Swap Split Sides", #selector(BrowserWindowController.swapSplitSides(_:))),
            item("Move Left in Split View", #selector(BrowserWindowController.movePaneEarlier(_:))),
            item("Move Right in Split View", #selector(BrowserWindowController.movePaneLater(_:))),
            item("Remove from Split View", #selector(BrowserWindowController.removeFromSplitViewAction(_:)), "-", [.control, .shift]),
            item("Close Split View", #selector(BrowserWindowController.closeSplitView(_:))),
        ]
        for number in 1...SplitView.maximumPages {
            let menuItem = item("Focus Pane \(number)", #selector(BrowserWindowController.focusSplitPaneByNumber(_:)), "\(number)", [.control, .shift])
            menuItem.tag = number
            tabItems.append(menuItem)
        }
        tabItems.append(.separator())
        for number in 1...9 {
            let title = number == 9 ? "Select Last Tab" : "Select Tab \(number)"
            let menuItem = item(title, #selector(BrowserWindowController.selectTabByNumber(_:)), "\(number)")
            menuItem.tag = number
            tabItems.append(menuItem)
        }
        main.addItem(submenu("Tabs", tabItems))

        var spaceItems: [NSMenuItem] = [
            item("Next Space", #selector(BrowserWindowController.selectNextSpace(_:)), right, [.command, .option]),
            hidden(item("Next Space", #selector(BrowserWindowController.selectNextSpace(_:)), right, [.command, .control])),
            item("Previous Space", #selector(BrowserWindowController.selectPreviousSpace(_:)), left, [.command, .option]),
            hidden(item("Previous Space", #selector(BrowserWindowController.selectPreviousSpace(_:)), left, [.command, .control])),
            item("Edit Space…", #selector(BrowserWindowController.customizeSpace(_:)), ",", [.command, .control]),
            .separator(),
        ]
        for number in 1...9 {
            let menuItem = item("Space \(number)", #selector(BrowserWindowController.selectSpaceByNumber(_:)), "\(number)", [.control])
            menuItem.tag = number
            spaceItems.append(menuItem)
        }
        main.addItem(submenu("Spaces", spaceItems))

        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        main.addItem(window)
        NSApp.windowsMenu = window.submenu

        let notes = ReleaseNotes.load(Bundle.main.url(forResource: "ReleaseNotes", withExtension: "json"))
        // The credits live in the standard About panel (the bundle's Credits.html), so this opens it as About does.
        let acknowledgements = item("Acknowledgements", #selector(AppIconController.showAboutPanel(_:)))
        acknowledgements.target = appIcon
        let help = submenu("Help", [item("Welcome to Loon", #selector(AppDelegate.showWelcome(_:)))] + (notes == nil ? [] : [
            item("What’s New in Loon", #selector(AppDelegate.showReleaseNotes(_:))),
        ]) + [
            .separator(),
            item("Send Feedback…", #selector(AppDelegate.sendFeedback(_:))),
            item("Report a Bug…", #selector(AppDelegate.reportBug(_:))),
            .separator(),
            acknowledgements,
        ])
        main.addItem(help)
        NSApp.helpMenu = help.submenu
        return main
    }

    private static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
    private static let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
    private static let right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))

    private static func windowSubmenu(_ title: String, _ contents: WindowMenu.Contents) -> NSMenuItem {
        let menu = WindowMenu(title: title)
        menu.contents = contents
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        menu.delegate = menu
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        return item
    }

    private static func item(_ title: String, _ action: Selector, _ shortcut: Shortcut) -> NSMenuItem {
        item(title, action, shortcut.key, shortcut.modifiers)
    }

    /// An item that is not shown but whose shortcut still works.
    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

/// Menu validation that decides every action by a case of its own. `menuDecision` answers nil for an action it has no
/// case for, and `validateMenuItem` turns such an item off: an action left to a catch-all once stayed enabled where it
/// did nothing (Leave Split View, with no split on screen). `MenuAuditTests` fails for any menu item it leaves undecided.
@MainActor
protocol MenuDeciding: NSMenuItemValidation {
    func menuDecision(_ item: NSMenuItem) -> Bool?
}

/// A command's key equivalent, shared by the menu bar and the sidebar's + menu so the two cannot disagree.
struct Shortcut {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    static let newTab = Shortcut(key: "t", modifiers: [.command])
    /// ⌥⌘N is New Little Window, as in Arc.
    static let newFolder = Shortcut(key: "n", modifiers: [.control, .option, .command])
    static let newSpace = Shortcut(key: "n", modifiers: [.command, .control])
    /// ⌃⇧= on a US keyboard; "+" with Control alone, so layouts with their own + key match too.
    static let openInSplitView = Shortcut(key: "+", modifiers: [.control])
}

/// Resolves the active browser when the menu opens, never a stale window/profile captured at launch.
@MainActor
final class WindowMenu: NSMenu, NSMenuDelegate {
    enum Contents { case profiles, split }
    var contents = Contents.profiles
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(for: Self.browser(forKey: NSApp.keyWindow))
    }

    /// The browser window the menu acts on: the key window when it is one; otherwise, while Settings, a web app's
    /// window or no window is key, the open browser window nearest the front.
    static func browser(forKey key: NSWindow?) -> BrowserWindowController? {
        if let browser = key?.windowController as? BrowserWindowController { return browser }
        // A closed window's controller can outlive its app, so it is skipped before anything else is read.
        return NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first { !$0.hasClosed }
    }
    func rebuild(for browser: BrowserWindowController?) {
        removeAllItems()
        guard let browser else { return }
        switch contents {
        case .profiles: browser.profileMenuItems().forEach(addItem)
        case .split:
            let source = browser.sidebarSplitMenu()
            if let choices = source.items.first?.submenu, choices.numberOfItems > 0 {
                for entry in choices.items { choices.removeItem(entry); addItem(entry) }
            } else if let message = source.items.first {
                let entry = addItem(withTitle: message.title, action: nil, keyEquivalent: "")
                entry.isEnabled = false
            }
        }
    }
}
