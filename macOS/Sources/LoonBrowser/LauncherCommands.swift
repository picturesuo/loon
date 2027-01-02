// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A command the launcher (the command bar, ⌘T or ⇧⌘A) offers next to the profile's spaces and pages.
/// Each also has a route through a menu or the site controls.
enum LauncherCommand: String, CaseIterable, Hashable {
    case newWindow, newPrivateWindow, newLittleWindow, newSpace, newFolder, reopenClosedTab, closeTab
    case clearTabs
    case openSplitView, removeFromSplitView, closeSplitView
    case fileLibrary, downloads, capturePage
    case printPage, sharePage, copyLink, copyMarkdownLink, duplicateTab
    case newBoost, zap, importFromArc
    case customizeSpace
    case settings, generalSettings, appearanceSettings, privacySettings, boostSettings, extensions
    case library, toggleSidebar, focusSidebar, about

    /// What the launcher shows for the command and finds it by: its title, words that find it besides the title
    /// (never shown), the menu bar shortcut that does the same as the launcher shows it, and its symbol.
    private var entry: (title: String, keywords: String, shortcut: String?, symbol: String) {
        switch self {
        case .newWindow: ("New Window", "window", "⌘N", "macwindow.badge.plus")
        case .newPrivateWindow: ("New Private Window", "incognito window", "⇧⌘N", "hand.raised")
        case .newLittleWindow: ("New Little Window", "little arc mini quick small window", "⌥⌘N", "macwindow")
        case .newSpace: ("New Space", "space add create", "⌃⌘N", "plus.square.on.square")
        case .newFolder: ("New Folder", "folder group", "⌃⌥⌘N", "folder.badge.plus")
        case .reopenClosedTab: ("Reopen Closed Tab", "undo close restore archive", "⇧⌘T", "arrow.uturn.backward")
        case .closeTab: ("Close Tab", "shut remove", "⌘W", "xmark")
        case .clearTabs: ("Clear Tabs", "archive close", "⇧⌘K", "arrow.down.to.line")
        case .openSplitView: ("Open in Split View", "split side by side pane add page", "⌃⇧=", "rectangle.split.2x1")
        case .removeFromSplitView: ("Remove from Split View", "split unsplit pane close leave take out", "⌃⇧-", "rectangle.badge.minus")
        case .closeSplitView: ("Close Split View", "split unsplit pane", nil, "rectangle")
        case .fileLibrary:
            ("File Library", "media screenshots files saved captures pictures tray", "⌥⌘L", "tray.and.arrow.down")
        case .downloads: ("Downloads", "files saved library", "⇧⌘J", "arrow.down.circle")
        case .capturePage: ("Capture Page", "screenshot snapshot picture image save png", "⇧⌘2", "camera.viewfinder")
        case .printPage: ("Print", "printer paper pdf", "⌘P", "printer")
        case .sharePage: ("Share", "send airdrop messages mail", nil, "square.and.arrow.up")
        case .copyLink: ("Copy Link", "url address current clipboard", "⇧⌘C", "link")
        case .copyMarkdownLink: ("Copy Link as Markdown", "url address md", "⌥⇧⌘C", "link")
        case .duplicateTab: ("Duplicate Tab", "clone again copy", nil, "square.on.square")
        case .zap: ("Zap", "boost hide element", nil, "bolt")
        case .newBoost: ("New Boost", "style css", nil, "wand.and.stars")
        case .importFromArc:
            ("Import from Arc",
             "arc bring over import spaces tabs favorites switch move migrate",
             nil, "square.and.arrow.down")
        case .customizeSpace:
            ("Edit Space",
             "customize settings preferences theme color tint accent width icon compact profile name",
             "⌃⌘,", "slider.horizontal.3")
        case .settings: ("Settings", "preferences options choices", "⌘,", "gearshape")
        case .generalSettings:
            ("General Settings",
             "preferences default browser links little window peek",
             nil, SettingsPane.general.symbol)
        case .appearanceSettings:
            ("Appearance Settings",
             "preferences sidebar look glass tint hue color",
             nil, SettingsPane.appearance.symbol)
        case .privacySettings:
            ("Privacy Settings",
             "preferences ads trackers blocking content clear browsing data",
             nil, SettingsPane.privacy.symbol)
        case .boostSettings: ("Boosts Settings", "manage style css", nil, SettingsPane.boosts.symbol)
        case .extensions:
            ("Extensions",
             "extensions add-ons plugins manage permissions settings",
             nil, SettingsPane.extensions.symbol)
        case .library: ("Library", "library archive archived closed tabs restore history", "⇧⌘L", "archivebox")
        case .focusSidebar: ("Focus Sidebar", "keyboard tabs folders", "⌥⌘S", "sidebar.left")
        case .toggleSidebar: ("Toggle Sidebar", "sidebar hide show", "⌘S", "sidebar.left")
        case .about: ("About Loon", "about version help credits", nil, "info.circle")
        }
    }

