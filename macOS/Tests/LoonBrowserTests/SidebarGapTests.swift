// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The person's ask, beside a picture of a black line at the sidebar's right edge: "remove that black line and make the
/// entire sidebar part where you can pull it". The gap between the sidebar and the page shows no line, and all of it
/// drags the sidebar's width. They found the edges still "too small and hard to figure out", so the sidebar's outermost
/// 8 pt, beside the rows, drag it too; the page and the rows on either side keep their clicks.
@MainActor
final class SidebarGapTests: ShellTestCase {
    private var nsWindow: NSWindow { window.window! }
    /// The window's frame view, which takes a click before the title bar and the content do.
    private var root: NSView { nsWindow.contentView!.superview! }
    /// The gap in the window's coordinates: from the sidebar's right edge to the page card's left edge, top to bottom.
    private var gap: NSRect {
        let sidebar = window.splitController.splitView.arrangedSubviews[0], card = window.pageArea.grid
        let left = sidebar.convert(sidebar.bounds, to: nil).maxX, right = card.convert(card.bounds, to: nil).minX
        return NSRect(x: left, y: 0, width: right - left, height: root.bounds.height)
    }
    /// Near both ends, halfway down, and in the window buttons' row. The outermost 3 pt resize the window itself, at every x.
    private var heights: [CGFloat] { [6, gap.height / 2, gap.height - 24, gap.height - 6] }
    private var across: [CGFloat] { [gap.minX - 7.5, gap.minX + 0.5, gap.maxX - 0.5] }

    override func setUp() async throws {
        try await super.setUp()
        nsWindow.setContentSize(NSSize(width: 1280, height: 820))
        root.layoutSubtreeIfNeeded()
    }

