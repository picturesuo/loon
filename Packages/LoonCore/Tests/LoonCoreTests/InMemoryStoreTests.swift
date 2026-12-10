// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The library behind a private window (the approved Arc plan's private-windows piece): it starts as a new library
/// does, takes commands, and lives only in memory, so two of them share nothing and closing one leaves nothing.
@MainActor
@Suite struct InMemoryStoreTests {
    @Test func anInMemoryLibraryStartsNewTakesCommandsAndSharesNothingWithAnother() throws {
        let first = try LoonStore.inMemory()
        let second = try LoonStore.inMemory()
        #expect(first.url == nil)
        #expect(first.state.profiles.count == 1)
        #expect(first.state.spaces.count == 1)

        let space = first.state.selectedSpaceID
        let tab = NodeID()
        try first.perform(.openTab(id: tab, url: URL(string: "https://example.com/")!, title: "Example",
                                   at: Location(.temporary(space))))
        try first.setSessionState(Data("history".utf8), for: tab)
        #expect(first.state.nodes[tab]?.url == URL(string: "https://example.com/"))
        #expect(try first.sessionState(for: tab) == Data("history".utf8))
        // A second in-memory library is a database of its own, not a view of the first.
        #expect(second.state.nodes[tab] == nil)
        #expect(second.state.selectedSpaceID != space)

        first.close()
        #expect(throws: CoreError.closed) { try first.perform(.closeTab(tab)) }
    }
}
