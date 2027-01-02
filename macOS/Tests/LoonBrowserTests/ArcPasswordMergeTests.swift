// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest
@testable import LoonBrowser

/// Intent, from the approved plan's arc-passwords part: each Arc password goes over, except that "a password Loon
/// already has for the same site and user is kept"; "never-save rows join the Never list"; and "Undo removes exactly
/// those". Arc's rows arrive newest first, and Loon keeps one password for each address and user name. Checked on every case up to the bound
/// below, on the store's own merge (`PasswordStore.Contents.bringingIn` and `takingBack`).
final class ArcPasswordMergeTests: XCTestCase {
    /// Origins on two sites, two of them on one site, and this Mac's localhost; a user name and none; two passwords.
    private static let origins = ["https://a.test", "https://www.a.test", "https://b.test", "http://localhost:8080"]
        .map { PasswordOrigin(text: $0)! }
    private static let users = ["", "u"]
    private static let secrets = ["1", "2"]
    private static let incoming: [PasswordStore.Contents.Incoming] = origins.flatMap { origin in
        users.flatMap { user in secrets.map { .init(origin: origin, user: user, password: $0) } }
    }
    private static let now = Date(timeIntervalSince1970: 1_797_000_000)

    /// Every saved list a profile can hold of at most two logins (no two of one origin and user name, as the store
    /// keeps them), every list of at most two incoming logins, and every Never list before and brought over from
    /// sites `a.test` and `b.test`.
    func testAnImportKeepsWhatWasThereAddsEachNewAddressAndUserAndUndoGivesBackExactlyThePast() {
        // One failing case says what broke; half a million more say nothing new.
        continueAfterFailure = false
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        func saved(_ login: PasswordStore.Contents.Incoming) -> SavedPassword {
            SavedPassword(id: UUID(), origin: login.origin.text, user: login.user, password: login.password, created: earlier,
                          modified: earlier)
        }
        var savedLists: [[SavedPassword]] = [[]]
        for first in Self.incoming {
            savedLists.append([saved(first)])
            for second in Self.incoming where (second.origin, second.user) != (first.origin, first.user) {
                savedLists.append([saved(first), saved(second)])
            }
        }
        var incomingLists: [[PasswordStore.Contents.Incoming]] = [[]]
        for first in Self.incoming {
            incomingLists.append([first])
            for second in Self.incoming { incomingLists.append([first, second]) }
        }
        let neverBefore: [Set<String>] = [[], ["a.test"]]
        let neverBrought: [Set<String>] = [[], ["a.test"], ["b.test"], ["a.test", "b.test"]]
        var cases = 0
        for logins in savedLists {
            for never in neverBefore {
                let before = PasswordStore.Contents(logins: logins, never: never)
                for arriving in incomingLists {
                    for arrivingNever in neverBrought {
                        cases += 1
                        check(before, arriving, arrivingNever)
                    }
                }
            }
        }
        XCTAssertEqual(cases, 241 * 2 * 273 * 4)
    }

    private func check(_ before: PasswordStore.Contents, _ arriving: [PasswordStore.Contents.Incoming], _ never: Set<String>) {
        let (after, brought) = before.bringingIn(arriving, never: never, now: Self.now)
        func key(_ site: String?, _ user: String) -> String { "\(site ?? "?") \(user)" }
        let had = Set(before.logins.map { key($0.site, $0.user) })
        // Every arriving login of a site and user name Loon did not have, the first of each address and user name.
        var expected: [String] = [], seen: Set<String> = []
        for login in arriving where !had.contains(key(login.origin.site, login.user))
            && seen.insert(key(login.origin.text, login.user)).inserted {
            expected.append("\(login.origin.text) \(login.user) \(login.password)")
        }
        func context() -> String {
            "before \(before.logins.map { "\($0.origin) \($0.user)" }) \(before.never), arriving "
                + "\(arriving.map { "\($0.origin.text) \($0.user) \($0.password)" }) \(never)"
        }

        XCTAssertEqual(Array(after.logins.prefix(before.logins.count)), before.logins, "kept as it was: \(context())")
        let added = after.logins.dropFirst(before.logins.count)
        XCTAssertEqual(added.map { "\($0.origin) \($0.user) \($0.password)" }, expected, "added: \(context())")
        XCTAssertEqual(brought.logins, Set(added.map(\.id)), context())
        XCTAssertEqual(brought.alreadySaved, arriving.filter { had.contains(key($0.origin.site, $0.user)) }.count, context())
        XCTAssertEqual(brought.sites, added.map { $0.site ?? "?" }, context())
        XCTAssertEqual(after.never, before.never.union(never), context())
        XCTAssertEqual(brought.never, never.subtracting(before.never), context())
        XCTAssertEqual(after.takingBack(brought), before, "Undo: \(context())")
    }
}
