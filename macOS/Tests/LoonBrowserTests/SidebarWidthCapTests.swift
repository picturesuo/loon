// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// The sidebar is never shown wider than 320 pt or two fifths of its window: by the divider, by a width an
/// earlier build saved, by the customization slider or after a relaunch. The narrowest is as before.
@MainActor
final class SidebarWidthCapTests: ShellTestCase {
    var state: BrowserState { browser.state }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    private func store(width: Double, in space: SpaceID? = nil) throws {
        let space = space ?? window.spaceID
        var settings = try XCTUnwrap(state.spaces[space]).settings
        settings.sidebarWidth = width
        try browser.tryPerform([.updateSpaceSettings(space, settings)])
        layout()
    }

    /// Moves the divider as a drag does, which reports itself with the divider's index.
    private func dragDivider(to width: CGFloat) {
        window.splitController.splitView.setPosition(width, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        layout()
    }

    private func setWindow(width: CGFloat) {
        window.window?.setContentSize(NSSize(width: width, height: 820))
        layout()
        layout()
    }

    func testASavedWidthAboveTheCapShowsAt320AndStaysAsSaved() throws {
        let home = window.spaceID
        try store(width: 480)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5, "480 pt saved shows at 320")
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 480, "the saved width is not rewritten by showing it")
        try store(width: 640)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5)
        try store(width: 300)
        XCTAssertEqual(window.sidebarWidth, 300, accuracy: 0.5, "a width inside the limits shows as saved")
    }

    func testASavedWidthAboveTheCapIsClampedWhenRestored() throws {
        try store(width: 480)
        try relaunch()
        layout()
        XCTAssertEqual(state.spaces[window.spaceID]?.settings.sidebarWidth, 480)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5, "the restored window shows the sidebar at the cap")
        XCTAssertEqual(window.pageArea.view.frame.width, 1280 - 320, accuracy: 1.5, "and the page has the rest")
    }

    func testTheDividerStopsAtTheCapAndSavesNoMore() async throws {
        let home = window.spaceID
        layout()
        dragDivider(to: 600)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5, "the divider cannot be dragged past 320 pt")
        window.sidebar.fireWidthTimer()
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 320)
        layout()
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5, "and stays where it was dragged after the save")
        dragDivider(to: 100)
        window.sidebar.fireWidthTimer()
        let narrowest = SidebarViewController.minimumWidth
        XCTAssertEqual(window.sidebar.view.frame.width, narrowest, accuracy: 0.5, "the narrowest is as before")
        XCTAssertEqual(window.sidebarWidth, narrowest, accuracy: 0.5)
    }

    func testANarrowWindowCapsTheSidebarAtTwoFifthsOfItsWidth() throws {
        let home = window.spaceID
        try store(width: 320)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5)
        setWindow(width: BrowserWindowController.minimumWindowSize.width)
        let capped = 0.4 * BrowserWindowController.minimumWindowSize.width
        XCTAssertEqual(window.sidebarWidth, capped, accuracy: 0.5, "two fifths of the minimum window")
        dragDivider(to: 400)
        XCTAssertEqual(window.sidebarWidth, capped, accuracy: 0.5, "the divider stops there too")
        window.sidebar.fireWidthTimer()
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 320, "the window's cap is not saved over the space's width")
        setWindow(width: 760)
        XCTAssertEqual(window.sidebarWidth, 304, accuracy: 0.5)
        setWindow(width: 1280)
        XCTAssertEqual(window.sidebarWidth, 320, accuracy: 0.5, "a wider window shows the saved width again")
        XCTAssertLessThanOrEqual(window.sidebarWidth, 0.4 * 1280)
    }

    func testTheNarrowestIsUnchanged() throws {
        let home = window.spaceID
        try store(width: 160)
        XCTAssertEqual(window.sidebar.view.frame.width, SidebarViewController.minimumWidth, accuracy: 0.5, "160 pt saved shows at 180")
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 160)
        XCTAssertEqual(window.sidebarItem.minimumThickness, 180)
        XCTAssertEqual(SidebarViewController.minimumWidth, 180)
    }

    /// The bug this guards: the save that follows every divider move, the shell's own included, wrote the width
    /// shown over the one stored.
    func testAWidthAtTheNarrowestStaysAsSavedWhenItsSaveLands() throws {
        let home = window.spaceID
        for stored in [180.0, 160] {
            try store(width: 260)
            try store(width: stored)
            window.sidebar.fireWidthTimer()
            layout()
            XCTAssertEqual(window.sidebar.view.frame.width, 180, accuracy: 0.5, "\(stored) pt saved shows at 180")
            XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, stored, "showing \(stored) pt saved rewrites nothing")
        }
        dragDivider(to: 240)
        window.sidebar.fireWidthTimer()
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 240, "the person's own move is still saved")
    }

    /// The person asked that a width they did not drag is never saved. A hidden column keeps the width it hid at, which
    /// may be another space's by the time it opens.
    func testShowingTheSidebarInAnotherSpaceKeepsBothWidths() throws {
        let home = window.spaceID
        try store(width: 200)
        let wide = SpaceID()
        try browser.tryPerform([.createSpace(id: wide, profileID: window.profileID, name: "Wide")])
        window.show(space: wide)
        try store(width: 300)
        window.show(space: home)
        window.splitController.toggleSidebar(nil)
        window.show(space: wide)
        window.splitController.toggleSidebar(nil)
        layout()
        XCTAssertEqual(window.sidebarWidth, 300, accuracy: 0.5, "it opens at the shown space's width")
        window.sidebar.fireWidthTimer()
        XCTAssertEqual(state.spaces[wide]?.settings.sidebarWidth, 300)
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 200)
    }

    func testTheCustomizationSliderEndsAtTheCap() throws {
        try store(width: 480)
        try performMenu("Spaces", "Customize Space…")
        let panel = try XCTUnwrap(window.customization)
        XCTAssertEqual(panel.widthSlider.maxValue, 320)
        XCTAssertEqual(panel.widthSlider.doubleValue, 320, "it shows the width the sidebar has")
        XCTAssertEqual(panel.widthLabel.stringValue, "320 pt")
        XCTAssertEqual(state.spaces[window.spaceID]?.settings.sidebarWidth, 480, "opening the panel rewrites nothing")
    }
}
