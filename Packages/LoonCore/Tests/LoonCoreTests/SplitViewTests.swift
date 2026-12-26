// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCoreTestSupport
import SQLite3
import Testing
@testable import LoonCore

/// A space's split view (two of its pages side by side) is kept in the library without changing the
/// schema, ends with its pages in the same transaction, and never stops a library from opening.
@MainActor
@Suite struct SplitViewTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// The row the store writes for a space's split view, read back as raw SQL.
    func rowText(_ raw: RawDatabase, _ space: SpaceID) -> String? {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(raw.handle, "SELECT value FROM meta WHERE key = 'split_view:\(space)'", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    func splitRowCount(_ raw: RawDatabase) -> Int { raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'split_view:%'") }

    @Test func aSplitViewSurvivesReopeningInAMetaRowWithoutASchemaChange() throws {
        let store = try LoonStore(url: dir.database)
        let docs = try store.openTab("docs")
        let chat = try store.openTab("chat", in: .kept(store.profile))
        let schemaBefore = try logicalDump(dir.database).split(separator: "\n").filter { $0.hasPrefix("CREATE") }
        let split = SplitView(leading: docs, trailing: chat, leadingFraction: 0.6180339887498949)
        try store.perform(.setSplitView(store.space, split))
        try store.perform(.activate(chat))
        #expect(store.state.splitViews == [store.space: split])
        let space = store.space
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.splitViews == [space: split], "pages, order and share come back bit for bit")
        #expect(reopened.state.spaces[space]?.selectedNodeID == chat, "the focused page is the space's selection")
        reopened.close()

        let raw = try RawDatabase(dir.database)
        #expect(rowText(raw, space) == "v1 \(docs) \(chat) 0.6180339887498949")
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged, so earlier builds of this schema still open the file")
        let schemaAfter = try logicalDump(dir.database).split(separator: "\n").filter { $0.hasPrefix("CREATE") }
        #expect(schemaAfter == schemaBefore, "no table, column or index was added")

        let again = try LoonStore(url: dir.database)
        try again.perform(.setSplitView(space, nil))
        #expect(again.state.splitViews.isEmpty)
        again.close()
        #expect(splitRowCount(raw) == 0, "ending the split removes its row")
    }

    /// The shell changes a split and moves the selection to the page it added or kept in one commit: that
    /// gives exactly the state the two commands give one after the other.
    @Test func aSplitChangeAndItsSelectionInOneCommitEqualTwoCommits() throws {
        let store = try LoonStore(url: dir.database)
        let docs = try store.openTab("docs"), chat = try store.openTab("chat"), mail = try store.openTab("mail")
        let notes = try store.openTab("notes", in: .kept(store.profile))
        try store.perform(.activate(docs))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let two = SplitView(leading: docs, trailing: chat)
        let three = try #require(two.adding(notes))
        let four = try #require(three.adding(mail))
        var oneByOne = store.state, together = store.state
        let steps: [(SplitView?, NodeID)] = [(two, chat), (three, notes), (four, mail), (four.removing([chat]), docs), (four.removing([chat]), mail)]
        for (split, other) in steps {
            for command in [Command.setSplitView(store.space, split), .activate(other)] {
                (oneByOne, _) = try oneByOne.applying([command], now: now)
            }
            (together, _) = try together.applying([.setSplitView(store.space, split), .activate(other)], now: now)
            #expect(together == oneByOne)
            #expect(together.splitViews[store.space] == split)
            #expect(together.spaces[store.space]?.selectedNodeID == other)
            #expect(together.selectedSpaceID == oneByOne.selectedSpaceID)
        }
        // The store takes the pair as one transaction too.
        try store.perform([.setSplitView(store.space, two), .activate(chat)])
        #expect(store.state.splitViews[store.space] == two)
        #expect(store.state.spaces[store.space]?.selectedNodeID == chat)
        store.close()
    }

    @Test func onlyTwoDifferentPagesTheSpaceShowsCanBeASplit() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let tab = try store.openTab("a")
        let other = try store.openTab("b")
        let favorite = try store.openTab("fav", in: .favorites(store.profile))
        let folder = try store.folder("Folder")
        let app = NodeID()
        try store.perform(.addWebApp(id: app, url: page("app"), title: "App", displayMode: .window, at: Location(.kept(store.profile))))
        let elsewhere = SpaceID()
        try store.perform(.createSpace(id: elsewhere, profileID: store.profile, name: "Elsewhere"))
        let away = try store.openTab("away", in: .temporary(elsewhere))
        let missing = NodeID()
        let before = store.state

        expectError(.invalidOperation("a split view needs two different pages")) { () throws(CoreError) in
            try store.perform(.setSplitView(space, SplitView(leading: tab, trailing: tab)))
        }
        expectError(.invalidOperation("a folder can’t be in a split view")) { () throws(CoreError) in
            try store.perform(.setSplitView(space, SplitView(leading: tab, trailing: folder)))
        }
        expectError(.invalidOperation("a split view’s pages must be in its space")) { () throws(CoreError) in
            try store.perform(.setSplitView(space, SplitView(leading: away, trailing: tab)))
        }
        expectError(.invalidOperation("a web app that opens in its own window can’t be in a split view")) { () throws(CoreError) in
            try store.perform(.setSplitView(space, SplitView(leading: tab, trailing: app)))
        }
        expectError(.notFound("node \(missing)")) { () throws(CoreError) in
            try store.perform(.setSplitView(space, SplitView(leading: tab, trailing: missing)))
        }
        let gone = SpaceID()
        expectError(.notFound("space \(gone)")) { () throws(CoreError) in
            try store.perform(.setSplitView(gone, SplitView(leading: tab, trailing: other)))
        }
        for share in [0.19, 0.81, .nan, .infinity, -0.5, 0] {
            expectError(.invalidSettings("split view share must be in \(SplitView.leadingFractionRange)")) { () throws(CoreError) in
                try store.perform(.setSplitView(space, SplitView(leading: tab, trailing: other, leadingFraction: share)))
            }
        }
        #expect(store.state == before, "every refusal left the library as it was")

        // A favorite is shown in every space of its profile, so it can be in each one's split.
        try store.perform(.setSplitView(space, SplitView(leading: favorite, trailing: tab, leadingFraction: 0.2)))
        try store.perform(.setSplitView(elsewhere, SplitView(leading: away, trailing: favorite, leadingFraction: 0.8)))
        #expect(store.state.splitViews.count == 2)
        // A new split replaces the space's old one; the pages themselves stay.
        try store.perform(.setSplitView(space, SplitView(leading: other, trailing: tab)))
        #expect(store.state.splitViews[space] == SplitView(leading: other, trailing: tab))
        #expect(store.state.nodes[favorite] != nil)
        store.close()
    }

    @Test func closingArchivingOrDeletingAPageEndsItsSplitInTheSameTransaction() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let temporary = try store.openTab("temporary")
        let kept = try store.openTab("kept", in: .kept(store.profile))
        let other = try store.openTab("other")

        // Closing a temporary page archives it; restoring it does not bring the split back.
        try store.perform(.setSplitView(space, SplitView(leading: temporary, trailing: kept)))
        let effects = try store.perform(.closeTab(temporary))
        #expect(effects.closedTabs == [temporary])
        #expect(store.state.splitViews.isEmpty)
        try store.perform(.restoreArchived(temporary))
        #expect(store.state.splitViews.isEmpty, "reopening a closed page shows it alone")

        // Closing a kept page keeps its row but ends the split; the other page stays.
        try store.perform(.setSplitView(space, SplitView(leading: kept, trailing: other)))
        let closed = try store.perform(.closeTab(kept))
        #expect(closed.unloadedTabs == [kept])
        #expect(store.state.nodes[kept] != nil && store.state.nodes[other] != nil)
        #expect(store.state.splitViews.isEmpty)

        try store.perform(.setSplitView(space, SplitView(leading: kept, trailing: other)))
        try store.perform(.deleteNode(other))
        #expect(store.state.splitViews.isEmpty)

        // A batch that fails changes nothing, the split included.
        try store.perform(.setSplitView(space, SplitView(leading: kept, trailing: temporary)))
        let before = store.state
        expectError(.notFound("node \(other)")) { () throws(CoreError) in
            try store.perform([.closeTab(temporary), .closeTab(other)])
        }
        #expect(store.state == before)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(splitRowCount(raw) == 1)
    }

    @Test func movesInsideTheSpaceKeepTheSplitAndMovesOutEndIt() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let a = try store.openTab("a")
        let b = try store.openTab("b")
        let folder = try store.folder("Folder")
        try store.perform(.setSplitView(space, SplitView(leading: a, trailing: b, leadingFraction: 0.3)))

        try store.perform(.keepTab(a))
        try store.perform(.move([a], to: Location(.kept(store.profile), parent: folder)))
        try store.perform(.move([b], to: Location(.favorites(store.profile))))
        try store.perform(.move([b], to: Location(.kept(store.profile), index: 0)))
        try store.perform(.unkeepTab(a, into: space))
        #expect(store.state.splitViews[space] == SplitView(leading: a, trailing: b, leadingFraction: 0.3),
                "keeping, unkeeping, folders and favorites all stay in the space")

        let elsewhere = SpaceID()
        try store.perform(.createSpace(id: elsewhere, profileID: store.profile, name: "Elsewhere"))
        try store.perform(.move([a], to: Location(.temporary(elsewhere))))
        #expect(store.state.splitViews.isEmpty, "a page moved to another space leaves its split")

        let work = ProfileID(), workSpace = SpaceID()
        try store.perform(.createProfile(id: work, name: "Work", firstSpaceID: workSpace))
        try store.perform(.move([a], to: Location(.temporary(space))))
        try store.perform(.setSplitView(space, SplitView(leading: a, trailing: b)))
        try store.perform(.move([b], to: Location(.kept(work)), crossProfile: .confirmed))
        #expect(store.state.splitViews.isEmpty, "a page moved to another profile leaves its split")

        let app = NodeID()
        try store.perform(.addWebApp(id: app, url: page("app"), title: "App", displayMode: .tab, at: Location(.kept(store.profile))))
        try store.perform(.setSplitView(space, SplitView(leading: app, trailing: a)))
        try store.perform(.setDisplayMode(app, .window))
        #expect(store.state.splitViews.isEmpty, "a web app set to open in its own window leaves its split")
        store.close()
    }

    @Test func deletingTheSpaceOrProfileEndsItsSplit() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.space
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Second"))
        let a = try store.openTab("a", in: .temporary(second))
        let b = try store.openTab("b", in: .temporary(second))
        try store.perform(.setSplitView(second, SplitView(leading: a, trailing: b)))
        try store.perform(.deleteSpace(second))
        #expect(store.state.splitViews.isEmpty)

        let work = ProfileID(), workSpace = SpaceID()
        try store.perform(.createProfile(id: work, name: "Work", firstSpaceID: workSpace))
        let c = try store.openTab("c", in: .temporary(workSpace))
        let d = try store.openTab("d", in: .temporary(workSpace))
        try store.perform(.setSplitView(workSpace, SplitView(leading: c, trailing: d)))
        try store.perform(.deleteProfile(work))
        #expect(store.state.splitViews.isEmpty)
        #expect(store.state.spaces[home] != nil)
        store.close()
        #expect(splitRowCount(try RawDatabase(dir.database)) == 0)
    }

    /// How an earlier build (two pages only) reads a split row: `v1` rows, and nothing else.
    func earlierBuildSplit(_ value: String?) -> SplitView? {
        guard let parts = value?.split(separator: " ", omittingEmptySubsequences: false), parts.count == 4, parts[0] == "v1",
              let leading = UUID(uuidString: String(parts[1])), let trailing = UUID(uuidString: String(parts[2])),
              let share = Double(parts[3]) else { return nil }
        return SplitView(leading: NodeID(leading), trailing: NodeID(trailing), leadingFraction: share)
    }

    /// Whether an earlier build, after opening the file cleanly, would remove the row: only `v1` rows were its own.
    func earlierBuildRemoves(_ value: String?) -> Bool { value?.hasPrefix("v1 ") == true }

    @Test func threeAndFourPagesComeBackAndTwoStayInTheFormEarlierBuildsRead() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let a = try store.openTab("a"), b = try store.openTab("b"), c = try store.openTab("c", in: .kept(store.profile))
        let d = try store.openTab("d", in: .favorites(store.profile))
        let three = SplitView(members: [a, b, c], widths: [0.25, 0.35, 0.4])
        try store.perform(.setSplitView(space, three))
        try store.perform(.activate(b))
        store.close()

        var raw = try RawDatabase(dir.database)
        #expect(rowText(raw, space) == "v2 \(a),\(b),\(c) 0.25,0.35,0.4 0.5")
        #expect(earlierBuildSplit(rowText(raw, space)) == nil, "an earlier build ignores a split it cannot show")
        #expect(!earlierBuildRemoves(rowText(raw, space)), "and leaves its row as it is")
        var reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.splitViews[space] == three, "pages, order and shares come back bit for bit")
        #expect(reopened.state.spaces[space]?.selectedNodeID == b, "with the focused page")

        let four = SplitView(members: [a, b, c, d], widths: [0.3, 0.7, 0.6, 0.4], topShare: 0.62)
        try reopened.perform(.setSplitView(space, four))
        reopened.close()
        raw = try RawDatabase(dir.database)
        #expect(rowText(raw, space) == "v2 \(a),\(b),\(c),\(d) 0.3,0.7,0.6,0.4 0.62")
        reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.splitViews[space] == four)
        #expect(reopened.state.splitViews[space]?.rows == [[0, 1], [2, 3]], "four pages are two rows of two")

        // Closing one page of four leaves the other three side by side, sharing the width equally.
        try reopened.perform(.closeTab(d))
        #expect(reopened.state.splitViews[space] == SplitView(members: [a, b, c]))
        // Closing another leaves two, written in the form earlier builds read, so they show it again.
        try reopened.perform(.closeTab(a))
        let two = try #require(reopened.state.splitViews[space])
        #expect(two.members == [b, c] && two.leadingFraction == 0.5)
        reopened.close()
        raw = try RawDatabase(dir.database)
        #expect(rowText(raw, space) == "v1 \(b) \(c) 0.5")
        #expect(earlierBuildSplit(rowText(raw, space)) == SplitView(leading: b, trailing: c))
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged")
    }

    @Test func largerSplitsMustFitTheirSpaceAndShareTheirRows() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let tabs = try (0..<5).map { try store.openTab("t\($0)") }
        let folder = try store.folder("Folder")
        let before = store.state
        let refusals: [(SplitView, CoreError)] = [
            (SplitView(members: tabs), .invalidOperation("a split view shows at most 4 pages")),
            (SplitView(members: [tabs[0], tabs[1], tabs[0]]), .invalidOperation("a split view needs two different pages")),
            (SplitView(members: [tabs[0], tabs[1], folder]), .invalidOperation("a folder can’t be in a split view")),
            (SplitView(members: [tabs[0]]), .invalidOperation("a split view needs two different pages")),
            (SplitView(members: Array(tabs.prefix(3)), widths: [0.05, 0.5, 0.45]),
             .invalidSettings("split view shares must be in range and fill each row")),
            (SplitView(members: Array(tabs.prefix(3)), widths: [0.3, 0.3, 0.3]),
             .invalidSettings("split view shares must be in range and fill each row")),
            (SplitView(members: Array(tabs.prefix(4)), widths: [0.5, 0.5, 0.9, 0.1]),
             .invalidSettings("split view shares must be in range and fill each row")),
            (SplitView(members: Array(tabs.prefix(4)), topShare: 0.9),
             .invalidSettings("split view shares must be in range and fill each row")),
            (SplitView(members: Array(tabs.prefix(3)), widths: [.nan, 0.5, 0.5]),
             .invalidSettings("split view shares must be in range and fill each row")),
        ]
        for (split, error) in refusals {
            expectError(error) { () throws(CoreError) in try store.perform(.setSplitView(space, split)) }
        }
        #expect(store.state == before, "every refusal left the library as it was")
        try store.perform(.setSplitView(space, SplitView(members: Array(tabs.prefix(4)), widths: [0.2, 0.8, 0.5, 0.5], topShare: 0.2)))
        #expect(store.state.splitViews[space]?.members.count == 4)
        store.close()
    }

    @Test func pagesLeavingALargerSplitShrinkItWhileTheRestStay() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let a = try store.openTab("a"), b = try store.openTab("b"), c = try store.openTab("c")
        let app = NodeID()
        try store.perform(.addWebApp(id: app, url: page("app"), title: "App", displayMode: .tab, at: Location(.kept(store.profile))))
        try store.perform(.setSplitView(space, SplitView(members: [a, app, b, c], topShare: 0.4)))

        // Moving one page to another space takes it out; the three left share the width equally.
        let elsewhere = SpaceID()
        try store.perform(.createSpace(id: elsewhere, profileID: store.profile, name: "Elsewhere"))
        try store.perform(.move([b], to: Location(.temporary(elsewhere))))
        #expect(store.state.splitViews[space] == SplitView(members: [a, app, c]))
        // Keeping a page or moving it into a folder of the space keeps it.
        let folder = try store.folder("Folder")
        try store.perform(.keepTab(a))
        try store.perform(.move([a], to: Location(.kept(store.profile), parent: folder)))
        #expect(store.state.splitViews[space]?.members == [a, app, c])
        // A web app set to open in its own window leaves; the two left keep their shares relative to each other.
        try store.perform(.setSplitView(space, SplitView(members: [a, app, c], widths: [0.2, 0.5, 0.3])))
        try store.perform(.setDisplayMode(app, .window))
        let two = try #require(store.state.splitViews[space])
        #expect(two.members == [a, c])
        #expect(abs(two.leadingFraction - 0.4) < 1e-12, "0.2 and 0.3 of the width become 0.4 and 0.6")
        // Deleting the space ends it.
        try store.perform(.setSplitView(elsewhere, SplitView(members: [b, try store.openTab("e", in: .temporary(elsewhere)), try store.openTab("f", in: .temporary(elsewhere))])))
        try store.perform(.deleteSpace(elsewhere))
        #expect(store.state.splitViews[elsewhere] == nil)
        store.close()
    }

    @Test func addingRemovingAndMovingPagesKeepReadingOrder() {
        let ids = (0..<5).map { _ in NodeID() }
        let two = SplitView(leading: ids[0], trailing: ids[1], leadingFraction: 0.3)
        let three = two.adding(ids[2])
        #expect(three?.members == Array(ids.prefix(3)) && three?.widths == SplitView.equalWidths(count: 3))
        #expect(three?.adding(ids[2]) == nil, "a page shows once")
        let four = three?.adding(ids[3])
        #expect(four?.rows == [[0, 1], [2, 3]])
        #expect(four?.adding(ids[4]) == nil, "four at most")
        #expect(four?.removing([ids[3]]) == SplitView(members: Array(ids.prefix(3))))
        #expect(two.removing([ids[0]]) == nil, "one page is no split")
        #expect(three?.moving(at: 0, by: 1)?.members == [ids[1], ids[0], ids[2]])
        #expect(three?.moving(at: 2, by: 1) == nil)
        #expect(three?.successor(of: ids[2]) == ids[1] && three?.successor(of: ids[1]) == ids[2])
        #expect(two.swapped == SplitView(leading: ids[1], trailing: ids[0], leadingFraction: 0.7))
        #expect(three?.swapped == three, "only two pages swap sides")
    }

    @Test func replacingAPagePutsAnotherInItsPlaceAtItsSize() {
        let ids = (0..<5).map { _ in NodeID() }
        let two = SplitView(leading: ids[0], trailing: ids[1], leadingFraction: 0.3)
        #expect(two.replacing(ids[1], with: ids[2]) == SplitView(leading: ids[0], trailing: ids[2], leadingFraction: 0.3))
        #expect(two.replacing(ids[0], with: ids[2]) == SplitView(leading: ids[2], trailing: ids[1], leadingFraction: 0.3))
        let four = SplitView(members: Array(ids.prefix(4)), widths: [0.4, 0.6, 0.7, 0.3], topShare: 0.35)
        let replaced = four.replacing(ids[3], with: ids[4])
        #expect(replaced?.members == [ids[0], ids[1], ids[2], ids[4]])
        #expect(replaced?.widths == four.widths && replaced?.topShare == four.topShare, "every place keeps its size")
        #expect(two.replacing(ids[2], with: ids[3]) == nil, "the page to replace is in the split")
        #expect(two.replacing(ids[0], with: ids[1]) == nil, "a page shows once")
        #expect(two.replacing(ids[0], with: ids[0]) == two, "replacing a page with itself changes nothing")
    }

    /// The page beside the focused one is on screen, so it is not idle even though it was focused long ago.
    @Test func idleArchivingSparesBothPagesOfASplit() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let space = store.space
        let focused = try store.openTab("focused")
        let beside = try store.openTab("beside")
        let idle = try store.openTab("idle")
        try store.perform(.setSplitView(space, SplitView(leading: focused, trailing: beside)))
        try store.perform(.activate(focused))
        clock.advance(SpaceSettings.defaultArchiveAfter + 60)
        try store.perform(.archiveIdleTabs(keeping: []))
        #expect(store.state.nodes[focused] != nil)
        #expect(store.state.nodes[beside] != nil, "the split's other page stays")
        #expect(store.state.nodes[idle] == nil && store.state.archive[idle] != nil, "other idle tabs are still archived")
        #expect(store.state.splitViews[space] != nil)
        store.close()
    }

    /// A library from before split views (or one an earlier build edited) opens unchanged. Rows that do
    /// not describe a valid split are ignored; those in this build's form are removed once the library
    /// has loaded cleanly, and any other form (a later build's) is left exactly as it is.
    @Test func malformedOrStaleRowsAreIgnoredAndRemovedAfterACleanOpen() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let a = try store.openTab("a")
        let b = try store.openTab("b")
        let folder = try store.folder("Folder")
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Second"))
        let c = try store.openTab("c", in: .temporary(second))
        let d = try store.openTab("d", in: .temporary(second))
        try store.perform(.setSplitView(second, SplitView(leading: c, trailing: d)))
        let third = SpaceID()
        try store.perform(.createSpace(id: third, profileID: store.profile, name: "Third"))
        let profile = store.profile
        store.close()

        let raw = try RawDatabase(dir.database)
        let gone = SpaceID(), missing = NodeID()
        // As an earlier build, which ignores split rows, would leave them: it closed `c` (archived) itself.
        #expect(raw.execute("UPDATE nodes SET position = position - 1 WHERE section = 'temporary' AND owner_id = '\(second)' AND position > (SELECT position FROM nodes WHERE id = '\(c)')") == SQLITE_OK)
        #expect(raw.execute("INSERT INTO archive (id, profile_id, space_id, url, title, archived_at, reason) VALUES ('\(c)', '\(profile)', '\(second)', 'https://example.test/c', 'c', 1, 'closed')") == SQLITE_OK)
        #expect(raw.execute("DELETE FROM nodes WHERE id = '\(c)'") == SQLITE_OK)
        let rows = [
            ("split_view:\(space)", "v1 \(a) \(b) 0.50"),          // valid, in a form this build would not write
            ("split_view:\(third)", "v3 \(a) \(b) 0.5"),            // a later form
            ("split_view:\(gone)", "v1 \(a) \(b) 0.5"),             // the space is gone
            ("split_view:\(space.description.lowercased())", "v1 \(a) \(b) 0.5"), // not the key this build writes
            ("split_view:not-a-uuid", "v1 \(a) \(b) 0.5"),
            ("split_view:", "v1"),
        ]
        for (key, value) in rows {
            #expect(raw.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('\(key)', '\(value)')") == SQLITE_OK)
        }
        let ignoredValues = ["v1 \(a) \(folder) 0.5", "v1 \(a) \(missing) 0.5", "v1 \(a) \(a) 0.5", "v1 \(a) \(b) 0.9",
                             "v1 \(a) \(b) 0,5", "v1 \(a) \(b) nan", "v1 \(a) \(b)", "v1 \(a) \(b) 0.5 extra",
                             "v2 \(a) \(b) 0.5", "v2 \(a),\(b),\(folder) 0.3,0.3,0.4 0.5", "v2 \(a),\(b),\(a) 0.3,0.3,0.4 0.5",
                             "v2 \(a),\(b),\(d) 0.5,0.3,0.4 0.5", "v2 \(a),\(b),\(d) 0.3,0.7 0.5", "v2 \(a),\(b),\(d),\(c),\(folder) 0.5,0.5,0.5,0.5,1 0.5"]
        var removable = Set(["split_view:\(gone)", "split_view:\(second)"])
        for (index, value) in ignoredValues.enumerated() {
            let extra = SpaceID()
            #expect(raw.execute("INSERT INTO spaces (id, profile_id, name, icon, position, accent, tint, sidebar_width, compact_mode, archive_after, selected_node_id) SELECT '\(extra)', profile_id, 'Extra \(index)', NULL, (SELECT count(*) FROM spaces WHERE profile_id = '\(profile)'), accent, tint, sidebar_width, compact_mode, archive_after, NULL FROM spaces WHERE id = '\(space)'") == SQLITE_OK)
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('split_view:\(extra)', '\(value)')") == SQLITE_OK)
            removable.insert("split_view:\(extra)")
        }
        let otherMeta = raw.scalar("SELECT count(*) FROM meta WHERE key NOT LIKE 'split_view:%'")
        let splitRowsBefore = splitRowCount(raw)

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state.splitViews == [space: SplitView(leading: a, trailing: b)],
                "only the valid row loads; the split whose page an earlier build closed is gone")
        #expect(reopened.state.archive[c] != nil && reopened.state.nodes[d] != nil, "the pages themselves are untouched")
        reopened.close()
        #expect(splitRowCount(raw) == splitRowsBefore - removable.count, "only this build's ignored rows were removed")
        for key in removable { #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = '\(key)'") == 0, "\(key) removed") }
        #expect(rowText(raw, space) == "v1 \(a) \(b) 0.50", "the valid row is left exactly as it was")
        #expect(rowText(raw, third) == "v3 \(a) \(b) 0.5", "a later build's row is left as it is")
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key IN ('split_view:\(space.description.lowercased())', 'split_view:not-a-uuid', 'split_view:')") == 3,
                "rows under keys this build never writes are left as they are")
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key NOT LIKE 'split_view:%'") == otherMeta, "no other row changed")

        // A second open has nothing to remove and changes nothing.
        let bytes = try logicalDump(dir.database)
        try LoonStore(url: dir.database).close()
        #expect(try logicalDump(dir.database) == bytes)
    }

    /// A library that is refused (here: its model is broken) is never written, split rows included.
    @Test func aRefusedLibraryKeepsItsSplitRows() throws {
        let store = try LoonStore(url: dir.database)
        let a = try store.openTab("a")
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('split_view:\(SpaceID())', 'junk')") == SQLITE_OK)
        #expect(raw.execute("UPDATE nodes SET position = 7 WHERE id = '\(a)'") == SQLITE_OK)
        let before = try logicalDump(dir.database)
        do {
            _ = try LoonStore(url: dir.database)
            Issue.record("a broken library opened")
        } catch {
            guard case .invalidState = error else { Issue.record("unexpected \(error)"); return }
        }
        #expect(try logicalDump(dir.database) == before)
    }

    /// A read-only library still opens with its valid split, and its ignored rows wait for a writable open.
    @Test func aReadOnlyLibraryOpensAndIsCleanedOnceWritable() throws {
        let store = try LoonStore(url: dir.database)
        let space = store.space
        let a = try store.openTab("a")
        let b = try store.openTab("b")
        try store.perform(.setSplitView(space, SplitView(leading: a, trailing: b)))
        store.close()
        #expect(try RawDatabase(dir.database).execute("INSERT INTO meta (key, value) VALUES ('split_view:\(SpaceID())', 'v1 \(a) \(b) 0.5')") == SQLITE_OK)
        // SQLite gives the -wal and -shm files it creates the database file's permissions.
        func setPermissions(_ mode: Int) {
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dir.database.path + suffix) {
                try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.database.path + suffix)
            }
        }
        setPermissions(0o444)
        defer { setPermissions(0o644) }
        let readOnly = try LoonStore(url: dir.database)
        #expect(readOnly.state.splitViews == [space: SplitView(leading: a, trailing: b)])
        readOnly.close()
        #expect(splitRowCount(try RawDatabase(dir.database)) == 2, "a read-only file is not written")
        setPermissions(0o644)
        try LoonStore(url: dir.database).close()
        #expect(splitRowCount(try RawDatabase(dir.database)) == 1)
    }

    /// Random command sequences with split views mixed in: after every command the library is valid, a
    /// split only ever ends through its own command or a rule (a page closed, archived, deleted, moved out
    /// of its space or profile, or set to open in its own window), and reopening gives the same state.
    @Test(arguments: [11, 12, 13] as [UInt64])
    func randomSequencesKeepSplitViewsConsistent(seed: UInt64) throws {
        let clock = TestClock()
        var store = try LoonStore(url: dir.database, clock: { clock.now })
        var rng = SeededGenerator(seed: seed)
        var setAccepted = 0, setRefused = 0, ended = 0
        for step in 0..<1500 {
            clock.advance(Double(Int.random(in: 0...7200, using: &rng)))
            let before = store.state
            let command: Command
            if Int.random(in: 0..<100, using: &rng) < 20 {
                // In display order, never by id: the store's first space has a random id.
                let space = before.orderedProfiles.flatMap { before.spaces(in: $0.id) }.map(\.id).randomElement(using: &rng)!
                let shown = before.nodes.values.filter { node in
                    node.kind != .folder && before.spaces[space].map { before.isVisible(node, in: $0) } == true
                }.sorted { $0.id.description < $1.id.description }
                let anyNode = before.nodes.keys.sorted { $0.description < $1.description }
                func member() -> NodeID {
                    (Int.random(in: 0..<6, using: &rng) == 0 ? anyNode.randomElement(using: &rng) : shown.randomElement(using: &rng)?.id) ?? NodeID()
                }
                // Mostly two pages; three or four drawn from different shown pages, now and then with a stray one.
                let count = [2, 2, 2, 3, 4].randomElement(using: &rng)!
                var drawn = Array(shown.shuffled(using: &rng).prefix(count).map(\.id))
                while drawn.count < count { drawn.append(member()) }
                if Int.random(in: 0..<6, using: &rng) == 0 { drawn[count - 1] = member() }
                command = Int.random(in: 0..<8, using: &rng) == 0
                    ? .setSplitView(space, nil)
                    : count == 2
                    ? .setSplitView(space, SplitView(leading: member(), trailing: member(),
                                                     leadingFraction: Double(Int.random(in: 15...85, using: &rng)) / 100))
                    : .setSplitView(space, SplitView(members: drawn,
                                                     topShare: Double(Int.random(in: 15...85, using: &rng)) / 100))
            } else {
                command = randomCommand(in: before, using: &rng)
            }
            do {
                let effects = try store.perform(command)
                try store.state.validate()
                if case .setSplitView = command { setAccepted += 1 }
                let touched = effects.closedTabs.union(effects.unloadedTabs).union(effects.profileChanged)
                for (space, split) in before.splitViews where store.state.splitViews[space] != split {
                    if case .setSplitView(space, _) = command { continue }
                    ended += 1
                    #expect(split.members.contains(where: touched.contains) || store.state.splitViewProblem(split, in: space) != nil,
                            "\(command) ended or shrank a split that still fit its space")
                    // A split only loses the pages a rule took out; it never gains or reorders one.
                    if let after = store.state.splitViews[space] {
                        let gone = Set(split.members).subtracting(after.members)
                        #expect(after.members == split.members.filter { !gone.contains($0) }, "\(command) reordered a split")
                        #expect(gone.allSatisfy { touched.contains($0) || store.state.splitViewMemberProblem($0, in: space) != nil },
                                "\(command) took out a page that still fit")
                    }
                }
                for (space, split) in store.state.splitViews where before.splitViews[space] != split {
                    if case .setSplitView(space, split) = command { continue }
                    guard let earlier = before.splitViews[space], Set(split.members).isSubset(of: earlier.members) else {
                        Issue.record("\(command) created or changed a split view")
                        continue
                    }
                }
            } catch {
                if case .setSplitView = command { setRefused += 1 }
                #expect(store.state == before, "refused \(command) changed state")
                if case .invalidState = error { Issue.record("invariant broken by \(command): \(error)") }
                if case .database = error { Issue.record("storage failed on \(command): \(error)") }
            }
            if step % 250 == 249 {
                let expected = store.state
                store.close()
                store = try LoonStore(url: dir.database, clock: { clock.now })
                #expect(store.state == expected, "reload after step \(step)")
            }
        }
        store.close()
        #expect(setAccepted > 20 && setRefused > 20 && ended > 5, "accepted \(setAccepted), refused \(setRefused), ended \(ended)")
    }
}
