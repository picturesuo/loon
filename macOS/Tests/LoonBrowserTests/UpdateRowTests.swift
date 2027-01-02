// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The sidebar's update card, asked for as "that built in update thing like arc had with the new update available
/// banner in the bottom there": it says an update is available, and its Restart button installs it. Sparkle's own
/// download, install and relaunch need a signed copy and an update feed, so they are checked outside this suite.
@MainActor
final class UpdateRowTests: ShellTestCase {
    func testTheRowShowsInEveryWindowOnceAnUpdateWaitsAndOneClickInstallsIt() throws {
        let other = browser.openWindow()
        let privateWindow = try XCTUnwrap(browser.openPrivateWindow())
        let sidebars = [window.sidebar, other.sidebar, privateWindow.sidebar]
        for sidebar in sidebars {
            XCTAssertTrue(sidebar.updateCard.isHiddenOrHasHiddenAncestor, "no card while no update waits")
        }
        var installs = 0
        browser.updates.hold(installNow: { installs += 1 })
        for sidebar in sidebars {
            XCTAssertFalse(sidebar.updateCard.isHiddenOrHasHiddenAncestor, "every open window shows the card")
        }
        XCTAssertFalse(browser.openWindow().sidebar.updateCard.isHiddenOrHasHiddenAncestor, "and so does a window opened later")
        XCTAssertEqual(installs, 0, "showing the card installs nothing")
        privateWindow.sidebar.updateButton.performClick(nil)
        XCTAssertEqual(installs, 1, "one click installs and relaunches")
    }

    /// Screenshots of each width, Light and Dark, go to LOON_TEST_ARTIFACTS.
    func testTheCardSaysAnUpdateIsAvailableWholeAboveTheSpaceBarAtEveryWidth() async throws {
        _ = try await openTabAlone("/page/Notes", title: "Page Notes")
        _ = try await openTabAlone("/page/Inbox", title: "Page Inbox")
        browser.updates.hold(installNow: {})
        let sidebar = window.sidebar
        for width in [180.0, 250, 320] {
            browser.perform([.setSidebarWidth(width)], in: window)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let card = sidebar.updateCard.convert(sidebar.updateCard.bounds, to: sidebar.view)
            let title = sidebar.updateCard.titleLabel.convert(sidebar.updateCard.titleLabel.bounds, to: sidebar.view)
            let button = sidebar.updateButton.convert(sidebar.updateButton.bounds, to: sidebar.view)
            let bar = sidebar.spaceBar.convert(sidebar.spaceBar.bounds, to: sidebar.view)
            XCTAssertEqual(sidebar.updateCard.titleLabel.stringValue, "Update available")
            XCTAssertEqual(sidebar.updateButton.title, "Restart")
            XCTAssertGreaterThanOrEqual(title.width, sidebar.updateCard.titleLabel.intrinsicContentSize.width, "Update available shows whole at \(width) pt")
            XCTAssertGreaterThanOrEqual(button.width, sidebar.updateButton.intrinsicContentSize.width, "Restart shows whole at \(width) pt")
            XCTAssertTrue(card.contains(title) && card.contains(button), "at \(width) pt")
            XCTAssertGreaterThanOrEqual(card.minX, sidebar.view.bounds.minX, "at \(width) pt")
            XCTAssertLessThanOrEqual(card.maxX, sidebar.view.bounds.maxX, "the card is inside the sidebar at \(width) pt")
            XCTAssertFalse(card.intersects(bar), "at \(width) pt")
            XCTAssertTrue(sidebar.view.isFlipped ? card.maxY <= bar.minY : card.minY >= bar.maxY, "the card is above the space bar at \(width) pt")
            try await saveScreenshot("sidebar-\(Int(width))-light", appearance: .aqua)
            try await saveScreenshot("sidebar-\(Int(width))-dark", appearance: .darkAqua)
        }
    }
}
