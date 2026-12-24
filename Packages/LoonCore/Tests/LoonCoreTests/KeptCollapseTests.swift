// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// A space's kept items can be hidden under its heading, as Arc's caret hides pinned tabs (asked for as "should be able
/// to collapse this as well" about the kept tabs under a space's name). Each space remembers its own choice across
/// reopening, without a schema change, and what is put into hidden kept items shows them again.
@MainActor
@Suite struct KeptCollapseTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    func collapsedRows(_ raw: RawDatabase) -> Int { raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'kept_collapsed:%'") }

    @Test func eachSpaceRemembersItsHiddenKeptItemsAcrossReopeningWithoutASchemaChange() throws {
        let store = try LoonStore(url: dir.database)
        _ = try store.openTab("docs", in: .kept(store.space))
        let home = store.space, other = SpaceID()
        try store.perform(.createSpace(id: other, profileID: store.profile, name: "Research"))
        let schemaBefore = try logicalDump(dir.database).split(separator: "\n").filter { $0.hasPrefix("CREATE") }
        try store.perform(.setKeptCollapsed(home, true))
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.spaces[home]?.keptCollapsed == true, "the hidden list stays hidden after reopening")
        #expect(reopened.state.spaces[other]?.keptCollapsed == false, "another space keeps its own list shown")
        reopened.close()
        let raw = try RawDatabase(dir.database)
        #expect(collapsedRows(raw) == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "earlier builds of this schema still open the file")
        let schemaAfter = try logicalDump(dir.database).split(separator: "\n").filter { $0.hasPrefix("CREATE") }
        #expect(schemaAfter == schemaBefore, "no table, column or index was added")

        let again = try LoonStore(url: dir.database)
        try again.perform(.setKeptCollapsed(home, false))
        again.close()
        #expect(collapsedRows(raw) == 0, "showing the list again removes its row")
        let last = try LoonStore(url: dir.database)
        #expect(last.state.spaces[home]?.keptCollapsed == false)
        last.close()
    }

    @Test func deletingASpaceRemovesItsRow() throws {
        let store = try LoonStore(url: dir.database)
        let other = SpaceID()
        try store.perform(.createSpace(id: other, profileID: store.profile, name: "Research"))
        try store.perform(.setKeptCollapsed(other, true))
        try store.perform(.deleteSpace(other))
        store.close()
        #expect(collapsedRows(try RawDatabase(dir.database)) == 0)
    }

    /// Keeping a tab, making a folder there, moving a tab in or restoring one shows the hidden list, so the item does not
    /// vanish; changes inside the list, and items going elsewhere, leave it hidden.
    @Test func whatEntersHiddenKeptItemsShowsThem() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let kept = try store.openTab("docs", in: .kept(space))
        let tab = try store.openTab("mail")
        func hide() throws { try store.perform(.setKeptCollapsed(space, true)) }
        var hidden: Bool { store.state.spaces[space]?.keptCollapsed == true }

        try hide()
        try store.perform(.updatePage(kept, url: page("docs/2"), title: "Docs 2"))
        try store.perform(.setCustomTitle(kept, "Mine"))
        _ = try store.openTab("news")
        #expect(hidden, "a change inside the list, or a new tab below it, leaves it hidden")

        try store.perform(.keepTab(tab))
        #expect(!hidden, "keeping a tab shows the list")

        try hide()
        _ = try store.folder("Reading", in: .kept(space))
        #expect(!hidden, "a new folder there shows the list")

        try hide()
        try store.perform(.unkeepTab(kept))
        #expect(hidden, "a tab leaving the list leaves it hidden")
        try store.perform(.move([kept], to: Location(.kept(space))))
        #expect(!hidden, "a tab moved in shows the list")

        try hide()
        try store.perform(.closeTab(try store.openTab("old")))
        let archived = try #require(store.state.archive.keys.first)
        try store.perform(.restoreArchived(archived, at: Location(.kept(space))))
        #expect(!hidden, "a tab restored into the list shows it")
        store.close()
    }
}
