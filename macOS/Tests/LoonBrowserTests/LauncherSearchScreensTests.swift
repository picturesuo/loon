// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Pictures of the launcher with a word typed that names a tab open in another space, rendered offscreen for review
/// beside Arc's bar. The window searches with Google, which is asked for its suggestions over the network as the app
/// asks it. Runs only when `LOON_TEST_ARTIFACTS` names a directory, and asserts nothing about the rows
/// (`CommandBarSearchTests` and `CommandBarTests` do), so the same test pictures any build.
@MainActor
final class LauncherSearchScreensTests: ShellTestCase {
    private var root: NSView { window.window!.contentView!.superview! }

    private func settle() async throws {
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        root.layoutSubtreeIfNeeded()
    }

    private func typeInLauncher(_ text: String) throws {
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        for character in text { editor.insertText(String(character), replacementRange: editor.selectedRange()) }
    }

    func testTypingTheNameOfATabInAnotherSpaceForReview() async throws {
        try XCTSkipUnless(artifactsDirectory() != nil, "set LOON_TEST_ARTIFACTS to a directory to save the launcher's screens")
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let home = window.spaceID
        // The space the window shows has its own pages; the page named hello is open in another space.
        _ = try await openTab("/page/video", title: "Page video")
        _ = try await openTab("/page/notes", title: "Page notes")
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        window.show(space: work)
        _ = try await openTab("/page/hello", title: "Page hello")
        window.show(space: home)
        window.context.addressInput = AddressInput(engine: .google)
        try await settle()

        window.showCommandBar(nil)
        try typeInLauncher("hello")
        // A build that asks for suggestions lists them once Google answers; one that does not keeps two rows.
        for _ in 0..<50 where (window.commandBar?.rows.count ?? 0) <= 2 { try await Task.sleep(for: .milliseconds(100)) }
        try await settle()
        try await saveScreenshot("launcher-typed-hello", appearance: .aqua)
        window.commandBar?.close(restoringFocus: false)
    }
}
