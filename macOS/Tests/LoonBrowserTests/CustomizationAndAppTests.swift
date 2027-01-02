// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Per-space customization through the real panel, and web apps in their own windows.
@MainActor
final class CustomizationAndAppTests: ShellTestCase {
    var state: BrowserState { browser.state }

    func testProfileOperationsLiveOnlyInFileMenu() throws {
        let bar = window.sidebar.spaceBar
        XCTAssertFalse(bar.chipStrip.isHidden)
        XCTAssertFalse(bar.trayButton.isHiddenOrHasHiddenAncestor)
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
        menu.rebuild(for: window)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       [state.selectedProfile.name, "New Profile", "Rename Profile…", "Move Profile Up", "Move Profile Down", "Delete Profile…"])
        XCTAssertTrue(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    /// File > Profiles offers only what can act on the shown profile: with one profile, Move Profile Up, Move Profile
    /// Down and Delete Profile… are dimmed rather than ending in a refusal notice; the first of two moves only down
    /// and the second only up.
    func testProfilesMenuOffersOnlyWhatCanAct() throws {
        func enabled() throws -> [String: Bool] {
            let menu = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
            menu.rebuild(for: window)
            return Dictionary(uniqueKeysWithValues: menu.items.filter { $0.action != nil }.map { ($0.title, window.validateMenuItem($0)) })
        }
        var items = try enabled()
        XCTAssertEqual(items["New Profile"], true)
        XCTAssertEqual(items["Rename Profile…"], true)
        XCTAssertEqual(items["Move Profile Up"], false)
        XCTAssertEqual(items["Move Profile Down"], false)
        XCTAssertEqual(items["Delete Profile…"], false, "the last profile can't be deleted")

        browser.newProfileEngineHandler = { .webkit }
        window.newProfile(nil)
        window.customization = nil
        XCTAssertEqual(state.orderedProfiles.last?.id, window.profileID, "the window shows the new profile")
        items = try enabled()
        XCTAssertEqual(items["Move Profile Up"], true)
        XCTAssertEqual(items["Move Profile Down"], false)
        XCTAssertEqual(items["Delete Profile…"], true)

        window.show(space: state.orderedProfiles[0].lastSelectedSpaceID)
        items = try enabled()
        XCTAssertEqual(items["Move Profile Up"], false)
        XCTAssertEqual(items["Move Profile Down"], true)
        XCTAssertNil(browser.lastNotice, "nothing was refused")
    }

    /// New Profile asks which engine the profile runs on (the Chromium profiles plan: "New Profile offers WebKit,
    /// the default, or Chromium, fixed for the profile"), and Cancel makes nothing.
    func testNewProfileAsksForItsEngineAndCancelMakesNone() throws {
        var asked = 0
        browser.newProfileEngineHandler = { asked += 1; return .chromium }
        window.newProfile(nil)
        XCTAssertEqual(asked, 1)
        let made = window.profileID
        XCTAssertEqual(state.profiles[made]?.engine, .chromium)
        XCTAssertEqual(state.profiles.count, 2)

        browser.newProfileEngineHandler = { nil }
        window.newProfile(nil)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(state.profiles.count, 2, "Cancel makes no profile")
        XCTAssertEqual(window.profileID, made)
    }

    /// Review of the landing: File > Profiles and Tabs > Split With Open Tab read only the key window, so they opened
    /// empty while Settings or another window that is not a browser window was key.
    func testProfilesAndSplitMenusActOnTheBrowserWindowWhileSettingsIsInFront() async throws {
        let docs = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        _ = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        // Hidden test windows never become key, so AppKit's key window is nil here: no browser window is key either.
        XCTAssertFalse(NSApp.keyWindow?.windowController is BrowserWindowController)
        let menus = MainMenu.make()
        let profiles = try XCTUnwrap(menus.item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
        profiles.menuNeedsUpdate(profiles)
        let current = profiles.items.first { $0.state == .on }
        XCTAssertEqual(current?.title, state.selectedProfile.name, "the window's profile is listed and checked: \(profiles.items.map(\.title))")
        XCTAssertTrue(current?.target === window, "and the profile commands act on that window")
        let split = try XCTUnwrap(menus.item(withTitle: "Tabs")?.submenu?.item(withTitle: "Split With Open Tab")?.submenu as? WindowMenu)
        split.menuNeedsUpdate(split)
        let choice = try XCTUnwrap(split.items.first { $0.representedObject as? NodeID == docs.nodeID },
                                   "the other open tab is offered: \(split.items.map(\.title))")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(choice.action), to: choice.target, from: choice))
        XCTAssertEqual(window.shownSplit?.members, [chat.nodeID, docs.nodeID], "choosing it splits the browser window")
    }

    /// Edit Space sets one glass and one strength (18 % at first) for every space and window, a new profile's included,
    /// and one space's color, its accent (the approved plan for Loon's space-switch animation: each space draws its own
    /// color). Both are kept after relaunch. A space button's menu edits that button's space.
    func testEditSpaceSetsOneStrengthForEverySpaceAndAColorForOne() async throws {
        let sidebar = window.sidebar, home = window.spaceID
        let materials = sequence(first: sidebar.view, next: { $0.superview }).filter { $0 is NSVisualEffectView }
        XCTAssertEqual(materials.count, 1, "one native sidebar material, the window's own")
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(window.space.settings.tint.alpha, 0)
        let research = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Research"))
        let otherWindow = browser.openWindow()
        otherWindow.show(space: research)
        XCTAssertEqual(state.selectedSpaceID, research)
        XCTAssertNotEqual(state.spaces[research]?.settings.accent, state.spaces[home]?.settings.accent)
        // Never write the user's accessibility defaults. AppKit can normalize a requested high-contrast
        // appearance to plain Aqua/Dark Aqua when the system Increase Contrast setting is off.
        for shown in [sidebar, otherWindow.sidebar] { shown.accessibilityDisplayOptions = { (false, false) } }
        window.window?.appearance = NSAppearance(named: .aqua)
        browser.refreshWindows()
        func paintedAlpha(_ shown: SidebarViewController = sidebar) throws -> CGFloat {
            shown.background.displayIfNeeded()
            return try XCTUnwrap(shown.background.layer?.backgroundColor).alpha
        }
        XCTAssertEqual(try paintedAlpha(), 0, "Neutral Glass paints no tint over the native material")
        XCTAssertEqual(try paintedAlpha(otherWindow.sidebar), 0)

        window.show(space: home)
        window.customizeSpace(nil)
        let editor = try XCTUnwrap(window.customization)
        XCTAssertEqual(editor.glassControl.selectedSegment, 0, "Neutral Glass")
        XCTAssertTrue(editor.strengthSlider.isHiddenOrHasHiddenAncestor, "Neutral Glass shows no strength to set")
        let neutralHeight = editor.preferredContentSize.height

        choose(.tinted, in: editor)
        XCTAssertEqual(browser.sidebarGlass, .tinted)
        XCTAssertFalse(editor.strengthSlider.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(editor.preferredContentSize.height, neutralHeight, "the panel grows to show the strength")
        XCTAssertEqual(markedColors(editor), [232], "the first space's color")
        // All eight colors and the custom one fit the panel at full size, before and after switching to Neutral and
        // back, which hides and shows the strength and lays the panel out again.
        try assertEveryColorFits(editor)
        choose(.neutral, in: editor)
        XCTAssertEqual(editor.preferredContentSize.height, neutralHeight, accuracy: 0.5, "and returns to its Neutral height")
        choose(.tinted, in: editor)
        try assertEveryColorFits(editor)
        // Choosing the chosen glass or color again keeps its mark.
        choose(.tinted, in: editor)
        try colorButton(232, in: editor).performClick(nil)
        XCTAssertEqual(editor.glassControl.selectedSegment, 1)
        XCTAssertEqual(markedColors(editor), [232])
        XCTAssertEqual(editor.strengthSlider.doubleValue, 18, "the accepted strength")
        XCTAssertEqual(editor.strengthLabel.stringValue, "18%")
        // Home's color changes Home only; the strength reaches every space in every window at once.
        let researchAccent = try XCTUnwrap(state.spaces[research]).settings.accent
        let rows = state.spaces.mapValues(\.settings.tint)
        try colorButton(24, in: editor).performClick(nil)
        editor.strengthSlider.doubleValue = 40
        send(editor.strengthSlider)
        XCTAssertEqual(editor.strengthLabel.stringValue, "40%")
        let look = RGBAColor(sidebarHue: 24, alpha: 0.4)
        XCTAssertEqual(state.spaces[home]?.settings.accent, RGBAColor(accentHue: 24))
        XCTAssertEqual(state.spaces[research]?.settings.accent, researchAccent, "another space keeps its color")
        XCTAssertEqual(browser.store.sidebarStrength, 0.4, "the library keeps one strength")
        XCTAssertEqual(state.spaces.mapValues(\.settings.tint), rows, "and rewrites no space's own tint")
        XCTAssertEqual(RGBAColor(sidebar.background.tint), look)
        XCTAssertEqual(RGBAColor(otherWindow.sidebar.background.tint).hueDegrees, researchAccent.hueDegrees, accuracy: 1)
        for shown in [sidebar, otherWindow.sidebar] { XCTAssertEqual(try paintedAlpha(shown), 0.4, accuracy: 0.001) }
        XCTAssertEqual(RGBAColor(try XCTUnwrap(window.pageArea.view as? TintedView).tint),
                       RGBAColor(SidebarChrome.gutter(tint: look, appearance: sidebar.view.effectiveAppearance)),
                       "the gutter around the page follows the space's color")

        // A new profile's first space draws its own color at the one strength.
        let profiles = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
        profiles.menuNeedsUpdate(profiles)
        let newProfile = try XCTUnwrap(profiles.items.first { $0.title == "New Profile" }, "\(profiles.items.map(\.title))")
        let firstProfile = window.profileID
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(newProfile.action), to: newProfile.target, from: newProfile))
        let switched = try XCTUnwrap(newProfile.target as? BrowserWindowController)
        window.customization = nil
        otherWindow.customization = nil
        XCTAssertNotEqual(switched.profileID, firstProfile)
        XCTAssertEqual(switched.space.name, "Home")
        switched.sidebar.accessibilityDisplayOptions = { (false, false) }
        browser.refreshWindows()
        XCTAssertEqual(RGBAColor(switched.sidebar.background.tint).hueDegrees, switched.space.settings.accent.hueDegrees, accuracy: 1)
        XCTAssertEqual(try paintedAlpha(switched.sidebar), 0.4, accuracy: 0.001)
        editor.strengthSlider.doubleValue = 30
        send(editor.strengthSlider)
        for shown in [sidebar, otherWindow.sidebar] { XCTAssertEqual(try paintedAlpha(shown), 0.3, accuracy: 0.001) }
        editor.strengthSlider.doubleValue = 40
        send(editor.strengthSlider)
        window.show(space: home)
        otherWindow.show(space: research)

