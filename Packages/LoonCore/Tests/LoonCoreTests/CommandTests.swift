// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

@MainActor
@Suite struct CommandTests {
    let dir: TempDirectory
    let clock = TestClock()
    let store: LoonStore

    init() throws {
        dir = try TempDirectory()
        let clock = clock
        store = try LoonStore(url: dir.database, clock: { clock.now })
    }

    /// Reopens the file in a fresh store and checks it matches what was published.
    func reopened() throws -> BrowserState {
        let expected = store.state
        store.close()
        let fresh = try LoonStore(url: dir.database)
        defer { fresh.close() }
        #expect(fresh.state == expected)
        return fresh.state
    }

    @Test func newStoreHasOneProfileWithOneSelectedSpace() throws {
        #expect(store.state.profiles.count == 1)
        #expect(store.state.spaces.count == 1)
        #expect(store.state.selectedProfile.lastSelectedSpaceID == store.space)
        _ = try reopened()
    }

    @Test func profilesAndSpacesCreateRenameReorderAndSelect() throws {
        let work = ProfileID(), workHome = SpaceID(), research = SpaceID()
        try store.perform(.createProfile(id: work, name: " Work ", firstSpaceID: workHome, firstSpaceName: "Inbox"))
        try store.perform(.createSpace(id: research, profileID: work, name: "Research", icon: "🔭", index: 0))
        try store.perform(.renameSpace(workHome, name: "Triage"))
        try store.perform(.moveProfile(work, toIndex: 0))
        try store.perform(.selectSpace(research))
        try store.perform(.selectProfile(store.state.orderedProfiles[1].id))

        #expect(store.state.orderedProfiles.map(\.name) == ["Work", "Personal"])
        #expect(store.state.spaces(in: work).map(\.name) == ["Research", "Triage"])
        #expect(store.state.selectedProfile.name == "Personal")
        try store.perform(.selectProfile(work))
        #expect(store.state.selectedSpaceID == research, "a profile reopens its last space")

        expectError(.invalidName) { () throws(CoreError) in try store.perform(.renameProfile(work, name: "   ")) }
        expectError(.invalidLocation("space index 5")) { () throws(CoreError) in try store.perform(.moveSpace(research, toIndex: 5)) }
        _ = try reopened()
    }

    @Test func nestedFoldersReorderAndMoveAcrossParents() throws {
        let a = try store.folder("A")
        let b = try store.folder("B", parent: a)
        let c = try store.folder("C", parent: b)
        let t1 = try store.openTab("one", in: .kept(store.space), parent: c)
        let t2 = try store.openTab("two", in: .kept(store.space), parent: c)
        let t3 = try store.openTab("three", in: .kept(store.space), parent: c, index: 0)
        #expect(store.titles(.kept(store.space), parent: c) == ["three", "one", "two"])

        // Outline-view index semantics: drop "three" between "one" and "two".
        try store.perform(.move([t3], to: Location(.kept(store.space), parent: c, index: 2)))
        #expect(store.titles(.kept(store.space), parent: c) == ["one", "three", "two"])

        // Move a group out to the root, ahead of A, keeping the given order.
        try store.perform(.move([t2, t1], to: Location(.kept(store.space), index: 0)))
        #expect(store.titles(.kept(store.space)) == ["two", "one", "A"])
        #expect(store.titles(.kept(store.space), parent: c) == ["three"])

        // Moving a folder carries its whole subtree.
        try store.perform(.move([b], to: Location(.kept(store.space))))
        #expect(store.state.subtree(of: b).map(\.title) == ["B", "C", "three"])
        #expect(store.state.children(ofFolder: a).isEmpty)
        _ = try reopened()
    }

    @Test func cyclesAreRejectedWithoutChangingState() throws {
        let a = try store.folder("A")
        let b = try store.folder("B", parent: a)
        let c = try store.folder("C", parent: b)
        let before = store.state

        for (moving, into) in [(a, a), (a, c), (b, c), (a, b)] {
            expectError(.wouldCreateCycle) { () throws(CoreError) in
                try store.perform(.move([moving], to: Location(.kept(store.space), parent: into)))
            }
        }
        expectError(.wouldCreateCycle) { () throws(CoreError) in
            try store.perform(.move([c, a], to: Location(.kept(store.space), parent: c)))
        }
        #expect(store.state == before)
        #expect(try reopened() == before)
    }

