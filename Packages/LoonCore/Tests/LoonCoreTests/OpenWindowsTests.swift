// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Loon reopens every browser window after a relaunch, so the library keeps the open windows, front to back, with
/// each one's space, selection and frame in one `meta` row. A record in a form this build does not write, such as
/// a later build's, is read as no windows and left as it is.
@MainActor
@Suite struct OpenWindowsTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func theOpenWindowsAreKeptAcrossLaunchesInOrder() throws {
        var store = try LoonStore(url: dir.database)
        #expect(store.openWindows.isEmpty, "a new library has none")
        let work = store.space, reading = SpaceID()
        try store.perform(.createSpace(id: reading, profileID: store.profile, name: "Reading"))
        let tab = try store.openTab("article", in: .temporary(reading))
        // The front window on a second display left of the main one, the window behind it on the main display.
        let windows = [
            WindowPlacement(spaceID: reading, selectedNodeID: tab, x: -1440, y: 212.5, width: 1100, height: 760),
            WindowPlacement(spaceID: work, x: 80, y: 120, width: 1280, height: 820),
        ]
        try store.setOpenWindows(windows)
        store.close()

        store = try LoonStore(url: dir.database)
        #expect(store.openWindows == windows)
        try store.setOpenWindows([])
        store.close()

        store = try LoonStore(url: dir.database)
        #expect(store.openWindows.isEmpty, "with every window closed none is recorded")
        store.close()
        #expect(try RawDatabase(dir.database).scalar("SELECT count(*) FROM meta WHERE key = 'open_windows'") == 0)
    }

    @Test func aRecordInAnotherFormReadsAsNoWindowsAndIsLeftAsItIs() throws {
        let created = try LoonStore(url: dir.database)
        let space = created.space
        created.close()
        let later = "v2 \(space) 80 120 1280 820 zoomed"
        #expect(try RawDatabase(dir.database).execute("INSERT INTO meta (key, value) VALUES ('open_windows', '\(later)')") == SQLITE_OK)

        let store = try LoonStore(url: dir.database)
        #expect(store.openWindows.isEmpty)
        store.close()
        #expect(try RawDatabase(dir.database).text("SELECT value FROM meta WHERE key = 'open_windows'") == later)
    }
}
