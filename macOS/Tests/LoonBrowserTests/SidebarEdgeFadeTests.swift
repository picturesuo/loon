// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The sidebar looks review found the list cut by hard lines: in a short window a scrolled folder's name sat half
/// hidden under the space heading, and the last rows were cut in half above the space bar, the update card and the
/// recent files. The list fades out at an edge where more rows lie past it, and nowhere else.
@MainActor
final class SidebarEdgeFadeTests: ShellTestCase {
    var scroll: OverlayScrollView { window.sidebar.outlineView.enclosingScrollView as! OverlayScrollView }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    /// A short window, as the review's 760 by 460 pt one, over more kept tabs than it can show.
    private func makeLongList() throws {
        window.window?.setContentSize(NSSize(width: 760, height: 460))
        let profile = window.profileID
        try browser.tryPerform((0..<20).map { index in
            .openTab(id: NodeID(), url: server.url("/page/kept-\(index)"), title: "Kept page \(index)", at: Location(.kept(profile)))
        })
        layout()
        XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, scroll.contentView.bounds.height, "the rows run past the window")
    }

    private func scroll(toY y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func testTheListFadesUnderTheHeadingOnlyOnceItIsScrolled() throws {
        try makeLongList()
        scroll(toY: 0)
        XCTAssertEqual(scroll.edgeOpacity.top, 1, "at the top no row lies under the heading")
        scroll(toY: 3 * Theme.rowHeight)
        XCTAssertEqual(scroll.edgeOpacity.top, 0, "scrolled, the rows fade out under the heading")
        XCTAssertNotNil(scroll.contentView.layer?.mask, "the fade is drawn")
        scroll(toY: 0)
        XCTAssertEqual(scroll.edgeOpacity.top, 1, "back at the top the first row shows whole")
    }

    func testTheListFadesAboveWhatIsBelowItWhileRowsLieBelow() throws {
        try makeLongList()
        browser.updates.hold(installNow: {})
        layout()
        XCTAssertFalse(window.sidebar.updateCard.isHidden, "the update card shows below the list")
        scroll(toY: 0)
        XCTAssertEqual(scroll.edgeOpacity.bottom, 0, "rows below the window fade out above the update card")
        let end = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        scroll(toY: end)
        XCTAssertEqual(scroll.edgeOpacity.bottom, 1, "at the end the last row shows whole")
        XCTAssertEqual(scroll.edgeOpacity.top, 0)
    }

    /// The recent files rise over the lower tabs: their surface fades in over its top, above the first file, so a tab
    /// under it fades out instead of being cut by its edge, and that fade leaves the tab its clicks.
    func testTheRecentFilesSurfaceFadesInAboveItsFirstRow() throws {
        try makeLongList()
        let view = showRecentFiles().view, surface = view.surface
        XCTAssertEqual(surface.topFade, OverlayScrollView.edgeFade)
        XCTAssertGreaterThan(surface.bounds.height, 2 * surface.topFade, "the list is open")
        let rows = view.table.frame
        let fadeBottom = surface.isFlipped ? surface.topFade : surface.bounds.height - surface.topFade
        XCTAssertTrue(surface.isFlipped ? rows.minY >= fadeBottom : rows.maxY <= fadeBottom, "the rows start below the fade")
        // Drawn solid, as in the pictures that fade: over the material the tint alone is nearly clear.
        surface.apply(tint: window.sidebar.background.tint, solid: true, chrome: window.sidebar.chrome)
        surface.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
        surface.cacheDisplay(in: surface.bounds, to: rep)
        let middle = rep.pixelsWide / 2
        func alpha(atPointFromTop y: CGFloat) -> CGFloat {
            rep.colorAt(x: middle, y: Int(y * CGFloat(rep.pixelsHigh) / surface.bounds.height))?.alphaComponent ?? -1
        }
        let below = alpha(atPointFromTop: surface.topFade + 4)
        XCTAssertGreaterThan(below, 0.9, "the surface is drawn solid below the fade")
        XCTAssertLessThan(alpha(atPointFromTop: 0.5), below * 0.2, "and nearly clear at its top edge")
        let inFade = surface.convert(NSPoint(x: surface.bounds.midX, y: surface.isFlipped ? 4 : surface.bounds.height - 4), to: view)
        XCTAssertFalse(view.pointerAreas.contains { $0.contains(inFade) }, "the fade is not the list's to click")
    }
}
