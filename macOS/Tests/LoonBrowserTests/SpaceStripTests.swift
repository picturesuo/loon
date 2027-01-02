// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The sidebar's bottom strip, its + panel and the space heading, as the approved sidebar plan asked: the File
/// Library button at the left, the spaces in the middle and + at the right, a + panel of New Tab, New Split, New
/// Folder and New Space, and the space's icon and name above its kept items.
@MainActor
final class SpaceStripTests: ShortcutTestCase {
    var bar: SpaceBar { window.sidebar.spaceBar }
    var heading: SpaceHeadingView { window.sidebar.spaceHeading }
    var state: BrowserState { browser.state }

    /// Three spaces, one with a kept folder, as the before and after pictures show them.
    @discardableResult
    func makeSpaces() throws -> (home: SpaceID, research: SpaceID, garden: SpaceID) {
        let home = window.spaceID, profile = window.profileID
        let research = SpaceID(), garden = SpaceID(), folder = NodeID()
        try browser.tryPerform([
            .renameSpace(home, name: "Tasks"),
            .setSpaceIcon(home, icon: "checklist"),
            .createSpace(id: research, profileID: profile, name: "Research"),
            .createSpace(id: garden, profileID: profile, name: "Garden", icon: "leaf"),
            .createFolder(id: folder, title: "Reading", at: Location(.kept(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/a"), title: "Page a", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: NodeID(), url: server.url("/page/b"), title: "Page b", at: Location(.kept(window.profileID))),
        ])
        window.show(space: home)
        return (home, research, garden)
    }

    func setSidebarWidth(_ width: Double) {
        browser.perform([.setSidebarWidth(width)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: bar) }

    /// A press on `view` with `clickCount`, delivered to whatever the window's hit test finds there: hidden test
    /// windows are not sent mouse events, so the window's step is done here.
    func press(_ view: NSView, clickCount: Int) throws {
        let nsWindow = try XCTUnwrap(window.window)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let content = try XCTUnwrap(nsWindow.contentView)
        let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: clickCount, pressure: 1))
        hit.mouseDown(with: event)
    }

    func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
    }

    /// Chooses an item the way an open menu does: the menu validates its items, then sends the item's action itself.
    /// (A real pop-up's tracking loop does not end in a hidden test window, so the menu is not put on screen.)
    func choose(_ title: String, in menu: NSMenu) throws {
        menu.update()
        let index = menu.indexOfItem(withTitle: title)
        XCTAssertGreaterThanOrEqual(index, 0, "\(title) is in \(menu.items.map(\.title))")
        guard index >= 0 else { return }
        XCTAssertTrue(menu.items[index].isEnabled, "\(title) is enabled")
        menu.performActionForItem(at: index)
    }

    /// Opens the + panel as a click on + does and picks `title`, which must be able to run.
    func create(_ title: String) throws {
        if bar.creationPanel == nil { bar.createButton.performClick(nil) }
        let panel = try XCTUnwrap(bar.creationPanel, "+ opens its panel")
        let index = try XCTUnwrap(panel.entries.firstIndex { $0.title == title }, "\(title) is in \(panel.entries.map(\.title))")
        XCTAssertTrue(panel.enabled[index], "\(title) can run")
        panel.pick(index)
        XCTAssertNil(bar.creationPanel, "picking closes the panel")
    }

    // MARK: Layout

    /// The plan's layout at the widths it names: the File Library button at the left, the space buttons between,
    /// + at the right, none overlapping or cut off; the heading's icon and name fit on one line.
    func testTheStripAndHeadingFitAtEveryWidthInLightAndDark() async throws {
        try makeSpaces()
        for width in [180.0, 260, 320] {
            setSidebarWidth(width)
            let context = "\(Int(width)) pt"
            let tray = frame(bar.trayButton), create = frame(bar.createButton), chips = frame(bar.chipStrip)
            XCTAssertGreaterThanOrEqual(tray.minX, 0, context)
            XCTAssertLessThanOrEqual(tray.maxX, chips.minX, "the File Library button is left of the spaces: \(context)")
            XCTAssertLessThanOrEqual(chips.maxX, create.minX, "+ is right of the spaces: \(context)")
            XCTAssertLessThanOrEqual(create.maxX, bar.bounds.maxX + 0.5, "+ is inside the bar: \(context)")
            XCTAssertTrue(bar.chips.allSatisfy(bar.showsWhole), "all three space buttons show: \(context)")
            XCTAssertEqual((chips.midX - bar.bounds.midX).magnitude, 0, accuracy: 1, "the spaces sit in the middle: \(context)")
            let current = try XCTUnwrap(bar.chips.first(where: \.isSelectedSpace))
            XCTAssertEqual(current.spaceID, window.spaceID)

            heading.layoutSubtreeIfNeeded()
            XCTAssertEqual(heading.nameField.stringValue, "Tasks")
            XCTAssertNotNil(heading.iconView.image)
            let name = heading.nameField.frame
            XCTAssertLessThanOrEqual(name.height, 20, "one line: \(context)")
            XCTAssertLessThanOrEqual(name.maxX, heading.bounds.maxX, context)
            XCTAssertGreaterThanOrEqual(name.width, heading.nameField.intrinsicContentSize.width - 0.5, "the whole name shows: \(context)")
            let headingInSidebar = heading.convert(heading.bounds, to: window.sidebar.view)
            let firstRow = window.sidebar.outlineView.convert(window.sidebar.outlineView.rect(ofRow: 0), to: window.sidebar.view)
            XCTAssertTrue(window.sidebar.view.isFlipped ? headingInSidebar.maxY <= firstRow.minY + 0.5 : headingInSidebar.minY >= firstRow.maxY - 0.5,
                          "the heading is above the kept items: \(context)")
            try await saveScreenshot("strip-\(Int(width))-L", appearance: .aqua)
            try await saveScreenshot("strip-\(Int(width))-D", appearance: .darkAqua)
        }
        window.window?.appearance = nil
    }

    // MARK: Every space in view

    /// The approved plan's "spaces should be always seeable": at 180, 260 and 320 pt, 1, 4, 9 and 14 spaces all show
    /// in the strip, which never scrolls; slots narrow from 34 pt to 16 pt, then every space but the current one is a
    /// dot in a slot down to 6 pt, and only past that do the dots wrap to a second row. The sidebar looks review asked
    /// that many spaces at a narrow width stay in one row of dots, as Arc's do. Each case's rows and dots are typed
    /// below from the strip's width at that sidebar width.
    func testEverySpaceStaysInViewAtEveryWidthInLightAndDark() async throws {
        try makeSpaces()
        // [sidebar width: [spaces: (rows, dots)]]. The bar is 16 pt narrower than the sidebar, and the strip the
        // bar less 66 pt for the two 32 pt buttons and their 1 pt gaps: 98, 178 and 238 pt. Icons fit while 16 pt each
        // does, dots while 6 pt each plus the current space's 16 pt does: thirteen dots and an icon take 94 of 98 pt.
        let expected: [Double: [Int: (rows: Int, dots: Bool)]] = [
            180: [1: (1, false), 4: (1, false), 9: (1, true), 14: (1, true)],
            260: [1: (1, false), 4: (1, false), 9: (1, false), 14: (1, true)],
            320: [1: (1, false), 4: (1, false), 9: (1, false), 14: (1, false)],
        ]
        for count in [1, 4, 9, 14] {
            let spaces = state.spaces(in: window.profileID)
            if spaces.count > count {
                browser.perform(spaces[count...].map { .deleteSpace($0.id) }, in: window)
            }
            for index in spaces.count..<max(count, spaces.count) {
                try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Space \(index + 1)")])
            }
            // A space in the middle is current, so dots sit on both sides of its icon.
            window.show(space: state.spaces(in: window.profileID)[count / 2].id)
            XCTAssertEqual(bar.chips.count, count)
            for width in [180.0, 260, 320] {
                setSidebarWidth(width)
                let context = "\(count) spaces at \(Int(width)) pt"
                XCTAssertEqual(bar.stripWidth, [180: 98, 260: 178, 320: 238][width], "the strip's width: \(context)")
                let want = try XCTUnwrap(expected[width]?[count])
                for chip in bar.chips {
                    XCTAssertTrue(bar.showsWhole(chip), "\(chip.toolTip ?? "") shows whole: \(context)")
                    XCTAssertEqual(chip.frame.height, 32, context)
                    if chip.isSelectedSpace {
                        XCTAssertFalse(chip.isDot, "the current space keeps its icon: \(context)")
                        XCTAssertNotNil(chip.image, context)
                        XCTAssertGreaterThanOrEqual(chip.frame.width, 16, context)
                    } else {
                        XCTAssertEqual(chip.isDot, want.dots, "dots: \(context)")
                        XCTAssertEqual(chip.image == nil, want.dots, "a dot shows no icon: \(context)")
                        XCTAssertGreaterThanOrEqual(chip.frame.width, want.dots ? 6 : 16, context)
                    }
                    XCTAssertLessThanOrEqual(chip.frame.width, 34, context)
                }
                let rowTops = Set(bar.chips.map { frame($0).minY.rounded() })
                XCTAssertEqual(rowTops.count, want.rows, "rows: \(context)")
                XCTAssertEqual(bar.frame.height, want.rows == 1 ? 32 : 66, "the bar grows by a row: \(context)")
                let order = bar.chips.sorted { frame($0).maxY == frame($1).maxY ? frame($0).minX < frame($1).minX : frame($0).maxY > frame($1).maxY }
                XCTAssertEqual(order.map(\.spaceID), state.spaces(in: window.profileID).map(\.id), "in order, row by row: \(context)")
                XCTAssertLessThanOrEqual(frame(bar.trayButton).maxX, frame(bar.chipStrip).minX, context)
                XCTAssertLessThanOrEqual(frame(bar.chipStrip).maxX, frame(bar.createButton).minX, context)
                XCTAssertEqual(window.sidebar.view.frame.width, width,
                               "the spaces never widen the sidebar: \(context)")
                try await saveScreenshot("strip-\(count)-\(Int(width))-L", appearance: .aqua)
                try await saveScreenshot("strip-\(count)-\(Int(width))-D", appearance: .darkAqua)
            }
        }
        window.window?.appearance = nil
        // Eleven spaces at 180 pt wrapped to two rows of dots before the review; fourteen now fit one row of 6 pt dots and
        // the current icon, and a fifteenth wraps.
        setSidebarWidth(180)
        browser.perform(state.spaces(in: window.profileID)[11...].map { .deleteSpace($0.id) }, in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(Set(bar.chips.map { frame($0).minY.rounded() }).count, 1, "eleven spaces fit one row at 180 pt")
        for name in ["Twelfth", "Thirteenth", "Fourteenth"] {
            try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: name)])
        }
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(Set(bar.chips.map { frame($0).minY.rounded() }).count, 1, "fourteen spaces fit one row at 180 pt")
        try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Fifteenth")])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(Set(bar.chips.map { frame($0).minY.rounded() }).count, 2, "fifteen wrap")
    }

    /// A dot is still its space's button: its name as tooltip and VoiceOver label, its space menu, a drop target that
    /// moves a tab into its space, and the arrow keys move through dots as through icons.
    func testADotKeepsItsNameMenuDropAndArrowKeys() async throws {
        let (home, _, _) = try makeSpaces()
        for index in 0..<11 {
            try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Space \(index + 4)")])
        }
        window.show(space: home)
        setSidebarWidth(180)
        let page = try await openTab("/page/c", title: "Page c")
        let research = try XCTUnwrap(bar.chips[1])
        XCTAssertTrue(research.isDot)
        XCTAssertEqual(research.toolTip, "Research")
        XCTAssertEqual(research.accessibilityLabel(), "Research")
        XCTAssertEqual(research.accessibilityRole(), .button)
        XCTAssertTrue(research.menu?.items.contains { $0.title == "Rename" } == true, "a dot keeps its space menu")

        let drag = try dragPasteboard(for: [page.nodeID])
        XCTAssertEqual(research.draggingEntered(drag), .move)
        let ringed = try rendering(of: research)
        research.draggingExited(drag)
        XCTAssertNotEqual(try rendering(of: research), ringed, "a dot under a drag is ringed")
        XCTAssertEqual(research.draggingEntered(drag), .move)
        XCTAssertTrue(research.performDragOperation(drag))
        XCTAssertEqual(state.nodes[page.nodeID]?.container, .temporary(research.spaceID), "the drop moved the tab into Research")

        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(bar.chips.first(where: \.isSelectedSpace))))
        try key(String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), keyCode: 124)
        XCTAssertEqual(window.spaceID, research.spaceID, "→ switches to the next space")
        XCTAssertTrue(nsWindow.firstResponder === research, "and the keyboard moves to its button")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(research.isDot, "the space now current shows its icon")
        XCTAssertTrue(bar.chips[0].isDot, "the one left becomes a dot")
        try await saveScreenshot("strip-dot-focused", appearance: .aqua)
        try key(String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), keyCode: 123)
        XCTAssertEqual(window.spaceID, home, "← goes back")
    }

    /// The +, the File Library button and each space button get Arc's 34 by 32 pt rounded fill under the pointer, darker
    /// while pressed, centred on the button even over a narrow dot; it goes when the pointer leaves the bar.
    func testThePointerGivesEachButtonARoundedFill() async throws {
        try makeSpaces()
        for index in 0..<11 {
            try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Space \(index + 4)")])
        }
        setSidebarWidth(180)
        let nsWindow = try XCTUnwrap(window.window)
        func move(to view: NSView) throws {
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            bar.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        XCTAssertTrue(bar.buttonFill.isHidden, "no fill before the pointer comes")
        let resting = try rendering(of: bar)
        let dot = try XCTUnwrap(bar.chips.last)
        XCTAssertTrue(dot.isDot)
        for (name, view) in [("+", bar.createButton), ("File Library", bar.trayButton), ("dot", dot as NSView),
                             ("current space", try XCTUnwrap(bar.chips.first(where: \.isSelectedSpace)) as NSView)] {
            try move(to: view)
            XCTAssertFalse(bar.buttonFill.isHidden, "\(name) has a fill")
            XCTAssertEqual(bar.buttonFill.frame.size, NSSize(width: 34, height: 32), name)
            XCTAssertEqual(bar.buttonFill.frame.midX, frame(view).midX, accuracy: 0.5, "centred on \(name)")
            XCTAssertEqual(bar.buttonFill.frame.midY, frame(view).midY, accuracy: 0.5, "centred on \(name)")
            XCTAssertNotEqual(try rendering(of: bar), resting, "the fill is drawn for \(name)")
        }
        try move(to: bar.createButton)
        try await saveScreenshot("strip-plus-hover-L", appearance: .aqua)
        try await saveScreenshot("strip-plus-hover-D", appearance: .darkAqua)
        let hovered = try rendering(of: bar)
        bar.press(bar.createButton, true)
        XCTAssertTrue(bar.buttonFill.isPressed)
        XCTAssertNotEqual(try rendering(of: bar), hovered, "pressing darkens the fill")
        try await saveScreenshot("strip-plus-pressed-L", appearance: .aqua)
        bar.press(bar.createButton, false)
        XCTAssertFalse(bar.buttonFill.isPressed)
        try move(to: dot)
        try await saveScreenshot("strip-dot-hover-L", appearance: .aqua)
        bar.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        XCTAssertTrue(bar.buttonFill.isHidden, "the fill goes when the pointer leaves")
        window.window?.appearance = nil
    }

    func rendering(of view: NSView) throws -> Data {
        view.window?.contentView?.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.tiffRepresentation)
    }

    // MARK: + panel

    /// Each + entry does what the menu bar's command does, in Arc's order from the top, and shows the menu bar's
    /// shortcut for it.
    func testThePlusPanelOffersEachEntryAndEachActs() async throws {
        let (home, _, _) = try makeSpaces()
        let page = try await openTab("/page/c", title: "Page c")
        bar.createButton.performClick(nil)
        let panel = try XCTUnwrap(bar.creationPanel)
        let titles = panel.groups.map { $0.map(\.title).joined(separator: ", ") }
        XCTAssertEqual(titles, ["New Space, New Folder", "New Split, New Tab"])

        // The shortcuts the menu bar gives the same commands, each acting on this window.
        let shown = Dictionary(uniqueKeysWithValues: panel.rows.map { ($0.entry.title, $0.shortcutLabel.stringValue) })
        let thin = "\u{2009}"
        XCTAssertEqual(shown["New Tab"], ["⌘", "T"].joined(separator: thin))
        XCTAssertEqual(shown["New Split"], ["⌃", "⇧", "="].joined(separator: thin), "⌃⇧= on a US keyboard")
        XCTAssertEqual(shown["New Folder"], ["⌃", "⌥", "⌘", "N"].joined(separator: thin), "⌥⌘N is New Little Window")
        XCTAssertEqual(shown["New Space"], ["⌃", "⌘", "N"].joined(separator: thin))
        for entry in panel.entries {
            XCTAssertTrue(panel.menuItem(for: entry).target === window, "\(entry.title) acts on this window")
        }
        panel.close()

        try create("New Tab")
        XCTAssertEqual(window.commandBar?.isOpen, true, "New Tab opens the launcher")
        window.commandBar?.close(restoringFocus: false)

        window.select(node: page.nodeID)
        try create("New Split")
        XCTAssertEqual(window.commandBar?.isOpen, true, "New Split opens the launcher for the new pane")
        XCTAssertNotNil(window.commandBar?.addingPane, "the launcher is adding a split pane")
        window.commandBar?.close(restoringFocus: false)

        let folders = state.nodes.values.filter { $0.kind == .folder }.count
        try create("New Folder")
        XCTAssertEqual(state.nodes.values.filter { $0.kind == .folder }.count, folders + 1)
        XCTAssertNotNil(window.sidebar.renamingNodeID, "the new folder is named in place")
        window.window?.makeFirstResponder(window.sidebar.outlineView)

        let spaces = state.spaces(in: window.profileID).count
        try create("New Space")
        XCTAssertEqual(state.spaces(in: window.profileID).count, spaces + 1)
        XCTAssertNotEqual(window.spaceID, home, "the window shows the new space")
    }

    /// The plan's keyboard for the + panel: it opens on New Tab, the arrow keys move through the entries and stop at
    /// either end, Return creates the chosen one, and Escape or a click elsewhere closes it. While it is open the +
    /// is turned 45 degrees into an x, over 0.2 s, or at once with Reduce Motion on; it turns back when it closes.
    func testThePlusPanelKeyboardAndItsTurningPlus() async throws {
        try makeSpaces()
        let page = try await openTab("/page/c", title: "Page c")
        window.select(node: page.nodeID)
        let nsWindow = try XCTUnwrap(window.window)
        defer { Motion.reducedOverride = nil }
        Motion.reducedOverride = false
        let create = bar.createButton
        func turn() -> CGFloat { atan2(create.glyph.transform.m12, create.glyph.transform.m11) * 180 / .pi }

        create.performClick(nil)
        var panel = try XCTUnwrap(bar.creationPanel)
        XCTAssertTrue(nsWindow.firstResponder === panel, "the panel takes the keyboard")
        XCTAssertEqual(panel.selectedIndex.map { panel.entries[$0].title }, "New Tab", "New Tab is chosen at first")
        XCTAssertEqual(turn(), -45, accuracy: 0.01, "+ turns into an x")
        XCTAssertEqual(create.glyph.animation(forKey: "transform")?.duration, 0.2, "over 0.2 s")
        window.window?.appearance = NSAppearance(named: .darkAqua)
        try await saveScreenshot("plus-panel-D", appearance: .darkAqua)

        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        var walked: [String] = []
        for _ in 0..<5 {
            try key(up, keyCode: 126)
            walked.append(panel.selectedIndex.map { panel.entries[$0].title } ?? "none")
        }
        XCTAssertEqual(walked, ["New Split", "New Folder", "New Space", "New Space", "New Space"], "↑ walks up and stops at the top")
        try key(down, keyCode: 125)
        XCTAssertEqual(panel.selectedIndex.map { panel.entries[$0].title }, "New Folder")
        try key(down, keyCode: 125)
        XCTAssertEqual(panel.selectedIndex.map { panel.entries[$0].title }, "New Split")
        try key("\r", keyCode: 36)
        XCTAssertNil(bar.creationPanel, "Return closes the panel")
        XCTAssertNotNil(window.commandBar?.addingPane, "and creates the chosen New Split")
        XCTAssertEqual(turn(), 0, accuracy: 0.01, "+ turns back")
        window.commandBar?.close(restoringFocus: false)

        // Escape closes it and gives the keyboard back to +.
        XCTAssertTrue(nsWindow.makeFirstResponder(create))
        try key(" ", keyCode: 49)
        panel = try XCTUnwrap(bar.creationPanel, "Space on + opens the panel")
        try key("\u{1b}", keyCode: 53)
        XCTAssertNil(bar.creationPanel, "Escape closes it")
        XCTAssertTrue(nsWindow.firstResponder === create, "the keyboard goes back to +")

        // A click elsewhere closes it; a click on + closes it without opening it again.
        Motion.reducedOverride = true
        create.performClick(nil)
        panel = try XCTUnwrap(bar.creationPanel)
        XCTAssertNil(create.glyph.animation(forKey: "transform"), "with Reduce Motion the + turns at once")
        XCTAssertEqual(turn(), -45, accuracy: 0.01)
        func click(at view: NSView) throws -> NSEvent? {
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            return panel.clickedSomewhere(try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        XCTAssertNotNil(try click(at: panel.rows[0]), "a click inside goes on to the panel")
        XCTAssertNotNil(bar.creationPanel, "and leaves it open")
        XCTAssertNotNil(try click(at: window.sidebar.outlineView), "a click elsewhere goes on to what it is on")
        XCTAssertNil(bar.creationPanel, "and closes the panel")
        XCTAssertEqual(turn(), 0, accuracy: 0.01)
        create.performClick(nil)
        panel = try XCTUnwrap(bar.creationPanel)
        XCTAssertNil(try click(at: create), "a click on + is used up")
        XCTAssertNil(bar.creationPanel, "and closes the panel")
        window.window?.appearance = nil
    }

    /// The menu bar's shortcuts for the + entries run those commands, pressed by key code on a US keyboard.
    func testTheMenuBarShortcutsRunThePlusEntries() async throws {
        let (home, _, _) = try makeSpaces()
        let page = try await openTab("/page/c", title: "Page c")
        installMenu(for: window)
        window.select(node: page.nodeID)

        try await expectPress(tKey, .maskCommand, performs: ["New Tab"])
        XCTAssertEqual(window.commandBar?.isOpen, true)
        window.commandBar?.close(restoringFocus: false)

        window.select(node: page.nodeID)
        try await expectPress(equalsKey, [.maskControl, .maskShift], performs: ["Open in Split View"])
        XCTAssertNotNil(window.commandBar?.addingPane, "⌃⇧= starts a split")
        window.commandBar?.close(restoringFocus: false)

        let folders = state.nodes.values.filter { $0.kind == .folder }.count
        try await expectPress(nKey, [.maskCommand, .maskAlternate, .maskControl], performs: ["New Folder"])
        XCTAssertEqual(state.nodes.values.filter { $0.kind == .folder }.count, folders + 1)
        window.window?.makeFirstResponder(window.sidebar.outlineView)

        let spaces = state.spaces(in: window.profileID).count
        try await expectPress(nKey, [.maskCommand, .maskControl], performs: ["New Space"])
        XCTAssertEqual(state.spaces(in: window.profileID).count, spaces + 1)
        XCTAssertNotEqual(window.spaceID, home)
    }

    /// Tab reaches + after the space buttons, it shows that it has the keyboard, and Space opens its panel.
    func testTabReachesThePlusAndSpaceOpensItsMenu() async throws {
        try makeSpaces()
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let create = bar.createButton
        let rep = try XCTUnwrap(create.bitmapImageRepForCachingDisplay(in: create.bounds))
        create.cacheDisplay(in: create.bounds, to: rep)
        let unfocused = try XCTUnwrap(rep.tiffRepresentation)

        // The key loop follows the buttons as shown. The File Library button takes the keyboard only with Keyboard
        // Navigation on, a system setting a test cannot set, so its place in the loop is also read from the loop.
        let current = try XCTUnwrap(bar.chips.first(where: \.isSelectedSpace))
        XCTAssertTrue(bar.nextKeyView === bar.trayButton, "the File Library button comes first")
        XCTAssertTrue(bar.trayButton.nextKeyView === bar.chips.first)
        XCTAssertTrue(bar.chips.last?.nextKeyView === create, "+ comes after the space buttons")

        // With Keyboard Navigation on (this Mac's setting, read, never changed), the File Library button takes a stop first.
        let libraryStops = NSApp.isFullKeyboardAccessEnabled
        XCTAssertTrue(nsWindow.makeFirstResponder(window.sidebar.outlineView))
        try key("\t", keyCode: 48)
        if libraryStops {
            XCTAssertTrue(nsWindow.firstResponder === bar.trayButton, "Tab from the list reaches the File Library button first")
            try key("\t", keyCode: 48)
        }
        XCTAssertTrue(nsWindow.firstResponder === current, "then the current space's button")
        try key("\t", keyCode: 48)
        XCTAssertTrue(nsWindow.firstResponder === create, "then +, not \(String(describing: nsWindow.firstResponder))")
        let focusedRep = try XCTUnwrap(create.bitmapImageRepForCachingDisplay(in: create.bounds))
        create.cacheDisplay(in: create.bounds, to: focusedRep)
        XCTAssertNotEqual(focusedRep.tiffRepresentation, unfocused, "+ draws its focus edge")
        try await saveScreenshot("plus-focused")
        try key(" ", keyCode: 49)
        let panel = try XCTUnwrap(bar.creationPanel, "Space opens the panel")
        XCTAssertEqual(panel.selectedIndex.map { panel.entries[$0].title }, "New Tab")
        try key("\u{1b}", keyCode: 53)
        XCTAssertTrue(nsWindow.firstResponder === create, "Escape gives the keyboard back to +")
        try key("\u{19}", keyCode: 48, modifiers: .shift)
        XCTAssertTrue(nsWindow.firstResponder === current, "Shift-Tab goes back to the current space's button")
        try key("\u{19}", keyCode: 48, modifiers: .shift)
        XCTAssertTrue(nsWindow.firstResponder === (libraryStops ? bar.trayButton : window.sidebar.outlineView),
                      "and then to \(libraryStops ? "the File Library button" : "the list")")
    }

    // MARK: Heading

    /// Each click on the heading hides or shows the kept tabs at once and never opens Edit Space (asked for as "when I
    /// press the space I don't want that thing to come up every time. If I press it again, it should go down").
    func testEachClickOnTheHeadingHidesOrShowsTheKeptTabsAndNeverOpensEditSpace() throws {
        try makeSpaces()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let shown = ["Reading", "Page a", "Page b", "New Tab"], folded = ["New Tab"]
        for (index, rows) in [folded, shown, folded].enumerated() {
            try press(heading, clickCount: 1)
            XCTAssertEqual(rowTitles(), rows, "after click \(index + 1)")
            XCTAssertNil(window.customization, "after click \(index + 1)")
        }

        XCTAssertTrue(heading.accessibilityPerformPress())
        XCTAssertEqual(rowTitles(), shown, "VoiceOver's press does the same")
    }

    /// With no kept tabs there is nothing to hide: a click changes nothing, so tabs kept later are not hidden.
    func testAClickOnTheHeadingWithNothingKeptChangesNothing() throws {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        try press(heading, clickCount: 1)
        XCTAssertEqual(state.sidebar.hidesKeptItems, false)
        XCTAssertNil(window.customization)
    }

    /// What a right-click on `view` opens: the menu of the view the window's hit test finds there, which AppKit asks for
    /// it before putting it on screen.
    func rightClickMenu(on view: NSView) throws -> NSMenu? {
        let nsWindow = try XCTUnwrap(window.window)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let content = try XCTUnwrap(nsWindow.contentView)
        let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        return hit.menu(for: event)
    }

    /// The ask was a way to edit a space from a right-click on the sidebar: a right-click on the space's name or icon
    /// opens the menu its space button has, with Edit Space… first, which opens the panel for the space shown. The
    /// right-click neither hides the kept tabs nor renames, and a rename in progress keeps the field's own menu.
    func testARightClickOnTheHeadingOffersEditSpaceFirstForTheShownSpace() throws {
        let (_, research, _) = try makeSpaces()
        window.show(space: research)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        for part in [heading.nameField, heading.iconView] as [NSView] {
            let menu = try XCTUnwrap(try rightClickMenu(on: part), "a right-click on the \(part === heading.iconView ? "icon" : "name")")
            XCTAssertEqual(menu.items.map(\.title), window.spaceMenu(for: research).items.map(\.title), "the space button's menu")
            XCTAssertEqual(menu.items.first?.title, "Edit Space…")
        }
        XCTAssertEqual(state.sidebar.hidesKeptItems, false, "a right-click hides nothing")
        XCTAssertFalse(heading.isRenaming, "and renames nothing")

        try choose("Edit Space…", in: try XCTUnwrap(try rightClickMenu(on: heading.nameField)))
        XCTAssertEqual(window.customization?.spaceID, research, "Edit Space… edits the space shown")
        XCTAssertEqual(window.spaceID, research)

        heading.beginRename()
        XCTAssertNil(try rightClickMenu(on: heading.iconView), "no space menu while the name is typed")
        heading.endRename()
    }

    /// A right-click on any empty part of the sidebar keeps that part's own items and ends with a line and Edit Space…,
    /// which opens the panel for the space shown.
    func testTheEmptySidebarsMenuEndsWithEditSpace() throws {
        let (_, research, _) = try makeSpaces()
        window.show(space: research)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let below = NSMenu()
        window.sidebar.menuNeedsUpdate(below)
        XCTAssertEqual(below.items.map(\.title), ["New Tab", "New Folder", "New Web App…", "", "Edit Space…"], "below the rows")
        XCTAssertTrue(below.items[3].isSeparatorItem)
        for section in [SidebarItem.Section.kept, .temporary, .favorites] {
            XCTAssertEqual(window.contextMenuItems(for: section).last?.title, "Edit Space…", "the \(section) section's place")
        }
        XCTAssertEqual(window.contextMenuItems(for: .favorites).map(\.title), ["Edit Space…"], "with no line before it alone")
        try choose("Edit Space…", in: below)
        XCTAssertEqual(window.customization?.spaceID, research)
    }

    /// The always-visible way in: a 20 pt sliders button at the heading's right edge shows with the pointer away, takes
    /// its own clicks and opens Edit Space for the space shown, a long name is cut short before it, and a click on the
    /// name still only hides the kept tabs.
    func testTheEditButtonShowsAtRestAndOpensThePanelWhileAClickOnTheNameOnlyHides() async throws {
        let (_, research, _) = try makeSpaces()
        window.show(space: research)
        setSidebarWidth(180)
        heading.layoutSubtreeIfNeeded()
        let button = heading.editButton
        // Auto Layout places the alignment box; the symbol's picture reaches past it.
        let box = button.alignmentRect(forFrame: button.frame)
        XCTAssertFalse(button.isHidden, "shown with the pointer away")
        XCTAssertEqual(box.size, NSSize(width: 20, height: 20))
        XCTAssertEqual(box.maxX, heading.bounds.maxX - Theme.rowIconX, accuracy: 0.5, "at the heading's right edge")
        XCTAssertEqual(button.accessibilityLabel(), "Edit Space")

        try press(heading.nameField, clickCount: 1)
        XCTAssertEqual(state.sidebar.hidesKeptItems, true, "a click on the name hides the kept tabs")
        XCTAssertNil(window.customization, "and opens nothing")

        let nsWindow = try XCTUnwrap(window.window)
        let content = try XCTUnwrap(nsWindow.contentView)
        let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: content.superview)
        XCTAssertTrue(content.hitTest(middle) === button, "the button takes its own clicks")
        button.performClick(nil)
        XCTAssertEqual(window.customization?.spaceID, research, "the button edits the space shown")
        XCTAssertEqual(state.sidebar.hidesKeptItems, true, "and hides or shows nothing")

        try browser.tryPerform([.renameSpace(research, name: "Research for the long trip in the spring")])
        heading.layoutSubtreeIfNeeded()
        let start = button.alignmentRect(forFrame: button.frame).minX
        XCTAssertLessThanOrEqual(heading.nameField.alignmentRect(forFrame: heading.nameField.frame).maxX, start, "a long name ends before the button")
        XCTAssertLessThanOrEqual(heading.caretButton.alignmentRect(forFrame: heading.caretButton.frame).maxX, start + 0.5, "and so does the caret")

        try await saveScreenshot("heading-edit-L", appearance: .aqua)
        try await saveScreenshot("heading-edit-D", appearance: .darkAqua)
        window.window?.appearance = nil
    }

    /// A double-click on the heading renames in place and leaves the kept tabs shown or hidden as they were, Return
    /// keeps the name, Escape keeps the old one, and the name survives a relaunch.
    func testADoubleClickOnTheHeadingRenamesTheSpaceAndLeavesTheKeptTabsAsTheyWere() async throws {
        let (home, _, _) = try makeSpaces()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        for hides in [true, false] {
            window.sidebar.setHidesKeptItems(hides)
            try press(heading, clickCount: 1)
            XCTAssertEqual(state.sidebar.hidesKeptItems, !hides, "the first click acts at once")
            try press(heading, clickCount: 2)
            XCTAssertTrue(heading.isRenaming, "a double-click starts the rename")
            XCTAssertEqual(state.sidebar.hidesKeptItems, hides, "and leaves the kept tabs as they were")
            XCTAssertNil(window.customization)
            if hides { heading.endRename() }
        }
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Errands", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.spaces[home]?.name, "Errands")
        XCTAssertFalse(heading.isRenaming)
        XCTAssertEqual(heading.nameField.stringValue, "Errands")

        heading.beginRename()
        let second = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        second.selectAll(nil)
        second.insertText("Thrown away", replacementRange: second.selectedRange())
        second.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(state.spaces[home]?.name, "Errands", "Escape keeps the old name")
        XCTAssertEqual(heading.nameField.stringValue, "Errands")
        try await saveScreenshot("heading-renamed")

        try relaunch()
        window.show(space: home)
        XCTAssertEqual(window.sidebar.spaceHeading.nameField.stringValue, "Errands", "the name survives a relaunch")
    }

    /// A space button's menu keeps New Space and adds Rename; Rename names that space even when another one is shown.
    /// The sidebar look is in Edit Space, so the menu has no Edit Sidebar Look… of its own.
    func testASpaceButtonsMenuRenamesThatSpaceAndOpensEditSpace() async throws {
        let (home, research, _) = try makeSpaces()
        let menu = window.spaceMenu(for: research)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Edit Space…", "Rename", "New Space", "Move Left", "Move Right", "Delete Space"])
        try choose("Rename", in: menu)
        XCTAssertEqual(window.spaceID, research, "Rename shows the space it names")
        XCTAssertTrue(heading.isRenaming)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Reading list", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.spaces[research]?.name, "Reading list")
        XCTAssertEqual(state.spaces[home]?.name, "Tasks", "the other space keeps its name")

        try choose("Edit Space…", in: window.spaceMenu(for: research))
        XCTAssertEqual(window.customization?.spaceID, research, "Edit Space… edits that space")
        XCTAssertNotNil(window.customization?.glassControl.superview, "with the sidebar look in the same panel")
        window.customization = nil

        let spaces = state.spaces(in: window.profileID).count
        try choose("New Space", in: window.spaceMenu(for: research))
        XCTAssertEqual(state.spaces(in: window.profileID).count, spaces + 1, "New Space from a space button's menu")
        XCTAssertFalse([home, research].contains(window.spaceID), "the window shows the new space")
    }

    /// A space button's menu offers only what can act: Move Left on the first space, Move Right on the last and Delete
    /// Space on a profile's only space are dimmed, so none of them ends in a refusal notice. Edit Space… on a space the
    /// window is not showing shows it first, as Rename does, so the panel edits the space whose button is lit.
    func testASpaceButtonsMenuOffersOnlyWhatCanActAndEditSpaceShowsItsSpace() async throws {
        func enabled(_ title: String, for id: SpaceID) throws -> Bool {
            let menu = window.spaceMenu(for: id)
            menu.update()
            return try XCTUnwrap(menu.item(withTitle: title), "\(title) is in the menu").isEnabled
        }
        let home = window.spaceID
        XCTAssertFalse(try enabled("Delete Space", for: home), "a profile's only space can't be deleted")
        XCTAssertFalse(try enabled("Move Left", for: home))
        XCTAssertFalse(try enabled("Move Right", for: home))
        XCTAssertTrue(try enabled("Edit Space…", for: home))

        let (first, research, garden) = try makeSpaces()
        XCTAssertEqual(first, home)
        for (id, left, right) in [(home, false, true), (research, true, true), (garden, true, false)] {
            let name = state.spaces[id]!.name
            XCTAssertEqual(try enabled("Move Left", for: id), left, "Move Left on \(name)")
            XCTAssertEqual(try enabled("Move Right", for: id), right, "Move Right on \(name)")
            XCTAssertTrue(try enabled("Delete Space", for: id), "Delete Space on \(name)")
        }
        try choose("Move Left", in: window.spaceMenu(for: research))
        XCTAssertEqual(state.spaces(in: window.profileID).map(\.id), [research, home, garden])

        XCTAssertEqual(window.spaceID, home)
        try choose("Edit Space…", in: window.spaceMenu(for: garden))
        XCTAssertEqual(window.spaceID, garden, "Edit Space… shows the space it edits")
        XCTAssertEqual(window.customization?.spaceID, garden)
        XCTAssertEqual(bar.chips.first(where: \.isSelectedSpace)?.spaceID, garden, "the panel's button is that space's")
        XCTAssertNil(browser.lastNotice, "nothing was refused")
    }

    /// A name being typed belongs to the space it was started for: when another space shows before it is done, by a
    /// switch or another button's Rename, the draft is saved to its own space and the other keeps its name.
    func testARenameStaysWithItsSpaceWhenAnotherShows() async throws {
        let (home, research, garden) = try makeSpaces()
        heading.beginRename()
        var editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Errands", replacementRange: editor.selectedRange())
        window.show(space: research)
        XCTAssertEqual(state.spaces[home]?.name, "Errands", "the draft goes to the space it was typed for")
        XCTAssertEqual(state.spaces[research]?.name, "Research", "the space now shown keeps its name")
        XCTAssertFalse(heading.isRenaming)
        XCTAssertEqual(heading.nameField.stringValue, "Research")

        heading.beginRename()
        editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Reading list", replacementRange: editor.selectedRange())
        try choose("Rename", in: window.spaceMenu(for: garden))
        XCTAssertEqual(state.spaces[research]?.name, "Reading list")
        XCTAssertEqual(state.spaces[garden]?.name, "Garden")
        XCTAssertEqual(window.spaceID, garden)
        XCTAssertTrue(heading.isRenaming, "the other button's Rename starts its own")
        XCTAssertEqual(heading.rename?.spaceID, garden)

        // Showing a space also moves the keyboard, which ends a rename by itself; the sidebar's notice that another
        // space is about to show must end it too, for a switch that leaves the keyboard where it is.
        editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Allotment", replacementRange: editor.selectedRange())
        window.sidebar.spaceWillChange(changing: true)
        XCTAssertFalse(heading.isRenaming, "a space about to show ends the rename")
        XCTAssertEqual(state.spaces[garden]?.name, "Allotment")
    }

    /// Rename on an empty space keeps the keyboard in its heading after the window offers the launcher for an empty
    /// space; the launcher comes once the name is done.
    func testRenamingAnEmptySpaceKeepsTheKeyboard() async throws {
        let (home, _, _) = try makeSpaces()
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        window.show(space: home)
        _ = try await openTab("/page/c", title: "Page c")
        try choose("Rename", in: window.spaceMenu(for: empty))
        XCTAssertEqual(window.spaceID, empty)
        // The empty window's launcher is offered on the next turn of the main queue, which runs before this one.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        XCTAssertNotEqual(window.commandBar?.isOpen, true, "the launcher waits")
        XCTAssertTrue(heading.isRenaming)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "the heading still has the keyboard")
        editor.selectAll(nil)
        editor.insertText("Inbox", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.spaces[empty]?.name, "Inbox")
        try await wait("the launcher once the name is done") { self.window.commandBar?.isOpen == true }
    }

    // MARK: New Folder

    /// New Folder puts the folder just after the selected kept item, in its folder; with a temporary tab selected,
    /// at the end of the kept items.
    func testNewFolderLandsAtTheSelection() async throws {
        let reading = NodeID(), inside = NodeID(), after = NodeID()
        try browser.tryPerform([
            .createFolder(id: reading, title: "Reading", at: Location(.kept(window.profileID))),
            .openTab(id: inside, url: server.url("/page/a"), title: "Page a", at: Location(.kept(window.profileID), parent: reading)),
            .openTab(id: after, url: server.url("/page/b"), title: "Page b", at: Location(.kept(window.profileID), parent: reading)),
            .setFolderExpanded(reading, true),
        ])
        window.select(node: inside)
        let before = Set(state.nodes.keys)
        try create("New Folder")
        let nested = try XCTUnwrap(state.nodes.values.first { !before.contains($0.id) })
        XCTAssertEqual(nested.parentID, reading, "the folder is in the selected tab's folder")
        XCTAssertEqual(state.children(of: .kept(window.profileID), parent: reading).map(\.id), [inside, nested.id, after],
                       "just after the selected tab")
        XCTAssertEqual(window.sidebar.renamingNodeID, nested.id)
        window.window?.makeFirstResponder(window.sidebar.outlineView)

        // In a closed folder the new folder is shown so it can be named.
        window.select(node: inside)
        browser.perform([.setFolderExpanded(reading, false)], in: window)
        let closed = Set(state.nodes.keys)
        window.newFolder(nil)
        let hidden = try XCTUnwrap(state.nodes.values.first { !closed.contains($0.id) })
        XCTAssertEqual(hidden.parentID, reading)
        XCTAssertEqual(state.nodes[reading]?.isExpanded, true, "its folder opens")
        XCTAssertEqual(window.sidebar.renamingNodeID, hidden.id, "and it is named in place")
        window.window?.makeFirstResponder(window.sidebar.outlineView)

        let page = try await openTab("/page/c", title: "Page c")
        window.select(node: page.nodeID)
        let known = Set(state.nodes.keys)
        window.newFolder(nil)
        let last = try XCTUnwrap(state.nodes.values.first { !known.contains($0.id) })
        XCTAssertNil(last.parentID)
        XCTAssertEqual(state.children(of: .kept(window.profileID)).last?.id, last.id, "with a tab selected, at the end of the kept items")
        XCTAssertEqual(window.sidebar.renamingNodeID, last.id, "and it is named in place")
    }

    /// When the space being named is deleted from another window, the rename ends without naming the space the window
    /// falls back to, and the next Rename starts.
    func testDeletingTheSpaceBeingNamedEndsItsRename() async throws {
        let (home, research, _) = try makeSpaces()
        window.show(space: research)
        heading.beginRename()
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Gone", replacementRange: editor.selectedRange())
        try browser.tryPerform([.deleteSpace(research)])
        XCTAssertNotEqual(window.spaceID, research)
        XCTAssertFalse(heading.isRenaming, "the rename ended with its space")
        XCTAssertFalse(state.spaces.values.contains { $0.name == "Gone" }, "the draft names no other space")
        XCTAssertEqual(heading.nameField.stringValue, window.space.name)
        heading.beginRename()
        XCTAssertTrue(heading.isRenaming, "the next Rename starts")
        XCTAssertEqual(heading.rename?.spaceID, window.spaceID)
        XCTAssertNotNil(state.spaces[home])
    }

    /// A short name is edited in the heading's whole width at the narrowest sidebar, so a longer one has room; the
    /// heading at rest is unchanged.
    func testRenamingAShortNameUsesTheHeadingsWidth() async throws {
        let (home, _, _) = try makeSpaces()
        try browser.tryPerform([.renameSpace(home, name: "A")])
        setSidebarWidth(180)
        heading.layoutSubtreeIfNeeded()
        let resting = heading.nameField.frame
        heading.beginRename()
        heading.layoutSubtreeIfNeeded()
        // An editable field's frame reaches past its text by its alignment insets; the constraint sets the alignment rect.
        let editing = heading.nameField.alignmentRect(forFrame: heading.nameField.frame)
        // The heading keeps the rows' inset at both ends, so its end is that far in from the sidebar's edge.
        XCTAssertEqual(editing.maxX, heading.bounds.maxX - Theme.rowIconX, accuracy: 0.5, "the field runs to the heading's end")
        // An editable field has no width of its own, so without a set width its end is left to chance.
        XCTAssertFalse(heading.nameField.hasAmbiguousLayout, "the field's width is set while renaming")
        XCTAssertGreaterThan(heading.nameField.frame.width, resting.width * 4)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("A much longer name", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.spaces[home]?.name, "A much longer name")
        try browser.tryPerform([.renameSpace(home, name: "A")])
        heading.layoutSubtreeIfNeeded()
        XCTAssertEqual(heading.nameField.frame, resting, "at rest the heading is as before")
    }
}

