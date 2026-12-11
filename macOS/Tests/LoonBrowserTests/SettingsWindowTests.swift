// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Loon > Settings… (⌘,): someone coming from Arc or Chrome presses ⌘, and finds Loon's choices together in one window
/// with General, Appearance, Privacy and Extensions panes, instead of spread across the Loon, View and History menus.
/// Each switch there changes the same stored preference as its menu item, both ways, and every control has a keyboard
/// path and a name VoiceOver reads.
@MainActor
final class SettingsWindowTests: ShellTestCase {
    var rulesFile: URL!

    /// A one-rule list, so Privacy's blocking switch can be used as it is in the shipped app.
    override var contentRules: URL? { rulesFile }

    override func setUp() async throws {
        rulesFile = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString).json")
        try Data(ContentBlockingTests.rule.utf8).write(to: rulesFile)
        try await super.setUp()
    }

    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: rulesFile)
    }

    // MARK: Helpers

    func appDelegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        return delegate
    }

    func loonMenu(_ menu: NSMenu = MainMenu.make()) throws -> NSMenu {
        try XCTUnwrap(menu.item(withTitle: "Loon")?.submenu)
    }

    func settings(file: StaticString = #filePath, line: UInt = #line) throws -> SettingsWindowController {
        try XCTUnwrap(SettingsWindowController.shared(for: browser), "Settings is open", file: file, line: line)
    }

    /// Every item of `menu` and of its submenus.
    func everyItem(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(everyItem) ?? []) } }

    /// Aims the menu bar's items at what would answer them with `responders` in front, nearest first, the way the
    /// responder chain does for a key window; hidden test windows are never key.
    func aim(_ menu: NSMenu, at responders: [NSObject]) {
        for item in menu.items {
            if let submenu = item.submenu { aim(submenu, at: responders); continue }
            guard let action = item.action, item.target == nil else { continue }
            item.target = responders.first { $0.responds(to: action) }
        }
    }

    /// A key press as AppKit offers it to the menu bar.
    func pressKeyEquivalent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags, in menu: NSMenu,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                                   context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                   isARepeat: false, keyCode: keyCode), file: file, line: line)
        XCTAssertTrue(menu.performKeyEquivalent(with: event), "the menu bar claims \(characters)", file: file, line: line)
    }

    /// A key press delivered to `window` the way AppKit delivers it to the first responder.
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
    }

    /// The views Tab gives the keyboard to in turn, from `first` round to it again.
    func tabLoop(in window: NSWindow, from first: NSView) throws -> [NSView] {
        XCTAssertTrue(window.makeFirstResponder(first), "\(first) takes the keyboard")
        var visited = [first]
        for _ in 0..<80 {
            try press("\t", keyCode: 48, in: window)
            guard let view = window.firstResponder as? NSView, view !== first else { break }
            visited.append(view)
        }
        return visited
    }

    /// The controls a person uses in `view`: enabled and shown, leaving out plain labels and scroll bars.
    func controls(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { subview -> [NSControl] in
            guard let control = subview as? NSControl else { return controls(in: subview) }
            if control is NSScroller || (control as? NSTextField)?.isEditable == false { return [] }
            return control.isEnabled && !control.isHiddenOrHasHiddenAncestor ? [control] : []
        }
    }

    /// What VoiceOver reads as a control's name: the label it was given, else a button's own title.
    func spokenName(of control: NSControl) -> String {
        if let label = control.accessibilityLabel(), !label.isEmpty { return label }
        if let button = control as? NSButton, !(button is NSPopUpButton) { return button.title }
        return ""
    }

    /// Gives the browser Loon's own Info.plist and macOS's answers from `handlers`, with Arc opening every web link.
    func useStandInDefaultBrowser() throws -> StandInWebLinkHandlers {
        let info = try DefaultBrowserTests.packagedInfo()
        let loon = try XCTUnwrap(info["CFBundleIdentifier"] as? String)
        let handlers = StandInWebLinkHandlers(handlers: ["http": DefaultBrowserTests.arc, "https": DefaultBrowserTests.arc],
                                              loon: loon)
        browser.defaultBrowser = DefaultBrowser(app: dataDirectory.appending(path: "Loon.app"), identifier: loon, info: info,
                                                handlers: handlers)
        return handlers
    }

    /// Saves the pane shown, in Light and in Dark, when the run keeps pictures.
    func savePictures(of settings: SettingsWindowController, _ name: String) throws {
        let window = try XCTUnwrap(settings.window)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot("settings-\(name)-\(suffix)", view: try XCTUnwrap(window.contentView))
        }
        window.appearance = nil
    }

    // MARK: Opening

    func testCommandCommaOpensSettingsWithItsFourPanes() throws {
        let menu = MainMenu.make()
        let loon = try loonMenu(menu)
        let item = try XCTUnwrap(loon.item(withTitle: "Settings…"))
        XCTAssertEqual(item.keyEquivalent, ",")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(everyItem(menu).filter { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == [.command] }.map(\.title),
                       ["Settings…"], "nothing else claims ⌘,")

        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        aim(menu, at: [window, appDelegate()])
        NSApp.mainMenu = menu
        try pressKeyEquivalent(",", keyCode: 43, modifiers: .command, in: menu)

        let settings = try settings()
        let nsWindow = try XCTUnwrap(settings.window)
        XCTAssertEqual(settings.pane, .general, "Settings opens on General")
        XCTAssertEqual(nsWindow.title, "General")
        XCTAssertTrue(nsWindow.contentView === settings.general.view)
        XCTAssertFalse(nsWindow.isVisible, "a hidden run never shows it")
        let toolbar = try XCTUnwrap(nsWindow.toolbar)
        let items = settings.toolbarDefaultItemIdentifiers(toolbar).compactMap {
            settings.toolbar(toolbar, itemForItemIdentifier: $0, willBeInsertedIntoToolbar: true)
        }
        XCTAssertEqual(items.map(\.label), ["General", "Appearance", "Privacy", "Extensions"])
        XCTAssertEqual(settings.toolbarSelectableItemIdentifiers(toolbar), items.map(\.itemIdentifier), "each pane's button stays chosen")
        for (item, pane) in zip(items, SettingsPane.allCases).reversed() {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(settings.pane, pane, "the \(item.label) button shows its pane")
            XCTAssertEqual(nsWindow.title, item.label)
            XCTAssertEqual(toolbar.selectedItemIdentifier, item.itemIdentifier)
            XCTAssertTrue(nsWindow.contentView === settings.controller(for: pane).view)
        }
        try pressKeyEquivalent(",", keyCode: 43, modifiers: .command, in: menu)
        XCTAssertTrue(try self.settings() === settings, "⌘, again brings the same window forward")
    }

    func testExtensionsMenuItemOpensTheExtensionsPaneAndKeysMoveBetweenPanes() throws {
        let menu = MainMenu.make()
        let item = try XCTUnwrap(try loonMenu(menu).item(withTitle: "Extensions…"))
        XCTAssertEqual(item.keyEquivalent, "", "Extensions… stays in the menu without ⌘,")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: appDelegate(), from: item))

        let settings = try settings()
        let nsWindow = try XCTUnwrap(settings.window)
        let extensions = try XCTUnwrap(ExtensionsSettingsController.shared(for: browser))
        XCTAssertEqual(settings.pane, .extensions)
        XCTAssertEqual(nsWindow.title, "Extensions")
        XCTAssertTrue(nsWindow.contentView === extensions.view)
        XCTAssertEqual(extensions.profileID, window.profileID, "on the front window's profile")
        XCTAssertTrue(nsWindow.styleMask.contains(.resizable), "the extensions list can be made larger")
        XCTAssertEqual(nsWindow.contentView?.frame.size, ExtensionsSettingsController.size)

        // ⌃Tab and ⌃⇧Tab move between panes as they move between tabs; ⌘W closes Settings.
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        aim(menu, at: [settings, appDelegate()])
        NSApp.mainMenu = menu
        try pressKeyEquivalent("\t", keyCode: 48, modifiers: .control, in: menu)
        XCTAssertEqual(settings.pane, .general, "⌃Tab goes round from the last pane to the first")
        XCTAssertFalse(nsWindow.styleMask.contains(.resizable), "General is drawn at its own size")
        // A made-up ⌃⇧Tab event carrying a tab character matches ⌃Tab's item, while a real one carries a back-tab
        // character; the item that owns ⌃⇧Tab is chosen instead.
        let previous = try XCTUnwrap(everyItem(menu).first { $0.title == "Select Previous Tab" && !$0.isHidden })
        XCTAssertEqual(previous.keyEquivalent, "\t")
        XCTAssertEqual(previous.keyEquivalentModifierMask, [.control, .shift])
        let tabs = try XCTUnwrap(previous.menu)
        tabs.performActionForItem(at: tabs.index(of: previous))
        XCTAssertEqual(settings.pane, .extensions)
        XCTAssertEqual(nsWindow.contentView?.frame.size, ExtensionsSettingsController.size, "at the size it had")
        let closed = expectation(forNotification: NSWindow.willCloseNotification, object: nsWindow)
        try pressKeyEquivalent("w", keyCode: 13, modifiers: .command, in: menu)
        wait(for: [closed], timeout: 1)
    }

    // MARK: Switches and their menu items

    func testEachGeneralSwitchChangesTheSamePreferenceAsItsMenuItem() throws {
        let delegate = appDelegate()
        let general = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID).general
        let links = try XCTUnwrap(try loonMenu().item(withTitle: "Links")?.submenu)
        let cases: [(NSButton, String, NSMenuItemValidation, () -> Bool)] = [
            (general.littleWindowCheckbox, "Open Links from Other Apps in a Little Window", delegate,
             { self.browser.store.isOn(.linksFromOtherAppsInLittleWindow) }),
            (general.peekOtherSitesCheckbox, "Peek Other Sites from Favorites and Kept Tabs", window,
             { LinkSettings.load(from: self.dataDirectory).peeksOtherSites }),
            (general.shiftClickPeekCheckbox, "Shift-Click Opens Peek", window,
             { LinkSettings.load(from: self.dataDirectory).shiftClickPeeks }),
        ]
        for (checkbox, title, target, stored) in cases {
            let item = try XCTUnwrap(links.item(withTitle: title))
            func menuState() -> NSControl.StateValue {
                XCTAssertTrue(target.validateMenuItem(item))
                return item.state
            }
            XCTAssertEqual(checkbox.state, .on, "\(title) is on in a new library")
            XCTAssertEqual(menuState(), .on)

            checkbox.performClick(nil)
            XCTAssertFalse(stored(), "the switch turns off \(title)")
            XCTAssertEqual(menuState(), .off, "and its menu item shows it off")
            XCTAssertEqual(checkbox.state, .off)

            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: target, from: item))
            XCTAssertTrue(stored(), "the menu item turns \(title) back on")
            XCTAssertEqual(checkbox.state, .on, "and Settings shows it on")
        }
    }

    func testBlockAdsAndTrackersIsTheSameSwitchInPrivacyAndTheViewMenu() async throws {
        let privacy = SettingsWindowController.show(for: browser, pane: .privacy, profile: window.profileID).privacy
        await browser.contentBlocking.prepare().value
        try await wait("the list ready") { privacy.blockingNote.stringValue == "Applies to every profile, from each page’s next load." }
        let item = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Block Ads and Trackers"))
        func menuState() -> NSControl.StateValue {
            XCTAssertTrue(window.validateMenuItem(item))
            return item.state
        }
        XCTAssertTrue(browser.store.blocksAdsAndTrackers, "on in a new library")
        XCTAssertEqual(privacy.blockingCheckbox.state, .on)
        XCTAssertEqual(menuState(), .on)

        privacy.blockingCheckbox.performClick(nil)
        XCTAssertFalse(browser.store.blocksAdsAndTrackers, "the switch turns blocking off")
        XCTAssertFalse(browser.contentBlocking.isEnabled)
        XCTAssertEqual(menuState(), .off, "and the View menu shows it off")

        try performMenu("View", "Block Ads and Trackers")
        XCTAssertTrue(browser.store.blocksAdsAndTrackers, "the menu item turns it back on")
        XCTAssertEqual(privacy.blockingCheckbox.state, .on, "and Privacy shows it on")
    }

    func testAppearanceEditsTheOneLookSidebarSettingsEdits() throws {
        let settings = SettingsWindowController.show(for: browser, pane: .appearance, profile: window.profileID)
        let look = settings.appearance.look
        let nsWindow = try XCTUnwrap(settings.window)
        XCTAssertTrue(look.doneButton.isHidden, "Settings has no Done button to press")
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(look.neutralButton.state, .on)
        let neutralHeight = try XCTUnwrap(nsWindow.contentView).frame.height

        look.tintedButton.performClick(nil)
        XCTAssertEqual(browser.store.sidebarGlass, .tinted, "the pane saves the library's one look")
        XCTAssertGreaterThan(try XCTUnwrap(nsWindow.contentView).frame.height, neutralHeight,
                             "the window grows to show the hue and strength")
        look.hueButtons[2].performClick(nil)
        let tint = try XCTUnwrap(browser.store.sidebarTint)
        XCTAssertEqual(SidebarLookController.offeredHue(near: tint.hueDegrees), SidebarLookController.hues[2])

        try performMenu("Loon", "Sidebar Settings…")
        let popover = try XCTUnwrap(window.sidebarLook)
        XCTAssertEqual(popover.tintedButton.state, .on, "Sidebar Settings… shows the look chosen in Settings")
        XCTAssertEqual(popover.hueButtons[2].state, .on)

        popover.neutralButton.performClick(nil)
        XCTAssertEqual(look.neutralButton.state, .on, "and Settings shows a choice made there")
        XCTAssertEqual(try XCTUnwrap(nsWindow.contentView).frame.height, neutralHeight, "fitting the neutral pane again")
    }

    func testPrivacyClearsTheChosenProfilesBrowsingDataOnly() async throws {
        let work = ProfileID()
        try browser.tryPerform([.createProfile(id: work, name: "Work", firstSpaceID: SpaceID())])
        profileIDs.insert(work.rawValue)
        let site = try XCTUnwrap(URL(string: "https://example.org/"))
        for profile in [window.profileID, work] {
            browser.rememberVisit(to: site, typed: true, in: profile)
            browser.recordHistory(site, title: "Example", in: profile)
        }
        XCTAssertNotNil(browser.store.siteCompletion(for: "exa", in: work))

        let privacy = SettingsWindowController.show(for: browser, pane: .privacy, profile: window.profileID).privacy
        XCTAssertEqual(privacy.profilePopup.itemTitles, browser.state.orderedProfiles.map(\.name))
        XCTAssertEqual(privacy.profilePopup.titleOfSelectedItem, browser.state.profiles[window.profileID]?.name,
                       "on the front window's profile")
        privacy.profilePopup.selectItem(withTitle: "Work")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(privacy.profilePopup.action), to: privacy.profilePopup.target,
                                       from: privacy.profilePopup))
        XCTAssertEqual(privacy.profileID, work)

        privacy.clearSuggestionsButton.performClick(nil)
        XCTAssertNil(browser.store.siteCompletion(for: "exa", in: work), "Work's site suggestions are cleared")
        XCTAssertNotNil(browser.store.siteCompletion(for: "exa", in: window.profileID), "the other profile keeps its own")
        XCTAssertEqual(privacy.dataNote.stringValue, "Site suggestions cleared for “Work”.")

        // Clear Browsing Data… is History > Clear Browsing Data… for the chosen profile, not the front window's.
        privacy.clearBrowsingDataButton.performClick(nil)
        let prompt = try XCTUnwrap(privacy.clearBrowsingDataPrompt, "Clear Browsing Data… opens its sheet")
        XCTAssertEqual(prompt.profileID, work, "on the chosen profile")
        XCTAssertTrue(prompt.alert.informativeText.contains("“Work”"), prompt.alert.informativeText)
        for (item, tick) in prompt.ticks where (tick.state == .on) != (item == .history) { tick.performClick(nil) }
        XCTAssertEqual(prompt.chosen, [.history])
        prompt.clear()
        await prompt.clearing?.value
        XCTAssertEqual(try browser.store.historyVisits(in: work), [], "Work's History is cleared")
        XCTAssertEqual(try browser.store.historyVisits(in: window.profileID).map(\.title), ["Example"],
                       "the other profile keeps its own")
        XCTAssertEqual(privacy.dataNote.stringValue, "Browsing data cleared for “Work”.")
        XCTAssertNil(privacy.clearBrowsingDataPrompt, "the pane lets the sheet go once it has cleared")

        privacy.clearHistoryButton.performClick(nil)
        let history = try XCTUnwrap(browser.historyWindow, "Clear History… opens History")
        XCTAssertEqual(history.profileID, work, "on the chosen profile")
        XCTAssertNotNil(history.clearPrompt, "asking which range to clear")
    }

    func testTheDefaultBrowserRowFollowsMacOSAndAsksAsTheMenuItemDoes() async throws {
        let handlers = try useStandInDefaultBrowser()
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let general = settings.general
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Links from other apps open in another browser.")
        XCTAssertTrue(general.makeDefaultButton.isEnabled)

        general.makeDefaultButton.performClick(nil)
        XCTAssertFalse(general.makeDefaultButton.isEnabled, "no second confirmation while macOS asks")
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Waiting for your answer in macOS’s confirmation.")
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http", "https"], "macOS was asked for each scheme, as from the menu")
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Loon is the default browser.")
        XCTAssertFalse(general.makeDefaultButton.isEnabled)
        let item = try XCTUnwrap(try loonMenu().items.first { $0.action == #selector(AppDelegate.makeDefaultBrowser(_:)) })
        XCTAssertFalse(appDelegate().validateMenuItem(item))
        XCTAssertEqual(item.title, "Loon Is the Default Browser")

        // The person picks another browser in System Settings; Settings coming forward shows it.
        handlers.handlers["https"] = DefaultBrowserTests.arc
        settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: settings.window))
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Links from other apps open in another browser.")
        XCTAssertTrue(general.makeDefaultButton.isEnabled)
    }

    // MARK: Launcher

    func testTheLauncherFindsSettingsAndEachPaneByName() throws {
        try performMenu("File", "Search Tabs and Spaces…")
        var bar: CommandBarController { window.commandBar! }
        bar.setQuery("settings")
        XCTAssertEqual(Array(bar.results.map(\.title).prefix(4)),
                       ["Settings", "General Settings", "Appearance Settings", "Privacy Settings"])
        XCTAssertEqual(bar.results.first?.address, "⌘,", "with its menu shortcut beside it")
        let runs: [(String, String, SettingsPane)] = [
            ("general", "General Settings", .general), ("appearance", "Appearance Settings", .appearance),
            ("privacy", "Privacy Settings", .privacy), ("extensions", "Extensions", .extensions),
            ("settings", "Settings", .extensions),
        ]
        for (query, title, pane) in runs {
            if !bar.isOpen { try performMenu("File", "Search Tabs and Spaces…") }
            bar.setQuery(query)
            XCTAssertEqual(bar.selectedEntry?.title, title, query)
            XCTAssertEqual(bar.selectedEntry?.kind, .command)
            bar.activateSelection()
            XCTAssertEqual(try settings().pane, pane, "\(title) shows \(pane.title)")
        }
    }

    // MARK: Keyboard and VoiceOver

    /// With Keyboard Navigation off, as macOS ships, Tab still reaches every control of every pane, Space presses the
    /// one Tab reached, and VoiceOver has a name to read for each.
    func testTabReachesEveryControlOfEveryPaneAndEachHasAName() async throws {
        _ = try useStandInDefaultBrowser()
        browser.setSidebarGlass(.tinted, in: window)
        await browser.contentBlocking.prepare().value
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window)
        for pane in SettingsPane.allCases {
            settings.select(pane)
            let shown = controls(in: try XCTUnwrap(nsWindow.contentView))
            let loop = try tabLoop(in: nsWindow, from: try XCTUnwrap(shown.first))
            for control in shown {
                let name = control.identifier?.rawValue ?? "\(control)"
                XCTAssertTrue(loop.contains { $0 === control }, "\(pane.title): Tab reaches \(name)")
                XCTAssertFalse(spokenName(of: control).isEmpty, "\(pane.title): \(name) has a name VoiceOver reads")
            }
            try savePictures(of: settings, pane.rawValue)
        }

        settings.select(.general)
        let checkbox = settings.general.littleWindowCheckbox
        XCTAssertTrue(nsWindow.makeFirstResponder(settings.general.shiftClickPeekCheckbox))
        for _ in 0..<10 where nsWindow.firstResponder !== checkbox { try press("\t", keyCode: 48, in: nsWindow) }
        XCTAssertTrue(nsWindow.firstResponder === checkbox)
        try press(" ", keyCode: 49, in: nsWindow)
        XCTAssertFalse(browser.opensLinksInLittleWindow, "Space presses the checkbox Tab reached")
    }
}
