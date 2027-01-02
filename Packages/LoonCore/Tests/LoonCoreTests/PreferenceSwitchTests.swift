// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// Loon > Links > Open Links from Other Apps in a Little Window and Settings > Privacy > Search suggestions: on in a
/// library that never set them, as in Arc, and the person's choice kept across launches.
@MainActor
@Suite struct PreferenceSwitchTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func aSwitchNeverSetIsOn() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.isOn(.linksFromOtherAppsInLittleWindow))
        // Search suggestions start on, as the owner asked for the launcher to list them as Arc's bar does.
        #expect(store.isOn(.searchSuggestions))
        // Keep playing videos in view starts on, by the approved plan for the small video window.
        #expect(store.isOn(.playingVideosStayInView))
        store.close()
    }

    @Test func aChoiceIsKeptAcrossLaunches() throws {
        var store = try LoonStore(url: dir.database)
        try store.set(.linksFromOtherAppsInLittleWindow, on: false)
        #expect(!store.isOn(.linksFromOtherAppsInLittleWindow))
        store.close()
        store = try LoonStore(url: dir.database)
        #expect(!store.isOn(.linksFromOtherAppsInLittleWindow))
        try store.set(.linksFromOtherAppsInLittleWindow, on: true)
        store.close()
        store = try LoonStore(url: dir.database)
        #expect(store.isOn(.linksFromOtherAppsInLittleWindow))
        store.close()
    }

    @Test func anUnreadableValueReadsAsTheDefault() throws {
        try LoonStore(url: dir.database).close()
        let raw = try RawDatabase(dir.database)
        raw.execute("INSERT INTO meta (key, value) VALUES ('switch.links_from_other_apps_in_little_window', 'maybe')")
        let store = try LoonStore(url: dir.database)
        #expect(store.isOn(.linksFromOtherAppsInLittleWindow))
        store.close()
    }
}