extension SpaceBar {
    /// Whether `chip` is drawn whole: its frame lies inside every view above it up to the sidebar's own view, so
    /// nothing clips it. (A hidden test window reports no visible rect, so the frames are compared instead.)
    func showsWhole(_ chip: SpaceChip) -> Bool {
        window?.contentView?.layoutSubtreeIfNeeded()
        guard !chip.isHiddenOrHasHiddenAncestor, let top = sidebar?.view else { return false }
        var view: NSView = chip
        while let parent = view.superview {
            let rect = chip.convert(chip.bounds, to: parent)
            if !parent.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect) { return false }
            if parent === top { return true }
            view = parent
        }
        return false
    }
}

extension SpaceStripTests {
    /// Home should show a small loon, not H, including in a new profile. Removing it is a lasting choice.
    func testHomeShowsALoonUntilThePersonChangesIt() async throws {
        let home = window.spaceID
        XCTAssertEqual(window.space.name, "Home")
        XCTAssertEqual(bar.chips.first?.image?.accessibilityDescription, "Loon")
        try await saveScreenshot("home", appearance: .darkAqua)
        try browser.tryPerform([.setSpaceIcon(home, icon: nil)])
        try relaunch()
        XCTAssertNil(state.spaces[home]?.icon)
        _ = try XCTUnwrap(window.createProfile())
        XCTAssertEqual(window.space.name, "Home")
        XCTAssertEqual(bar.chips.first?.image?.accessibilityDescription, "Loon")
    }

