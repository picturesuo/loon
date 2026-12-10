// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// Defects found by reading the shell, each pinned by a test that asserts the correct behavior. A
/// test whose defect is still there is marked with `XCTExpectFailure`, matched to its own assertions
/// (their messages start with the defect's id), so the suite stays green while it fails, and an
/// unexpected pass (the defect fixed) or any other failure fails loudly.
///
/// None is pinned here now: every defect in the index of docs/state-machines.md (D01 to D15) is fixed, and
/// its test runs without an expected failure in the suite the index names. The next one found is pinned here.
@MainActor
final class KnownDefectTests: ShellTestCase {

    // MARK: Helpers

    /// Matches only the defect's own assertions, whose messages carry its id.
    private nonisolated static func defect(_ id: String) -> (XCTIssue) -> Bool {
        { $0.compactDescription.contains("\(id):") }
    }

    /// Polls until `condition` holds or `timeout` (awake time) passes; never fails the test itself.
    private func eventually(within timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Closes an Extensions settings window and lets its last refresh finish. The refresh task holds the
    /// controller, whose `application` is unowned: a refresh still queued when the browser is released at
    /// teardown would read a destroyed object.
    private func settle(_ settings: ExtensionsSettingsController) async throws {
        ExtensionsSettingsController.forget(browser)
        try await Task.sleep(for: .milliseconds(300))
        await settings.refreshTask?.value
    }

    private func fixture(_ name: String) -> URL {
        ExtensionIntegrationTests.fixtures.appending(path: name, directoryHint: .isDirectory)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
}
