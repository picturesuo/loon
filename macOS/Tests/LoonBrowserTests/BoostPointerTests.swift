// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The ask: the pointer over the Boost panel is the normal one, never the text cursor of the page underneath. The
/// panel's color field, its text boxes and Zap keep theirs.
@MainActor
final class BoostPointerTests: ShellTestCase {
    /// Has a cursor rect no other view uses. AppKit keeps the last rect's cursor until it finds another, so each look
    /// starts from this one.
    private final class Mark: NSView {
        static let cursor = NSCursor.operationNotAllowed
        override func resetCursorRects() { addCursorRect(bounds, cursor: Self.cursor) }
    }
    private let mark = Mark(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    /// The cursor of the cursor rect AppKit finds at the middle of `view`, or at `point` in it. Where there is none (nil),
    /// WebKit sets the page's cursor, also under a view that covers the page.
    private func cursor(over view: NSView, at point: NSPoint? = nil) throws -> NSCursor? {
        let nsWindow = try XCTUnwrap(view.window), root = try XCTUnwrap(nsWindow.contentView?.superview)
        func update(_ view: NSView, at place: NSPoint) throws {
            view.cursorUpdate(with: try XCTUnwrap(NSEvent.enterExitEvent(
                with: .cursorUpdate, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        }
        try update(mark, at: mark.convert(NSPoint(x: 5, y: 5), to: nil))
        let place = view.convert(point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = try XCTUnwrap(root.hitTest(place))
        XCTAssertTrue(hit.isDescendant(of: view), "\(hit) covers \(view)")
        try update(hit, at: place)
        // What WebKit asks before it sets a page's cursor.
        let found = NSApp.perform(NSSelectorFromString("_cursorRectCursor"))?.takeUnretainedValue() as? NSCursor
        return found == Mark.cursor ? nil : found
    }

    func testTheBoostPanelShowsTheNormalPointerOverAPage() async throws {
        _ = try await openTab("/field-notes", title: "Atlas field notes")
        window.editBoost()
        let pane = window.focusedPane, editor = try XCTUnwrap(pane.boostEditor)
        editor.codeButton.performClick(nil)
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.contentView?.addSubview(mark, positioned: .below, relativeTo: nil)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        nsWindow.resetCursorRects()

        let page = pane.webContainer
        XCTAssertNil(try cursor(over: page), "the page sets its own cursor")
        XCTAssertEqual(try cursor(over: editor.view, at: NSPoint(x: 4, y: editor.view.bounds.midY)), .arrow, "the panel's edge")
        let controls: [NSView] = [editor.closeButton, editor.enabled, editor.resetButton, editor.swatches[0], editor.fontTiles[0],
                                  editor.sizeTile, editor.zapButton, editor.codeButton, editor.shareTile]
        for control in controls { XCTAssertEqual(try cursor(over: control), .arrow, "\(control)") }
        XCTAssertEqual(try cursor(over: editor.colorPad), .crosshair)
        XCTAssertEqual(try cursor(over: editor.name), .iBeam)
        XCTAssertEqual(try cursor(over: editor.css), .iBeam)

        editor.toggleZap()
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        nsWindow.resetCursorRects()
        XCTAssertEqual(try cursor(over: try XCTUnwrap(editor.zap)), .crosshair, "Zap picks on the page")
        XCTAssertEqual(try cursor(over: editor.zapButton), .arrow)
    }
}
