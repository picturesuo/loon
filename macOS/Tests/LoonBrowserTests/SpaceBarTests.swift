// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The space buttons at the foot of the sidebar: what each one shows, and how the keyboard reaches them.
@MainActor
final class SpaceBarTests: ShellTestCase {
    var bar: SpaceBar { window.sidebar.spaceBar }
    var state: BrowserState { browser.state }

    func chip(_ space: SpaceID) throws -> SpaceChip { try XCTUnwrap(bar.chips.first { $0.spaceID == space }) }

    /// Review of the space-button landing: every space without an icon showed the same grid symbol instead of
    /// its initial, so two such spaces could not be told apart at a glance.
    func testASpaceWithoutAnIconShowsItsInitial() async throws {
        let home = window.spaceID, profile = window.profileID
        let research = SpaceID(), fieldwork = SpaceID(), grid = SpaceID(), garden = SpaceID()
        try browser.tryPerform([
            .setSpaceIcon(home, icon: nil),
            .renameSpace(home, name: "Reading"),
            .createSpace(id: research, profileID: profile, name: "Research"),
            .createSpace(id: fieldwork, profileID: profile, name: "Fieldwork"),
            .createSpace(id: grid, profileID: profile, name: "Grid", icon: "circle.grid.2x2"),
            .createSpace(id: garden, profileID: profile, name: "Garden", icon: "leaf"),
        ])
        XCTAssertNil(browser.state.spaces[home]?.icon, "removing the Home loon leaves the space without an icon")
        // With a space that has an icon current, the other buttons share one color and differ only in what they show.
        window.show(space: garden)
        func picture(_ space: SpaceID) throws -> Data { try XCTUnwrap(try chip(space).image?.tiffRepresentation) }
        XCTAssertEqual(try picture(home), try picture(research), "Reading and Research share the initial R")
        XCTAssertNotEqual(try picture(research), try picture(fieldwork), "Research (R) and Fieldwork (F) look different")
        XCTAssertNotEqual(try picture(research), try picture(grid), "a space without an icon is not drawn as the grid symbol")
        try await saveScreenshot("space-buttons-iconless")
    }

