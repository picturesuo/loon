// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonChromium
import XCTest

/// `LCSpotlight`, the time limit every call to macOS's Spotlight service goes through (intent: a Spotlight that has
/// stopped answering holds up nothing in Loon). Each test makes a limit of its own: the app's shared one stays
/// closed for the whole test process on a Mac whose Spotlight is really stuck.
final class SpotlightLimitTests: XCTestCase {
    /// The calls that ran, by name. They run on the limit's own thread.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String] = []
        func note(_ name: String) { lock.withLock { made.append(name) } }
        var names: [String] { lock.withLock { made } }
    }

    func testAnAnswerInTimeIsReturned() {
        let spotlight = LCSpotlight(limit: 30)
        XCTAssertEqual(spotlight.ask { "Lease Agreement" } as? String, "Lease Agreement")
        XCTAssertNil(spotlight.ask { nil }, "Spotlight knowing nothing is an answer too")
        XCTAssertEqual(spotlight.ask { "Tide tables" } as? String, "Tide tables")
        XCTAssertEqual(spotlight.asked, 3)
    }

    func testACallThatDoesNotReturnCostsOneWaitAndSpotlightIsAskedAgainOnceItDoes() async throws {
        let spotlight = LCSpotlight(limit: 0.2)
        let calls = Calls()
        let comesBack = DispatchSemaphore(value: 0)
        let stuck = spotlight.ask {
            calls.note("stuck")
            comesBack.wait()
            return "late"
        }
        XCTAssertNil(stuck, "the caller goes on once the limit has passed")
        let behind = spotlight.ask {
            calls.note("behind")
            return "never asked"
        }
        XCTAssertNil(behind, "nobody waits behind a call that is still out")

        comesBack.signal()
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        var answer: String?
        while answer == nil, clock.now < deadline {
            answer = spotlight.ask { "answered" } as? String
            if answer == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertEqual(answer, "answered", "once the stuck call returned, Spotlight is asked again")
        XCTAssertEqual(calls.names, ["stuck"], "the call behind the stuck one never reached Spotlight")
    }
}
