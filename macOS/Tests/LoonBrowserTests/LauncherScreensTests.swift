// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Pictures of where the launcher sits, rendered offscreen for review: over one page at the sidebar's
/// narrowest, default and widest, with the sidebar hidden, over the focused pane of a split of two and of
/// four, and in a window with no tab; then, in the dark appearance to set beside Arc's, the card with nothing
/// typed, with a query typed and a row chosen, and while a visited site completes in its field. Runs only when `LOON_TEST_ARTIFACTS` names a directory, and asserts
/// nothing about the placement itself (`LauncherPlacementTests` does), so the same test pictures any build.
@MainActor
final class LauncherScreensTests: ShellTestCase {
    private var root: NSView { window.window!.contentView!.superview! }

    private func settle() async throws {
        root.layoutSubtreeIfNeeded()
        // The window's deferred work (a launcher offered to an empty window) runs on a later turn.
        try await Task.sleep(for: .milliseconds(200))
        root.layoutSubtreeIfNeeded()
    }

    private func setSidebar(_ width: Double) throws {
        var settings = try XCTUnwrap(browser.state.spaces[window.spaceID]).settings
        settings.sidebarWidth = width
        try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
    }

    private func openLauncher() {
        if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
    }

    private func closeLauncher() {
        window.commandBar?.close(restoringFocus: false)
    }

    private func picture(_ name: String) async throws {
        try await settle()
        try await saveScreenshot(name, appearance: .aqua)
    }

    func testLauncherScreensForReview() async throws {
        try XCTSkipUnless(artifactsDirectory() != nil, "set LOON_TEST_ARTIFACTS to a directory to save the launcher's screens")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        var tabs: [BrowserTab] = []
        for name in ["one", "two", "three", "four"] { tabs.append(try await openTab("/page/\(name)", title: "Page \(name)")) }
        let space = window.spaceID
        window.select(tabs[0])

        // (a) One page, the sidebar at its narrowest, its default and the widest it can be asked for.
        for (label, width) in [("minimum", 180.0), ("default", 260), ("maximum", 480)] {
            try setSidebar(width)
            try await settle()
            openLauncher()
            try await picture("a-launcher-sidebar-\(label)")
            closeLauncher()
        }

        // (a) In Light, to set beside Arc's: a query typed and its first row chosen.
        try setSidebar(260)
        openLauncher()
        try typeInLauncher("page")
        try await picture("a-launcher-light-typed-page")
        closeLauncher()

        // (b) The sidebar hidden.
        try setSidebar(260)
        window.sidebarItem.isCollapsed = true
        try await settle()
        openLauncher()
        try await picture("b-launcher-sidebar-collapsed")
        closeLauncher()
        window.sidebarItem.isCollapsed = false
        try await settle()

        // (c) A split of two, the right pane focused.
        try browser.tryPerform([.setSplitView(space, SplitView(members: tabs.prefix(2).map(\.nodeID)))])
        window.select(tabs[0])
        window.select(tabs[1])
        try await settle()
        XCTAssertEqual(window.pageArea.panes.count, 2)
        openLauncher()
        try await picture("c-launcher-split-2-right-pane")
        closeLauncher()

        // (d) A split of four, the bottom right pane focused.
        try browser.tryPerform([.setSplitView(space, SplitView(members: tabs.map(\.nodeID)))])
        window.select(tabs[0])
        window.select(tabs[3])
        try await settle()
        XCTAssertEqual(window.pageArea.panes.count, 4)
        openLauncher()
        try await picture("d-launcher-split-4-bottom-right-pane")
        closeLauncher()

        // (e) A window with no tab left.
        try browser.tryPerform([.setSplitView(space, nil)])
        for tab in tabs { window.close(tab) }
        for node in temporaryNodes { window.closeNode(node.id) }
        XCTAssertNil(window.selectedTab)
        try await picture("e-empty-window")
        closeLauncher()
    }

    /// Types into the launcher's field the way the keyboard does, through its field editor.
    private func typeInLauncher(_ text: String) throws {
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        for character in text { editor.insertText(String(character), replacementRange: editor.selectedRange()) }
    }

    func testLauncherDarkScreensForReview() async throws {
        try XCTSkipUnless(artifactsDirectory() != nil, "set LOON_TEST_ARTIFACTS to a directory to save the launcher's screens")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        var tabs: [BrowserTab] = []
        for (path, title) in [("/page/one", "Page one"), ("/page/two", "Page two"), ("/page/three", "Page three"),
                              ("/page/four", "Page four"), ("/page/five", "Page five"), ("/page/six", "Page six")] {
            tabs.append(try await openTab(path, title: title))
        }
        // A deep page of the fixture site under the name localhost, so typing its start completes it.
        let site = try XCTUnwrap(window.selectedTab)
        window.navigate(to: URL(string: "http://localhost:\(server.port)/page/deep")!)
        try await waitForLoad(site, title: "Page deep")
        let space = window.spaceID

        func dark(_ name: String) async throws {
            try await settle()
            try await saveScreenshot(name, appearance: .darkAqua)
        }

        openLauncher()
        try await dark("f-dark-nothing-typed")
        try typeInLauncher("page")
        try await dark("g-dark-typed-page")
        closeLauncher()

        window.sidebarItem.isCollapsed = true
        try await settle()
        openLauncher()
        try await dark("h-dark-nothing-typed-sidebar-hidden")
        closeLauncher()
        window.sidebarItem.isCollapsed = false
        try await settle()

        openLauncher()
        try typeInLauncher("loc")
        try await dark("i-dark-site-completing")
        closeLauncher()

        try browser.tryPerform([.setSplitView(space, SplitView(members: tabs.prefix(2).map(\.nodeID)))])
        window.select(tabs[0])
        window.select(tabs[1])
        try await settle()
        openLauncher()
        try await dark("j-dark-split-2-right-pane")
        closeLauncher()
    }
}
