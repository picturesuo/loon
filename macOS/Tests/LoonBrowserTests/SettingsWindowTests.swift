// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Loon > Settings… (⌘,): someone coming from Arc or Chrome presses ⌘, and finds Loon's choices together in one window
/// with General, Appearance, Privacy, Passwords, Boosts and Extensions pages, instead of spread across the Loon, View and History menus.
/// Each switch there changes the same stored preference as its menu item, both ways, and every control has a keyboard
/// path and a name VoiceOver reads.
@MainActor
final class SettingsWindowTests: ShellTestCase {
    var rulesFolder: URL!
    var rulesFile: URL!

    /// A one-rule list in the form the app ships its list, so Privacy's blocking switch works as in the shipped app.
    override var contentRules: URL? { rulesFile }

    override func setUp() async throws {
        rulesFolder = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rulesFolder, withIntermediateDirectories: true)
        rulesFile = try ContentBlockingTests.writeRules(ContentBlockingTests.rule, in: rulesFolder)
        try await super.setUp()
    }

    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: rulesFolder)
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
            guard var view = window.firstResponder as? NSView else { break }
            // A text field takes the keyboard through the window's field editor, which works for it.
            if let editor = view as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { view = field }
            guard view !== first else { break }
            visited.append(view)
        }
        return visited
    }

    /// The controls a person uses in `view`: enabled and shown, leaving out plain labels, pictures and scroll bars.
    func controls(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { subview -> [NSControl] in
            guard let control = subview as? NSControl else { return controls(in: subview) }
            if control is NSScroller || control is NSImageView || (control as? NSTextField)?.isEditable == false { return [] }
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
        XCTAssertTrue(window.makeFirstResponder(settings.root), "nothing is ringed")
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot("settings-\(name)-\(suffix)", view: try XCTUnwrap(window.contentView))
        }
        window.appearance = nil
    }

    // MARK: Opening

    func testCommandCommaOpensSettingsWithItsPanes() throws {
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
        XCTAssertTrue(settings.general.view.window === nsWindow)
        XCTAssertFalse(nsWindow.isVisible, "a hidden run never shows it")
        XCTAssertNil(nsWindow.toolbar, "the pages are listed in a sidebar, as the browser lists its tabs")
        XCTAssertEqual(settings.rows.map { $0.accessibilityLabel() }, ["General", "Appearance", "Privacy", "Passwords", "Boosts", "Extensions"])
        for (row, pane) in zip(settings.rows, SettingsPane.allCases).reversed() {
            row.performClick(nil)
            XCTAssertEqual(settings.pane, pane, "the \(pane.title) row shows its page")
            XCTAssertEqual(nsWindow.title, pane.title)
            XCTAssertEqual(settings.rows.filter(\.isSelected).map(\.pane), [pane], "and only it is marked")
            XCTAssertTrue(settings.controller(for: pane).view.window === nsWindow)
            for other in SettingsPane.allCases where other != pane {
                XCTAssertNil(settings.controller(for: other).view.window, "\(other.title) is not under it")
            }
        }
        try pressKeyEquivalent(",", keyCode: 43, modifiers: .command, in: menu)
        XCTAssertTrue(try self.settings() === settings, "⌘, again brings the same window forward")
    }

    /// Asked for as one window that matches the rest of the app: 720 x 540 points on every page, so moving between pages
    /// never moves its edges, resized down to 640 x 440, and kept at the size a person gave it.
    func testEveryPageKeepsTheWindowsSize() throws {
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window), content = try XCTUnwrap(nsWindow.contentView)
        XCTAssertTrue(nsWindow.styleMask.contains(.resizable))
        XCTAssertEqual(nsWindow.contentMinSize, NSSize(width: 640, height: 440))
        // Tinted glass adds rows to Appearance.
        browser.setSidebarGlass(.tinted, in: window)
        for size in [NSSize(width: 720, height: 540), NSSize(width: 640, height: 440), NSSize(width: 900, height: 700)] {
            if content.frame.size != size { nsWindow.setContentSize(size) }
            for pane in SettingsPane.allCases {
                settings.select(pane)
                content.layoutSubtreeIfNeeded()
                XCTAssertEqual(content.frame.size, size, "\(pane.title) leaves the window at \(size)")
                let page = settings.controller(for: pane).view
                XCTAssertEqual(page.frame.size, try XCTUnwrap(page.superview).bounds.size, "\(pane.title) fills the card")
            }
        }
    }

    /// Every page is to read in dark as in light. The Boosts icon, which Loon draws itself, once stayed black there.
    func testEverySidebarIconIsLightInDark() throws {
        let settings = SettingsWindowController.show(for: browser, pane: .boosts, profile: window.profileID)
        let content = try XCTUnwrap(settings.window?.contentView)
        settings.window?.appearance = NSAppearance(named: .darkAqua)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(settings.rows.count, 6)
        for row in settings.rows {
            // The icon's part of the row, before its words.
            XCTAssertGreaterThan(try brightest(in: row, width: 34), 0.6, row.pane.title)
        }
    }

    /// The same for the arrows of the Extensions page, Loon's own glyphs too.
    func testTheExtensionsArrowsAreLightInDark() async throws {
        let settings = SettingsWindowController.show(for: browser, pane: .extensions, profile: window.profileID)
        settings.window?.appearance = NSAppearance(named: .darkAqua)
        let extensions = settings.extensions
        await extensions.installPackage(at: ExtensionIntegrationTests.fixtures.appending(path: "messenger"))
        settings.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(try brightest(in: extensions.backButton, width: extensions.backButton.bounds.width), 0.6, "back")
        await extensions.keepReviewOff()
        settings.window?.contentView?.layoutSubtreeIfNeeded()
        let open = try XCTUnwrap(extensions.rows.first).openButton
        XCTAssertGreaterThan(try brightest(in: open, width: open.bounds.width), 0.6, "open")
    }

    /// The brightest pixel `view` draws in its first `width` points, of those at least a fifth opaque. A glyph inked in
    /// secondaryLabelColor is 55% opaque in Dark, and on a 1x display, as on GitHub's Macs, its thin strokes cover few
    /// pixels whole, so a cut at half passed over all of them. Colors here are not premultiplied, so a faint edge of a
    /// black glyph stays black.
    private func brightest(in view: NSView, width: CGFloat) throws -> CGFloat {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var brightest: CGFloat = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<Int(width * CGFloat(bitmap.pixelsWide) / view.bounds.width) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.2 else { continue }
                brightest = max(brightest, color.brightnessComponent)
            }
        }
        return brightest
    }

    func testTheLauncherOpensTheExtensionsPaneAndKeysMoveBetweenPanes() throws {
        XCTAssertNil(try loonMenu().item(withTitle: "Extensions…"), "extensions are managed in Settings, as in Arc")
        XCTAssertTrue(window.launcherCommands.contains(.extensions))
        window.perform(.extensions)

        let settings = try settings()
        let nsWindow = try XCTUnwrap(settings.window)
        let extensions = try XCTUnwrap(ExtensionsSettingsController.shared(for: browser))
        XCTAssertEqual(settings.pane, .extensions)
        XCTAssertEqual(nsWindow.title, "Extensions")
        XCTAssertTrue(extensions.view.window === nsWindow)
        XCTAssertEqual(extensions.profileID, window.profileID, "on the front window's profile")

        // ⌃Tab and ⌃⇧Tab move between panes as they move between tabs; ⌘W closes Settings.
        let menu = MainMenu.make()
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        aim(menu, at: [settings, appDelegate()])
        NSApp.mainMenu = menu
        try pressKeyEquivalent("\t", keyCode: 48, modifiers: .control, in: menu)
        XCTAssertEqual(settings.pane, .general, "⌃Tab goes round from the last pane to the first")
        // A made-up ⌃⇧Tab event carrying a tab character matches ⌃Tab's item, while a real one carries a back-tab
        // character; the item that owns ⌃⇧Tab is chosen instead.
        let previous = try XCTUnwrap(everyItem(menu).first {
            $0.keyEquivalent == "\t" && $0.keyEquivalentModifierMask == [.control, .shift] && !$0.isHidden
        }, "the menu bar has an item on ⌃⇧Tab")
        let tabs = try XCTUnwrap(previous.menu)
        tabs.performActionForItem(at: tabs.index(of: previous))
        XCTAssertEqual(settings.pane, .extensions)

        // The up and down arrows move between pages too, stopping at the first and last.
        XCTAssertTrue(nsWindow.makeFirstResponder(settings.rows.last))
        func arrow(_ key: NSEvent.SpecialKey, keyCode: UInt16) throws {
            try press(String(key.unicodeScalar), keyCode: keyCode, modifiers: [.function, .numericPad], in: nsWindow)
        }
        try arrow(.downArrow, keyCode: 125)
        XCTAssertEqual(settings.pane, .extensions, "nothing is below the last page")
        try arrow(.upArrow, keyCode: 126)
        XCTAssertEqual(settings.pane, .boosts)
        XCTAssertTrue(nsWindow.firstResponder === settings.rows[4], "the keyboard goes with the mark")
        try arrow(.upArrow, keyCode: 126)
        XCTAssertEqual(settings.pane, .passwords)

        let closed = expectation(forNotification: NSWindow.willCloseNotification, object: nsWindow)
        try pressKeyEquivalent("w", keyCode: 13, modifiers: .command, in: menu)
        wait(for: [closed], timeout: 1)
    }

    // MARK: Switches and their menu items

    /// The link choices live only in Settings > General, as Arc keeps them in its Links settings; the Loon menu has no
    /// copies of them.
    func testEachGeneralSwitchChangesItsStoredPreference() throws {
        XCTAssertNil(try loonMenu().item(withTitle: "Links"))
        let general = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID).general
        let cases: [(SettingsSwitch, String, () -> Bool)] = [
            (general.smallVideoSwitch, "Keep playing videos in view",
             { self.browser.store.isOn(.playingVideosStayInView) }),
            (general.littleWindowSwitch, "Open links from other apps in a little window",
             { self.browser.store.isOn(.linksFromOtherAppsInLittleWindow) }),
            (general.peekOtherSitesSwitch, "Peek other sites from favorites and kept tabs",
             { LinkSettings.load(from: self.dataDirectory).peeksOtherSites }),
            (general.shiftClickPeekSwitch, "Shift-click opens Peek",
             { LinkSettings.load(from: self.dataDirectory).shiftClickPeeks }),
        ]
        for (control, title, stored) in cases {
            XCTAssertEqual(control.accessibilityLabel(), title)
            XCTAssertEqual(control.state, .on, "\(title) is on in a new library")
            XCTAssertTrue(stored())
            control.performClick(nil)
            XCTAssertFalse(stored(), "the switch turns off \(title)")
            XCTAssertEqual(control.state, .off)
            control.performClick(nil)
            XCTAssertTrue(stored(), "and back on")
            XCTAssertEqual(control.state, .on)
        }
    }

    func testBlockAdsAndTrackersIsTheSameSwitchInPrivacyAndTheViewMenu() async throws {
        let privacy = SettingsWindowController.show(for: browser, pane: .privacy, profile: window.profileID).privacy
        await browser.contentBlocking.prepare().value
        try await wait("the list ready") { privacy.blockingNote.isHidden }
        let item = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Block Ads and Trackers"))
        func menuState() -> NSControl.StateValue {
            XCTAssertTrue(window.validateMenuItem(item))
            return item.state
        }
        XCTAssertTrue(browser.store.blocksAdsAndTrackers, "on in a new library")
        XCTAssertEqual(privacy.blockingSwitch.state, .on)
        XCTAssertEqual(menuState(), .on)

        privacy.blockingSwitch.performClick(nil)
        XCTAssertFalse(browser.store.blocksAdsAndTrackers, "the switch turns blocking off")
        XCTAssertFalse(browser.contentBlocking.isEnabled)
        XCTAssertEqual(menuState(), .off, "and the View menu shows it off")

        try performMenu("View", "Block Ads and Trackers")
        XCTAssertTrue(browser.store.blocksAdsAndTrackers, "the menu item turns it back on")
        XCTAssertEqual(privacy.blockingSwitch.state, .on, "and Privacy shows it on")
    }

    /// Intent: the launcher's search suggestions send typed words to the engine, so Settings > Privacy keeps a switch
    /// for them, on as in Arc, saved for the library (docs/privacy.md, Searches).
    func testShowSearchSuggestionsIsAPrivacySwitchKeptInTheLibrary() throws {
        let privacy = SettingsWindowController.show(for: browser, pane: .privacy, profile: window.profileID).privacy
        XCTAssertTrue(browser.store.isOn(.searchSuggestions), "on in a new library")
        XCTAssertEqual(privacy.suggestionsSwitch.state, .on)

        privacy.suggestionsSwitch.performClick(nil)
        XCTAssertFalse(browser.store.isOn(.searchSuggestions), "the switch turns suggestions off")
        XCTAssertFalse(browser.showsSearchSuggestions)
        privacy.suggestionsSwitch.performClick(nil)
        XCTAssertTrue(browser.store.isOn(.searchSuggestions))
    }

    func testAppearanceEditsTheOneLookSidebarSettingsEdits() throws {
        let settings = SettingsWindowController.show(for: browser, pane: .appearance, profile: window.profileID)
        // Under Reduce Transparency, as on GitHub's Macs, the sidebar is a solid blend whose hue is not the tint's.
        settings.root.accessibilityDisplayOptions = { (reduceTransparency: false, increaseContrast: false) }
        let look = settings.appearance.look
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(look.neutralButton.state, .on)
        XCTAssertTrue(look.hueButtons.allSatisfy(\.isHiddenOrHasHiddenAncestor), "Neutral glass has no color to choose")
        try savePictures(of: settings, "appearance-neutral")

        look.tintedButton.performClick(nil)
        XCTAssertEqual(browser.store.sidebarGlass, .tinted, "the pane saves the library's one look")
        XCTAssertFalse(look.hueButtons.contains(where: \.isHiddenOrHasHiddenAncestor), "Tinted glass shows its colors")
        look.hueButtons[2].performClick(nil)
        XCTAssertEqual(look.hueLabel.stringValue, "This space’s color: Home")
        XCTAssertEqual(browser.state.spaces[window.spaceID]?.settings.accent, RGBAColor(accentHue: 24), "a hue is the space's color")
        let orange = settings.root.tintFill.tint
        XCTAssertEqual(RGBAColor(orange).hueDegrees, 24, accuracy: 1, "Settings' own sidebar takes the tint, as the browser's does")

        // Settings follows the browser window to another space, and names it.
        let home = window.spaceID, reading = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Reading"))
        browser.setAccent(RGBAColor(sidebarHue: 175), of: reading, in: window)
        window.show(space: reading)
        XCTAssertEqual(look.hueLabel.stringValue, "This space’s color: Reading")
        XCTAssertEqual(look.hueButtons.map(\.isOn), SidebarLookController.hues.map { $0 == 175 })
        XCTAssertEqual(RGBAColor(settings.root.tintFill.tint).hueDegrees, 175, accuracy: 1)
        window.show(space: home)
        XCTAssertEqual(look.hueLabel.stringValue, "This space’s color: Home")
        XCTAssertEqual(settings.root.tintFill.tint, orange)

        window.customizeSpace(nil)
        let panel = try XCTUnwrap(window.customization)
        XCTAssertEqual(panel.glassControl.selectedSegment, 1, "Edit Space shows the look chosen in Settings")
        XCTAssertEqual(panel.accentButtons[2].state, .on)

        panel.glassControl.selectedSegment = 0
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(panel.glassControl.action), to: panel.glassControl.target, from: panel.glassControl))
        XCTAssertEqual(look.neutralButton.state, .on, "and Settings shows a choice made there")
        XCTAssertTrue(look.hueButtons.allSatisfy(\.isHiddenOrHasHiddenAncestor))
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
        XCTAssertEqual(privacy.profileMenu.choiceTitles, browser.state.orderedProfiles.map(\.name))
        XCTAssertEqual(privacy.profileMenu.value, browser.state.profiles[window.profileID]?.name, "on the front window's profile")
        XCTAssertTrue(privacy.profileMenu.choose("Work"))
        XCTAssertEqual(privacy.profileMenu.value, "Work")
        XCTAssertEqual(privacy.profileID, work)

        // Clear Browsing Data… is History > Clear Browsing Data… for the chosen profile, not the front window's, and
        // the one button the pane has for clearing: its ticks cover history and site suggestions.
        XCTAssertEqual(controls(in: privacy.view).map(spokenName(of:)).filter { $0.hasPrefix("Clear") },
                       ["Clear Browsing Data…"])
        privacy.clearBrowsingDataButton.performClick(nil)
        let prompt = try XCTUnwrap(privacy.clearBrowsingDataPrompt, "Clear Browsing Data… opens its sheet")
        XCTAssertEqual(prompt.profileID, work, "on the chosen profile")
        XCTAssertTrue(prompt.alert.informativeText.contains("“Work”"), prompt.alert.informativeText)
        for (item, tick) in prompt.ticks where (tick.state == .on) != [.history, .siteSuggestions].contains(item) {
            tick.performClick(nil)
        }
        XCTAssertEqual(prompt.chosen, [.history, .siteSuggestions])
        prompt.clear()
        await prompt.clearing?.value
        XCTAssertEqual(try browser.store.historyVisits(in: work), [], "Work's History is cleared")
        XCTAssertNil(browser.store.siteCompletion(for: "exa", in: work), "and its site suggestions")
        XCTAssertEqual(try browser.store.historyVisits(in: window.profileID).map(\.title), ["Example"],
                       "the other profile keeps its own")
        XCTAssertNotNil(browser.store.siteCompletion(for: "exa", in: window.profileID))
        XCTAssertEqual(privacy.dataNote.stringValue, "Browsing data cleared for “Work”.")
        XCTAssertNil(privacy.clearBrowsingDataPrompt, "the pane lets the sheet go once it has cleared")
    }

    /// Most people have one profile, so a menu offering only it would be a choice with nothing to choose: Privacy's
    /// profile menu shows only once there is a second profile, and General's one search tile is then a tile for each.
    func testProfilesAreNamedOnlyOnceThereIsASecondProfile() async throws {
        await browser.contentBlocking.prepare().value
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window)
        let general = settings.general, privacy = settings.privacy
        XCTAssertEqual(general.searchEngineTiles.map(\.tile.label), ["Search engine"])
        XCTAssertEqual(general.searchEngineTiles.first?.tile.identifier?.rawValue, "settings.searchEngine")
        try savePictures(of: settings, "general-one-profile")
        settings.select(.privacy)
        XCTAssertTrue(privacy.profileMenu.isHidden)
        try savePictures(of: settings, "privacy-one-profile")

        let work = ProfileID()
        try browser.tryPerform([.createProfile(id: work, name: "Work", firstSpaceID: SpaceID())])
        profileIDs.insert(work.rawValue)
        // Settings redraws from the library when it comes forward again (`windowDidBecomeKey`).
        settings.reload()
        let names = browser.state.orderedProfiles.map(\.name)
        XCTAssertEqual(general.searchEngineTiles.map(\.tile.label), names)
        XCTAssertEqual(general.searchEngineTiles.map { spokenName(of: $0.tile) }, names.map { "Search engine for \($0)" })
        XCTAssertFalse(privacy.profileMenu.isHidden)
        XCTAssertEqual(privacy.profileMenu.choiceTitles, names)
        for pane in [SettingsPane.general, .privacy] {
            settings.select(pane)
            let loop = try tabLoop(in: nsWindow, from: settings.rows[SettingsPane.allCases.firstIndex(of: pane)!])
            for tile in general.searchEngineTiles.map(\.tile) + [privacy.profileMenu] where tile.window === nsWindow {
                XCTAssertTrue(loop.contains { $0 === tile }, "\(pane.title): Tab reaches \(spokenName(of: tile))")
            }
            try savePictures(of: settings, "\(pane.rawValue)-two-profiles")
        }
    }

    func testTheDefaultBrowserRowFollowsMacOSAndAsksAsTheMenuItemDoes() async throws {
        let handlers = try useStandInDefaultBrowser()
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let general = settings.general
        XCTAssertTrue(general.defaultBrowserStatus.isHidden)
        XCTAssertFalse(general.makeDefaultButton.isHidden)
        XCTAssertTrue(general.makeDefaultButton.isEnabled)
        XCTAssertEqual(general.makeDefaultButton.toolTip, "Links from other apps open in another browser.")
        XCTAssertEqual(spokenName(of: general.makeDefaultButton), "Make Loon the Default Browser…")

        general.makeDefaultButton.performClick(nil)
        XCTAssertFalse(general.makeDefaultButton.isEnabled, "no second confirmation while macOS asks")
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Waiting for your answer…")
        XCTAssertEqual(general.defaultBrowserStatus.accessibilityLabel(), "Waiting for your answer in macOS’s confirmation.")
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http", "https"], "macOS was asked for each scheme, as from the menu")
        XCTAssertEqual(general.defaultBrowserStatus.stringValue, "Loon ✓")
        XCTAssertEqual(general.defaultBrowserStatus.accessibilityLabel(), "Loon is the default browser.")
        XCTAssertFalse(general.defaultBrowserStatus.isHidden)
        XCTAssertTrue(general.makeDefaultButton.isHidden, "nothing is left to ask macOS")
        try savePictures(of: settings, "general-default-browser")
        let item = try XCTUnwrap(try loonMenu().items.first { $0.action == #selector(AppDelegate.makeDefaultBrowser(_:)) })
        XCTAssertFalse(appDelegate().validateMenuItem(item))
        XCTAssertEqual(item.title, "Loon Is the Default Browser")

        // The person picks another browser in System Settings; Settings coming forward shows it.
        handlers.handlers["https"] = DefaultBrowserTests.arc
        settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: settings.window))
        XCTAssertTrue(general.defaultBrowserStatus.isHidden)
        XCTAssertFalse(general.makeDefaultButton.isHidden)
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
            ("privacy", "Privacy Settings", .privacy), ("boosts settings", "Boosts Settings", .boosts),
            ("extensions", "Extensions", .extensions),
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

    /// Asked for as choosing what color the search bar is: Settings > Appearance > Launcher highlight fills the
    /// launcher's chosen row with the color picked there, a light one deepened until its white words read, and Each
    /// space's accent puts the space's own color back.
    func testTheLauncherHighlightPickedInAppearanceFillsTheLaunchersChosenRow() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        func chosenRowFill(picture: String? = nil) async throws -> NSColor {
            window.showCommandBar(nil)
            let bar = try XCTUnwrap(window.commandBar)
            defer { bar.close(restoringFocus: false) }
            bar.setQuery("page")
            XCTAssertEqual(bar.selectedIndex, 0)
            if let picture { try await saveScreenshot(picture, appearance: .aqua) }
            let plate = try XCTUnwrap(bar.overlay.table.rowView(atRow: 0, makeIfNecessary: true) as? CommandBarRowView)
            return try XCTUnwrap(plate.accent.usingColorSpace(.sRGB))
        }
        func components(_ color: NSColor) -> [Int] {
            [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        let spaceFill = try await chosenRowFill()

        let appearance = SettingsWindowController.show(for: browser, pane: .appearance, profile: window.profileID).appearance
        XCTAssertEqual(appearance.spaceAccentSwatch.isOn, true, "a new library highlights with each space's accent")
        appearance.highlightSwatches[6].performClick(nil)
        XCTAssertEqual(AppearanceSettingsPane.highlightPresets[6].name, "Pink")
        XCTAssertEqual(browser.store.launcherHighlight, AppearanceSettingsPane.highlightPresets[6].color)
        XCTAssertEqual(appearance.highlightSwatches.map(\.isOn), (0..<8).map { $0 == 6 })
        XCTAssertEqual(appearance.highlightName.stringValue, "Pink")
        XCTAssertEqual(appearance.spaceAccentSwatch.isOn, false)
        let pink = try await chosenRowFill(picture: "launcher-highlight-pink")
        XCTAssertEqual(components(pink), [214, 32, 107], "the pink swatch fills the row as it shows")
        XCTAssertEqual(components(try XCTUnwrap(appearance.sample.fill.usingColorSpace(.sRGB))), [214, 32, 107], "and the sample under the swatches")

        // Arc's own highlight, read from a screenshot of its search bar, is too light for white words.
        appearance.otherColorButton.performClick(nil)
        let panel = NSColorPanel.shared
        panel.color = NSColor(srgbRed: 144 / 255.0, green: 149 / 255.0, blue: 251 / 255.0, alpha: 1)
        // The panel sends its action as a person's pick in it does.
        XCTAssertTrue(NSApp.sendAction(#selector(AppearanceSettingsPane.colorPanelChanged(_:)), to: appearance, from: panel))
        XCTAssertTrue(appearance.highlightSwatches.allSatisfy { !$0.isOn }, "no preset is marked for another color")
        XCTAssertFalse(appearance.otherSwatch.isHidden)
        XCTAssertTrue(appearance.otherSwatch.isOn, "the other color's swatch is marked")
        let deepened = try await chosenRowFill(picture: "launcher-highlight-arc-color")
        XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(.white, deepened), 4.5, "white words read on \(deepened)")
        XCTAssertLessThan(components(deepened)[2], 251, "deepened from the color picked")
        XCTAssertEqual(deepened.hueComponent * 360, 237.2, accuracy: 1, "keeping the picked hue, 237.2°")
        XCTAssertEqual(components(try XCTUnwrap(appearance.sample.fill.usingColorSpace(.sRGB))), components(deepened),
                       "the sample shows the color as the launcher deepens it")

        appearance.spaceAccentSwatch.performClick(nil)
        XCTAssertNil(browser.store.launcherHighlight)
        let back = try await chosenRowFill()
        XCTAssertEqual(components(back), components(spaceFill), "the space's own color is back")
    }

    /// With Keyboard Navigation off, as macOS ships, Tab still reaches every control of every page, Space presses the
    /// one Tab reached, and VoiceOver has a name to read for each.
    /// Of the sidebar's rows it stops only at the one shown, as at a group of radio buttons; the arrow keys reach the others.
    func testTabReachesEveryControlOfEveryPaneAndEachHasAName() async throws {
        _ = try useStandInDefaultBrowser()
        browser.setSidebarGlass(.tinted, in: window)
        await browser.contentBlocking.prepare().value
        let settings = SettingsWindowController.show(for: browser, pane: .general, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window)
        for pane in SettingsPane.allCases {
            settings.select(pane)
            try savePictures(of: settings, "\(pane.rawValue)-tinted")
            let every = controls(in: try XCTUnwrap(nsWindow.contentView))
            for control in every {
                XCTAssertFalse(spokenName(of: control).isEmpty,
                               "\(pane.title): \(control.identifier?.rawValue ?? "\(control)") has a name VoiceOver reads")
            }
            let shown = every.filter { ($0 as? SettingsSidebarRow)?.isSelected ?? true }
            let loop = try tabLoop(in: nsWindow, from: try XCTUnwrap(shown.first))
            for control in shown {
                let name = control.identifier?.rawValue ?? "\(control)"
                XCTAssertTrue(loop.contains { $0 === control }, "\(pane.title): Tab reaches \(name)")
            }
        }

        settings.select(.general)
        let first = settings.general.littleWindowSwitch
        XCTAssertTrue(nsWindow.makeFirstResponder(settings.general.shiftClickPeekSwitch))
        for _ in 0..<10 where nsWindow.firstResponder !== first { try press("\t", keyCode: 48, in: nsWindow) }
        XCTAssertTrue(nsWindow.firstResponder === first)
        try press(" ", keyCode: 49, in: nsWindow)
        XCTAssertFalse(browser.opensLinksInLittleWindow, "Space flips the switch Tab reached")
    }

    /// Asked for as one list with a page for each extension: the back arrow, Escape and ⌘[ each return to the list, and
    /// with Keyboard Navigation off Tab reaches every control of the list, an extension's page and its review.
    func testAnExtensionsPageGoesBackAndTabReachesItsControls() async throws {
        let settings = SettingsWindowController.show(for: browser, pane: .extensions, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window), extensions = settings.extensions
        let menu = MainMenu.make()
        aim(menu, at: [settings, appDelegate()])
        let back = try XCTUnwrap(everyItem(menu).first { $0.keyEquivalent == "[" && $0.keyEquivalentModifierMask == [.command] })
        func check(_ page: String) throws {
            XCTAssertTrue(nsWindow.firstResponder === settings.root, "\(page): nothing is ringed on a page just shown")
            let every = controls(in: try XCTUnwrap(nsWindow.contentView)).filter { ($0 as? SettingsSidebarRow)?.isSelected ?? true }
            for control in every { XCTAssertFalse(spokenName(of: control).isEmpty, "\(page): \(control) has a name") }
            let loop = try tabLoop(in: nsWindow, from: try XCTUnwrap(every.first))
            for control in every {
                XCTAssertTrue(loop.contains { $0 === control }, "\(page): Tab reaches \(control.identifier?.rawValue ?? "\(control)")")
            }
            XCTAssertTrue(nsWindow.makeFirstResponder(settings.root))
        }
        XCTAssertFalse(settings.validateMenuItem(back), "the list has nothing to go back to")

        let installed = await extensions.installPackage(at: ExtensionIntegrationTests.fixtures.appending(path: "messenger"))
        let id = try XCTUnwrap(installed)
        try check("review")
        try press("\u{1b}", keyCode: 53, in: nsWindow)
        XCTAssertNil(extensions.selectedID, "Escape returns to the list")
        await extensions.setEnabled(true, for: id)
        extensions.open(id)
        try check("detail")
        XCTAssertTrue(settings.validateMenuItem(back))
        try pressKeyEquivalent("[", keyCode: 33, modifiers: .command, in: menu)
        XCTAssertNil(extensions.selectedID, "⌘[ returns to the list")
        try check("list")
        let row = try XCTUnwrap(extensions.rows.first)
        row.openButton.performClick(nil)
        XCTAssertEqual(extensions.selectedID, id)
        extensions.backButton.performClick(nil)
        XCTAssertNil(extensions.selectedID, "the arrow returns to the list")
        try press("\t", keyCode: 48, in: nsWindow)
        XCTAssertTrue(nsWindow.firstResponder === row.openButton, "Tab goes on from the extension just left")

        extensions.open(id)
        SettingsWindowController.show(for: browser)
        XCTAssertEqual(extensions.selectedID, id, "⌘, leaves the page as it was")
        SettingsWindowController.show(for: browser, pane: .extensions)
        XCTAssertNil(extensions.selectedID, "asked for by name, Extensions opens on its list")
    }

    /// Pictures of the Extensions page with one and several extensions, and of a page and a review, neutral and tinted, at
    /// the window's first and smallest sizes. A long name and long sites stay inside their tiles.
    func testExtensionTilesHoldLongNamesAndSites() async throws {
        let settings = SettingsWindowController.show(for: browser, pane: .extensions, profile: window.profileID)
        let nsWindow = try XCTUnwrap(settings.window), extensions = settings.extensions
        let folder = dataDirectory.appending(path: "long", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "version": "2026.12.1015", "permissions": ["storage", "declarativeNetRequestWithHostAccess", "tabs"],
            "name": "Coupon Finder, Price History and Automatic Discounts for Every Shop",
            "host_permissions": ["https://*.checkout.international-store-front.example.com/*", "<all_urls>"],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
        func fixture(_ name: String) -> URL { ExtensionIntegrationTests.fixtures.appending(path: name) }
        func shoot(_ name: String) throws {
            for size in [NSSize(width: 640, height: 440), NSSize(width: 720, height: 540)] {
                nsWindow.setContentSize(size)
                nsWindow.contentView?.layoutSubtreeIfNeeded()
                for tile in tiles(in: extensions.view) where !tile.isHiddenOrHasHiddenAncestor {
                    for part in tile.subviews {
                        XCTAssertTrue(tile.bounds.contains(part.frame), "\(name): \(tile.titleLabel.stringValue) holds \(part) at \(size)")
                    }
                }
                try savePictures(of: settings, "extensions-\(name)-\(Int(size.width))")
            }
        }
        let long = await extensions.installPackage(at: folder)
        try shoot("review-long")
        await extensions.keepReviewOff()
        try shoot("one")
        await extensions.installPackage(at: fixture("messenger"))
        try shoot("review")
        extensions.setReviewChoice("storage", true)
        await extensions.approveReview()
        browser.setSidebarGlass(.tinted, in: window)
        try shoot("detail-tinted")
        await extensions.installPackage(at: fixture("broken-worker"))
        await extensions.approveReview()
        try shoot("problem")
        await extensions.installPackage(at: fixture("capabilities"))
        try shoot("review-unsupported")
        extensions.goBack()
        try shoot("many")
        extensions.open(try XCTUnwrap(long))
        try shoot("detail-long")
    }

    func tiles(in view: NSView) -> [SettingTile] {
        view.subviews.flatMap { ($0 as? SettingTile).map { [$0] } ?? tiles(in: $0) }
    }

    // MARK: Boosts

    /// Asked for as getting to a site's Boost more easily: Edit in Settings > Boosts goes to the tab already open on the
    /// Boost's site, or opens the site in a new one, and shows the Boost's panel over the page.
    func testEditOpensTheBoostsSiteWithItsPanel() async throws {
        let page = try await openTab("/page/one", title: "Page one")
        var boost = try XCTUnwrap(Boost(name: "Big type", url: server.url("/page/one")))
        boost.css = "body { font-size: 20px }"
        try browser.tryPerform([.addBoost(boost)])
        let blank = try XCTUnwrap(window.newTab())
        XCTAssertTrue(window.selectedTab === blank)
        let settings = SettingsWindowController.show(for: browser, pane: .boosts, profile: window.profileID)
        let row = try XCTUnwrap(settings.boostsIfShown?.yourRows.first)
        try savePictures(of: settings, "boosts-own")

        row.edit.performClick(nil)
        XCTAssertTrue(window.selectedTab === page, "the tab open on the site comes forward")
        XCTAssertEqual(window.focusedPane.boostEditor?.name.stringValue, "Big type", "with the Boost's panel over its page")

        window.close(page)
        row.edit.performClick(nil)
        let opened = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(opened === page || opened === blank, "a site with no open tab opens in a new one")
        XCTAssertEqual(browser.state.nodes[opened.nodeID]?.url?.host(), "127.0.0.1")
        XCTAssertNil(window.focusedPane.boostEditor, "no page has loaded yet to show the panel over")
        // A Boost's site has no port, and nothing answers at its own; the test's server stands in for it.
        opened.load(server.url("/page/two"))
        try await wait("the panel over the page") { self.window.focusedPane.boostEditor?.name.stringValue == "Big type" }
    }
}
