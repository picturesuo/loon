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
    /// Arc's page card, measured from its screenshots: 10 pt from the window's top, right and bottom while the
    /// sidebar shows, 8 pt from the sidebar.
    func testThePageAndSplitPanesShareOneClippedIsland() async throws {
        let area = window.pageArea!
        let root = area.view
        root.layoutSubtreeIfNeeded()
        let grid = area.grid
        XCTAssertEqual(grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(grid.frame.minY, 10, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxX - grid.frame.maxX, 10, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxY - grid.frame.maxY, 10, accuracy: 0.5)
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
            let gutter = try XCTUnwrap(rep.colorAt(x: Int((areaRect.maxX - 5) * scale),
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
        XCTAssertEqual(area.grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(area.grid.frame.minY, 10, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.grid.layer?.masksToBounds, false, "each pane clips itself, and the focused one's glow reaches past it")
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius, "the cards still have inner corners")
        XCTAssertEqual(area.panes.count, 2)

        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window.window))
        area.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(area.isFullScreen)
        XCTAssertEqual(area.grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.panes.count, 2)
    }

    /// Arc's split view, from the approved plan matching it: 10 pt margins and gaps, 32 pt pane headers in the page's
    /// own top color with black or white text and glyphs, a centered link glyph and 13 pt semibold domain, and the
    /// pane with the keyboard outlined 2 pt in the accent with a soft glow that no other pane has.
    func testSplitPanesTakeArcsSpacingHeadersAndFocusGlow() async throws {
        let dark = try await openTab("/swatch?141414", title: "Swatch 141414")
        let light = try await openTab("/swatch?f6f7f9", title: "Swatch f6f7f9")
        try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: [dark.nodeID, light.nodeID]))])
        window.select(light)
        let area = window.pageArea!
        let root = area.view
        window.sidebarItem.isCollapsed = true
        try await wait("sidebar hidden") { self.window.sidebarItem.isCollapsed }
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.panes.count, 2)
        let left = area.panes[0], right = area.panes[1]
        XCTAssertEqual(area.grid.frame, root.bounds.insetBy(dx: 10, dy: 10), "10 pt margins on every side")
        XCTAssertEqual(right.view.frame.minX - left.view.frame.maxX, 10, accuracy: 0.5, "10 pt between the panes")

        let leftHeader = try XCTUnwrap(left.paneHeader), rightHeader = try XCTUnwrap(right.paneHeader)
        try await wait("headers take their pages' colors") { leftHeader.pageColor != nil && rightHeader.pageColor != nil }
        func rgb(_ color: NSColor) throws -> [Double] {
            let c = try XCTUnwrap(color.usingColorSpace(.sRGB))
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Double($0 * 255).rounded() }
        }
        for (header, expected, ink) in [(leftHeader, [20.0, 20, 20], NSColor.white), (rightHeader, [246.0, 247, 249], NSColor.black)] {
            XCTAssertEqual(header.frame.height, 32)
            for (channel, want) in zip(try rgb(header.fill), expected) { XCTAssertEqual(channel, want, accuracy: 2) }
            XCTAssertEqual(try rgb(header.site.textColor ?? .clear), try rgb(ink))
            XCTAssertEqual(try rgb(header.reload.contentTintColor ?? .clear), try rgb(ink))
            XCTAssertEqual(header.site.font, NSFont.systemFont(ofSize: 13, weight: .semibold))
            XCTAssertFalse(header.link.isHidden, "a link glyph before the domain")
            XCTAssertEqual(header.site.stringValue, "127.0.0.1:\(server.port)")
            let address = try XCTUnwrap(header.site.superview)
            XCTAssertEqual(address.frame.midX, header.bounds.midX, accuracy: 1, "the domain is centered")
        }

        XCTAssertTrue(right.isFocusedPane)
        XCTAssertFalse(right.focusRing.isHidden)
        XCTAssertTrue(left.focusRing.isHidden, "no outline on the pane without the keyboard")
        XCTAssertEqual(FocusRingView.width, 2)
        XCTAssertFalse(area.focusGlow.isHidden)
        XCTAssertEqual(area.focusGlow.frame, right.view.frame.insetBy(dx: -12, dy: -12), "the glow surrounds the focused pane")
        XCTAssertEqual(FocusGlowView.blur, 6)
        XCTAssertTrue(area.focusGlow.superview === area.grid && area.grid.subviews.first === area.focusGlow,
                      "the glow lies under every pane")
        window.focus(left)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.focusGlow.frame, left.view.frame.insetBy(dx: -12, dy: -12), "the glow follows the keyboard")
        XCTAssertTrue(right.focusRing.isHidden)

        try performMenu("Tabs", "Close Split View")
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(area.focusGlow.isHidden, "a page shown alone has no glow")
        XCTAssertEqual(area.grid.frame, root.bounds, "and reaches every edge with the sidebar hidden")
    }
}