        // Reduced transparency and increased contrast, each on its own, keep the solid fallback at the strongest look.
        for (reduce, contrast, solid) in [(true, false, true), (false, false, false), (false, true, true), (false, false, false)] {
            sidebar.accessibilityDisplayOptions = { (reduce, contrast) }
            // Deliver the normal notification to this hidden test process, without changing system settings.
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            let expected = solid ? 1 : 0.4
            try await wait("accessibility change updates the sidebar") { abs(sidebar.background.tint.alphaComponent - expected) < 0.001 }
            XCTAssertEqual(try paintedAlpha(), expected, accuracy: 0.001)
            XCTAssertEqual(RGBAColor(sidebar.background.tint), solid ? RGBAColor(sidebar.chrome.background) : look,
                           "reduce \(reduce), contrast \(contrast)")
        }
        _ = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Errands"))

        // The space buttons still work beside the look, and their menu's Edit Space… edits that button's space.
        let bar = sidebar.spaceBar
        XCTAssertEqual(bar.chips.count, 3)
        let first = try XCTUnwrap(bar.chips.first), second = try XCTUnwrap(bar.chips.dropFirst().first)
        XCTAssertTrue(window.window!.makeFirstResponder(first))
        first.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.window!.windowNumber, context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124)))
        XCTAssertEqual(window.spaceID, research)
        XCTAssertTrue(second.isSelectedSpace)
        XCTAssertTrue(window.window?.firstResponder === second)
        XCTAssertEqual(second.toolTip, "Research")
        first.performClick(nil)
        XCTAssertEqual(window.spaceID, home)
        XCTAssertNil(second.menu?.item(withTitle: "Edit Sidebar Look…"), "Edit Space holds the look")
        let menuItem = try XCTUnwrap(second.menu?.item(withTitle: "Edit Space…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menuItem.action), to: menuItem.target, from: menuItem))
        let other = try XCTUnwrap(window.customization)
        XCTAssertEqual(other.spaceID, research)
        try colorButton(175, in: other).performClick(nil)
        XCTAssertEqual(state.spaces[research]?.settings.accent, RGBAColor(accentHue: 175), "the space whose button was clicked")
        XCTAssertEqual(state.spaces[home]?.settings.accent, RGBAColor(accentHue: 24), "and not another")
        XCTAssertEqual(RGBAColor(sidebar.background.tint).hueDegrees, 175, accuracy: 1, "the window shows that space's color")
        XCTAssertEqual(sidebar.background.tint.alphaComponent, 0.4, accuracy: 0.001)

        try relaunch()
        XCTAssertEqual(browser.sidebarGlass, .tinted, "the setting survives relaunch")
        window.show(space: home)
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        browser.refreshWindows()
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), look, "the look survives relaunch")
        window.customizeSpace(nil)
        let restored = try XCTUnwrap(window.customization)
        XCTAssertEqual(restored.glassControl.selectedSegment, 1)
        XCTAssertEqual(markedColors(restored), [24])
        XCTAssertEqual(restored.strengthSlider.doubleValue, 40)
        choose(.neutral, in: restored)
        XCTAssertTrue(restored.strengthSlider.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(try paintedAlpha(window.sidebar), 0, "Neutral Glass in every space")
        try relaunch()
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(browser.store.sidebarStrength, 0.4, "Neutral Glass leaves the chosen strength stored")
        XCTAssertEqual(state.spaces[home]?.settings.accent, RGBAColor(accentHue: 24), "and the space's color")
    }

    /// A web app's window draws the color of the space last shown in the app's profile, and a little window its own
    /// space's (the approved plan for Loon's space-switch animation: these windows draw their space's color too).
    func testWebAppAndLittleWindowsDrawTheirSpacesColor() throws {
        let home = window.spaceID, reading = SpaceID(), app = NodeID(), work = ProfileID(), office = SpaceID()
        profileIDs.insert(work.rawValue)
        try browser.tryPerform([
            .createSpace(id: reading, profileID: window.profileID, name: "Reading"),
            .addWebApp(id: app, url: server.url("/page/app"), title: "App", displayMode: .window, at: Location(.kept(window.profileID))),
            .createProfile(id: work, name: "Work", firstSpaceID: office),
        ])
        for (space, hue) in [(home, 24.0), (reading, 205), (office, 330)] {
            browser.setAccent(RGBAColor(sidebarHue: hue), of: space, in: window)
        }
        browser.setSidebarGlass(.tinted, in: window)
        window.show(space: home)
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/little")))
        XCTAssertEqual(RGBAColor(appWindow.bar.tint), RGBAColor(sidebarHue: 24, alpha: 0.18))
        XCTAssertEqual(RGBAColor(little.bar.tint), RGBAColor(sidebarHue: 24, alpha: 0.18))
        window.show(space: reading)
        XCTAssertEqual(RGBAColor(appWindow.bar.tint), RGBAColor(sidebarHue: 205, alpha: 0.18))
        XCTAssertEqual(RGBAColor(little.bar.tint), RGBAColor(sidebarHue: 24, alpha: 0.18), "a little window keeps its space's")
        window.show(space: office)
        XCTAssertEqual(RGBAColor(appWindow.bar.tint), RGBAColor(sidebarHue: 205, alpha: 0.18), "not another profile's space's")
        browser.setAccent(RGBAColor(sidebarHue: 268), of: home, in: window)
        XCTAssertTrue(browser.setSidebarStrength(0.4, in: window))
        XCTAssertEqual(RGBAColor(little.bar.tint), RGBAColor(sidebarHue: 268, alpha: 0.4))
        XCTAssertEqual(RGBAColor(appWindow.bar.tint), RGBAColor(sidebarHue: 205, alpha: 0.4))
    }

    /// The hues of the colors Edit Space marks as chosen.
    func markedColors(_ panel: SpaceCustomizationController) -> [Double] {
        zip(panel.accentButtons, SidebarLookController.hues).filter { $0.0.state == .on }.map(\.1)
    }

    func colorButton(_ hue: Double, in panel: SpaceCustomizationController) throws -> NSButton {
        try XCTUnwrap(zip(panel.accentButtons, SidebarLookController.hues).first { $0.1 == hue }?.0)
    }

    /// Picks Neutral or Tinted Glass in Edit Space, as a click on its segment does.
    func choose(_ glass: SidebarGlass, in panel: SpaceCustomizationController) {
        panel.glassControl.selectedSegment = glass == .tinted ? 1 : 0
        send(panel.glassControl)
    }

    /// The library an older build saved (`Fixtures/pre-rename-library`: Studio's tint chosen at 0.2, Errands made with
    /// the old 0.12 default) opens in Neutral Glass. Errands keeps its hue with no strength of its own, and Studio
    /// keeps 0.2. Tinted Glass with no strength saved draws each space at its own; choosing Tinted Glass in Edit Space
    /// saves the strength it shows for every space and rewrites neither space.
    func testAnOlderLibrarysDefaultTintOpensNeutralWhileAChosenStrengthSurvives() throws {
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        browser.shutDown()
        for suffix in ["", "-wal", "-shm", ".lock"] {
            try? FileManager.default.removeItem(at: dataDirectory.appending(path: StorageNames.database + suffix))
        }
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/pre-rename-library/crs.sqlite", withExtension: nil))
        try FileManager.default.copyItem(at: fixture, to: dataDirectory.appending(path: StorageNames.Legacy.crs.database))
        try openBrowser()
        window = browser.openWindow()
        let spaces = Dictionary(uniqueKeysWithValues: state.spaces.values.map { ($0.name, $0.id) })
        let studio = try XCTUnwrap(spaces["Studio"]), errands = try XCTUnwrap(spaces["Errands"])
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(state.spaces[errands]?.settings.tint, RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0),
                       "the old default strength is retired, its hue kept")
        XCTAssertEqual(state.spaces[studio]?.settings.tint, RGBAColor(red: 0.17, green: 0.62, blue: 0.56, alpha: 0.2),
                       "a chosen strength survives")

        let second = browser.openWindow()
        second.show(space: errands)
        window.show(space: studio)
        for shown in [window.sidebar, second.sidebar] { shown.accessibilityDisplayOptions = { (false, false) } }
        browser.refreshWindows()
        XCTAssertEqual(window.sidebar.background.tint.alphaComponent, 0, "Studio opens in Neutral Glass")
        XCTAssertEqual(second.sidebar.background.tint.alphaComponent, 0, "Errands opens in Neutral Glass")
        let rows = state.spaces.mapValues(\.settings.tint)
        // As a library left in Tinted Glass with no strength saved.
        try browser.store.setSidebarGlass(.tinted)
        browser.refreshWindows()
        XCTAssertEqual(window.sidebar.background.tint.alphaComponent, 0.2, accuracy: 0.001, "Studio at its own strength")
        XCTAssertEqual(second.sidebar.background.tint.alphaComponent, 0.18, accuracy: 0.001, "Errands at the default strength")
        // A strength kept from before the editor, below the 5 % it offers, is shown as drawn.
        var faint = try XCTUnwrap(state.spaces[studio]).settings
        faint.tint.alpha = 0.01
        browser.perform([.updateSpaceSettings(studio, faint)], in: window)
        window.customizeSpace(nil)
        let editor = try XCTUnwrap(window.customization)
        XCTAssertEqual(window.sidebar.background.tint.alphaComponent, 0.01, accuracy: 0.001)
        XCTAssertEqual(editor.strengthLabel.stringValue, "1%")
        XCTAssertEqual(editor.strengthSlider.doubleValue, 5, "the slider shows the nearest it offers")
        window.customization = nil
        faint.tint.alpha = 0.2
        browser.perform([.updateSpaceSettings(studio, faint)], in: window)
        try browser.store.setSidebarGlass(.neutral)
        browser.setSidebarGlass(.tinted, in: window)
        XCTAssertEqual(browser.store.sidebarStrength, 0.2, "the strength the editor showed, from the space shown")
        for (shown, space) in [(window!, studio), (second, errands)] {
            let drawn = RGBAColor(shown.sidebar.background.tint), accent = try XCTUnwrap(state.spaces[space]).settings.accent
            XCTAssertEqual(drawn.alpha, 0.2, accuracy: 0.001)
            XCTAssertEqual(drawn.hueDegrees, accent.hueDegrees, accuracy: 1, "each space draws its own color")
        }
        XCTAssertEqual(state.spaces.mapValues(\.settings.tint), rows, "neither space is rewritten")
    }

    func send(_ control: NSControl) {
        XCTAssertTrue(NSApp.sendAction(control.action!, to: control.target, from: control))
    }

    func endEditing(_ field: NSTextField, in panel: SpaceCustomizationController, text: String) {
        field.stringValue = text
        panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }

    /// Renders the panel in a borderless window that is never ordered in.
    func savePanel(_ name: String, _ panel: NSViewController) throws {
        let host = NSWindow(contentRect: panel.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentViewController = panel
        defer { host.contentViewController = nil }
        try saveViewScreenshot(name, view: try XCTUnwrap(host.contentView))
    }

    /// Spaces saved in the pink and the purple earlier builds gave a profile's fourth and fifth space still show their
    /// color marked in both pickers (one list of colors, marked alike in both), and one far from all eight shows none:
    /// Edit Space then marks its custom color dot instead, filled with that color.
    func testBothPickersMarkTheColorNearestASpacesOwn() throws {
        window.customizeSpace(nil)
        let panel = try XCTUnwrap(window.customization)
        let look = SidebarLookController(application: browser, window: window, place: .settings)
        _ = look.view
        for (accent, marked) in [(RGBAColor(red: 0.80, green: 0.27, blue: 0.47), 3), (RGBAColor(red: 0.53, green: 0.38, blue: 0.86), 4),
                                 (RGBAColor(red: 0.8, green: 0.8, blue: 0.1), nil)] as [(RGBAColor, Int?)] {
            browser.setAccent(accent, of: window.spaceID, in: window)
            look.reload()
            XCTAssertEqual(look.hueButtons.map(\.isOn), (0..<8).map { $0 == marked }, "the look editor, \(accent)")
            XCTAssertEqual(panel.accentButtons.map { $0.state == .on }, (0..<8).map { $0 == marked }, "Edit Space, \(accent)")
            XCTAssertEqual(panel.accentWell.isChosen, marked == nil, "the custom color dot, \(accent)")
            XCTAssertEqual(RGBAColor(panel.accentWell.color), accent)
        }
    }

    func testCustomizationControlsPersistAndChangeTheWindow() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/styled").absoluteString)
        try await waitForLoad(tab, title: "Page styled")
        let home = window.spaceID

        try performMenu("Spaces", "Edit Space…")
        let panel = try XCTUnwrap(window.customization)
        XCTAssertEqual(panel.spaceID, home)
        // The icon choices are 28 pt wells, six to a row of equal widths (within a point of rounding) across the panel, which is as tall as its contents.
        panel.view.layoutSubtreeIfNeeded()
        let wells = panel.iconButtons.map(\.frame)
        XCTAssertTrue(wells.allSatisfy { abs($0.height - 28) < 0.5 }, "\(wells.map(\.height))")
        XCTAssertTrue(wells.allSatisfy { abs($0.width - wells[0].width) <= 1 }, "\(wells.map(\.width))")
        XCTAssertGreaterThan(wells[0].width, 40)
        XCTAssertEqual(panel.preferredContentSize.width, 330)
        XCTAssertEqual(panel.preferredContentSize.height, panel.view.fittingSize.height, accuracy: 0.5)

        panel.accentButtons[2].performClick(nil)
        XCTAssertEqual(state.spaces[home]?.settings.accent, Theme.accentPresets[2])
        XCTAssertEqual(RGBAColor(window.sidebar.outlineView.accent), Theme.accentPresets[2])
        XCTAssertEqual(RGBAColor(window.content.progressBar.color), Theme.accentPresets[2])
        browser.setSidebarGlass(.tinted, in: window)
        XCTAssertTrue(browser.setSidebarStrength(0.25, in: window))
        assertSidebarIsDrawn(with: RGBAColor(sidebarHue: Theme.accentPresets[2].hueDegrees, alpha: 0.25))
        // Settings' sidebar look editor's hues and this panel's colors set the same value, from the same eight colors: a
        // pick in either is marked in both.
        let look = SidebarLookController(application: browser, window: window, place: .settings)
        _ = look.view
        XCTAssertEqual(look.hueButtons.map(\.isOn), (0..<8).map { $0 == 2 })
        let violet = try XCTUnwrap(zip(look.hueButtons, SidebarLookController.hues).first { $0.1 == 330 }?.0)
        violet.performClick(nil)
        XCTAssertEqual(state.spaces[home]?.settings.accent, RGBAColor(accentHue: 330))
        assertSidebarIsDrawn(with: RGBAColor(sidebarHue: 330, alpha: 0.25))
        XCTAssertEqual(panel.accentButtons.map { $0.state == .on }, (0..<8).map { $0 == 3 })

        XCTAssertEqual(panel.widthSlider.minValue, 180)
        XCTAssertEqual(panel.widthSlider.maxValue, 320, "the slider ends at the widest the sidebar is shown")
        panel.widthSlider.doubleValue = 310
        send(panel.widthSlider)
        XCTAssertEqual(state.sidebar.width, 310)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebarWidth, 310, accuracy: 1)

        let iconIndex = try XCTUnwrap(Theme.spaceSymbols.firstIndex(of: "leaf"))
        panel.iconButtons[iconIndex].performClick(nil)
        XCTAssertEqual(state.spaces[home]?.icon, "leaf")
        endEditing(panel.nameField, in: panel, text: "Garden")
        XCTAssertNil(panel.profileNameField.superview, "ordinary space settings do not expose profile operations")
        let rename = try XCTUnwrap(window.profileMenuItems().first { $0.title == "Rename Profile…" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rename.action), to: rename.target, from: rename))
        let profile = try XCTUnwrap(window.customization)
        XCTAssertNil(profile.nameField.superview)
        endEditing(profile.profileNameField, in: profile, text: "Ana")
        XCTAssertEqual(state.spaces[home]?.name, "Garden")
        XCTAssertEqual(state.selectedProfile.name, "Ana")
        XCTAssertEqual(window.profileMenuItems().first?.title, "Ana")
        panel.archivePopup.selectItem(withTitle: "Never")
        send(panel.archivePopup)
        XCTAssertNil(state.spaces[home]?.settings.archiveTemporaryTabsAfter)
        try savePanel("40-customize-panel", panel)

        // Over the strong tint, the New Tab row and enabled controls stay readable; Back stays
        // disabled (and dim) because there is nothing to go back to.
        let chrome = window.sidebar.chrome
        let newTab = try newTabRow()
        let colors: [(String, NSColor?)] = [
            ("New Tab", newTab.label.textColor), ("New Tab plus", newTab.plus.contentTintColor),
            ("Reload", window.sidebar.reloadButton.contentTintColor),
        ]
        for (name, color) in colors {
            XCTAssertGreaterThanOrEqual(chrome.contrast(of: try XCTUnwrap(color, name)), SidebarChrome.minimumContrast, name)
        }
        XCTAssertFalse(window.sidebar.backButton.isEnabled)
        try await saveScreenshot("41-space-garden")

        // A blank name is refused with a message and nothing changes.
        endEditing(panel.nameField, in: panel, text: "   ")
        XCTAssertEqual(state.spaces[home]?.name, "Garden")
        XCTAssertEqual(window.sidebar.noticeView.text, "Names can’t be empty.")
        XCTAssertEqual(panel.nameField.stringValue, "Garden", "the field shows the stored name again")

        // A second space with its own icon and color; the width and compact rows set there are every space's.
        try performMenu("File", "New Space")
        let night = window.spaceID
        let nightPanel = try XCTUnwrap(window.customization)
        endEditing(nightPanel.nameField, in: nightPanel, text: "Night")
        endEditing(nightPanel.emojiField, in: nightPanel, text: "🌙")
        nightPanel.accentButtons[4].performClick(nil)
        nightPanel.compactCheckbox.performClick(nil)
        nightPanel.widthSlider.doubleValue = 220
        send(nightPanel.widthSlider)
        XCTAssertEqual(state.spaces[night]?.icon, "🌙")
        XCTAssertTrue(state.sidebar.isCompact)
        _ = try await openTab("/page/night", title: "Page night")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.peek.edge.isHidden, "nothing offers the sidebar back while it shows, compact or not")
        XCTAssertEqual(window.sidebarWidth, 220, accuracy: 1)
        XCTAssertEqual(RGBAColor(window.sidebar.outlineView.accent), Theme.accentPresets[4])
        try await saveScreenshot("42-space-night-compact")

        window.sidebar.spaceBar.chips[0].performClick(nil)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.spaceID, home)
        XCTAssertTrue(window.peek.edge.isHidden)
        XCTAssertEqual(window.sidebarWidth, 220, accuracy: 1, "the sidebar keeps its size from space to space")
        XCTAssertEqual(RGBAColor(window.sidebar.outlineView.accent), RGBAColor(accentHue: 330))
        XCTAssertEqual(window.sidebar.spaceBar.chips.map(\.toolTip), ["Garden", "Night"])

        // Dragging the divider saves the new width for every space.
        window.splitController.splitView.setPosition(300, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        try await wait("width saved") { self.state.sidebar.width == 300 }
        window.show(space: night)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebarWidth, 300, accuracy: 1)
    }

    /// Intent: the owner asked for Edit Space to be "formatted better", one plain panel with rounded fields like the
    /// sidebar's, the eight color dots without the wide swatch, clear sections and the sidebar look in the same panel.
    /// Every setting stays reachable there, each color has a VoiceOver name of its own, Tab moves between the two
    /// fields, and typing goes in inside the rounded fill rather than at its edge.
    func testEditSpaceIsOnePanelWithTheSidebarLookRoundedFieldsAndNamedColors() throws {
        let home = window.spaceID
        try performMenu("Spaces", "Edit Space…")
        let panel = try XCTUnwrap(window.customization)
        let host = NSWindow(contentRect: panel.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentViewController = panel
        defer { host.contentViewController = nil }
        // AppKit works the Tab order out when a popover's window is first shown, which a window never ordered in skips.
        host.recalculateKeyViewLoop()
        let controls: [NSView] = [panel.nameField, panel.emojiField, panel.archivePopup, panel.glassControl,
                                  panel.strengthSlider, panel.widthSlider, panel.compactCheckbox, panel.accentWell]
            + panel.iconButtons + panel.accentButtons
        for control in controls {
            XCTAssertTrue(control.isDescendant(of: panel.view), "\(control.identifier?.rawValue ?? "?") is in the panel")
        }
        XCTAssertEqual(panel.accentButtons.map { $0.accessibilityLabel() ?? "" },
                       ["Blue", "Teal", "Orange", "Pink", "Purple", "Green", "Sky Blue", "Gold"].map { "\($0) accent color" })
        XCTAssertEqual(panel.accentWell.accessibilityLabel(), "Custom accent color")
        XCTAssertEqual(panel.strengthSlider.accessibilityLabel(), "Tint strength for every space")
        XCTAssertEqual((0..<panel.glassControl.segmentCount).map { panel.glassControl.label(forSegment: $0) },
                       ["Neutral Glass", "Tinted Glass"])
        try assertEveryColorFits(panel)

        XCTAssertTrue(host.makeFirstResponder(panel.nameField))
        let editor = try XCTUnwrap(panel.nameField.currentEditor() as? NSTextView)
        let typing = editor.enclosingScrollView?.frame ?? editor.frame
        let inField = panel.nameField.convert(typing, from: editor.enclosingScrollView?.superview ?? editor.superview)
        XCTAssertGreaterThanOrEqual(inField.minX, PanelFieldCell.inset - 0.5, "the text starts inside the rounded fill")
        XCTAssertLessThanOrEqual(inField.maxX, panel.nameField.bounds.maxX - PanelFieldCell.inset + 0.5)
        XCTAssertEqual(inField.midY, panel.nameField.bounds.midY, accuracy: 1, "and is centered in its height")
        editor.selectAll(nil)
        editor.insertText("Studio", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertTrue(panel.emojiField.currentEditor() != nil,
                      "Tab goes from the name to the emoji field, not \(String(describing: panel.nameField.nextValidKeyView))")
        XCTAssertEqual(state.spaces[home]?.name, "Studio", "and leaving the name keeps it")
        try saveViewScreenshot("edit-space-one-panel", view: try XCTUnwrap(host.contentView))
    }

    /// Intent: the owner's "you can use emojis as spaces. lets do that too": any emoji, typed or picked from Emoji &
    /// Symbols into Customize's field, becomes the space's icon at once, and a second one replaces the first.
    func testAnyEmojiTypedOrPickedBecomesTheSpacesIconAtOnce() throws {
        let home = window.spaceID
        try performMenu("Spaces", "Edit Space…")
        let panel = try XCTUnwrap(window.customization)
        // The panel's popover is not shown in hidden runs; a window that is never ordered in gives the field its editor.
        let host = NSWindow(contentRect: panel.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentViewController = panel
        defer { host.contentViewController = nil }
        XCTAssertTrue(host.makeFirstResponder(panel.emojiField))
        let editor = try XCTUnwrap(panel.emojiField.currentEditor() as? NSTextView)
        for emoji in ["📚", "🤑", "👩🏽‍💻", "🇨🇦"] {
            editor.insertText(emoji, replacementRange: editor.selectedRange())
            XCTAssertEqual(state.spaces[home]?.icon, emoji, "the icon changes as \(emoji) goes in, before Return")
            XCTAssertEqual(panel.emojiField.stringValue, emoji, "the field shows only the newest")
        }
        host.makeFirstResponder(nil)
        XCTAssertEqual(state.spaces[home]?.icon, "🇨🇦", "leaving the field keeps the flag")
        try saveViewScreenshot("customize-emoji-picked", view: try XCTUnwrap(host.contentView))
    }

    func testEmptyAndErrorStates() async throws {
        // A fresh space with nothing in it shows no section headings or instructions: only the New Tab row, and the
        // page area's mark. VoiceOver still hears what it is.
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: empty)
        XCTAssertEqual(window.sidebar.rowSummaries().map { $0["row"] as? String }, ["section", "section"])
        XCTAssertTrue(window.sidebar.favoritesGrid.isHidden, "no favorites take no room")
        XCTAssertFalse(window.content.startView.isHidden)
        XCTAssertTrue(window.content.startView.titleLabel.isHidden && window.content.startView.hintLabel.isHidden,
                      "the empty page says nothing")
        XCTAssertEqual(window.content.startView.accessibilityLabel(), "Empty is empty")
        try await saveScreenshot("50-empty-space")

        // A storage error is shown and changes nothing.
        let before = state
        browser.perform([.renameSpace(SpaceID(), name: "Ghost")], in: window)
        XCTAssertEqual(window.sidebar.noticeView.text, "That item no longer exists.")
        XCTAssertEqual(state, before)

        // A closed kept tab says it is closed and offers to open it again.
        let tab = try await openTab("/page/kept", title: "Page kept")
        window.toggleKeep(tab.nodeID)
        let other = try await openTab("/page/other", title: "Page other")
        window.closeNode(other.nodeID)
        window.select(node: tab.nodeID)
        window.closeNode(tab.nodeID)
        XCTAssertEqual(window.selectedNodeID, tab.nodeID, "nothing else to show, so the kept tab stays selected")
        XCTAssertEqual(window.content.startView.titleLabel.stringValue, "Page kept")
        XCTAssertFalse(window.content.startView.titleLabel.isHidden)
        XCTAssertTrue(window.content.startView.hintLabel.isHidden, "no sentence about where its row is")
        XCTAssertFalse(window.content.startView.actionButton.isHidden)
        try await saveScreenshot("51-closed-kept-tab")
        window.content.startView.actionButton.performClick(nil)
        let reopened = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(reopened, title: "Page kept")
    }

    /// Applies a sidebar width and compact mode and returns the width the sidebar took.
    func applySidebar(width: Double, compact: Bool) throws -> CGFloat {
        browser.perform([.setCompactSidebar(compact), .setSidebarWidth(width)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        // The narrowest column AppKit gives is the sidebar's minimum thickness plus the inset of the container
        // it floats in; the space bar's chips scroll rather than hold the sidebar wider.
        let narrowest = window.sidebarItem.minimumThickness + window.sidebarWidth - window.sidebar.view.frame.width
        XCTAssertEqual(window.sidebarWidth, max(width, narrowest), accuracy: 0.5, "the sidebar keeps its chosen width")
        return window.sidebarWidth
    }

    /// An empty space's list shows no section headings and no instructions at any width, compact or not (the space's own
    /// heading, its icon and name, sits above the list): a little room
    /// for kept tabs to be dropped into and the New Tab row, which never wraps. The sidebar keeps the
    /// width chosen, down to the narrowest it is shown at.
    func testEmptySectionsShowNoWordsAtEveryWidth() async throws {
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: empty)
        let outline = window.sidebar.outlineView
        for compact in [true, false] {
            for width in [180.0, 200, 260] {
                let name = "\(compact ? "compact" : "regular")-\(Int(width))"
                _ = try applySidebar(width: width, compact: compact)
                XCTAssertEqual(outline.numberOfRows, 2, "only the two sections' places: \(name)")
                XCTAssertLessThanOrEqual(outline.rect(ofRow: 0).height, 12, "the kept place is a sliver: \(name)")
                let row = try newTabRow()
                row.layoutSubtreeIfNeeded()
                XCTAssertEqual(row.label.stringValue, "New Tab")
                XCTAssertLessThanOrEqual(row.label.frame.height, 20, "one line: \(name)")
                XCTAssertLessThanOrEqual(row.convert(row.label.frame, to: outline).maxX, outline.bounds.width + 0.5, name)
                XCTAssertTrue(window.sidebar.favoritesGrid.isHidden, name)
                XCTAssertEqual(outline.view(atColumn: 0, row: 0, makeIfNecessary: true)?.accessibilityLabel(), "Kept tabs")
                XCTAssertEqual(row.accessibilityLabel(), "Tabs", "VoiceOver still hears the section: \(name)")
                try await saveScreenshot("43-empty-\(name)-light", appearance: .aqua)
                try await saveScreenshot("43-empty-\(name)-dark", appearance: .darkAqua)
            }
        }
        window.window?.appearance = nil
        // Narrower than the narrowest shown width, the sidebar is shown at that width and the setting is kept.
        _ = try applySidebar(width: 160, compact: false)
        XCTAssertEqual(window.sidebar.view.frame.width, SidebarViewController.minimumWidth, accuracy: 0.5)
        XCTAssertEqual(state.sidebar.width, 160, "the stored width is not rewritten")
    }

    /// Resizing the sidebar back and forth, through its settings and by hand, keeps the rows, the selection
    /// and the keyboard, and never starts a row-height update while another is applied.
    func testRepeatedResizesKeepRowsSelectionAndKeyboard() async throws {
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: empty)
        let outline = window.sidebar.outlineView
        let kept = NodeID()
        try browser.tryPerform([
            .openTab(id: NodeID(), url: server.url("/page/a"), title: "Page a", at: Location(.temporary(empty), index: 0)),
            .openTab(id: kept, url: server.url("/page/b"), title: "Page b", at: Location(.kept(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/c"), title: "Page c", at: Location(.favorites(window.profileID))),
        ])
        window.select(node: kept)
        let responder = window.window?.firstResponder
        for width in [180.0, 200, 260, 180] {
            _ = try applySidebar(width: width, compact: false)
            XCTAssertEqual(window.selectedNodeID, kept)
            XCTAssertEqual(outline.selectedRow, window.sidebar.row(of: kept))
            XCTAssertGreaterThanOrEqual(outline.selectedRow, 0)
            XCTAssertTrue(window.window?.firstResponder === responder)
        }
        for position in [400.0, 160, 260, 180] {
            window.splitController.splitView.setPosition(position, ofDividerAt: 0)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(window.sidebar.view.frame.width, SidebarViewController.minimumWidth - 0.5,
                                        "never narrower than the narrowest shown width")
            let shown = try XCTUnwrap(outline.enclosingScrollView).contentView.bounds.width
            XCTAssertEqual(outline.frame.width, shown, accuracy: 0.5, "the outline is as wide as the sidebar shows")
            XCTAssertEqual(window.selectedNodeID, kept)
        }
        XCTAssertLessThanOrEqual(outline.deepestHeightNote, 1)
    }

    /// A populated space shows its name in the heading under the profile favorites even at minimum width, with no
    /// section heading in the list and no change to the selection.
    func testSingleSpaceHasAHeadingAndFooterChipButNoSelectionChange() async throws {
        let name = "Fieldwork and planning for the winter season"
        let tab = try await openTab("/split-docs", title: "Project Notes")
        try browser.tryPerform([.renameSpace(window.spaceID, name: name)])
        let outline = window.sidebar.outlineView
        for (width, appearance) in [(180.0, NSAppearance.Name.accessibilityHighContrastAqua),
                                    (260.0, .accessibilityHighContrastDarkAqua)] {
            window.window?.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            _ = try applySidebar(width: width, compact: false)
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
            XCTAssertEqual(cell.identifier?.rawValue, "kept.drop")
            XCTAssertTrue(cell.subviews.isEmpty)
            let heading = window.sidebar.spaceHeading
            XCTAssertFalse(heading.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(heading.nameField.stringValue, name, "the heading names the space")
            XCTAssertGreaterThan(heading.frame.height, 0)
            XCTAssertFalse(window.sidebar.spaceBar.chipStrip.isHidden)
            XCTAssertEqual(outline.selectedRow, window.sidebar.row(of: tab.nodeID))
            try await saveScreenshot("studio-space-\(Int(width))", appearance: appearance)
        }
    }

    /// The narrowest sidebar with favorites, kept tabs and a folder.
    func testNarrowSidebarWithItemsRenders() async throws {
        let folder = NodeID(), inner = NodeID(), favorite = NodeID(), keptTab = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research and reading", at: Location(.kept(window.profileID))),
            .openTab(id: inner, url: server.url("/page/inner"), title: "A long kept page title", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: keptTab, url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(window.profileID))),
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
        ])
        for compact in [true, false] {
            for width in [180.0, 200, 260] {
                _ = try applySidebar(width: width, compact: compact)
                let rows = window.sidebar.rowSummaries()
                XCTAssertEqual(rows.first?["section"] as? String, "favorites")
                XCTAssertEqual(window.sidebar.favoritesGrid.tiles.count, 1)
                XCTAssertTrue(try newTabRow().showsLine, "a line sets the tabs apart from the kept items")
                try await saveScreenshot("44-items-\(compact ? "compact" : "regular")-\(Int(width))-light", appearance: .aqua)
                try await saveScreenshot("44-items-\(compact ? "compact" : "regular")-\(Int(width))-dark", appearance: .darkAqua)
            }
        }
        window.window?.appearance = nil
    }

    /// The sidebar look applies live (the approved Loon sidebar plan, piece 7): a new strength, which a drag of the
    /// slider changes many times a second, recolors the controls already on screen in place. The same New Tab row, tab
    /// row and cell and favorite tile take the new chrome, with no reload and the selection kept. The default hue's
    /// controls need a different strength over its strongest tint than over its faintest in Light and in Dark alike, so
    /// the test holds whichever appearance the Mac is set to.
    func testANewSidebarStrengthRecolorsTheControlsOnScreenInPlace() throws {
        let sidebar = window.sidebar, outline = sidebar.outlineView, kept = NodeID()
        try browser.tryPerform([
            .openTab(id: kept, url: server.url("/page/b"), title: "Page b", at: Location(.kept(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/c"), title: "Page c", at: Location(.favorites(window.profileID))),
        ])
        window.select(node: kept)
        let faint = RGBAColor(sidebarHue: SpaceSettings.defaultTintHue, alpha: SpaceSettings.tintStrengthRange.lowerBound)
        let strong = RGBAColor(sidebarHue: SpaceSettings.defaultTintHue, alpha: SpaceSettings.tintStrengthRange.upperBound)
        window.window?.contentView?.layoutSubtreeIfNeeded()

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            drawSidebar(with: faint)
            window.window?.appearance = NSAppearance(named: name)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let before = expectedChrome(faint, in: sidebar), after = expectedChrome(strong, in: sidebar)
            XCTAssertEqual(sidebar.chrome, before, name.rawValue)
            XCTAssertNotEqual(before.secondary, after.secondary, "\(name.rawValue): the two looks need different control colors")

            let row = sidebar.row(of: kept)
            let newTab = try XCTUnwrap((0..<outline.numberOfRows).lazy.compactMap {
                outline.view(atColumn: 0, row: $0, makeIfNecessary: false) as? NewTabRowView
            }.first)
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView)
            let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: false) as? TabRowView)
            let tile = try XCTUnwrap(sidebar.favoritesGrid.tiles.first)
            func colors() -> [String: NSColor?] {
                ["New Tab row": newTab.label.textColor, "tab close button": cell.closeButton.contentTintColor]
            }
            XCTAssertEqual(colors(), colors().mapValues { _ in before.secondary }, name.rawValue)
            XCTAssertEqual(newTab.chrome, before, name.rawValue)
            XCTAssertEqual(rowView.chrome, before, name.rawValue)
            XCTAssertEqual(tile.chrome, before, name.rawValue)
            let reloads = sidebar.reloadCount, selected = outline.selectedRow

            XCTAssertTrue(browser.setSidebarStrength(strong.alpha, in: window))

            XCTAssertEqual(sidebar.reloadCount, reloads, "\(name.rawValue): recolored, not reloaded")
            XCTAssertEqual(outline.selectedRow, selected, name.rawValue)
            XCTAssertTrue(outline.view(atColumn: 0, row: row, makeIfNecessary: false) === cell, "\(name.rawValue): the same tab cell")
            XCTAssertTrue(outline.rowView(atRow: row, makeIfNecessary: false) === rowView, "\(name.rawValue): the same tab row")
            XCTAssertGreaterThanOrEqual(outline.row(for: newTab), 0, "\(name.rawValue): the same New Tab row")
            XCTAssertTrue(sidebar.favoritesGrid.tiles.first === tile, "\(name.rawValue): the same favorite tile")
            XCTAssertEqual(sidebar.chrome, after, name.rawValue)
            XCTAssertEqual(colors(), colors().mapValues { _ in after.secondary }, name.rawValue)
            XCTAssertEqual(newTab.chrome, after, name.rawValue)
            XCTAssertEqual(rowView.chrome, after, name.rawValue)
            XCTAssertEqual(tile.chrome, after, name.rawValue)
        }
        window.window?.appearance = nil
    }

    /// The ask: Edit Space… opens its panel above the space button in the window's bottom strip, where the panel
    /// stays over the window, not under the window's bottom edge. The strip itself stands in while the space buttons
    /// are hidden, and the panel opens above it too. AppKit places a popover by the room each screen has, moving one
    /// shown far off every screen back toward them, so the test reads the edge the window asks AppKit for. The space
    /// button is flipped, so its top edge is minY; the strip is not, so its top edge is maxY.
    func testCustomizeAsksToOpenAboveTheSpaceButtonAndTheStrip() throws {
        func request(from anchor: NSView) -> RecordingPopover.Request? {
            let popover = RecordingPopover()
            window.showCustomization(SpaceCustomizationController(application: browser, spaceID: window.spaceID),
                                     from: anchor, in: popover)
            return popover.request
        }

        let chip = try XCTUnwrap(window.sidebar.spaceBar.chips.first(where: \.isSelectedSpace))
        XCTAssertTrue(chip.isFlipped)
        XCTAssertEqual(request(from: chip), RecordingPopover.Request(anchor: chip, rect: chip.bounds, edge: .minY))

        let strip = window.sidebar.spaceBar
        XCTAssertFalse(strip.isFlipped)
        XCTAssertEqual(request(from: strip), RecordingPopover.Request(anchor: strip, rect: strip.bounds, edge: .maxY))
    }

    /// Each of Edit Space's eight color dots and its custom color dot is on screen at 22 points, side by side and inside
    /// the panel's 16-point margins, at the panel's 330-point width.
    func assertEveryColorFits(_ panel: SpaceCustomizationController, file: StaticString = #filePath, line: UInt = #line) throws {
        panel.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.view.bounds.width, 330, accuracy: 0.5, "laid out at its own width", file: file, line: line)
        let inside = panel.view.bounds.insetBy(dx: 16, dy: 0)
        let dots: [NSView] = panel.accentButtons + [panel.accentWell]
        let frames = dots.map { $0.convert($0.bounds, to: panel.view) }
        XCTAssertEqual(frames.count, 9, file: file, line: line)
        for (index, frame) in frames.enumerated() {
            XCTAssertEqual(frame.width, 22, accuracy: 0.5, "dot \(index)", file: file, line: line)
            XCTAssertEqual(frame.height, 22, accuracy: 0.5, "dot \(index)", file: file, line: line)
            XCTAssertTrue(inside.contains(frame), "dot \(index) \(frame) in \(inside)", file: file, line: line)
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX, "dots do not overlap", file: file, line: line)
        }
    }

    /// Switching between Light and Dark, for the window or for the whole app (as a window without its
    /// own appearance follows the system setting), works the sidebar's chrome out again for the new
    /// appearance with no settings change. Every heading, hint, button, row control and the address
    /// field's placeholder takes it and stays readable over the tint, and the sidebar is recolored in
    /// place: the same row views and heights, selection, keyboard focus and half-typed text.
    func testSidebarChromeFollowsLightAndDarkInPlace() async throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua)), dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        defer {
            window.window?.appearance = nil
            NSApp.appearance = nil
        }
        func show(_ appearance: NSAppearance, byApp: Bool) {
            window.window?.appearance = byApp ? nil : appearance
            NSApp.appearance = byApp ? appearance : nil
            window.window?.contentView?.layoutSubtreeIfNeeded()
        }
        let tint = RGBAColor(sidebarHue: 24, alpha: 0.30)
        let sidebar = window.sidebar
        let outline = sidebar.outlineView

        /// Each chrome color the sidebar shows, with the color it should have and the surface under it.
        func chromeColors(_ chrome: SidebarChrome) -> [(String, NSColor?, NSColor, NSColor)] {
            let (secondary, tertiary, hint) = (chrome.secondary, chrome.tertiary, chrome.fieldHint)
            var colors: [(String, NSColor?, NSColor, NSColor)] = [
                ("Back", sidebar.backButton.contentTintColor, secondary, chrome.background),
                ("Forward", sidebar.forwardButton.contentTintColor, secondary, chrome.background),
                ("Reload", sidebar.reloadButton.contentTintColor, secondary, chrome.background),
                ("New Tab", sidebar.newTabButton.contentTintColor, secondary, chrome.background),
                ("File Library", sidebar.spaceBar.trayButton.contentTintColor, secondary, chrome.background),
                ("address placeholder", sidebar.addressField.textField.placeholderAttributedString?
                    .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, hint, chrome.field),
            ]
            if sidebar.addressField.display.security == .local {
                colors.append(("search glyph", sidebar.addressField.securityIcon.contentTintColor, hint, chrome.field))
            }
            for row in 0..<outline.numberOfRows {
                switch outline.view(atColumn: 0, row: row, makeIfNecessary: false) {
                case let cell as NewTabRowView:
                    colors.append(("New Tab row", cell.label.textColor, secondary, chrome.background))
                    colors.append(("New Tab row plus", cell.plus.contentTintColor, secondary, chrome.background))
                case let cell as NodeCellView:
                    let name = cell.titleLabel.stringValue
                    colors.append(("\(name) close button", cell.closeButton.contentTintColor, secondary, chrome.background))
                    colors.append(("\(name) badge", cell.badge.contentTintColor, tertiary, chrome.background))
                    if cell.kind == .folder {
                        colors.append(("\(name) folder icon", cell.icon.contentTintColor, secondary, chrome.background))
                    } else if let id = cell.nodeID, browser.liveTabs[id] == nil {
                        colors.append(("\(name) closed title", cell.titleLabel.textColor, secondary, chrome.background))
                    }
                default:
                    break
                }
            }
            return colors
        }
        func assertFollows(_ appearance: NSAppearance, _ context: String) {
            let shown = sidebar.view.effectiveAppearance
            XCTAssertEqual(shown.bestMatch(from: [.aqua, .darkAqua]), appearance.name, context)
            let expected = expectedChrome(tint, in: sidebar)
            XCTAssertEqual(sidebar.chrome, expected, "the chrome is worked out for the appearance shown: \(context)")
            for (name, color, wanted, surface) in chromeColors(expected) {
                XCTAssertEqual(color, wanted, "\(name): \(context)")
                guard let color else { continue }
                XCTAssertGreaterThanOrEqual(expected.contrast(of: color, over: surface), SidebarChrome.minimumContrast,
                                            "\(name) reads: \(context)")
            }
        }
        func rowViews() -> [ObjectIdentifier?] {
            (0..<outline.numberOfRows).map { outline.view(atColumn: 0, row: $0, makeIfNecessary: false).map(ObjectIdentifier.init) }
        }
        func rowHeights() -> [CGFloat] { (0..<outline.numberOfRows).map { outline.rect(ofRow: $0).height } }

        /// Applies the tint, width and compact mode in `start`, then switches to the other appearance and back.
        func switchBackAndForth(_ name: String, from start: NSAppearance, byApp: Bool) async throws {
            let other = start === light ? dark : light
            for (width, compact) in [(180.0, false), (200, false), (260, false), (180, true)] {
                show(start, byApp: byApp)
                drawSidebar(with: tint)
                browser.perform([.setSidebarWidth(width), .setCompactSidebar(compact)], in: window)
                window.window?.contentView?.layoutSubtreeIfNeeded()
                let context = "\(name), \(Int(width)) pt\(compact ? " compact" : ""), \(byApp ? "app" : "window") appearance"
                assertFollows(start, "after the settings: \(context)")
                let before = sidebar.chrome, views = rowViews(), heights = rowHeights(), reloads = sidebar.reloadCount, syncs = window.syncCount
                let selected = outline.selectedRow, responder = window.window?.firstResponder
                // Setting the width starts the 0.4 s width save, which a slow run reaches between the reads
                // below; it lands here on every run, and a save that redraws the rows fails the comparison.
                sidebar.fireWidthTimer()
                for appearance in [other, start] {
                    show(appearance, byApp: byApp)
                    let step = "\(appearance === dark ? "dark" : "light"), no settings change: \(context)"
                    assertFollows(appearance, step)
                    if appearance === other { XCTAssertNotEqual(sidebar.chrome, before, step) }
                    XCTAssertEqual(rowViews(), views, "recolored in place, not reloaded: \(step) reloads \(sidebar.reloadCount - reloads) syncs \(window.syncCount - syncs)")
                    XCTAssertEqual(rowHeights(), heights, step)
                    XCTAssertEqual(outline.selectedRow, selected, step)
                    XCTAssertTrue(window.window?.firstResponder === responder, "the keyboard stays where it was: \(step)")
                    try await saveScreenshot("45-appearance-\(name)-\(Int(width))\(compact ? "-compact" : "")"
                                             + "-\(byApp ? "app" : "window")-\(start === light ? "from-light" : "from-dark")"
                                             + "-\(appearance === dark ? "dark" : "light")")
                }
            }
        }
        /// Switches to the other appearance and back, by the window and by the app, while `editor` holds
        /// half-typed text.
        func switchKeeps(_ editor: NSTextView, _ name: String) {
            for byApp in [false, true] {
                let start = sidebar.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                for appearance in [start === light ? dark : light, start] {
                    show(appearance, byApp: byApp)
                    let step = "\(name), \(appearance === dark ? "dark" : "light"), \(byApp ? "app" : "window") appearance"
                    assertFollows(appearance, step)
                    XCTAssertTrue(window.window?.firstResponder === editor, "still typing: \(step)")
                    XCTAssertEqual(editor.string, "half-typed", step)
                }
            }
        }

        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: empty)
        for byApp in [false, true] {
            try await switchBackAndForth("empty", from: light, byApp: byApp)
            try await switchBackAndForth("empty", from: dark, byApp: byApp)
        }
        XCTAssertTrue(window.window.map { $0.makeFirstResponder(sidebar.addressField.textField) } ?? false)
        let address = try XCTUnwrap(sidebar.addressField.textField.currentEditor() as? NSTextView)
        address.insertText("half-typed", replacementRange: address.selectedRange())
        switchKeeps(address, "address field")
        XCTAssertTrue(sidebar.addressField.isEditing)
        window.window?.makeFirstResponder(nil)

        let space = window.spaceID
        let folder = NodeID(), kept = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research", at: Location(.kept(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/inner"), title: "Inner page", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: kept, url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
        ])
        window.show(space: space)
        window.select(node: kept)
        // The page's title arriving redraws the rows from the store; let it arrive before rows are compared.
        let keptPage = try XCTUnwrap(browser.liveTabs[kept])
        try await waitForLoad(keptPage, title: "Page kept")
        try await wait("the title recorded") { self.state.nodes[kept]?.title == "Page kept" }
        for byApp in [false, true] {
            try await switchBackAndForth("items", from: light, byApp: byApp)
            try await switchBackAndForth("items", from: dark, byApp: byApp)
        }
        XCTAssertEqual(window.selectedNodeID, kept)
        sidebar.beginRename(kept)
        let rename = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        rename.insertText("half-typed", replacementRange: NSRange(location: 0, length: rename.string.utf16.count))
        switchKeeps(rename, "inline rename")
        XCTAssertEqual(sidebar.renamingNodeID, kept)
        XCTAssertLessThanOrEqual(outline.deepestHeightNote, 1, "no row-height note inside another")
    }

    /// Offscreen screenshots paint their flat stand-in for the sidebar's glass in the window's
    /// appearance, so a Dark screenshot shows the tinted sidebar dark under its light text.
    func testScreenshotsPaintTheSidebarInTheWindowsAppearance() async throws {
        defer { window.window?.appearance = nil }
        let light = try XCTUnwrap(NSAppearance(named: .aqua)), dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let tint = RGBAColor(sidebarHue: 24, alpha: 0.30)
        drawSidebar(with: tint)
        let sidebar = window.sidebar.view
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        for (appearance, other) in [(light, dark), (dark, light)] {
            let png = try await WindowSnapshot.png(of: window, appearance: appearance)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            // Inside the sidebar where nothing is drawn: 6 pt in from its leading edge, 70% of the way down.
            let rect = sidebar.convert(sidebar.bounds, to: root)
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            let sample = try XCTUnwrap(rep.shownColor(x: Int((rect.minX + 6) * scale), y: Int(root.bounds.height * 0.7 * scale)))
            func distance(to appearance: NSAppearance) -> CGFloat {
                let fill = SidebarChrome.make(tint: tint, appearance: appearance).background
                return hypot(hypot(fill.redComponent - sample.redComponent, fill.greenComponent - sample.greenComponent),
                             fill.blueComponent - sample.blueComponent)
            }
            XCTAssertLessThan(distance(to: appearance) * 4, distance(to: other),
                              "the sidebar is painted in the window's appearance: \(appearance.name.rawValue)")
        }
    }

    // MARK: Web apps

    func testWebAppsOpenInTheirOwnWindowAndKeepTheirRow() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/xfo").absoluteString)  // a cookie for the profile
        try await waitForLoad(tab, title: "Framing Forbidden")

        try performMenu("File", "New Web App…")
        let sheet = try XCTUnwrap(window.webAppSheet)
        XCTAssertEqual(sheet.urlField.stringValue, server.url("/xfo").absoluteString, "filled from the current page")
        sheet.urlField.stringValue = "not a url with spaces"
        XCTAssertFalse(sheet.validate())
        XCTAssertFalse(sheet.addButton.isEnabled)
        sheet.urlField.stringValue = server.url("/app").absoluteString + "?\(server.port)"
        sheet.nameField.stringValue = "Fixture App"
        XCTAssertTrue(sheet.validate())
        try savePanel("60-new-web-app", sheet)
        sheet.addButton.performClick(nil)
        XCTAssertNil(window.webAppSheet)
        let app = try XCTUnwrap(state.children(of: .kept(window.profileID)).first)
        XCTAssertEqual(app.kind, .webApp)
        XCTAssertEqual(app.displayMode, .window)
        XCTAssertEqual(app.title, "Fixture App")

        // Clicking its row opens its own window in the same profile.
        clickRow(of: app.id)
        let appWindow = try XCTUnwrap(browser.appWindows[app.id])
        XCTAssertTrue(window.selectedTab === tab, "the browser window keeps showing its tab")
        let page = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(page, title: "Fixture App")
        XCTAssertTrue(page.webView?.configuration.websiteDataStore === window.context.profile.dataStore)
        XCTAssertEqual(page.extensionTab?.window?.windowType, .popup)
        XCTAssertFalse(appWindow.window?.isVisible ?? true)
        try saveViewScreenshot("61-web-app-window", view: try XCTUnwrap(appWindow.window?.contentView?.superview))

        // A link inside the app stays; a link to another site opens as a browser tab.
        try await click(elementID: "inside", in: page)
        try await waitForLoad(page, title: "Page inside")
        try await js("history.back()", in: page)
        try await waitForLoad(page, title: "Fixture App")
        let before = temporaryNodes.count
        try await click(elementID: "out", in: page)
        try await wait("outside link opened as a tab") { self.temporaryNodes.count == before + 1 }
        XCTAssertEqual(temporaryNodes.first?.url?.host(), "localhost")
        XCTAssertEqual(page.url?.path(), "/app", "the app window stays on its site")
        window.select(node: tab.nodeID)

        // Closing the window keeps the app; reopening restores its history.
        appWindow.window?.close()
        XCTAssertNil(browser.appWindows[app.id])
        XCTAssertNil(browser.liveTabs[app.id])
        XCTAssertNotNil(state.nodes[app.id], "the app's row stays")
        XCTAssertTrue(page.isClosed)
        clickRow(of: app.id)
        let reopened = try XCTUnwrap(browser.appWindows[app.id]?.tab)
        try await wait("app restored") { reopened.url?.path() == "/app" && !reopened.isLoading }
        XCTAssertTrue(reopened.canGoForward, "its history came back (it had gone back from Page inside)")

        // Open as Tab moves the same page into the browser window, without a reload.
        let requests = server.count("/app")
        let webView = try XCTUnwrap(reopened.webView)
        let extensionTab = try XCTUnwrap(reopened.extensionTab)
        browser.appWindows[app.id]?.openInBrowserButton.performClick(nil)
        XCTAssertNil(browser.appWindows[app.id])
        XCTAssertEqual(state.nodes[app.id]?.displayMode, .tab)
        XCTAssertTrue(window.selectedTab === reopened)
        XCTAssertTrue(reopened.webView === webView)
        XCTAssertTrue(reopened.webView?.superview === window.content.webContainer)
        XCTAssertEqual(server.count("/app"), requests)
        XCTAssertTrue(reopened.extensionTab === extensionTab, "extensions see the same tab move")
        XCTAssertTrue(extensionTab.window === window.extensionWindows[window.profileID])

        // And back into its own window.
        try performContextMenu("Open in App Window", for: app.id)
        XCTAssertTrue(browser.appWindows[app.id]?.tab === reopened)
        XCTAssertTrue(reopened.webView === webView)
        XCTAssertEqual(server.count("/app"), requests)

        // Add Page as Web App from a tab, as a favorite would be kept in Kept.
        window.select(node: tab.nodeID)
        try performMenu("Tabs", "Add Page as Web App")
        XCTAssertEqual(state.children(of: .kept(window.profileID)).filter { $0.kind == .webApp }.count, 2)
    }
}

/// Stands in for the panel's popover, which AppKit shows only from a window on screen: it keeps what it was asked
/// to open from and shows nothing.
private final class RecordingPopover: NSPopover {
    struct Request: Equatable {
        let anchor: NSView
        let rect: NSRect
        let edge: NSRectEdge
    }

    private(set) var request: Request?

    override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
        request = Request(anchor: positioningView, rect: positioningRect, edge: preferredEdge)
    }
}