    @Test func keepingAndUnkeepingPreservesIdentity() throws {
        let tab = try store.openTab("article")
        try store.perform(.updatePage(tab, url: page("article#part-2"), title: "Part 2"))
        try store.perform(.keepTab(tab))
        var node = try #require(store.state.nodes[tab])
        #expect(node.container == .kept(store.space))
        #expect(node.homeURL == page("article#part-2"), "keeping records the current page as home")

        try store.perform(.updatePage(tab, url: page("elsewhere"), title: "Elsewhere"))
        #expect(store.state.nodes[tab]?.homeURL == page("article#part-2"), "navigation does not move home")

        try store.perform(.unkeepTab(tab))
        node = try #require(store.state.nodes[tab])
        #expect(node.container == .temporary(store.space))
        #expect(node.homeURL == nil)
        #expect(node.position == 0, "an unkept tab goes to the top of the temporary list")

        expectError(.invalidOperation("only kept tabs can be unkept")) { () throws(CoreError) in try store.perform(.unkeepTab(tab)) }
        try store.perform(.keepTab(tab, at: Location(.favorites(store.profile))))
        #expect(store.state.nodes[tab]?.container == .favorites(store.profile))
        expectError(.invalidOperation("only temporary tabs can be kept")) { () throws(CoreError) in try store.perform(.keepTab(tab)) }
        #expect(try reopened().nodes[tab]?.container == .favorites(store.profile))
    }

    @Test func movesAcrossSpacesInOneProfileNeedNoConfirmation() throws {
        let other = SpaceID()
        try store.perform(.createSpace(id: other, profileID: store.profile, name: "Other"))
        let folder = try store.folder("Reading")
        let inner = try store.openTab("paper", in: .kept(store.space), parent: folder)
        try store.perform(.activate(inner))

        let effects = try store.perform(.move([folder], to: Location(.kept(other))))
        #expect(effects.profileChanged.isEmpty, "same profile: live views can be reparented")
        #expect(store.state.nodes[inner]?.container == .kept(other))
        #expect(store.state.spaces[store.space]?.selectedNodeID == nil, "a moved selection leaves its old space")
        #expect(try store.state.crossProfileNotice(moving: [folder], to: Location(.kept(store.space))) == nil)
        _ = try reopened()
    }

    @Test func crossProfileMovesRequireConsentAndNeverCarrySessionState() throws {
        let work = ProfileID(), workSpace = SpaceID()
        try store.perform(.createProfile(id: work, name: "Work", firstSpaceID: workSpace))
        let folder = try store.folder("Project")
        let tab = try store.openTab("dashboard", in: .kept(store.space), parent: folder)
        let empty = try store.folder("Empty", parent: folder)
        try store.setSessionState(Data("history".utf8), for: tab)
        let personal = store.profile
        let before = store.state

        let destination = Location(.kept(workSpace))
        let notice = try #require(try store.state.crossProfileNotice(moving: [folder], to: destination))
        #expect(notice == CrossProfileNotice(sourceProfileIDs: [personal], targetProfileID: work, affectedNodeIDs: [tab]))
        _ = empty

        expectError(.crossProfileMoveNeedsConfirmation(notice)) { () throws(CoreError) in
            try store.perform(.move([folder], to: destination))
        }
        #expect(store.state == before)
        #expect(try store.sessionState(for: tab) == Data("history".utf8))

        let effects = try store.perform(.move([folder], to: destination, crossProfile: .confirmed))
        #expect(effects.profileChanged == [tab])
        #expect(store.state.profileID(ofNode: tab) == work)
        #expect(store.state.nodes[tab]?.url == page("dashboard"), "metadata moves")
        #expect(try store.sessionState(for: tab) == nil, "session state never crosses profiles")

        // keep and unkeep refuse to cross profiles implicitly.
        let temp = try store.openTab("loose")
        expectError(.crossProfileMoveNeedsConfirmation(CrossProfileNotice(sourceProfileIDs: [personal], targetProfileID: work, affectedNodeIDs: [temp]))) { () throws(CoreError) in
            try store.perform(.keepTab(temp, at: Location(.kept(workSpace))))
        }
        _ = try reopened()
    }

