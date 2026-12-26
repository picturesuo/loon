// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Pictures of what Open in Split View shows before anything is chosen, from one page and from a split of
/// two, rendered offscreen for review. Runs only when `LOON_TEST_ARTIFACTS` names a directory and asserts
/// nothing about the layout (`SplitFirstPaneTests` does), so the same test pictures any build.
@MainActor
final class SplitFirstScreensTests: ShellTestCase {
    private var root: NSView { window.window!.contentView!.superview! }

    private func picture(_ name: String) async throws {
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        root.layoutSubtreeIfNeeded()
        try await saveScreenshot(name, appearance: .aqua)
    }

    func testSplitFirstScreensForReview() async throws {
        try XCTSkipUnless(artifactsDirectory() != nil, "set LOON_TEST_ARTIFACTS to a directory to save the split screens")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let notes = try await openTab("/page/notes", title: "Page notes")
        let chat = try await openTab("/page/chat", title: "Page chat")
        window.select(notes)
        window.focusShownPage()

        window.openSplitView()
        try await picture("split-1-from-one-page")
        window.commandBar?.overlay.cancelOperation(nil)

        window.openSplitView(with: chat.nodeID)
        window.openSplitView()
        try await picture("split-2-third-pane")
        window.commandBar?.overlay.cancelOperation(nil)
        try await picture("split-3-after-cancel")
    }
}