    /// What the window shows of a bar button in Light, measured from a picture of the window as Arc's bar was measured from
    /// the owner's screenshot: the size in points of what stands out from the sidebar behind it, how colorful that is
    /// (the mean gap between its strongest and weakest channel, 0 to 255) and how much darker than the sidebar its
    /// darkest pixel is (0 to 1).
    func ink(of chip: NSView) async throws -> (size: NSSize, colorfulness: Double, darkness: Double) {
        let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: .aqua))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        let scale = CGFloat(rep.pixelsWide) / root.bounds.width
        let frame = chip.convert(chip.bounds, to: root)
        let left = Int((frame.minX * scale).rounded()), width = Int((frame.width * scale).rounded())
        let top = Int(((root.isFlipped ? frame.minY : root.bounds.height - frame.maxY) * scale).rounded())
        let height = Int((frame.height * scale).rounded())
        func pixel(_ x: Int, _ y: Int) throws -> [CGFloat] {
            let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        func lightness(_ channels: [CGFloat]) -> Double { Double(0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]) }
        let sidebar = try pixel(left + 1, top + 1)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, spread = 0.0, inked = 0, darkness = 0.0
        for y in top..<(top + height) {
            for x in left..<(left + width) {
                let channels = try pixel(x, y)
                guard zip(channels, sidebar).map({ abs($0 - $1) }).max()! > 0.06 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                spread += Double(channels.max()! - channels.min()!) * 255
                darkness = max(darkness, lightness(sidebar) - lightness(channels))
                inked += 1
            }
        }
        XCTAssertGreaterThan(inked, 0, "\(chip.toolTip ?? "the button") shows something")
        guard inked > 0 else { return (.zero, 0, 0) }
        return (NSSize(width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale),
                spread / Double(inked), darkness)
    }

    /// Intent: the owner's ask, comparing Loon's bar with Arc's: "your spaces are too together simpler is better look
    /// at arcs", "in their space the sun icon is farther and bigger, and you can use emojis as spaces". The spaces are
    /// set up as the owner's screenshots show them: books and money-face emoji, and Tasks, first with no icon (Loon
    /// drew its T 6 by 7 pt) and then with the sun. The numbers are measured from the owner's Arc screenshot: the space
    /// icons sit 34 pt apart and are 13 to 14 pt across, the sun 13 pt; the spaces other than the current one are
    /// gray, emoji included.
    func testTheSpaceButtonsAreSpacedSizedAndQuietAsArcs() async throws {
        let profile = window.profileID
        let reading = SpaceID(), money = SpaceID(), tasks = SpaceID()
        try browser.tryPerform([
            .createSpace(id: reading, profileID: profile, name: "Reading", icon: "📚"),
            .createSpace(id: money, profileID: profile, name: "Money", icon: "🤑"),
            .createSpace(id: tasks, profileID: profile, name: "Tasks"),
        ])
        var settings = window.space.settings
        settings.sidebarWidth = 260
        for space in state.spaces(in: profile) { browser.perform([.updateSpaceSettings(space.id, settings)], in: window) }
        window.show(space: tasks)
        window.window?.contentView?.layoutSubtreeIfNeeded()

        let centers = bar.chips.map { $0.convert($0.bounds, to: bar).midX }
        XCTAssertEqual(zip(centers, centers.dropFirst()).map { $1 - $0 }, [34, 34, 34], "Arc's spaces are 34 pt apart")

        let letter = try await ink(of: chip(tasks)).size
        XCTAssertGreaterThanOrEqual(letter.height, 9, "a space's initial reads at two thirds of Arc's 13 pt icon: \(letter)")
        try await saveScreenshot("space-bar-arc-letter-L", appearance: .aqua)

        try browser.tryPerform([.setSpaceIcon(tasks, icon: "sun.max")])
        let sun = try await ink(of: chip(tasks))
        XCTAssertEqual(sun.size.width, 13, accuracy: 1, "the sun is as wide as Arc's: \(sun.size)")
        XCTAssertEqual(sun.size.height, 13, accuracy: 1, "and as tall: \(sun.size)")
        let library = try await ink(of: bar.trayButton)
        XCTAssertGreaterThanOrEqual(sun.darkness, library.darkness, "the current space's sun is as dark as the File Library button")
        for space in [reading, money] {
            let other = try await ink(of: chip(space))
            XCTAssertEqual(other.size.width, 13.5, accuracy: 1, "an emoji is as wide as Arc's: \(other.size)")
            XCTAssertLessThan(other.colorfulness, 3, "another space's emoji is gray, as Arc's are")
            XCTAssertGreaterThan(sun.darkness, other.darkness + 0.15, "the current space stands out from the others")
        }
        try await saveScreenshot("space-bar-arc-sun-L", appearance: .aqua)
        try await saveScreenshot("space-bar-arc-sun-D", appearance: .darkAqua)

        window.show(space: money)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let currentEmoji = try await ink(of: chip(money)), books = try await ink(of: chip(reading))
        XCTAssertGreaterThan(currentEmoji.colorfulness, 30, "the current space's emoji keeps its colors")
        XCTAssertLessThan(books.colorfulness, 3, "the books stay gray")
        try await saveScreenshot("space-bar-arc-emoji-current-L", appearance: .aqua)
        window.window?.appearance = nil
    }

    /// Review of the space-button landing: the list ended the sidebar's Tab order, so the keyboard never reached
    /// the space buttons, and nothing showed which button had it.
    func testTabFromTheListReachesTheCurrentSpaceButtonWhichShowsFocus() async throws {
        try answerTabAndSpaceAsTheActiveApp()
        let nsWindow = try XCTUnwrap(window.window)
        let home = window.spaceID
        let research = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Research"))
        window.show(space: home)
        func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            nsWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        func rendering(of view: NSView) throws -> Data {
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try XCTUnwrap(rep.tiffRepresentation)
        }
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let current = try chip(home)
        let unfocused = try rendering(of: current)
        // With Keyboard Navigation on (this Mac's setting, read, never changed), the File Library button, left of the
        // space buttons, takes a stop between the list and them.
        let libraryStops = NSApp.isFullKeyboardAccessEnabled
        let library = window.sidebar.spaceBar.trayButton
        XCTAssertTrue(nsWindow.makeFirstResponder(window.sidebar.outlineView))
        try press("\t", keyCode: 48)
        if libraryStops {
            XCTAssertTrue(nsWindow.firstResponder === library, "Tab from the list reaches the File Library button first")
            try press("\t", keyCode: 48)
        }
        XCTAssertTrue(nsWindow.firstResponder === current,
                      "Tab from the list moves to the current space's button, not \(String(describing: nsWindow.firstResponder))")
        XCTAssertNotEqual(try rendering(of: current), unfocused, "the button with the keyboard looks focused")
        try await saveScreenshot("space-button-focused")
        try press(String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), keyCode: 124)
        XCTAssertEqual(window.spaceID, research, "the right arrow switches to the next space")
        XCTAssertTrue(nsWindow.firstResponder === (try chip(research)), "and the keyboard moves to its button")
        try press("\u{19}", keyCode: 48, modifiers: .shift)
        if libraryStops {
            XCTAssertTrue(nsWindow.firstResponder === library, "Shift-Tab goes back to the File Library button")
            try press("\u{19}", keyCode: 48, modifiers: .shift)
        }
        XCTAssertTrue(nsWindow.firstResponder === window.sidebar.outlineView,
                      "Shift-Tab goes back to the list, not \(String(describing: nsWindow.firstResponder))")
    }
}