    @Test func closingAndDeletingNeverSilentlyDestroysKeptItems() throws {
        let folder = try store.folder("Keep me")
        let kept = try store.openTab("kept", in: .kept(store.space), parent: folder)
        let app = NodeID()
        try store.perform(.addWebApp(id: app, url: page("mail"), title: "Mail", displayMode: .window, at: Location(.favorites(store.profile))))

        // Closing a kept tab or app only unloads it.
        #expect(try store.perform(.closeTab(kept)).unloadedTabs == [kept])
        #expect(try store.perform(.closeTab(app)).unloadedTabs == [app])
        #expect(store.state.nodes[kept] != nil && store.state.nodes[app] != nil)

        // Deleting a folder with kept content needs explicit consent.
        let summary = DiscardSummary(keptTabs: 1, webApps: 0, folders: 1)
        expectError(.wouldDiscardKeptItems(summary)) { () throws(CoreError) in try store.perform(.deleteNode(folder)) }
        #expect(store.state.nodes[kept] != nil)

        // Ungrouping keeps the content.
        try store.perform(.ungroupFolder(folder))
        #expect(store.state.nodes[folder] == nil)
        #expect(store.state.nodes[kept]?.parentID == nil)

        // Spaces and profiles holding kept content refuse deletion without consent.
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Second"))
        expectError(.wouldDiscardKeptItems(DiscardSummary(keptTabs: 1, webApps: 0, folders: 0))) { () throws(CoreError) in
            try store.perform(.deleteSpace(store.space))
        }
        try store.perform(.createProfile(name: "Spare"))
        expectError(.wouldDiscardKeptItems(DiscardSummary(keptTabs: 1, webApps: 1, folders: 0))) { () throws(CoreError) in
            try store.perform(.deleteProfile(store.profile))
        }
        expectError(.cannotDeleteLast("space in profile")) { () throws(CoreError) in
            try store.perform(.deleteSpace(store.state.spaces(in: store.state.orderedProfiles[1].id)[0].id))
        }

        // With consent the content goes, and the shell is told which views to close.
        let effects = try store.perform(.deleteNode(kept, discardKeptItems: true))
        #expect(effects.closedTabs == [kept])
        _ = try reopened()
    }

    @Test func temporaryTabsArchiveAndRestoreWithTheirIdentity() throws {
        let closed = try store.openTab("closed")
        try store.setSessionState(Data("back-forward".utf8), for: closed)
        #expect(try store.perform(.closeTab(closed)).closedTabs == [closed])
        let entry = try #require(store.state.archive[closed])
        #expect(entry.reason == .closed && entry.url == page("closed"))
        #expect(try store.sessionState(for: closed) == Data("back-forward".utf8), "archived tabs keep session state")

        try store.perform(.restoreArchived(closed))
        #expect(store.state.nodes[closed]?.container == .temporary(store.space))
        #expect(store.state.archive[closed] == nil)

        // Idle sweep archives stale temporary tabs but not the selected one or kept ones.
        let stale = try store.openTab("stale")
        let selected = try store.openTab("selected")
        let kept = try store.openTab("kept", in: .kept(store.space))
        try store.perform(.activate(selected))
        clock.advance(SpaceSettings.defaultArchiveAfter + 1)
        let fresh = try store.openTab("fresh")
        let effects = try store.perform(.archiveIdleTabs(keeping: []))
        #expect(effects.closedTabs == [closed, stale])
        #expect(store.state.archive[stale]?.reason == .idle)
        #expect(store.state.nodes[selected] != nil && store.state.nodes[kept] != nil && store.state.nodes[fresh] != nil)

        // Deleting a space archives its temporary tabs and detaches archive entries.
        let second = SpaceID()
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Second"))
        let doomed = try store.openTab("doomed", in: .temporary(second))
        try store.perform(.deleteSpace(second))
        #expect(store.state.archive[doomed]?.reason == .spaceDeleted)
        #expect(store.state.archive[doomed]?.spaceID == nil)
        try store.perform(.restoreArchived(doomed))
        #expect(store.state.nodes[doomed]?.container == .temporary(store.state.selectedProfile.lastSelectedSpaceID))
        _ = try reopened()
    }

    @Test func perSpaceCustomizationRoundTripsExactly() throws {
        let second = SpaceID()
        let custom = SpaceSettings(
            accent: RGBAColor(red: 0.1, green: 0.7000000000000001, blue: 1.0 / 3.0),
            tint: RGBAColor(red: 0.95, green: 0.41, blue: 0.2, alpha: 0.075),
            sidebarWidth: 312.5, compactMode: true, archiveTemporaryTabsAfter: nil)
        try store.perform(.createSpace(id: second, profileID: store.profile, name: "Focus", icon: "🌙", settings: custom))
        try store.perform(.setSpaceIcon(store.space, icon: "house"))

        let state = try reopened()
        #expect(state.spaces[second]?.settings == custom)
        #expect(state.spaces[second]?.icon == "🌙")
        #expect(state.spaces[store.space]?.icon == "house")
        #expect(state.spaces[store.space]?.settings == SpaceSettings(), "spaces keep independent settings")

        let reopenedStore = try LoonStore(url: dir.database)
        defer { reopenedStore.close() }
        var bad = custom
        bad.sidebarWidth = 20
        expectError(.invalidSettings("sidebar width must be in 160.0...640.0")) { () throws(CoreError) in
            try reopenedStore.perform(.updateSpaceSettings(second, bad))
        }
        bad = custom
        bad.accent.red = 1.5
        expectError(.invalidSettings("color components must be in 0...1")) { () throws(CoreError) in
            try reopenedStore.perform(.updateSpaceSettings(second, bad))
        }
    }

