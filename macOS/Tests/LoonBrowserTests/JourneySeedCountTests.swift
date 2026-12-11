// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest

/// The random-journey tests run a fifth of their seeds on a routine run and every seed before a release,
/// as the plan for faster checks settled; a test's own count variable still replays or widens it.
final class JourneySeedCountTests: XCTestCase {
    func testARoutineRunTakesAFifthRoundedUp() {
        XCTAssertEqual(journeySeedCount(of: 30, environment: [:]), 6)
        XCTAssertEqual(journeySeedCount(of: 10, environment: [:]), 2)
        XCTAssertEqual(journeySeedCount(of: 3, environment: [:]), 1)
    }

    func testAllSeedsRunsEverySeed() {
        XCTAssertEqual(journeySeedCount(of: 30, environment: ["LOON_ALL_SEEDS": "1"]), 30)
        XCTAssertEqual(journeySeedCount(of: 30, environment: ["LOON_ALL_SEEDS": "0"]), 6)
    }

    func testATestsOwnVariableSetsTheCount() {
        let environment = ["LOON_SPLIT_SEEDS": "45", "LOON_ALL_SEEDS": "1"]
        XCTAssertEqual(journeySeedCount(of: 30, variable: "LOON_SPLIT_SEEDS", environment: environment), 45)
        XCTAssertEqual(journeySeedCount(of: 30, variable: "LOON_SPLIT_SEEDS", environment: ["LOON_SPLIT_SEEDS": "many"]), 6,
                       "a value that is not a whole number is ignored")
    }
}
