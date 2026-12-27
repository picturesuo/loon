// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The defect this answers: a click on the empty part of the sidebar's list, below the tabs, took the highlight off the
/// shown tab's row, so the sidebar no longer said which tab was shown.
@MainActor
final class ShownRowHighlightTests: ShellTestCase {
    private var list: SidebarOutlineView { window.sidebar.outlineView }

    /// The tabs whose rows are drawn highlighted, top to bottom.
    private var highlighted: [String] {
        (0..<list.numberOfRows).compactMap { row in
            guard list.rowView(atRow: row, makeIfNecessary: false)?.isSelected == true,
                  let id = (list.item(atRow: row) as? SidebarItem)?.nodeID else { return nil }
            return browser.state.nodes[id]?.displayTitle
        }
    }

    private func click(_ tab: BrowserTab, _ modifiers: NSEvent.ModifierFlags = []) throws {
        let row = list.rect(ofRow: window.sidebar.row(of: tab.nodeID))
        try clickList(at: NSPoint(x: row.midX, y: row.midY), modifiers: modifiers)
    }

    func testAClickBelowTheTabsLeavesTheShownTabHighlighted() async throws {
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        _ = try await openTab("/page/c", title: "Page c")
        try click(b)
        XCTAssertEqual(highlighted, ["Page b"])
        try await saveScreenshot("shown-row-1-before-the-click")

        let changing = expectation(forNotification: NSOutlineView.selectionIsChangingNotification, object: list)
        changing.isInverted = true
        try clickTheListsEmptyPart()
        await fulfillment(of: [changing], timeout: 0)
        try await saveScreenshot("shown-row-2-after-the-click")
        XCTAssertEqual(highlighted, ["Page b"], "the shown tab's row stays highlighted")
        XCTAssertTrue(window.selectedTab === b, "and its page stays shown")

        try click(a, .command)
        XCTAssertEqual(highlighted, ["Page b", "Page a"], "⌘-click selects a second tab and shows it")
        try clickTheListsEmptyPart()
        try await saveScreenshot("shown-row-3-after-the-click-with-two-selected")
        XCTAssertEqual(highlighted, ["Page a"], "of several selected tabs the shown one stays highlighted")
        XCTAssertEqual(window.sidebar.chosenNodes, [], "and is the only one selected")
        XCTAssertTrue(window.selectedTab === a, "and its page stays shown")
    }
}
