// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest

/// Deletes the per-test WebKit directories this test run created, once the whole bundle finishes.
///
/// Teardown already removes each data store through WebKit, but WebKit's network process can
/// recreate a store's directory while shutting down, and persistent extension controllers have no
/// removal API. Only directories named by identifiers this run generated are touched.
final class TestDataJanitor: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared: TestDataJanitor = {
        let janitor = TestDataJanitor()
        XCTestObservationCenter.shared.addTestObserver(janitor)
        return janitor
    }()

    private let lock = NSLock()
    private var storeIDs: Set<UUID> = []
    private var controllerIDs: Set<UUID> = []

    func track(store id: UUID) {
        _ = lock.withLock { storeIDs.insert(id) }
    }

    func untrack(store id: UUID) {
        _ = lock.withLock { storeIDs.remove(id) }
    }

    func track(controller id: UUID) {
        _ = lock.withLock { controllerIDs.insert(id) }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        sweep()
    }

    func sweep() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/WebKit/\(bundleID)")
        let (stores, controllers) = lock.withLock { (storeIDs, controllerIDs) }
        for id in stores {
            try? FileManager.default.removeItem(at: root.appending(path: "WebsiteDataStore/\(id.uuidString.lowercased())"))
        }
        for id in controllers {
            try? FileManager.default.removeItem(at: root.appending(path: "WebExtensions/\(id.uuidString.uppercased())"))
        }
    }
}
