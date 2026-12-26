// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// The width a sidebar is shown at: at least 180 pt, at most 320 pt and never more than 40% of its window.
@Suite struct SidebarWidthTests {
    @Test func aSavedWidthAboveTheCapIsShownAtTheCap() {
        #expect(SidebarWidth.shown(480, inWindowOfWidth: 1280) == 320)
        #expect(SidebarWidth.shown(640, inWindowOfWidth: 1280) == 320)
        #expect(SidebarWidth.shown(321, inWindowOfWidth: 1280) == 320)
    }

    @Test func aWidthInsideTheLimitsIsShownAsSaved() {
        for width in [180.0, 200, 260, 312.5, 320] {
            #expect(SidebarWidth.shown(width, inWindowOfWidth: 1280) == width)
        }
    }

    @Test func theCapIsTwoFifthsOfANarrowWindow() {
        #expect(SidebarWidth.maximum(inWindowOfWidth: 600) == 240)
        #expect(SidebarWidth.shown(480, inWindowOfWidth: 600) == 240)
        #expect(SidebarWidth.shown(260, inWindowOfWidth: 600) == 240)
        #expect(SidebarWidth.maximum(inWindowOfWidth: 720) == 288, "the narrowest browser window")
        #expect(SidebarWidth.maximum(inWindowOfWidth: 799) == 319, "whole points")
        #expect(SidebarWidth.maximum(inWindowOfWidth: 800) == 320)
        #expect(SidebarWidth.maximum(inWindowOfWidth: 3000) == 320)
    }

    @Test func theMinimumStillHolds() {
        #expect(SidebarWidth.shown(160, inWindowOfWidth: 1280) == 180, "an older build's 160 pt shows at 180")
        #expect(SidebarWidth.shown(0, inWindowOfWidth: 1280) == 180)
        #expect(SidebarWidth.maximum(inWindowOfWidth: 400) == 180, "two fifths of 400 is under the minimum")
        #expect(SidebarWidth.shown(480, inWindowOfWidth: 400) == 180)
        #expect(SidebarWidth.shown(160, inWindowOfWidth: 0) == 180)
    }

    @Test("Every width is shown inside the limits", arguments: Array(UInt64(1)...500))
    func randomWidths(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        let stored = Double(random.next(801))
        let window = Double(random.next(3001))
        let shown = SidebarWidth.shown(stored, inWindowOfWidth: window)
        let cap = SidebarWidth.maximum(inWindowOfWidth: window)
        #expect(cap >= SidebarWidth.minimum && cap <= SidebarWidth.maximum)
        #expect(cap == SidebarWidth.minimum || cap <= window * SidebarWidth.maximumWindowShare, "seed \(seed)")
        #expect(shown >= SidebarWidth.minimum && shown <= cap, "seed \(seed): \(stored) in \(window) shows at \(shown)")
        #expect(SidebarWidth.shown(shown, inWindowOfWidth: window) == shown, "showing a shown width changes nothing")
        if (SidebarWidth.minimum...cap).contains(stored) { #expect(shown == stored) }
        #expect(SidebarWidth.shown(stored + 1, inWindowOfWidth: window) >= shown, "a wider saved width is never shown narrower")
    }
}
