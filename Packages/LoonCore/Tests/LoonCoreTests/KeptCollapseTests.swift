// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import Testing
@testable import LoonCore

/// The kept items can be hidden under the space's heading, as Arc's caret hides pinned tabs (asked for as "should be
/// able to collapse this as well" about the kept tabs under a space's name). Every space shows the same kept items, so
/// they hide and show together, and the choice is kept across reopening. What is put into hidden kept items shows them.
@MainActor
@Suite struct KeptCollapseTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func hiddenKeptItemsStayHiddenAcrossReopeningAndDeletingTheSpaceTheyWereHiddenIn() throws {
        let store = try LoonStore(url: dir.database)
        _ = try store.openTab("docs", in: .kept(store.profile))
        let home = store.space
        try store.perform(.createSpace(profileID: store.profile, name: "Research"))
        try store.perform(.setHidesKeptItems(true))
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.sidebar.hidesKeptItems, "the hidden list stays hidden after reopening")
        try reopened.perform(.deleteSpace(home))
        #expect(reopened.state.sidebar.hidesKeptItems, "the choice belongs to no one space")
        try reopened.perform(.setHidesKeptItems(false))
        reopened.close()

        let last = try LoonStore(url: dir.database)
        #expect(!last.state.sidebar.hidesKeptItems)
        last.close()
    }

    /// Keeping a tab, making a folder there, moving a tab in or restoring one shows the hidden list, so the item does not
    /// vanish; changes inside the list, and items going elsewhere, leave it hidden.
    @Test func whatEntersHiddenKeptItemsShowsThem() throws {
        let store = try LoonStore(url: dir.database)
        let list = Container.kept(store.profile)
        let kept = try store.openTab("docs", in: list)
        let tab = try store.openTab("mail")
        func hide() throws { try store.perform(.setHidesKeptItems(true)) }
        var hidden: Bool { store.state.sidebar.hidesKeptItems }

        try hide()
        try store.perform(.updatePage(kept, url: page("docs/2"), title: "Docs 2"))
        try store.perform(.setCustomTitle(kept, "Mine"))
        _ = try store.openTab("news")
        #expect(hidden, "a change inside the list, or a new tab below it, leaves it hidden")

        try store.perform(.keepTab(tab))
        #expect(!hidden, "keeping a tab shows the list")

        try hide()
        _ = try store.folder("Reading", in: list)
        #expect(!hidden, "a new folder there shows the list")

        try hide()
        try store.perform(.unkeepTab(kept))
        #expect(hidden, "a tab leaving the list leaves it hidden")
        try store.perform(.move([kept], to: Location(list)))
        #expect(!hidden, "a tab moved in shows the list")

        try hide()
        try store.perform(.closeTab(try store.openTab("old")))
        let archived = try #require(store.state.archive.keys.first)
        try store.perform(.restoreArchived(archived, at: Location(list)))
        #expect(!hidden, "a tab restored into the list shows it")
        store.close()
    }
}
