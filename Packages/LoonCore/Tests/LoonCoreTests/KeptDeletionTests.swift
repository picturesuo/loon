// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The ask these answer: deleting a kept tab, or a folder with kept tabs, asks nothing, leaves the tabs in the archive,
/// and Undo puts everything back. Both rules are checked on every kept tree up to a size, deleting each of its rows.
@MainActor
@Suite struct KeptDeletionTests {
    /// A tab (nil) or a folder with what it holds.
    private indirect enum Shape { case tab, folder([Shape]) }

    /// Every list of rows made of exactly `count` tabs and folders.
    private static func lists(_ count: Int) -> [[Shape]] {
        guard count > 0 else { return [[]] }
        return (1...count).flatMap { size -> [[Shape]] in
            let firsts = lists(size - 1).map { Shape.folder($0) } + (size == 1 ? [.tab] : [])
            return firsts.flatMap { first in lists(count - size).map { [first] + $0 } }
        }
    }

    /// What a person sees and keeps of a row.
    private struct Row: Equatable {
        var id: NodeID, kind: NodeKind, parent: NodeID?, position: Int, name: String?, home: URL?, isExpanded: Bool, space: SpaceID?
    }

    private let store: LoonStore
    private let kept: Container
    /// The one space that shows some of the folders.
    private let trips = SpaceID()
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    init() throws {
        store = try LoonStore.inMemory()
        kept = .kept(store.profile)
    }

    private func rows(_ state: BrowserState) -> [Row] {
        state.children(of: kept).flatMap { state.subtree(of: $0.id) }.map {
            Row(id: $0.id, kind: $0.kind, parent: $0.parentID, position: $0.position,
                name: $0.kind == .folder ? $0.title : $0.customTitle, home: $0.homeURL, isExpanded: $0.isExpanded,
                space: state.folderSpaces[$0.id])
        }
    }

    /// The library with these kept rows. Every other tab has a name of its own and shows a page away from its home;
    /// every other folder is closed and, outside other folders, kept to one space.
    private func library(_ shapes: [Shape]) throws -> BrowserState {
        var commands: [Command] = [.createSpace(id: trips, profileID: store.profile, name: "Trips")], tabs = 0, folders = 0
        func add(_ shapes: [Shape], in parent: NodeID?) {
            for shape in shapes {
                let id = NodeID()
                switch shape {
                case .tab:
                    tabs += 1
                    commands.append(.openTab(id: id, url: page("home-\(tabs)"), title: "Home \(tabs)", at: Location(kept, parent: parent)))
                    if tabs % 2 == 1 {
                        commands.append(.setCustomTitle(id, "My name \(tabs)"))
                        commands.append(.updatePage(id, url: page("away-\(tabs)"), title: "Away \(tabs)"))
                    }
                case .folder(let children):
                    folders += 1
                    commands.append(.createFolder(id: id, title: "Folder \(folders)", at: Location(kept, parent: parent)))
                    if folders % 2 == 1 {
                        commands.append(.setFolderExpanded(id, false))
                        if parent == nil { commands.append(.setFolderSpace(id, trips)) }
                    }
                    add(children, in: id)
                }
            }
        }
        add(shapes, in: nil)
        return try store.state.applying(commands, now: now).0
    }

    /// Deletes a row as the shell does, without consent to lose anything.
    private func delete(_ id: NodeID, in state: BrowserState) throws -> (deletion: KeptDeletion, state: BrowserState) {
        let deletion = try #require(KeptDeletion(of: id, in: state))
        let resets = deletion.tabs.compactMap { tab -> Command? in
            guard let node = state.nodes[tab], let home = node.homeURL, node.url != home else { return nil }
            return .updatePage(tab, url: home, title: "Home")
        }
        let commands = deletion.commands(homeResets: resets, into: store.space, discardKeptItems: false)
        return (deletion, try state.applying(commands, now: now).0)
    }

    @Test func deletingAnyRowArchivesItsTabsAtTheirHomePagesAndUndoPutsEveryRowBack() throws {
        var cases = 0
        for shapes in (1...5).flatMap(Self.lists) {
            let before = try library(shapes)
            for row in rows(before) {
                let gone = before.subtree(of: row.id)
                let (deletion, after) = try delete(row.id, in: before)
                #expect(rows(after).map(\.id) == rows(before).map(\.id).filter { id in !gone.contains { $0.id == id } })
                #expect(after.children(of: .temporary(store.space)).isEmpty)
                let tabs = gone.filter { $0.kind == .tab }
                #expect(after.archive.mapValues(\.url) == Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0.homeURL) }))

                let undone = try after.applying(deletion.undo(in: after), now: now).0
                if tabs.isEmpty {
                    #expect(undone == after, "a folder without tabs leaves nothing in the archive to put back")
                } else {
                    #expect(rows(undone) == rows(before))
                    #expect(undone.archive.isEmpty)
                }
                cases += 1
            }
        }
        #expect(cases == 2_410)
    }

    @Test func undoAfterAnyOtherChangePutsBackEveryTabStillInTheArchive() throws {
        for shapes in (1...4).flatMap(Self.lists) {
            let before = try library(shapes)
            for row in rows(before) {
                let (deletion, after) = try delete(row.id, in: before)
                let changes: [Command] = rows(after).map { .deleteNode($0.id, discardKeptItems: true) }
                    + deletion.tabs.flatMap { [.restoreArchived($0), .deleteArchived([$0])] } + [.deleteSpace(trips)]
                for change in changes {
                    let changed = try after.applying([change], now: now).0
                    let undone = try changed.applying(deletion.undo(in: changed), now: now).0
                    let kept = Set(rows(undone).map(\.id))
                    #expect(changed.archive.keys.allSatisfy(kept.contains))
                    #expect(undone.archive.isEmpty)
                    #expect(kept.isSuperset(of: rows(changed).map(\.id)), "what the change left stays")
                }
            }
        }
    }

    @Test func aTabRestoredSinceAndArchivedForBeingIdleStaysThere() throws {
        let before = try library([.folder([.tab, .tab])])
        let folder = try #require(rows(before).first?.id)
        let (deletion, after) = try delete(folder, in: before)
        let later = now.addingTimeInterval(SpaceSettings.defaultArchiveAfter + 1)
        let idle = try after.applying([.restoreArchived(deletion.tabs[0])], now: now).0.applying([.archiveIdleTabs(keeping: [])], now: later).0
        let undone = try idle.applying(deletion.undo(in: idle), now: later).0
        #expect(rows(undone).map(\.id) == [folder, deletion.tabs[1]])
        #expect(Set(undone.archive.keys) == [deletion.tabs[0]])
    }
}
