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
/// drags the sidebar's width; the page and the rows on either side keep their clicks.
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
    private var across: [CGFloat] { [gap.minX + 0.5, gap.midX, gap.maxX - 0.5] }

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
        NSApp.postEvent(try mouse(.leftMouseDragged, at: end), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseUp, at: end), atStart: false)
        try XCTUnwrap(hit(point)).mouseDown(with: try mouse(.leftMouseDown, at: point))
        NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
        root.layoutSubtreeIfNeeded()
    }

    func testNoLineIsDrawnBetweenTheSidebarAndThePage() async throws {
        defer { nsWindow.appearance = nil }
        _ = try await openTab("/page/one", title: "Page one")
        let tints = [RGBAColor(sidebarHue: 175, alpha: 0), RGBAColor(sidebarHue: 175, alpha: 0.36), RGBAColor(sidebarHue: 20, alpha: 0.4)]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for tint in tints {
                browser.setSidebarGlass(.tinted, in: window)
                _ = browser.setSidebarTint(tint, in: window)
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

    func testTheWholeGapDragsTheSidebarAndTheWidthIsSaved() async throws {
        try checkTheWholeGapDrags("one page")
        let docs = try await openTab("/page/one", title: "Page one")
        _ = try await openTab("/page/two", title: "Page two")
        window.openSplitView(with: docs.nodeID)
        root.layoutSubtreeIfNeeded()
        try checkTheWholeGapDrags("a split")
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        try checkTheWholeGapDrags("full screen")
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
    }

    private func checkTheWholeGapDrags(_ what: String, line: UInt = #line) throws {
        for (row, y) in heights.enumerated() {
            for column in across.indices {
                // Each drag moves the gap, so its columns are read again.
                let before = window.sidebarWidth, by: CGFloat = before < 260 ? 20 : -20
                try drag(from: NSPoint(x: across[column], y: y), by: by)
                XCTAssertEqual(window.sidebarWidth, before + by, accuracy: 1, "\(what): row \(row), column \(column) of the gap", line: line)
                window.sidebar.fireWidthTimer()
                XCTAssertEqual(window.space.settings.sidebarWidth, before + by, accuracy: 1, "\(what): the width is saved", line: line)
            }
        }
    }

    func testTheResizePointerShowsOverTheWholeGapAndNoFurther() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        let areas = try pointerAreas(.resizeLeftRight)
        for y in heights {
            for x in across { XCTAssertTrue(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)") }
            for x in [gap.minX - 4, gap.maxX + 0.5] { XCTAssertFalse(areas.contains { $0.contains(NSPoint(x: x, y: y)) }, "\(x), \(y) in \(areas)") }
        }
        window.splitController.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        let hidden = try pointerAreas(.resizeLeftRight)
        XCTAssertFalse(hidden.contains { $0.contains(NSPoint(x: PageAreaController.sidebarGap - 0.5, y: gap.height / 2)) }, "with the sidebar hidden: \(hidden)")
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
        XCTAssertTrue(hit(NSPoint(x: gap.minX - 4, y: row.midY))?.isDescendant(of: outline) == true, "a row keeps all but the few points AppKit gives the edge")
        window.splitController.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        for x in [SidebarPeek.edgeWidth + 0.5, PageAreaController.sidebarGap - 0.5] {
            XCTAssertTrue(hit(NSPoint(x: x, y: gap.height / 2))?.isDescendant(of: page) == true, "with the sidebar hidden the page has \(x)")
        }
    }
}
