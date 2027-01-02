// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Security
@testable import LoonBrowser

/// A stand-in for macOS's Keychain password box: a read waits on it until the test answers.
final class KeychainBox: @unchecked Sendable {
    private let allows: Bool
    private let answered = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0

    init(allows: Bool) { self.allows = allows }

    var asked: Int { lock.withLock { count } }

    func wait() throws {
        lock.withLock { count += 1 }
        // Bounded, so a read wrongly made on the main thread fails the test instead of holding it for good.
        _ = answered.wait(timeout: .now() + 10)
        answered.signal()
        guard allows else { throw PasswordKeyError(status: errSecAuthFailed) }
    }

    func answer() { answered.signal() }
}

extension PasswordKeys {
    /// `keys` read through `box`, cached as Loon's own keys are, so each profile's first read waits on it.
    static func waiting(on box: KeychainBox, for keys: PasswordKeys) -> PasswordKeys {
        .cached(PasswordKeys(key: { profile, make in
            try box.wait()
            return try keys.key(profile, make)
        }, delete: { _ in }))
    }
}