    /// The menu bar item that does the same, whose key `shortcut` shows (`MenuAuditTests`); nil where the menu bar has none.
    var menuAction: Selector? {
        switch self {
        case .newWindow: #selector(AppDelegate.newWindow(_:))
        case .newPrivateWindow: #selector(BrowserWindowController.newPrivateWindow(_:))
        case .newLittleWindow: #selector(AppDelegate.newLittleWindow(_:))
        case .newSpace: #selector(BrowserWindowController.newSpace(_:))
        case .newFolder: #selector(BrowserWindowController.newFolder(_:))
        case .reopenClosedTab: #selector(BrowserWindowController.reopenClosedTab(_:))
        case .closeTab: #selector(BrowserWindowController.closeTab(_:))
        case .clearTabs: #selector(BrowserWindowController.clearTabs(_:))
        case .openSplitView: #selector(BrowserWindowController.openInSplitView(_:))
        case .removeFromSplitView: #selector(BrowserWindowController.removeFromSplitViewAction(_:))
        case .closeSplitView: #selector(BrowserWindowController.closeSplitView(_:))
        case .fileLibrary: #selector(BrowserWindowController.toggleLibrary(_:))
        case .downloads: #selector(BrowserWindowController.showDownloads(_:))
        case .capturePage: #selector(BrowserWindowController.capturePage(_:))
        case .printPage: #selector(BrowserWindowController.printPage(_:))
        case .sharePage: #selector(BrowserWindowController.sharePage(_:))
        case .copyLink: #selector(BrowserWindowController.copyLink(_:))
        case .copyMarkdownLink: #selector(BrowserWindowController.copyLinkAsMarkdown(_:))
        case .duplicateTab: #selector(BrowserWindowController.duplicateTab(_:))
        case .importFromArc: #selector(BrowserWindowController.importArcFolder(_:))
        case .customizeSpace: #selector(BrowserWindowController.customizeSpace(_:))
        case .settings: #selector(AppDelegate.showSettings(_:))
        case .library: #selector(BrowserWindowController.showLibrary(_:))
        case .toggleSidebar: #selector(NSSplitViewController.toggleSidebar(_:))
        case .focusSidebar: #selector(BrowserWindowController.focusSidebar(_:))
        case .about: #selector(AppIconController.showAboutPanel(_:))
        case .newBoost, .zap, .generalSettings, .appearanceSettings, .privacySettings, .boostSettings, .extensions: nil
        }
    }

    var title: String { entry.title }
    var keywords: String { entry.keywords }
    var shortcut: String? { entry.shortcut }
    var symbol: String { entry.symbol }
}

