// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The plate behind the sidebar's Back, Forward and Reload, from the request that they draw a hover plate filling
/// their 32 pt frame in the hover style the sidebar's rows use: the rows' fill with their 11 pt corner under the
/// pointer, their darker fill while the button is held down, and none on a button that cannot be used. Read from the
/// pixels each button draws.
@MainActor
final class ToolbarPlateTests: ShellTestCase {
    /// The color `button` draws `point` in from its top-left corner (the plate is the same from every corner).
    private func drawn(_ button: NSButton, at point: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws -> [CGFloat] {
        let picture = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds), file: file, line: line)
        button.cacheDisplay(in: button.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / button.bounds.width
        let color = try XCTUnwrap(picture.shownColor(x: Int(point.x * scale), y: Int(point.y * scale)), file: file, line: line)
        return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
    }

    private func components(_ color: NSColor, shownBy view: NSView) throws -> [CGFloat] {
        var resolved: NSColor?
        view.effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
        let color = try XCTUnwrap(resolved)
        return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
    }

    private func assertDraws(_ button: NSButton, _ expected: [CGFloat], at point: NSPoint, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let shown = try drawn(button, at: point, file: file, line: line)
        // A clear pixel has no color to compare.
        for (got, want) in zip(shown, expected).dropFirst(expected[3] == 0 ? 3 : 0) {
            XCTAssertEqual(got, want, accuracy: 0.02, "\(message): drew \(shown), not \(expected)", file: file, line: line)
        }
    }

    func testTheToolbarsButtonsShowTheRowsPlateUnderThePointer() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        let nsWindow = try XCTUnwrap(window.window), sidebar = window.sidebar
        nsWindow.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertTrue(sidebar.backButton.isEnabled, "a page to go back to")
        XCTAssertFalse(sidebar.forwardButton.isEnabled, "none to go forward to")
        func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil))
        }
        let clear: [CGFloat] = [0, 0, 0, 0]
        // The middle of three edges, which only a plate as large as the frame reaches, and a place inside the frame's
        // corner that an 11 pt corner leaves clear and a smaller one would fill.
        let edges = [NSPoint(x: 0.5, y: 16), NSPoint(x: 31.5, y: 16), NSPoint(x: 16, y: 0.5)], corner = NSPoint(x: 2.5, y: 2.5)

        for button in [sidebar.backButton, sidebar.reloadButton] as [NSButton] {
            let name = button.identifier?.rawValue ?? ""
            XCTAssertEqual(button.bounds.size, NSSize(width: 32, height: 32), name)
            let hover = try components(Theme.hoverFill, shownBy: button), press = try components(Theme.pressFill, shownBy: button)
            for edge in edges { try assertDraws(button, clear, at: edge, "\(name) at rest") }
            button.mouseEntered(with: try pointer(.mouseEntered))
            for edge in edges { try assertDraws(button, hover, at: edge, "\(name) under the pointer") }
            try assertDraws(button, clear, at: corner, "\(name)'s plate has the rows' 11 pt corner")
            button.highlight(true)
            for edge in edges { try assertDraws(button, press, at: edge, "\(name) held down") }
            button.highlight(false)
            button.mouseExited(with: try pointer(.mouseExited))
            for edge in edges { try assertDraws(button, clear, at: edge, "\(name) after the pointer left") }
        }

        let forward = sidebar.forwardButton
        forward.mouseEntered(with: try pointer(.mouseEntered))
        for edge in edges { try assertDraws(forward, clear, at: edge, "Forward has nowhere to go, so it shows no plate") }
        forward.mouseExited(with: try pointer(.mouseExited))
    }
}
