// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The sidebar's rows and buttons track the pointer with one area each, made once: layout, scrolling and window
/// moves keep it, rather than removing and adding it again on every pass, and it stays over the view's visible part.
@MainActor
final class PointerTrackingTests: ShellTestCase {
    func testARowKeepsItsOneTrackingAreaThroughLayoutAndResizing() throws {
        let row = try XCTUnwrap(window.sidebar.outlineView.rowView(atRow: max(window.sidebar.outlineView.selectedRow, 0), makeIfNecessary: true) as? TabRowView)
        let owned = { row.trackingAreas.filter { $0.owner === row } }
        let area = try XCTUnwrap(owned().first)
        XCTAssertEqual(owned().count, 1)
        XCTAssertTrue(area.options.contains(.inVisibleRect))
        XCTAssertTrue(area.options.contains(.activeAlways))

        let root = try XCTUnwrap(window.window?.contentView)
        for size in [NSSize(width: 1000, height: 640), NSSize(width: 1300, height: 860)] {
            window.window?.setContentSize(size)
            root.layoutSubtreeIfNeeded()
            row.updateTrackingAreas()
            XCTAssertEqual(owned().count, 1, "one area at \(size)")
            XCTAssertTrue(owned().first === area, "the same area at \(size)")
        }
    }
}