extension BrowserWindowController {
    /// The commands that can act in this window now, in the order the launcher lists them.
    var launcherCommands: [LauncherCommand] {
        // What these ask of the library comes from the launcher's one reading of it, not a pass of their own at
        // every typed letter.
        let library = searchList, inUse = application.nodesInUse
        return LauncherCommand.allCases.filter { command in
            switch command {
            case .reopenClosedTab: return hasClosedTabs
            case .clearTabs: return library.spaceTabs.contains { !inUse.contains($0) }
            case .openSplitView: return selectedTab != nil && (shownSplit?.members.count ?? 0) < SplitView.maximumPages
            // The page with the keyboard, the one the menu item and ⌃⇧- take out, is a pane of the split on screen.
            case .removeFromSplitView: return selectedNodeID.map { shownSplit?.contains($0) == true } ?? false
            case .closeSplitView: return state.splitViews[spaceID] != nil
            case .newBoost, .zap: return boostURL != nil
            case .capturePage: return canCapturePage
            case .printPage, .sharePage, .copyMarkdownLink, .duplicateTab: return pageWithKeyboard != nil
            // When their menu bar items are on: Copy Link copies the address field's link, which a page that failed
            // to load still has, and Close Tab closes the selected row, loaded or not.
            case .copyLink: return !sidebar.addressField.display.link.isEmpty
            case .closeTab: return selectedNodeID != nil
            // Only a library that is the person's own has Arc's folder to read (`BrowserApplication.arcDirectory`).
            case .importFromArc: return application.arcDirectory != nil
            // A private window keeps no space, folder or archive of its own to manage.
            case .newSpace, .newFolder, .customizeSpace, .library: return !application.isPrivate
            default: return true
            }
        }
    }

    /// Does what the command's menu item does.
    func perform(_ command: LauncherCommand) {
        switch command {
        case .newWindow:
            // From a private window, as ⌘N there: an ordinary window of the browser that opened it.
            if let parent = application.privateParent { parent.openWindow(space: parent.frontWindow?.spaceID) }
            else { application.openWindow(space: spaceID) }
        case .newPrivateWindow: newPrivateWindow(nil)
        // As ⌥⌘N, which the app's own browser answers, also from a private window.
        case .newLittleWindow: (application.privateParent ?? application).openLittleWindow(url: nil)
        case .newSpace: newSpace(nil)
        case .newFolder: newFolder(nil)
        case .reopenClosedTab: reopenClosedTab()
        case .closeTab: closeTab(nil)
        case .clearTabs: clearTabs()
        case .openSplitView: openSplitView()
        case .removeFromSplitView: selectedNodeID.map(removeFromSplitView)
        case .closeSplitView: closeSplitView()
        case .fileLibrary: toggleLibrary(nil)
        case .downloads: showDownloads(nil)
        case .newBoost: editBoost()
        case .zap: startZap()
        case .capturePage: capturePage(nil)
        case .printPage: printPage(nil)
        case .sharePage: sharePage(nil)
        case .copyLink: copyLink(nil)
        case .copyMarkdownLink: copyLinkAsMarkdown(nil)
        case .duplicateTab: duplicateTab(nil)
        case .importFromArc: importArcFolder(nil)
        case .customizeSpace: customizeSpace(nil)
        case .settings: showSettings(pane: nil)
        case .generalSettings: showSettings(pane: .general)
        case .appearanceSettings: showSettings(pane: .appearance)
        case .privacySettings: showSettings(pane: .privacy)
        case .boostSettings: showSettings(pane: .boosts)
        case .extensions: showExtensions(nil)
        case .library: showLibrary(nil)
        case .focusSidebar: enterSidebar()
        case .toggleSidebar: splitController.toggleSidebar(nil)
        case .about: application.showAboutPanel()
        }
    }
}

extension BrowserApplication {
    /// The standard About panel: the app's name, version and the credits in its bundle, nothing fetched,
    /// with the icon the app shows now. A hidden browser never shows a window, so it only counts the request.
    func showAboutPanel() {
        aboutPanelRequests += 1
        guard !isHidden else { return }
        AppIconController.shared.showAboutPanel(nil)
    }
}
