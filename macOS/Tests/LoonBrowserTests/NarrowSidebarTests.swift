// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The sidebar at the widths people narrow it to, with many spaces and long titles, empty and filled.
@MainActor
final class NarrowSidebarTests: ShellTestCase {
    var state: BrowserState { browser.state }

    private func setWidth(_ width: Double, of space: SpaceID, compact: Bool = false) throws {
        var settings = try XCTUnwrap(state.spaces[space]).settings
        settings.sidebarWidth = width
        settings.compactMode = compact
        browser.perform([.updateSpaceSettings(space, settings)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func frameInWindow(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    /// With nine spaces, long titles and the sidebar at its narrowest and wider, nothing is squeezed: every
    /// space's button shows whole without scrolling, in a slot wide enough to click, the navigation
    /// keeps clear of the window buttons, no section needs words, rows stay one line with the full title in
    /// the tooltip and for VoiceOver, and favorites are tiles big enough to click. A stored 160 pt (an older
    /// build allowed it) is shown at 180 and kept. Measurements and screenshots go to LOON_TEST_ARTIFACTS.
    func testTheNarrowSidebarKeepsEverythingReachable() async throws {
        let home = window.spaceID
        var spaces = [home]
        for index in 1...7 {
            spaces.append(try XCTUnwrap(window.createSpace(in: window.profileID, name: "Space number \(index) with a long name")))
        }
        let empty = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Empty"))
        spaces.append(empty)
        let folder = NodeID(), longKept = NodeID(), fav = NodeID()
        let longTitle = "A long kept page title that never fits a narrow sidebar"
        try browser.tryPerform([
            .createFolder(id: folder, title: "A folder with a rather long name for research", at: Location(.kept(home))),
            .openTab(id: longKept, url: server.url("/page/inner"), title: longTitle, at: Location(.kept(home), parent: folder)),
            .openTab(id: NodeID(), url: server.url("/page/kept"), title: "Kept page", at: Location(.kept(home))),
            .openTab(id: fav, url: server.url("/page/fav"), title: "Favorite with a long title", at: Location(.favorites(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/fav2"), title: "Second favorite", at: Location(.favorites(window.profileID))),
            .openTab(id: NodeID(), url: server.url("/page/t1"), title: "Temporary tab with a long, long title", at: Location(.temporary(home), index: 0)),
        ])
        var record: [[String: Any]] = []
        for (name, space) in [("populated", home), ("empty", empty)] {
            window.show(space: space)
            for width in [160.0, 180, 240, 260] {
                try setWidth(width, of: space)
                let context = "\(name) at \(Int(width)) pt"
                let sidebar = window.sidebar
                let bar = sidebar.spaceBar
                // The column is the sidebar plus the inset of the container it floats in.
                let inset = window.sidebarWidth - sidebar.view.frame.width
                XCTAssertEqual(window.sidebarWidth, max(width, SidebarViewController.minimumWidth + inset), accuracy: 0.5, context)
                XCTAssertGreaterThanOrEqual(sidebar.view.frame.width, SidebarViewController.minimumWidth - 0.5, context)
                XCTAssertEqual(state.spaces[space]?.settings.sidebarWidth, width, "the stored width is kept: \(context)")

                // The window buttons and the navigation never meet.
                let zoom = try XCTUnwrap(window.window?.standardWindowButton(.zoomButton))
                let lights = frameInWindow(zoom), back = frameInWindow(sidebar.backButton)
                XCTAssertFalse(back.intersects(lights), "navigation keeps clear of the window buttons: \(context)")

                // Every space's button shows whole between the File Library button and +, without scrolling.
                let fullyVisible = bar.chips.filter(bar.showsWhole).count
                XCTAssertEqual(fullyVisible, bar.chips.count, "every space shows: \(context)")
                for chip in bar.chips {
                    XCTAssertGreaterThanOrEqual(chip.frame.width, chip.isDot ? 9 : 16, "slots stay wide enough to click: \(context)")
                }
                XCTAssertLessThanOrEqual(frame(in: bar, bar.trayButton).maxX, frame(in: bar, bar.chipStrip).minX, context)
                XCTAssertLessThanOrEqual(frame(in: bar, bar.chipStrip).maxX, frame(in: bar, bar.createButton).minX, context)

                // No words for empty sections, and every row one line high.
                let outline = sidebar.outlineView
                for row in 0..<outline.numberOfRows {
                    XCTAssertLessThanOrEqual(outline.rect(ofRow: row).height, Theme.rowHeight + NewTabRowView.lineHeight + 2, context)
                    if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeCellView, cell.nodeID == longKept {
                        cell.layoutSubtreeIfNeeded()
                        XCTAssertEqual(cell.titleLabel.lineBreakMode, .byTruncatingTail)
                        XCTAssertTrue(cell.toolTip?.hasPrefix(longTitle) == true, "the tooltip has the whole title: \(context)")
                        XCTAssertTrue(cell.accessibilityLabel()?.hasPrefix(longTitle) == true, "so does VoiceOver: \(context)")
                        XCTAssertGreaterThan(cell.titleLabel.frame.width, 40, "some of the title shows: \(context)")
                    }
                }
                let words = Set(outline.subviews.flatMap { $0.subviews }.flatMap(\.subviews).compactMap { ($0 as? NSTextField)?.stringValue })
                XCTAssertTrue(words.isDisjoint(with: ["Favorites", "Kept", "Tabs"]), "no headings: \(context)")

                // Favorites are tiles big enough to click, three to a row.
                let grid = sidebar.favoritesGrid
                XCTAssertEqual(grid.tiles.count, 2)
                for tile in grid.tiles {
                    XCTAssertGreaterThanOrEqual(tile.frame.width, 44, "a tile is easy to click: \(context)")
                    XCTAssertGreaterThanOrEqual(tile.frame.height, 36)
                    XCTAssertLessThanOrEqual(tile.frame.maxX, grid.bounds.width - FavoritesGridView.horizontalInset + 0.5, context)
                }
                XCTAssertEqual(Set(grid.tiles.map { $0.frame.minY }).count, 1, "both tiles share a row of three: \(context)")

                record.append([
                    "state": name, "storedWidth": width, "shownWidth": sidebar.view.frame.width,
                    "windowButtonsMaxX": lights.maxX, "navigationMinX": back.minX, "chips": bar.chips.count,
                    "chipsFullyVisible": fullyVisible, "chipStripWidth": bar.chipStrip.frame.width,
                    "dots": bar.chips.filter(\.isDot).count, "stripRows": bar.stripLayout.rows,
                    "outlineRows": outline.numberOfRows, "favoriteTiles": grid.tiles.count,
                    "tileSize": grid.tiles.first.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "",
                ])
                try await saveScreenshot("narrow-\(name)-\(Int(width))-light", appearance: .aqua)
                try await saveScreenshot("narrow-\(name)-\(Int(width))-dark", appearance: .darkAqua)
            }
        }
        window.window?.appearance = nil
        if let directory = artifactsDirectory() {
            let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appending(path: "narrow-sidebar.json"))
        }
    }

    func testDeliberateSwipesOnListAndTilesWrapOnceAndIgnoreMomentum() throws {
        let first = window.spaceID, second = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Marsh"))
        _ = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Cove"))
        window.show(space: first)
        let list = try XCTUnwrap(window.sidebar.outlineView.enclosingScrollView)
        let grid = window.sidebar.favoritesGrid
        // Synthetic gestures must not inherit the active desktop's modifier keys. The real handler
        // intentionally rejects a modified swipe, including a modifier held only on its first event.
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        func wheel(_ target: NSView, _ phase: NSEvent.Phase, _ x: Int32, _ y: Int32 = 0,
                   momentum: Int64 = 0, flags: CGEventFlags = []) throws {
            func event(_ dx: Int32) throws -> NSEvent {
                let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                               wheel1: y, wheel2: dx, wheel3: 0))
                cg.flags = flags
                // CG and NSEvent have different phase bit layouts.
                let cgPhase: CGScrollPhase? = switch phase {
                case .began: .began; case .changed: .changed; case .ended: .ended; case .cancelled: .cancelled
                default: nil
                }
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(cgPhase?.rawValue ?? 0))
                cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                return try XCTUnwrap(NSEvent(cgEvent: cg))
            }
            let raw = try event(x)
            let e = raw.isDirectionInvertedFromDevice ? raw : try event(-x)
            XCTAssertTrue(e.hasPreciseScrollingDeltas)
            XCTAssertEqual(e.modifierFlags.contains(.shift), flags.contains(.maskShift))
            XCTAssertEqual(e.phase, phase)
            XCTAssertEqual(e.momentumPhase.isEmpty, momentum == 0)
            target.scrollWheel(with: e)
        }
        try wheel(list, .began, -3, flags: .maskShift); try wheel(list, .changed, -70); try wheel(list, .ended, 0)
        XCTAssertEqual(window.spaceID, first, "a swipe begun with a modifier does not change spaces")
        try wheel(list, .began, -3); try wheel(list, .changed, -20)
        XCTAssertEqual(window.spaceID, first)
        try wheel(list, .changed, -45)
        XCTAssertEqual(window.spaceID, second, "a fresh unmodified swipe switches at the threshold")
        try wheel(list, .changed, -110); try wheel(list, .ended, 0)
        try wheel(list, [], -100, momentum: 1); try wheel(list, [], -120, momentum: 2)
        XCTAssertEqual(window.spaceID, second)
        try wheel(grid, .began, 3); try wheel(grid, .changed, 70); try wheel(grid, .ended, 0)
        XCTAssertEqual(window.spaceID, first)
        try wheel(list, .began, 2, 20); try wheel(list, .changed, 90); try wheel(list, .ended, 0)
        try wheel(grid, .began, 1); try wheel(grid, .cancelled, 0); try wheel(grid, .changed, 90)
        window.sidebar.sidebarDragDidBegin(); try wheel(grid, .began, 80); window.sidebar.sidebarDragDidEnd()
        try wheel(grid, [], 100)
        XCTAssertEqual(window.spaceID, first)
        try wheel(grid, .began, 1); try wheel(grid, .changed, 80); try wheel(grid, .ended, 0)
        XCTAssertEqual(window.spaceID, state.spaces(in: window.profileID).last?.id)
    }

    private func frame(in bar: NSView, _ view: NSView) -> NSRect { view.convert(view.bounds, to: bar) }
}