    private func hit(_ point: NSPoint) -> NSView? { root.hitTest(point) }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                         pressure: type == .leftMouseUp ? 0 : 1))
    }

    /// Presses at `point`, moves sideways and lets go. The view under the press runs its own loop until the release.
    private func drag(from point: NSPoint, by distance: CGFloat) throws {
        let end = NSPoint(x: point.x + distance, y: point.y)
        try postMouse(try mouse(.leftMouseDragged, at: end), try mouse(.leftMouseUp, at: end))
        try XCTUnwrap(hit(point)).mouseDown(with: try mouse(.leftMouseDown, at: point))
        NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
        root.layoutSubtreeIfNeeded()
    }

    func testNoLineIsDrawnBetweenTheSidebarAndThePage() async throws {
        defer { nsWindow.appearance = nil }
        _ = try await openTab("/page/one", title: "Page one")
        let tints = [RGBAColor(sidebarHue: 175, alpha: 0.05), RGBAColor(sidebarHue: 175, alpha: 0.36), RGBAColor(sidebarHue: 20, alpha: 0.4)]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for tint in tints {
                drawSidebar(with: tint)
                try await saveScreenshot("sidebar-gap-\(name == .aqua ? "light" : "dark")-\(Int(tint.alpha * 100))", appearance: name)
                let png = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: name))
                let picture = try XCTUnwrap(NSBitmapImageRep(data: png))
                let scale = CGFloat(picture.pixelsWide) / root.bounds.width, y = picture.pixelsHigh / 2
                func color(_ x: Int) throws -> [Int] {
                    let c = try XCTUnwrap(picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
                }
                // The frame on the page's far side, which never had a line.
                let frame = try color(Int((root.bounds.maxX - 5) * scale))
                let strip = try (Int(gap.minX * scale)..<Int(gap.maxX * scale)).map(color)
                XCTAssertGreaterThanOrEqual(strip.count, 8)
                XCTAssertTrue(strip.allSatisfy { $0 == frame }, "\(name.rawValue), tint \(tint): \(strip) beside a frame of \(frame)")
            }
        }
    }

    func testTheWholeAreaDragsTheSidebarAndTheWidthIsSaved() async throws {
        try checkTheWholeAreaDrags("one page")
        let docs = try await openTab("/page/one", title: "Page one")
        _ = try await openTab("/page/two", title: "Page two")
        window.openSplitView(with: docs.nodeID)
        root.layoutSubtreeIfNeeded()
        try checkTheWholeAreaDrags("a split")
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        try checkTheWholeAreaDrags("full screen")
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
    }

    private func checkTheWholeAreaDrags(_ what: String, line: UInt = #line) throws {
        for (row, y) in heights.enumerated() {
            for column in across.indices {
                // Each drag moves the gap, so its columns are read again.
                let before = window.sidebarWidth, by: CGFloat = before < 260 ? 20 : -20
                try drag(from: NSPoint(x: across[column], y: y), by: by)
                XCTAssertEqual(window.sidebarWidth, before + by, accuracy: 1, "\(what): row \(row), column \(column) of the area", line: line)
                window.sidebar.fireWidthTimer()
                XCTAssertEqual(browser.state.sidebar.width, before + by, accuracy: 1, "\(what): the width is saved", line: line)
            }
        }
    }

    func testTheResizePointerShowsOverTheWholeAreaAndNoFurther() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        let areas = try pointerAreas(.resizeLeftRight)
        for y in heights {
            for x in across { XCTAssertTrue(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)") }
            for x in [gap.minX - 8.5, gap.maxX + 0.5] { XCTAssertFalse(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)") }
        }
        window.library.show(.media)
        root.layoutSubtreeIfNeeded()
        let library = try pointerAreas(.resizeLeftRight)
        XCTAssertFalse(library.contains { $0.contains(NSPoint(x: gap.midX, y: gap.height / 2)) }, "the Library's edge does not drag: \(library)")
        window.library.close(restoringFocus: false)
        window.splitController.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        let hidden = try pointerAreas(.resizeLeftRight)
        XCTAssertFalse(hidden.contains { $0.contains(NSPoint(x: PageAreaController.sidebarGap - 0.5, y: gap.height / 2)) }, "with the sidebar hidden: \(hidden)")
    }

    /// The person could not move the size of the sidebar floating over the page. Its edge is the docked one's, 8 pt to either side.
    func testTheFloatingSidebarsEdgeShowsTheResizePointerAndTakesThePress() async throws {
        let tab = try await openTab("/page/one", title: "Page one"), page = try XCTUnwrap(tab.pageView)
        let other = try await openTab("/page/two", title: "Page two")
        window.select(tab)
        window.openSplitView(with: other.nodeID)
        window.select(other)
        window.splitController.toggleSidebar(nil)
        window.peek.show()
        root.layoutSubtreeIfNeeded()
        let panel = window.peek.hover.panel, edge = panel.convert(panel.bounds, to: nil), reach: CGFloat = 8
        let areas = try pointerAreas(.resizeLeftRight)
        for y in [edge.minY + 6, edge.midY, edge.maxY - 24, edge.maxY - 6] {
            for x in [edge.maxX - reach + 0.5, edge.maxX, edge.maxX + reach - 0.5] {
                XCTAssertTrue(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)")
                XCTAssertEqual(hit(NSPoint(x: x, y: y))?.mouseDownCanMoveWindow, false, "a press at \(x), \(y) never moves the window")
            }
            for x in [edge.maxX - reach - 0.5, edge.maxX + reach + 0.5] {
                XCTAssertFalse(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)")
            }
        }
        let inside = hit(NSPoint(x: edge.maxX - reach - 0.5, y: edge.midY)), outside = hit(NSPoint(x: edge.maxX + reach + 0.5, y: edge.midY))
        XCTAssertTrue(inside?.isDescendant(of: window.sidebar.contentView) == true, "the sidebar keeps its clicks up to the edge")
        XCTAssertTrue(outside?.isDescendant(of: page) == true, "and the page its own")
        window.noteMouseDown(try mouse(.leftMouseDown, at: NSPoint(x: edge.maxX + reach - 0.5, y: edge.midY)))
        XCTAssertTrue(window.selectedTab === other, "a press on the edge does not choose the page beneath")
        window.noteMouseDown(try mouse(.leftMouseDown, at: NSPoint(x: edge.maxX + reach + 0.5, y: edge.midY)))
        XCTAssertTrue(window.selectedTab === tab, "a press beside it does")

        // Docked, the Library cannot be dragged either: its width is its own.
        window.library.show(.media)
        root.layoutSubtreeIfNeeded()
        let wide = panel.convert(panel.bounds, to: nil)
        XCTAssertEqual(wide.width, LibraryView.width, accuracy: 0.5)
        XCTAssertFalse(try pointerAreas(.resizeLeftRight).contains { $0.contains(NSPoint(x: wide.maxX, y: wide.midY)) }, "the Library's edge does not drag")
        window.library.close(restoringFocus: false)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(try pointerAreas(.resizeLeftRight).contains { $0.contains(NSPoint(x: edge.maxX, y: edge.midY)) }, "the tabs' edge drags again")
    }

    private static var cursorRects: [(rect: NSRect, cursor: NSCursor)] = []

    /// Where the window's views ask for `cursor`, in the window's coordinates.
    private func pointerAreas(_ cursor: NSCursor) throws -> [NSRect] {
        let add = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.addCursorRect(_:cursor:))))
        Self.cursorRects = []
        let record: @convention(block) (NSView, NSRect, NSCursor) -> Void = { view, rect, cursor in
            nonisolated(unsafe) let view = view, cursor = cursor
            MainActor.assumeIsolated { Self.cursorRects.append((view.convert(rect, to: nil), cursor)) }
        }
        let old = method_setImplementation(add, imp_implementationWithBlock(record))
        defer { method_setImplementation(add, old) }
        func ask(_ view: NSView) {
            // AppKit gives a hidden view's areas no pointer.
            guard !view.isHidden else { return }
            view.resetCursorRects()
            view.subviews.forEach(ask)
        }
        ask(root)
        return Self.cursorRects.filter { $0.cursor == cursor }.map(\.rect)
    }

    func testThePageAndTheRowsBesideTheGapKeepTheirClicks() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let page = try XCTUnwrap(tab.pageView), outline = window.sidebar.outlineView
        let row = outline.convert(outline.rect(ofRow: outline.selectedRow), to: nil)
        XCTAssertTrue(hit(NSPoint(x: gap.maxX + 0.5, y: gap.height / 2))?.isDescendant(of: page) == true, "the page's first point is the page's")
        XCTAssertTrue(hit(NSPoint(x: gap.minX - 8.5, y: row.midY))?.isDescendant(of: outline) == true, "a row keeps its whole plate")
        window.splitController.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        // The outermost points resize the window itself.
        for x in [4, SidebarPeek.edgeWidth - 0.5, SidebarPeek.edgeWidth + 0.5] {
            XCTAssertTrue(hit(NSPoint(x: x, y: gap.height / 2))?.isDescendant(of: page) == true, "with the sidebar hidden the page has \(x)")
        }
    }
}
