// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// A commit checks the invariants only where its commands wrote, so that switching tabs in a library of
/// thousands of nodes stays fast, and it must still refuse every change that breaks an invariant. Each case
/// breaks one invariant the way a faulty command would, through the writes the reducer makes, and the
/// commit's check (`validate(changesFrom:)`) must refuse it for the reason the full check names.
@MainActor
@Suite struct CommitCheckTests {
    enum Break: String, CaseIterable, Sendable {
        // A written node or archive entry breaks a rule of its own.
        case temporaryFolder, favoriteFolder, folderWithAddress, tabWithDisplayMode, webAppWithoutHome
        case nodeInAMissingSpace, parentIsATab, folderInsideItsOwnChild, restoredTabStillArchived
        case openTabArchived, archiveEntryWithoutProfile, archiveEntryInAnotherProfilesSpace
        // A written node leaves a gap or a repeat in its siblings' positions.
        case movedPastTheEnd, removedFromTheMiddle, addedOnAnotherTabsPosition
        // A space's selection or a split view no longer fits.
        case folderSelected, folderInASplitView
        // Untouched rows lose what they refer to.
        case spaceDeletedWithItsTabs, spaceMovedToAnotherProfile, profileDeletedWithItsFavorites
        case folderDeletedWithItsChildren, folderMovedToAnotherProfile, folderTurnedIntoATab
    }

    /// A library with each kind of row an invariant names: two profiles, a second space, nested folders,
    /// kept, temporary and favorite tabs, a web app, an archived tab and a split view.
    @MainActor
    struct Library {
        let state: BrowserState
        let personal: ProfileID, work: ProfileID
        let home: SpaceID, second: SpaceID, workSpace: SpaceID
        let folder: NodeID, inner: NodeID, first: NodeID, second1: NodeID, innerTab: NodeID, app: NodeID
        let temporary1: NodeID, temporary2: NodeID, secondTab: NodeID, favorite: NodeID, workFavorite: NodeID
        let archived: NodeID

        init(in dir: TempDirectory) throws {
            let store = try LoonStore(url: dir.database)
            personal = store.profile
            home = store.space
            second = SpaceID()
            work = ProfileID()
            workSpace = SpaceID()
            try store.perform(.createSpace(id: second, profileID: personal, name: "Second"))
            try store.perform(.createProfile(id: work, name: "Work", firstSpaceID: workSpace))
            folder = try store.folder("Folder")
            first = try store.openTab("first", in: .kept(personal), parent: folder)
            second1 = try store.openTab("second", in: .kept(personal), parent: folder)
            inner = try store.folder("Inner", parent: folder)
            innerTab = try store.openTab("inner", in: .kept(personal), parent: inner)
            app = NodeID()
            try store.perform(.addWebApp(id: app, url: page("app"), title: "App", at: Location(.kept(personal))))
            temporary1 = try store.openTab("temporary-1")
            temporary2 = try store.openTab("temporary-2")
            secondTab = try store.openTab("other-space", in: .temporary(second))
            archived = try store.openTab("archived", in: .temporary(second))
            try store.perform(.closeTab(archived))
            favorite = try store.openTab("favorite", in: .favorites(personal))
            workFavorite = try store.openTab("work-favorite", in: .favorites(work))
            try store.perform(.activate(temporary1))
            try store.perform(.setSplitView(home, SplitView(leading: temporary1, trailing: temporary2)))
            state = store.state
            store.close()
        }

