// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// The launcher's highlight color, asked for as a way to choose the color of the search bar's chosen row: one
/// library-wide choice that holds across launches and can go back to each space's accent.
@MainActor
@Suite struct LauncherHighlightTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// Arc's purple highlight, read from a screenshot of its search bar: (144, 149, 251).
    static let arcPurple = RGBAColor(red: 144.0 / 255, green: 149.0 / 255, blue: 251.0 / 255)

    @Test func aChosenHighlightHoldsAcrossLaunchesAndCanBeCleared() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.launcherHighlight == nil)
        try store.setLauncherHighlight(Self.arcPurple)
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.launcherHighlight == Self.arcPurple)
        try reopened.setLauncherHighlight(nil)
        reopened.close()

        let cleared = try LoonStore(url: dir.database)
        #expect(cleared.launcherHighlight == nil)
        cleared.close()
    }

    /// The row is filled solid, so a see-through or out-of-range color is refused and the saved one stays.
    @Test func aColorTheRowCannotBeFilledWithIsRefused() throws {
        let store = try LoonStore(url: dir.database)
        try store.setLauncherHighlight(Self.arcPurple)
        for color in [RGBAColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.4), RGBAColor(red: 1.2, green: 0, blue: 0)] {
            #expect(throws: CoreError.self) { try store.setLauncherHighlight(color) }
        }
        #expect(store.launcherHighlight == Self.arcPurple)
        store.close()
    }

    /// A saved value this build cannot read is ignored, so the launcher uses the space's accent.
    @Test func anUnreadableSavedHighlightFallsBackToTheSpacesAccent() throws {
        try LoonStore(url: dir.database).close()
        #expect(try RawDatabase(dir.database).execute(
            "INSERT OR REPLACE INTO meta (key, value) VALUES ('launcher_highlight', '0.5 2 0.1 1')") == SQLITE_OK)
        let store = try LoonStore(url: dir.database)
        #expect(store.launcherHighlight == nil)
        store.close()
    }
}
