// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A command the launcher (the command bar, ⌘T or ⇧⌘A) offers next to the profile's spaces and pages.
/// Each one is also a menu item with the same shortcut, so nothing is reachable only from here.
enum LauncherCommand: String, CaseIterable, Hashable {
    case newWindow, newSpace, newFolder, reopenClosedTab
    case clearTabs
    case openSplitView, closeSplitView
    case downloads, capturePage
    case printPage, sharePage, copyMarkdownLink, duplicateTab
    case importFromArc
    case customizeSpace
    case settings, generalSettings, appearanceSettings, privacySettings, extensions
    case library, toggleSidebar, about

    var title: String {
        switch self {
        case .newWindow: "New Window"
        case .newSpace: "New Space"
        case .newFolder: "New Folder"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .clearTabs: "Clear Tabs"
        case .openSplitView: "Open in Split View"
        case .closeSplitView: "Close Split View"
        case .downloads: "File Library"
        case .capturePage: "Capture Page"
        case .printPage: "Print"
        case .sharePage: "Share"
        case .copyMarkdownLink: "Copy Link as Markdown"
        case .duplicateTab: "Duplicate Tab"
        case .importFromArc: "Import from Arc"
        case .customizeSpace: "Customize Space"
        case .settings: "Settings"
        case .generalSettings: "General Settings"
        case .appearanceSettings: "Appearance Settings"
        case .privacySettings: "Privacy Settings"
        case .extensions: "Extensions"
        case .library: "Library"
        case .toggleSidebar: "Toggle Sidebar"
        case .about: "About Loon"
        }
    }

    /// Words that find the command besides its title; never shown.
    var keywords: String {
        switch self {
        case .newWindow: "window"
        case .newSpace: "space add create"
        case .newFolder: "folder group"
        case .reopenClosedTab: "undo close restore archive"
        case .clearTabs: "archive close"
        case .openSplitView: "split side by side pane add page"
        case .closeSplitView: "split unsplit pane"
        case .downloads: "downloads screenshots files saved captures tray"
        case .capturePage: "screenshot snapshot picture image save png"
        case .printPage: "printer paper pdf"
        case .sharePage: "send airdrop messages mail"
        case .copyMarkdownLink: "url address md"
        case .duplicateTab: "clone again copy"
        case .importFromArc: "arc bring over import spaces tabs favorites switch move migrate"
        case .customizeSpace: "settings preferences theme color tint accent width icon compact profile name"
        case .settings: "preferences options choices"
        case .generalSettings: "preferences default browser links little window peek"
        case .appearanceSettings: "preferences sidebar look glass tint hue color"
        case .privacySettings: "preferences ads trackers blocking content clear browsing data"
        case .extensions: "extensions add-ons plugins manage permissions settings"
        case .library: "library archive archived closed tabs restore history"
        case .toggleSidebar: "sidebar hide show"
        case .about: "about version help credits"
        }
    }

    /// The menu bar shortcut that does the same, as the launcher shows it.
    var shortcut: String? {
        switch self {
        case .newWindow: "⌘N"
        case .newSpace: "⌃⌘N"
        case .newFolder: "⌃⌥⌘N"
        case .reopenClosedTab: "⇧⌘T"
        case .clearTabs: "⇧⌘K"
        case .openSplitView: "⌃⇧="
        case .closeSplitView: nil
        case .downloads: "⇧⌘J"
        case .capturePage: "⇧⌘2"
        case .printPage: "⌘P"
        case .sharePage: nil
        case .copyMarkdownLink: "⌥⇧⌘C"
        case .duplicateTab: nil
        case .importFromArc: nil
        case .customizeSpace: "⌃⌘,"
        case .settings: "⌘,"
        case .generalSettings, .appearanceSettings, .privacySettings, .extensions: nil
        case .library: "⇧⌘L"
        case .toggleSidebar: "⌘S"
        case .about: nil
        }
    }

    var symbol: String {
        switch self {
        case .newWindow: "macwindow.badge.plus"
        case .newSpace: "plus.square.on.square"
        case .newFolder: "folder.badge.plus"
        case .reopenClosedTab: "arrow.uturn.backward"
        case .clearTabs: "arrow.down.to.line"
        case .openSplitView: "rectangle.split.2x1"
        case .closeSplitView: "rectangle"
        case .downloads: "tray.and.arrow.down"
        case .capturePage: "camera.viewfinder"
        case .printPage: "printer"
        case .sharePage: "square.and.arrow.up"
        case .copyMarkdownLink: "link"
        case .duplicateTab: "square.on.square"
        case .importFromArc: "square.and.arrow.down"
        case .customizeSpace: "slider.horizontal.3"
        case .settings: "gearshape"
        case .generalSettings: SettingsPane.general.symbol
        case .appearanceSettings: SettingsPane.appearance.symbol
        case .privacySettings: SettingsPane.privacy.symbol
        case .extensions: SettingsPane.extensions.symbol
        case .library: "archivebox"
        case .toggleSidebar: "sidebar.left"
        case .about: "info.circle"
        }
    }
}

extension BrowserWindowController {
    /// The commands that can act in this window now, in the order the launcher lists them.
    var launcherCommands: [LauncherCommand] {
        LauncherCommand.allCases.filter { command in
            switch command {
            case .reopenClosedTab: return hasClosedTabs
            case .clearTabs: return !clearableTabs.isEmpty
            case .openSplitView: return selectedTab != nil && (shownSplit?.members.count ?? 0) < SplitView.maximumPages
            case .closeSplitView: return state.splitViews[spaceID] != nil
            case .capturePage: return canCapturePage
            case .printPage, .sharePage, .copyMarkdownLink, .duplicateTab: return pageWithKeyboard != nil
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
        case .newSpace: newSpace(nil)
        case .newFolder: newFolder(nil)
        case .reopenClosedTab: reopenClosedTab()
        case .clearTabs: clearTabs()
        case .openSplitView: openSplitView()
        case .closeSplitView: closeSplitView()
        case .downloads: showDownloads(nil)
        case .capturePage: capturePage(nil)
        case .printPage: printPage(nil)
        case .sharePage: sharePage(nil)
        case .copyMarkdownLink: copyLinkAsMarkdown(nil)
        case .duplicateTab: duplicateTab(nil)
        case .importFromArc: importArcFolder(nil)
        case .customizeSpace: customizeSpace(nil)
        case .settings: showSettings(pane: nil)
        case .generalSettings: showSettings(pane: .general)
        case .appearanceSettings: showSettings(pane: .appearance)
        case .privacySettings: showSettings(pane: .privacy)
        case .extensions: showExtensions(nil)
        case .library: showLibrary(nil)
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