        /// Breaks the state as `breaking` says and returns what the refusal must say.
        func apply(_ breaking: Break, to next: inout BrowserState) -> String {
            switch breaking {
            case .temporaryFolder:
                next.updateNode(secondTab) { $0.kind = .folder }
                return "temporary node \(secondTab) must be a root tab"
            case .favoriteFolder:
                next.updateNode(favorite) { $0.kind = .folder }
                return "favorite \(favorite) must be a root tab or app"
            case .folderWithAddress:
                next.updateNode(folder) { $0.url = page("folder") }
                return "folder \(folder) has URLs"
            case .tabWithDisplayMode:
                next.updateNode(first) { $0.displayMode = .tab }
                return "tab \(first) has a display mode"
            case .webAppWithoutHome:
                next.updateNode(app) { $0.homeURL = nil }
                return "web app \(app) incomplete"
            case .nodeInAMissingSpace:
                next.updateNode(secondTab) { $0.container = .temporary(SpaceID()) }
                return "node \(secondTab) container missing"
            case .parentIsATab:
                next.updateNode(second1) { $0.parentID = first }
                return "node \(second1) parent invalid"
            case .folderInsideItsOwnChild:
                next.updateNode(folder) { $0.parentID = inner }
                return "node \(folder) is in a cycle"
            case .restoredTabStillArchived:
                next.setNode(Node(id: archived, kind: .tab, container: .temporary(second), position: 1, title: "archived",
                                  url: page("archived"), createdAt: .now, lastActiveAt: .now), for: archived)
                return "node \(archived) is also archived"
            case .openTabArchived:
                next.setArchiveEntry(ArchiveEntry(id: first, profileID: personal, spaceID: home, url: page("first"),
                                                  title: "first", archivedAt: .now, reason: .closed), for: first)
                return "node \(first) is also archived"
            case .archiveEntryWithoutProfile:
                next.updateArchiveEntry(archived) { $0.profileID = ProfileID() }
                return "archive entry \(archived) has no profile"
            case .archiveEntryInAnotherProfilesSpace:
                next.updateArchiveEntry(archived) { $0.spaceID = workSpace }
                return "archive entry \(archived) space invalid"
            case .movedPastTheEnd:
                next.updateNode(second1) { $0.position = 7 }
                return "are not dense: [0, 2, 7]"
            case .removedFromTheMiddle:
                next.setNode(nil, for: first)
                return "are not dense: [1, 2]"
            case .addedOnAnotherTabsPosition:
                let id = NodeID()
                next.setNode(Node(id: id, kind: .tab, container: .temporary(home), position: 0, title: "added",
                                  url: page("added"), createdAt: .now, lastActiveAt: .now), for: id)
                return "are not dense: [0, 0, 1]"
            case .folderSelected:
                next.spaces[home]!.selectedNodeID = folder
                return "space \(home) selection invalid"
            case .folderInASplitView:
                next.splitViews[home] = SplitView(leading: temporary1, trailing: folder)
                return "split view of space \(home) invalid"
            case .spaceDeletedWithItsTabs:
                next.spaces[second] = nil
                return "node \(secondTab) container missing"
            case .spaceMovedToAnotherProfile:
                next.spaces[second]!.profileID = work
                return "archive entry \(archived) space invalid"
            case .profileDeletedWithItsFavorites:
                next.profiles[work] = nil
                next.spaces[workSpace] = nil
                return "node \(workFavorite) container missing"
            case .folderDeletedWithItsChildren:
                next.setNode(nil, for: inner)
                return "node \(innerTab) parent invalid"
            case .folderMovedToAnotherProfile:
                next.updateNode(inner) { node in
                    node.container = .kept(work)
                    node.parentID = nil
                    node.position = 0
                }
                return "node \(innerTab) parent invalid"
            case .folderTurnedIntoATab:
                next.updateNode(inner) { $0.kind = .tab }
                return "node \(innerTab) parent invalid"
            }
        }
    }

    @Test(arguments: Break.allCases)
    func aCommitIsRefusedWhenItBreaksAnInvariant(_ breaking: Break) throws {
        let dir = try TempDirectory()
        let library = try Library(in: dir)
        let old = library.state
        try old.validate()
        var next = old
        next.touched = BrowserState.Touched()
        let reason = library.apply(breaking, to: &next)

        do {
            try next.validate()
            Issue.record("the full check accepted \(breaking)")
        } catch {
            guard case .invalidState = error else { Issue.record("the full check threw \(error)"); return }
        }
        do {
            try next.validate(changesFrom: old)
            Issue.record("the commit's check accepted \(breaking)")
        } catch {
            guard case .invalidState(let refusal) = error else { Issue.record("the commit's check threw \(error)"); return }
            #expect(refusal.contains(reason), "refused for \(refusal)")
        }
    }
}