    /// Upgrading an existing Home replaces its initial exactly once, without replacing a custom icon.
    func testEarlierHomesGetTheLoonOnlyOnce() throws {
        let file = dataDirectory.appending(path: "Earlier.sqlite")
        let earlier = try LoonStore(url: file)
        let home = earlier.state.selectedSpaceID, custom = SpaceID(), named = SpaceID()
        try earlier.perform([
            .setSpaceIcon(home, icon: nil),
            .createProfile(name: "Work", firstSpaceID: custom),
            .setSpaceIcon(custom, icon: "leaf"),
            .createProfile(name: "Travel", firstSpaceID: named, firstSpaceName: "Trips"),
        ])
        earlier.close()
        let library = try LoonStore(url: file)
        try library.giveHomeSpacesTheirIcon()
        XCTAssertEqual(library.state.spaces[home]?.icon, "loon")
        XCTAssertEqual(library.state.spaces[custom]?.icon, "leaf")
        XCTAssertNil(library.state.spaces[named]?.icon)
        try library.perform(.setSpaceIcon(home, icon: nil))
        library.close()
        let reopened = try LoonStore(url: file)
        defer { reopened.close() }
        try reopened.giveHomeSpacesTheirIcon()
        XCTAssertNil(reopened.state.spaces[home]?.icon)
    }

