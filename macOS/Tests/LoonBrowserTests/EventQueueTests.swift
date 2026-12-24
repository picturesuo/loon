// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// From a bug: the split divider test hung in every full run and in no smaller one. The tests before it had filled
/// the process's event queue, so macOS dropped the release it posted and the divider's mouse loop never ended.
@MainActor
final class EventQueueTests: ShellTestCase {
    /// Fills the queue before the harness sets the test up, as the tests of a full run do.
    override func setUp() async throws {
        let aMinuteAgo = ProcessInfo.processInfo.systemUptime - 60
        for _ in 0..<1_000 {
            NSApplication.shared.postEvent(try XCTUnwrap(NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: aMinuteAgo, windowNumber: 0,
                context: nil, subtype: 0, data1: 0, data2: 0)), atStart: false)
        }
        try await super.setUp()
    }

    func testADragAndReleasePostedAfterALongRunBothArrive() throws {
        let nsWindow = try XCTUnwrap(window.window)
        for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 600, y: 400), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
        }
        var arrived: [NSEvent.EventType] = []
        while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: nil, inMode: .eventTracking,
                                          dequeue: true) {
            arrived.append(event.type)
        }
        XCTAssertEqual(arrived, [.leftMouseDragged, .leftMouseUp])
    }
}
