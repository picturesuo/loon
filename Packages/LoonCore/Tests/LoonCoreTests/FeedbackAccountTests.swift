// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// LOON-1070's plan: the feedback account's email and key are kept in the library, so the next report needs no code,
/// and Delete My Account forgets both.
@MainActor @Suite struct FeedbackAccountTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func theAccountIsKeptAcrossOpensUntilForgotten() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.feedbackAccount == nil)
        let account = FeedbackAccount(email: "sam@example.com", key: String(repeating: "3f", count: 32))
        try store.setFeedbackAccount(account)
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.feedbackAccount == account)
        try reopened.setFeedbackAccount(nil)
        reopened.close()
        let again = try LoonStore(url: dir.database)
        #expect(again.feedbackAccount == nil)
        again.close()
    }
}