    /// A tab dragged into a folder should show a quiet insertion mark rather than AppKit's blue line.
    func testTabDropUsesTheSidebarInk() async throws {
        let folder = NodeID(), trail = NodeID(), map = NodeID()
        try browser.tryPerform([
            .createFolder(id: folder, title: "Trip", at: Location(.kept(window.profileID))),
            .openTab(id: trail, url: server.url("/page/trail"), title: "Trail guide", at: Location(.kept(window.profileID), parent: folder)),
            .openTab(id: map, url: server.url("/page/map"), title: "Map", at: Location(.kept(window.profileID))),
        ])
        // The mark takes its ink as the drag moves, so the window has the picture's appearance before the drag starts.
        window.window?.appearance = NSAppearance(named: .darkAqua)
        let outline = window.sidebar.outlineView, target = window.sidebar.item(.node(folder))
        let drag = try dragPasteboard(for: [map])
        XCTAssertEqual(validateDrop(drag, item: target, index: 0), .move)
        XCTAssertEqual(outline.draggingDestinationFeedbackStyle, .none)
        try await saveScreenshot("drop", appearance: .darkAqua)
        let mark = outline.dropMark
        XCTAssertEqual(mark.ink, window.sidebar.chrome.secondary)
        XCTAssertFalse(mark.isHidden)
        XCTAssertEqual(mark.frame.midY, outline.rect(ofRow: window.sidebar.row(of: trail)).minY, accuracy: 1)
        XCTAssertTrue(acceptDrop(drag, item: target, index: 0))
        XCTAssertTrue(mark.isHidden)
        XCTAssertEqual(state.children(of: .kept(window.profileID), parent: folder).map(\.id), [map, trail])
    }
}

