// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

@MainActor
final class IslandShellTests: ShellTestCase {
    func testThePageAndSplitPanesShareOneClippedIsland() async throws {
        let area = window.pageArea!
        let root = area.view
        root.layoutSubtreeIfNeeded()
        let grid = area.grid
        XCTAssertEqual(grid.frame.minX, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(grid.frame.minY, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxX - grid.frame.maxX, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxY - grid.frame.maxY, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(grid.layer?.masksToBounds, true)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: name)
            var expected: CGColor?
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                expected = NSColor.windowBackgroundColor.cgColor
            }
            XCTAssertEqual(try XCTUnwrap(grid.layer?.backgroundColor), try XCTUnwrap(expected),
                          "the island backing follows the window's \(name.rawValue) appearance")
        }
        window.window?.appearance = nil

        _ = try await openTab("/page/one", title: "Page one")
        try performMenu("Tabs", "Open in Split View")
        window.commandBar?.setQuery(server.url("/page/two").absoluteString)
        window.commandBar?.activateSelection()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.panes.count, 2)
        XCTAssertTrue(area.panes.allSatisfy { $0.view.isDescendant(of: grid) })
        for pane in area.panes {
            if let webView = pane.shownTab?.webView, webView.superview != nil {
                XCTAssertTrue(webView.isDescendant(of: grid))
            }
            XCTAssertEqual(pane.focusRing.cornerRadius, PageAreaController.islandRadius)
        }
    }

    /// The page sits in a visible rounded inset (asked for with the quiet sidebar), and new spaces start
    /// in Neutral Glass with no tint (asked for with the glass sidebar). Together they left the gutter
    /// the same white as an ordinary page in Light, so the inset and its corners vanished.
    func testTheRoundedPageStaysVisibleInNeutralGlass() async throws {
        defer { window.window?.appearance = nil }
        var settings = window.space.settings
        settings.tint = RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0)
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        _ = try await openTab("/page/one", title: "Page one")
        let area = window.pageArea!
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let png = try await WindowSnapshot.png(of: window, appearance: appearance)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            let areaRect = area.view.convert(area.view.bounds, to: root)
            let gridRect = area.grid.convert(area.grid.bounds, to: root)
            // Halfway across the gutter to the right of the page, and inside the page below its text.
            let gutter = try XCTUnwrap(rep.colorAt(x: Int((areaRect.maxX - PageAreaController.islandInset / 2) * scale),
                                                   y: Int(root.bounds.height * 0.5 * scale))?.usingColorSpace(.sRGB))
            let page = try XCTUnwrap(rep.colorAt(x: Int(gridRect.midX * scale),
                                                 y: Int(root.bounds.height * 0.7 * scale))?.usingColorSpace(.sRGB))
            let step = max(abs(gutter.redComponent - page.redComponent), abs(gutter.greenComponent - page.greenComponent),
                           abs(gutter.blueComponent - page.blueComponent)) * 255
            XCTAssertGreaterThanOrEqual(step, 8, "the gutter stands apart from a white page in \(name.rawValue): \(gutter) vs \(page)")
        }
    }

    func testBrowserFullscreenDelegatePreservesTheReveal() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        try performMenu("Tabs", "Open in Split View")
        window.commandBar?.setQuery(server.url("/page/two").absoluteString)
        window.commandBar?.activateSelection()
        let area = window.pageArea!
        XCTAssertEqual(area.panes.count, 2)
        let notification = Notification(name: NSWindow.didEnterFullScreenNotification, object: window.window)
        window.windowDidEnterFullScreen(notification)
        area.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(area.isFullScreen)
        XCTAssertEqual(area.grid.frame.minX, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(area.grid.frame.minY, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.grid.layer?.masksToBounds, true)
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius, "the cards still have inner corners")
        XCTAssertEqual(area.panes.count, 2)

        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window.window))
        area.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(area.isFullScreen)
        XCTAssertEqual(area.grid.frame.minX, PageAreaController.islandInset, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.panes.count, 2)
    }
}
