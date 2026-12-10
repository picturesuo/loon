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

    func chip(_ space: SpaceID) throws -> SpaceChip { try XCTUnwrap(bar.chips.first { $0.spaceID == space }) }

    /// Review of the space-button landing: every space without an icon showed the same grid symbol instead of
    /// its initial, so two such spaces could not be told apart at a glance.
    func testASpaceWithoutAnIconShowsItsInitial() async throws {
        let home = window.spaceID, profile = window.profileID
        XCTAssertNil(window.space.icon, "a new library's first space has no icon")
        let research = SpaceID(), fieldwork = SpaceID(), grid = SpaceID(), garden = SpaceID()
        try browser.tryPerform([
            .renameSpace(home, name: "Reading"),
            .createSpace(id: research, profileID: profile, name: "Research"),
            .createSpace(id: fieldwork, profileID: profile, name: "Fieldwork"),
            .createSpace(id: grid, profileID: profile, name: "Grid", icon: "circle.grid.2x2"),
            .createSpace(id: garden, profileID: profile, name: "Garden", icon: "leaf"),
        ])
        // With a space that has an icon current, the other buttons share one color and differ only in what they show.
        window.show(space: garden)
        func picture(_ space: SpaceID) throws -> Data { try XCTUnwrap(try chip(space).image?.tiffRepresentation) }
        XCTAssertEqual(try picture(home), try picture(research), "Reading and Research share the initial R")
        XCTAssertNotEqual(try picture(research), try picture(fieldwork), "Research (R) and Fieldwork (F) look different")
        XCTAssertNotEqual(try picture(research), try picture(grid), "a space without an icon is not drawn as the grid symbol")
        try await saveScreenshot("space-buttons-iconless")
    }

    /// Review of the space-button landing: the list ended the sidebar's Tab order, so the keyboard never reached
    /// the space buttons, and nothing showed which button had it.
    func testTabFromTheListReachesTheCurrentSpaceButtonWhichShowsFocus() async throws {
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