extension SpaceStripTests {
    /// The outline's rows by title, top to bottom, and the New Tab row as "New Tab".
    func rowTitles(in target: BrowserWindowController? = nil) -> [String] {
        (target ?? window).sidebar.rowSummaries().compactMap { row in
            if row["section"] as? String == "temporary", row["row"] as? String == "section" { return "New Tab" }
            return row["title"] as? String
        }
    }

    func hover(_ inside: Bool) throws {
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(
            with: inside ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil))
        if inside { heading.mouseEntered(with: event) } else { heading.mouseExited(with: event) }
    }

    /// Every space shows the same kept rows at the same width and scroll place, below its own name, and only the open
    /// tabs change (asked for as "that should carry on over spaces" and "the sidebar should remain the same space size
    /// across spaces").
    func testEverySpaceShowsTheSameKeptRowsWidthAndPlace() async throws {
        let (home, research, garden) = try makeSpaces()
        let many = (1...60).map { "Pin \($0)" }
        try browser.tryPerform(many.map { .openTab(id: NodeID(), url: server.url("/page/a"), title: $0, at: Location(.kept(window.profileID))) }
            + [.openTab(id: NodeID(), url: server.url("/page/b"), title: "Flights", at: Location(.temporary(home))),
               .openTab(id: NodeID(), url: server.url("/page/c"), title: "Papers", at: Location(.temporary(research)))])
        window.show(space: home)
        setSidebarWidth(300)
        let clip = try XCTUnwrap(window.sidebar.outlineView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 400))
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let place = clip.bounds.origin, width = window.sidebarWidth
        XCTAssertEqual(place.y, 400, accuracy: 1, "the list is long enough to scroll")
        XCTAssertEqual(width, 300, accuracy: 0.5)

        let kept = ["Reading", "Page a", "Page b"] + many + ["New Tab"]
        for (space, name, tabs) in [(home, "Tasks", ["Flights"]), (research, "Research", ["Papers"]), (garden, "Garden", []), (home, "Tasks", ["Flights"])] {
            window.show(space: space)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(rowTitles(), kept + tabs, name)
            XCTAssertEqual(heading.nameField.stringValue, name)
            XCTAssertEqual(window.sidebarWidth, width, accuracy: 0.5, name)
            XCTAssertEqual(clip.bounds.minY, place.y, accuracy: 1, name)
        }
    }

    /// The caret after the space's name hides and shows its kept items, as Arc's caret hides pinned tabs (asked for as
    /// "should be able to collapse this as well" about a space's kept tabs). It shows under the pointer and stays while
    /// the items are hidden; New Tab and the tabs stay, one row under the name with no line between ("There's too much
    /// space between the task and the sidebars", "there's only that line is throwing me off with the folders"); every
    /// space hides them together, through a relaunch; revealing a kept tab shows the items again.
    func testTheCaretHidesAndShowsTheKeptItemsInEverySpace() async throws {
        let (home, research, _) = try makeSpaces()
        let kept = ["Coffee Chats", "Z Fellows 2026", "Ambition Tutorial"]
        try browser.tryPerform(kept.map { .openTab(id: NodeID(), url: server.url("/page/a"), title: $0, at: Location(.kept(window.profileID))) }
            + [.openTab(id: NodeID(), url: server.url("/page/b"), title: "Flights", at: Location(.temporary(home)))])
        window.show(space: home)
        let second = browser.openWindow()
        second.show(space: home)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let shown = ["Reading", "Page a", "Page b"] + kept + ["New Tab", "Flights"]
        XCTAssertEqual(rowTitles(), shown)
        XCTAssertTrue(heading.caretButton.isHidden, "the caret waits for the pointer")

        try hover(true)
        XCTAssertFalse(heading.caretButton.isHidden, "the pointer over the heading shows the caret")
        XCTAssertEqual(heading.caretButton.accessibilityLabel(), "Hide Kept Tabs")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let caret = heading.caretButton.convert(heading.caretButton.bounds, to: heading)
        let name = heading.nameField.alignmentRect(forFrame: heading.nameField.frame)
        XCTAssertGreaterThanOrEqual(caret.minX, name.maxX, "the caret sits after the name")
        XCTAssertLessThanOrEqual(caret.maxX, heading.bounds.maxX, "and inside the heading")
        try await saveScreenshot("kept-hover-L", appearance: .aqua)

        let point = heading.convert(NSPoint(x: caret.midX, y: caret.midY), to: heading.superview)
        XCTAssertTrue(heading.hitTest(point) === heading.caretButton, "a click there goes to the caret, not the heading")
        heading.caretButton.performClick(nil)
        XCTAssertEqual(state.sidebar.hidesKeptItems, true)
        XCTAssertEqual(rowTitles(), ["New Tab", "Flights"], "the kept items go; New Tab and the tabs stay")
        XCTAssertEqual(rowTitles(in: second), ["New Tab", "Flights"], "another window on the space hides them too")
        XCTAssertNil(window.customization, "the caret does not open Edit Space")
        try hover(false)
        XCTAssertFalse(heading.caretButton.isHidden, "the caret stays while the kept items are hidden")
        XCTAssertEqual(heading.caretButton.accessibilityLabel(), "Show Kept Tabs")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let newTab = try XCTUnwrap(window.sidebar.outlineView.view(atColumn: 0, row: window.sidebar.outlineView.row(
            forItem: window.sidebar.item(.section(.temporary))), makeIfNecessary: false) as? NewTabRowView)
        newTab.layoutSubtreeIfNeeded()
        XCTAssertTrue(newTab.line.isHidden, "no line under hidden kept items")
        func middle(_ view: NSView) -> CGFloat { view.convert(NSPoint(x: 0, y: view.bounds.midY), to: nil).y }
        XCTAssertEqual(middle(heading.iconView) - middle(newTab.plus), 41, accuracy: 0.5, "New Tab sits one row under the name")
        try await saveScreenshot("kept-hidden-L", appearance: .aqua)
        try await saveScreenshot("kept-hidden-D", appearance: .darkAqua)
        window.window?.appearance = nil

        window.show(space: research)
        XCTAssertEqual(rowTitles().first, "New Tab", "every space shows the same kept items, so they are hidden here too")
        XCTAssertFalse(heading.caretButton.isHidden)
        window.show(space: home)
        XCTAssertEqual(rowTitles(), ["New Tab", "Flights"], "coming back, the items are still hidden")

        try relaunch()
        window.show(space: home)
        XCTAssertEqual(rowTitles(), ["New Tab", "Flights"], "hidden kept items stay hidden after a relaunch")
        XCTAssertFalse(heading.caretButton.isHidden)

        heading.caretButton.performClick(nil)
        XCTAssertEqual(rowTitles(), shown, "the caret shows them again, the folder still open")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let newTabAgain = try XCTUnwrap(window.sidebar.outlineView.view(atColumn: 0, row: window.sidebar.outlineView.row(
            forItem: window.sidebar.item(.section(.temporary))), makeIfNecessary: true) as? NewTabRowView)
        newTabAgain.layoutSubtreeIfNeeded()
        XCTAssertFalse(newTabAgain.line.isHidden, "and the line under them comes back")

        heading.caretButton.performClick(nil)
        let coffee = try XCTUnwrap(state.children(of: .kept(window.profileID)).first { $0.title == "Coffee Chats" })
        window.reveal(coffee.id)
        XCTAssertEqual(state.sidebar.hidesKeptItems, false, "revealing a kept tab, as the launcher does, shows the items")
        XCTAssertEqual(rowTitles(), shown)
    }
}