    @Test func batchesAreAllOrNothing() throws {
        let space = SpaceID()
        let before = store.state
        expectError(.notFound("node \(NodeID(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!))")) { () throws(CoreError) in
            try store.perform([
                .createSpace(id: space, profileID: store.profile, name: "Half"),
                .selectSpace(space),
                .closeTab(NodeID(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!)),
            ])
        }
        #expect(store.state == before)
        try store.perform([.createSpace(id: space, profileID: store.profile, name: "Whole"), .selectSpace(space)])
        #expect(store.state.selectedSpaceID == space)
        _ = try reopened()
    }

    @Test func locationRulesRejectInvalidPlacements() throws {
        let folder = try store.folder("F")
        let app = NodeID()
        try store.perform(.addWebApp(id: app, url: page("app"), title: "App", at: Location(.kept(store.space))))
        expectError(.invalidLocation("temporary tabs are tabs only")) { () throws(CoreError) in
            try store.perform(.move([app], to: Location(.temporary(store.space))))
        }
        expectError(.invalidLocation("favorites hold tabs and apps only")) { () throws(CoreError) in
            try store.perform(.move([folder], to: Location(.favorites(store.profile))))
        }
        let tab = try store.openTab("t")
        expectError(.invalidLocation("parent must be a folder in the destination")) { () throws(CoreError) in
            try store.perform(.move([tab], to: Location(.kept(store.space), parent: app)))
        }
        expectError(.invalidLocation("index 9 of 2")) { () throws(CoreError) in
            try store.perform(.move([tab], to: Location(.kept(store.space), index: 9)))
        }
        expectError(.duplicateID("node \(tab)")) { () throws(CoreError) in
            try store.perform(.openTab(id: tab, url: page("again"), at: Location(.temporary(store.space))))
        }
    }
}

/// `user:password@` is dropped wherever a page address enters the library, and nothing else is.
@MainActor
@Suite struct UserInfoTests {
    let dir: TempDirectory
    let store: LoonStore

    init() throws {
        dir = try TempDirectory()
        store = try LoonStore(url: dir.database)
    }

    @Test func removesOnlyTheCredentials() {
        func stripped(_ text: String) -> String { URL(string: text)!.removingUserInfo.absoluteString }
        #expect(stripped("https://www.mybank.example:signin@attacker.example/login") == "https://attacker.example/login")
        #expect(stripped("http://user@127.0.0.1:8080/a/b?c=d@e#f@g") == "http://127.0.0.1:8080/a/b?c=d@e#f@g")
        #expect(stripped("http://u:p%40ss@[::1]:9/x") == "http://[::1]:9/x")
        #expect(stripped("https://example.com/p@th?q=a@b") == "https://example.com/p@th?q=a@b")
        #expect(stripped("https://example.com") == "https://example.com")
        #expect(stripped("mailto:someone@example.com") == "mailto:someone@example.com")
        #expect(stripped("about:blank") == "about:blank")
        #expect(URL(string: "http://a:b@host.test/")!.hasUserInfo)
        #expect(!URL(string: "http://host.test/@x")!.hasUserInfo)
    }

    @Test func neverReachesTheDatabaseOrAReloadedState() throws {
        let secret = "synthetic-secret-9c1d"
        let id = NodeID(), kept = NodeID(), app = NodeID()
        let space = store.space
        let url = URL(string: "https://bank.example:\(secret)@attacker.example/login?x=1#top")!
        try store.perform(.openTab(id: id, url: url, title: "t", at: Location(.temporary(space))))
        try store.perform(.openTab(id: kept, url: url, title: "k", at: Location(.kept(space))))
        try store.perform(.addWebApp(id: app, url: url, title: "a", at: Location(.kept(space))))
        try store.perform(.updatePage(id, url: URL(string: "http://u:\(secret)@host.test/next")!, title: "n"))
        try store.perform(.setHomeURL(kept, URL(string: "http://u:\(secret)@host.test/home")!))
        try store.perform(.closeTab(id))

        let clean = "https://attacker.example/login?x=1#top"
        #expect(store.state.nodes[kept]?.url?.absoluteString == clean)
        #expect(store.state.nodes[app]?.homeURL?.absoluteString == clean)
        #expect(store.state.nodes[kept]?.homeURL?.absoluteString == "http://host.test/home")
        #expect(store.state.archiveEntries(in: store.profile).first?.url?.absoluteString == "http://host.test/next")
        store.close()

        let bytes = try Data(contentsOf: dir.database)
        let wal = (try? Data(contentsOf: dir.url.appendingPathComponent("loom.sqlite-wal"))) ?? Data()
        #expect(bytes.range(of: Data(secret.utf8)) == nil)
        #expect(wal.range(of: Data(secret.utf8)) == nil)
    }
}
