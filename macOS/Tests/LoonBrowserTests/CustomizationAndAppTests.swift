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

    /// The sidebar look editor (the approved Loon sidebar plan, piece 7, with the accepted look: Neutral Glass, hue
    /// 232, strength 18 %) sets one look for every space and window, new spaces and a new profile's first space
    /// included, and keeps it after relaunch. It opens from a click on the space's heading and from a space button's menu.
    func testSidebarLookEditorSetsOneLookForEverySpaceAndWindow() async throws {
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

        window.sidebar.spaceHeading.onClick()
        let editor = try XCTUnwrap(window.sidebarLook)
        XCTAssertEqual(editor.neutralButton.state, .on)
        XCTAssertEqual(editor.tintedButton.state, .off)
        XCTAssertTrue(editor.strengthSlider.isHiddenOrHasHiddenAncestor, "Neutral Glass shows no hue or strength to set")

        // A new library starts at the accepted look, even with Research, made with its own accent before any tint
        // was chosen, selected: that space's accent never becomes the look.
        editor.tintedButton.performClick(nil)
        XCTAssertEqual(browser.sidebarGlass, .tinted)
        XCTAssertFalse(editor.strengthSlider.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(markedHues(editor), [232], "the accepted hue")
        // All eight hues fit the editor at full size, before and after switching to Neutral and back, which hides
        // and shows the row and lays the editor out again.
        try assertEveryHueFits(editor)
        editor.neutralButton.performClick(nil)
        editor.tintedButton.performClick(nil)
        try assertEveryHueFits(editor)
        // Clicking the chosen mode or hue again keeps its mark.
        editor.tintedButton.performClick(nil)
        try hueButton(232, in: editor).performClick(nil)
        XCTAssertEqual(editor.tintedButton.state, .on)
        XCTAssertEqual(markedHues(editor), [232])
        XCTAssertEqual(editor.strengthSlider.doubleValue, 18, "the accepted strength")
        XCTAssertEqual(editor.strengthLabel.stringValue, "Strength 18 %")
        for shown in [sidebar, otherWindow.sidebar] {
            let drawn = RGBAColor(shown.background.tint)
            XCTAssertEqual(drawn.alpha, 0.18, accuracy: 0.001)
            XCTAssertEqual(drawn.hueDegrees, 232, accuracy: 1)
        }

        // One hue and strength, chosen once, reach every space in every window at once.
        let rows = state.spaces.mapValues(\.settings.tint)
        try hueButton(24, in: editor).performClick(nil)
        editor.strengthSlider.doubleValue = 40
        send(editor.strengthSlider)
        XCTAssertEqual(editor.strengthLabel.stringValue, "Strength 40 %")
        let look = RGBAColor(sidebarHue: 24, alpha: 0.4)
        XCTAssertEqual(browser.store.sidebarTint, look, "the library keeps one look")
        XCTAssertEqual(state.spaces.mapValues(\.settings.tint), rows, "and rewrites no space's own tint")
        for shown in [sidebar, otherWindow.sidebar] {
            XCTAssertEqual(RGBAColor(shown.background.tint), look)
            XCTAssertEqual(try paintedAlpha(shown), 0.4, accuracy: 0.001)
        }
        // An accent colors a space's selection, never the shared look.
        try performMenu("Spaces", "Customize Space…")
        try XCTUnwrap(window.customization).accentButtons[3].performClick(nil)
        XCTAssertEqual(RGBAColor(sidebar.background.tint), look)

        // A new profile's first space draws the look, and the editor still shows it, not that Home's own tint.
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
        XCTAssertEqual(RGBAColor(switched.sidebar.background.tint), look)
        window.sidebarLook = nil
        window.sidebar.spaceHeading.onClick()
        let afterProfile = try XCTUnwrap(window.sidebarLook)
        XCTAssertEqual(markedHues(afterProfile), [24])
        XCTAssertEqual(afterProfile.strengthSlider.doubleValue, 40)
        afterProfile.strengthSlider.doubleValue = 30
        send(afterProfile.strengthSlider)
        let thirty = RGBAColor(sidebarHue: 24, alpha: 0.3)
        for shown in [sidebar, otherWindow.sidebar] { XCTAssertEqual(RGBAColor(shown.background.tint), thirty, "a later edit keeps the hue") }
        afterProfile.strengthSlider.doubleValue = 40
        send(afterProfile.strengthSlider)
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
        let next = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Errands"))
        otherWindow.show(space: next)
        XCTAssertEqual(RGBAColor(otherWindow.sidebar.background.tint), look)

        // The space buttons still work beside the look, and their menu opens the editor too.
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
        window.sidebarLook = nil
        let menuItem = try XCTUnwrap(first.menu?.item(withTitle: "Edit Sidebar Look…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menuItem.action), to: menuItem.target, from: menuItem))
        XCTAssertEqual(markedHues(try XCTUnwrap(window.sidebarLook)), [24])

        try relaunch()
        XCTAssertEqual(browser.sidebarGlass, .tinted, "the setting survives relaunch")
        XCTAssertEqual(browser.store.sidebarTint, look, "the look survives relaunch")
        window.show(space: home)
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        browser.refreshWindows()
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), look)
        window.sidebar.spaceHeading.onClick()
        let restored = try XCTUnwrap(window.sidebarLook)
        XCTAssertEqual(restored.tintedButton.state, .on)
        XCTAssertEqual(markedHues(restored), [24])
        XCTAssertEqual(restored.strengthSlider.doubleValue, 40)
        restored.neutralButton.performClick(nil)
        XCTAssertTrue(restored.strengthSlider.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(try paintedAlpha(window.sidebar), 0, "Neutral Glass in every space")
        try relaunch()
        XCTAssertEqual(browser.sidebarGlass, .neutral)
        XCTAssertEqual(browser.store.sidebarTint, look, "Neutral Glass leaves the chosen hue and strength stored")
    }

    /// A space imported from Arc draws the sidebar look like every other space, the accepted 232 at 18 % before
    /// any is chosen (the approved Loon sidebar plan, piece 7: one look for every space).
    func testAnArcImportDrawsTheSidebarLook() async throws {
        let export = dataDirectory.appending(path: "Arc Data Export.md")
        try Data("# Personal\n- \(server.url("/page/arc-a"))\n".utf8).write(to: export)
        ArcImportController.chooseFileOverride = { export }
        ArcImportController.previewHandler = { _ in true }
        defer {
            ArcImportController.chooseFileOverride = nil
            ArcImportController.previewHandler = nil
        }
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        let before = Set(state.spaces.keys)
        try performMenu("File", "Import Arc Export File…")
        let imported = try XCTUnwrap(Set(state.spaces.keys).subtracting(before).first)
        window.show(space: imported)
        // Imported before any tint was chosen, it starts at the new library's accepted look, not its own accent.
        browser.setSidebarGlass(.tinted, in: window)
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), SpaceSettings.defaultSidebarTint)
        browser.setSidebarTint(hue: 110, strength: 0.33, in: window)
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), RGBAColor(sidebarHue: 110, alpha: 0.33))
    }

    /// The hues the editor marks as chosen.
    func markedHues(_ editor: SidebarLookController) -> [Double] {
        zip(editor.hueButtons, SidebarLookController.hues).filter { $0.0.state == .on }.map(\.1)
    }

    func hueButton(_ hue: Double, in editor: SidebarLookController) throws -> NSButton {
        try XCTUnwrap(zip(editor.hueButtons, SidebarLookController.hues).first { $0.1 == hue }?.0)
    }

    /// The library an older build saved (`Fixtures/pre-rename-library`: Studio's tint chosen at 0.2, Errands made with
    /// the old 0.12 default) opens in Neutral Glass. Errands keeps its hue with no strength of its own, and Studio
    /// keeps 0.2. Tinted Glass with no look saved draws each space's own; choosing Tinted Glass in the editor saves
    /// the look it shows for every space and rewrites neither space.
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
        // As a library left in Tinted Glass with no look saved.
        try browser.store.setSidebarGlass(.tinted)
        browser.refreshWindows()
        XCTAssertEqual(window.sidebar.background.tint.alphaComponent, 0.2, accuracy: 0.001, "Studio at its own strength")
        XCTAssertEqual(second.sidebar.background.tint.alphaComponent, 0.18, accuracy: 0.001, "Errands at the default strength")
        // A strength kept from before the editor, below the 5 % it offers, is shown as drawn.
        var faint = try XCTUnwrap(state.spaces[studio]).settings
        faint.tint.alpha = 0.01
        browser.perform([.updateSpaceSettings(studio, faint)], in: window)
        window.presentSidebarLook()
        let editor = try XCTUnwrap(window.sidebarLook)
        XCTAssertEqual(window.sidebar.background.tint.alphaComponent, 0.01, accuracy: 0.001)
        XCTAssertEqual(editor.strengthLabel.stringValue, "Strength 1 %")
        XCTAssertEqual(editor.strengthSlider.doubleValue, 5, "the slider shows the nearest it offers")
        window.sidebarLook = nil
        faint.tint.alpha = 0.2
        browser.perform([.updateSpaceSettings(studio, faint)], in: window)
        try browser.store.setSidebarGlass(.neutral)
        browser.setSidebarGlass(.tinted, in: window)
        let studioLook = RGBAColor(red: 0.17, green: 0.62, blue: 0.56, alpha: 0.2)
        XCTAssertEqual(browser.store.sidebarTint, studioLook, "the look the editor showed, from the selected space")
        XCTAssertEqual(RGBAColor(second.sidebar.background.tint), studioLook, "Errands draws the one look")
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

    func testCustomizationControlsPersistAndChangeTheWindow() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/styled").absoluteString)
        try await waitForLoad(tab, title: "Page styled")
        let home = window.spaceID

        try performMenu("Spaces", "Customize Space…")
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
        browser.setSidebarTint(hue: 24, strength: 0.25, in: window)
        assertSidebarIsDrawn(with: RGBAColor(sidebarHue: 24, alpha: 0.25))

        XCTAssertEqual(panel.widthSlider.minValue, 180)
        XCTAssertEqual(panel.widthSlider.maxValue, 320, "the slider ends at the widest the sidebar is shown")
        panel.widthSlider.doubleValue = 310
        send(panel.widthSlider)
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 310)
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

        // A second space with its own look; switching spaces switches the look.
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
        XCTAssertEqual(state.spaces[night]?.settings.compactMode, true)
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
        XCTAssertEqual(window.sidebarWidth, 310, accuracy: 1)
        XCTAssertEqual(RGBAColor(window.sidebar.outlineView.accent), Theme.accentPresets[2])
        XCTAssertEqual(window.sidebar.spaceBar.chips.map(\.toolTip), ["Garden", "Night"])

        // Dragging the divider saves the new width for the shown space only.
        window.splitController.splitView.setPosition(300, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        try await wait("width saved") { self.state.spaces[home]?.settings.sidebarWidth == 300 }
        XCTAssertEqual(state.spaces[night]?.settings.sidebarWidth, 220)
    }

    /// Intent: the owner's "you can use emojis as spaces. lets do that too": any emoji, typed or picked from Emoji &
    /// Symbols into Customize's field, becomes the space's icon at once, and a second one replaces the first.
    func testAnyEmojiTypedOrPickedBecomesTheSpacesIconAtOnce() throws {
        let home = window.spaceID
        try performMenu("Spaces", "Customize Space…")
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

    /// Applies a sidebar width and compact mode to `space` and returns the width the sidebar took.
    func applySidebar(width: Double, compact: Bool, to space: SpaceID) throws -> CGFloat {
        var settings = try XCTUnwrap(state.spaces[space]).settings
        settings.compactMode = compact
        settings.sidebarWidth = width
        browser.perform([.updateSpaceSettings(space, settings)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        // The narrowest column AppKit gives is the sidebar's minimum thickness plus the inset of the container
        // it floats in; the space bar's chips scroll rather than hold the sidebar wider.
        let narrowest = window.sidebarItem.minimumThickness + window.sidebarWidth - window.sidebar.view.frame.width
        XCTAssertEqual(window.sidebarWidth, max(width, narrowest), accuracy: 0.5, "the sidebar keeps its chosen width")
        return window.sidebarWidth
    }

    /// An empty space's list shows no section headings and no instructions at any width, compact or not (the space's own
    /// heading, its icon and name, sits above the list): a little room
    /// for kept tabs to be dropped into and the New Tab row, which never wraps. The sidebar keeps the width the
    /// space chose, down to the narrowest it is shown at.
    func testEmptySectionsShowNoWordsAtEveryWidth() async throws {
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: empty)
        let outline = window.sidebar.outlineView
        for compact in [true, false] {
            for width in [180.0, 200, 260] {
                let name = "\(compact ? "compact" : "regular")-\(Int(width))"
                _ = try applySidebar(width: width, compact: compact, to: empty)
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
        _ = try applySidebar(width: 160, compact: false, to: empty)
        XCTAssertEqual(window.sidebar.view.frame.width, SidebarViewController.minimumWidth, accuracy: 0.5)
        XCTAssertEqual(state.spaces[empty]?.settings.sidebarWidth, 160, "the stored width is not rewritten")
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
            .openTab(id: kept, url: server.url("/page/b"), title: "Page b", at: Location(.kept(empty))),
            .openTab(id: NodeID(), url: server.url("/page/c"), title: "Page c", at: Location(.favorites(window.profileID))),
        ])
        window.select(node: kept)
        let responder = window.window?.firstResponder
        for width in [180.0, 200, 260, 180] {
            _ = try applySidebar(width: width, compact: false, to: empty)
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
            _ = try applySidebar(width: width, compact: false, to: window.spaceID)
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
        let space = window.spaceID
        let folder = NodeID(), inner = NodeID(), favorite = NodeID(), keptTab = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Research and reading", at: Location(.kept(space))),
            .openTab(id: inner, url: server.url("/page/inner"), title: "A long kept page title", at: Location(.kept(space), parent: folder)),
            .openTab(id: keptTab, url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(space))),
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
        ])
        for compact in [true, false] {
            for width in [180.0, 200, 260] {
                _ = try applySidebar(width: width, compact: compact, to: space)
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

    /// The sidebar look applies live (the approved Loon sidebar plan, piece 7): a new hue
    /// and strength recolor the controls already on screen in place. The same New Tab row, tab row and cell and
    /// favorite tile take the new chrome, with no reload and the selection kept. Teal at full strength is the offered
    /// look whose controls need a different strength from the accepted look's in Light and in Dark alike, so the
    /// test holds whichever appearance the Mac is set to.
    func testANewSidebarTintRecolorsTheControlsOnScreenInPlace() throws {
        let sidebar = window.sidebar, outline = sidebar.outlineView, kept = NodeID()
        try browser.tryPerform([
            .openTab(id: kept, url: server.url("/page/b"), title: "Page b", at: Location(.kept(window.spaceID))),
            .openTab(id: NodeID(), url: server.url("/page/c"), title: "Page c", at: Location(.favorites(window.profileID))),
        ])
        browser.setSidebarGlass(.tinted, in: window)
        window.select(node: kept)
        let accepted = RGBAColor(sidebarHue: SpaceSettings.defaultTintHue, alpha: SpaceSettings.defaultTintStrength)
        let strong = RGBAColor(sidebarHue: 175, alpha: SpaceSettings.tintStrengthRange.upperBound)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(sidebar.chrome, expectedChrome(accepted, in: sidebar), "a new library starts at the accepted look")

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            XCTAssertTrue(browser.setSidebarTint(accepted, in: window))
            window.window?.appearance = NSAppearance(named: name)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let before = expectedChrome(accepted, in: sidebar), after = expectedChrome(strong, in: sidebar)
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

            XCTAssertTrue(browser.setSidebarTint(strong, in: window))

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

    /// The ask: Customize… opens its panel above the space button in the window's bottom strip, where the panel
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

    /// The editor's popover grows to show the hues and strength when Tinted Glass is chosen and returns to its
    /// Neutral height when Neutral Glass is chosen again. The editor's own frame can be larger than a popover that
    /// kept its old size, which clips the editor's top, so the popover's window is measured. AppKit can put a
    /// popover's second resize in one turn of the run loop off to the next, so each size is waited for.
    func testTheSidebarLookPopoverFollowsTheGlassChoice() async throws {
        let host = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 400), styleMask: .borderless,
                            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.orderFrontRegardless()
        defer { host.close() }
        let anchor = NSView(frame: NSRect(x: 186, y: 10, width: 28, height: 28))
        host.contentView?.addSubview(anchor)
        let editor = SidebarLookController(application: browser, window: window)
        let popover = NSPopover()
        popover.animates = false
        popover.contentViewController = editor
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        defer { popover.close() }
        let shown = try XCTUnwrap(editor.view.window)
        let neutral = shown.frame.height
        editor.tintedButton.performClick(nil)
        try await wait("Tinted to show the hues and strength") { shown.frame.height > neutral + 40 }
        editor.neutralButton.performClick(nil)
        try await wait("Neutral to return to its height") { abs(shown.frame.height - neutral) <= 0.5 }
    }

    /// Every hue swatch is on screen at 24 points, side by side and inside the editor's 16-point margins, at the
    /// width the editor asks for. AppKit can meet a row too wide for that width by breaking the width constraint
    /// and widening the editor, which leaves the frames fitting, so the width actually laid out is checked too.
    func assertEveryHueFits(_ editor: SidebarLookController, file: StaticString = #filePath, line: UInt = #line) throws {
        editor.view.layoutSubtreeIfNeeded()
        let asked = try XCTUnwrap(editor.widthConstraint,
                                  "the editor sets its own width", file: file, line: line)
        XCTAssertEqual(editor.view.bounds.width, asked.constant, accuracy: 0.5, "laid out at the width it asks for",
                       file: file, line: line)
        let inside = editor.view.bounds.insetBy(dx: 16, dy: 0)
        let frames = editor.hueButtons.map { $0.convert($0.bounds, to: editor.view) }
        XCTAssertEqual(frames.count, 8, file: file, line: line)
        for (frame, hue) in zip(frames, SidebarLookController.hues) {
            XCTAssertEqual(frame.width, 24, accuracy: 0.5, "hue \(Int(hue))", file: file, line: line)
            XCTAssertTrue(inside.contains(frame), "hue \(Int(hue)) \(frame) in \(inside)", file: file, line: line)
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX, "swatches do not overlap", file: file, line: line)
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
        let tint = RGBAColor(red: 0.89, green: 0.45, blue: 0.20, alpha: 0.30)
        browser.setSidebarGlass(.tinted, in: window)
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
                browser.setSidebarTint(tint, in: window)
                var settings = window.space.settings
                settings.sidebarWidth = width
                settings.compactMode = compact
                browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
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
            .createFolder(id: folder, title: "Research", at: Location(.kept(space))),
            .openTab(id: NodeID(), url: server.url("/page/inner"), title: "Inner page", at: Location(.kept(space), parent: folder)),
            .openTab(id: kept, url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(space))),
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
        let tint = RGBAColor(red: 0.89, green: 0.45, blue: 0.20, alpha: 0.30)
        browser.setSidebarGlass(.tinted, in: window)
        browser.setSidebarTint(tint, in: window)
        assertSidebarIsDrawn(with: tint)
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
        let app = try XCTUnwrap(state.children(of: .kept(window.spaceID)).first)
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
        XCTAssertEqual(state.children(of: .kept(window.spaceID)).filter { $0.kind == .webApp }.count, 2)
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
