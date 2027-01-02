// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The approved starter set for a library this build creates: six favorites in order, Home with an empty
/// Read later folder and Work with an empty Projects folder, each folder only in its space. Its three rules, from the
/// approved plan, are checked over every case up to a bound: it is never added to a library that is not new or not
/// empty; an import takes away only the starter items still unopened, unmoved and unrenamed; and Undo puts them back.
@MainActor @Suite struct StarterSetTests {
    static let workSettings = SpaceSettings(accent: RGBAColor(red: 0.8, green: 0.3, blue: 0.2),
                                            tint: RGBAColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 0))

    @Test func aNewLibraryGetsTheApprovedSetOnce() throws {
        let dir = try TempDirectory()
        let clock = TestClock()
        var store: LoonStore? = try LoonStore(url: dir.database, clock: { clock.now })
        let home = try #require(store?.state.selectedSpace)
        #expect(store?.starterSetDue == true)
        #expect(try store?.endStarterSetOffer(workSettings: Self.workSettings) != nil)

        let state = try #require(store?.state)
        let profile = home.profileID
        #expect(state.children(of: .favorites(profile)).map(\.title)
                    == ["Gmail", "Google Calendar", "Google Drive", "YouTube", "Spotify", "Wikipedia"])
        #expect(state.children(of: .favorites(profile)).map { $0.url?.host() }
                    == ["mail.google.com", "calendar.google.com", "drive.google.com", "www.youtube.com", "open.spotify.com",
                        "www.wikipedia.org"])
        let spaces = state.spaces(in: profile)
        #expect(spaces.map(\.name) == ["Home", "Work"])
        #expect(spaces.map(\.icon) == ["loon", "briefcase"])
        #expect(spaces[1].settings == Self.workSettings)
        let folders = state.children(of: .kept(profile))
        #expect(folders.map(\.title) == ["Read later", "Projects"])
        #expect(folders.allSatisfy { $0.kind == .folder && state.children(ofFolder: $0.id).isEmpty })
        #expect(folders.map { state.folderSpaces[$0.id] } == [home.id, spaces[1].id])
        #expect(state.sidebar.width == 250)
        #expect(state.selectedSpaceID == home.id)

        // Offered once: a second end, or the library opened again, adds nothing.
        #expect(try store?.endStarterSetOffer(workSettings: Self.workSettings) == nil)
        #expect(store?.state == state)
        store?.close()
        store = nil
        clock.advance(3600)
        let reopened = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(!reopened.starterSetDue)
        #expect(try reopened.endStarterSetOffer(workSettings: Self.workSettings) == nil)
        #expect(reopened.state == state)
        // Read back from the file, every item still counts as untouched.
        let removal = try #require(StarterSet.removal(of: reopened.starterSet, from: reopened.state))
        #expect(removal.items.count == 8)
        #expect(removal.space?.id == spaces[1].id.rawValue)
    }

    /// Rule: the starter set is never added to a library that is not new or not empty. Bounded check: every library kind
    /// (made by this build, or by an earlier one without the row) with every subset of six kinds of content, ended twice.
    @Test func neverAddedToALibraryThatIsNotNewOrNotEmpty() throws {
        enum Content: CaseIterable { case temporaryTab, keptTab, favorite, folder, secondSpace, secondProfile }
        for madeByThisBuild in [true, false] {
            for mask in 0..<(1 << Content.allCases.count) {
                let contents = Content.allCases.indices.filter { mask & (1 << $0) != 0 }.map { Content.allCases[$0] }
                let dir = try TempDirectory()
                var store: LoonStore? = try LoonStore(url: dir.database)
                let space = try #require(store?.state.selectedSpaceID)
                let profile = try #require(store?.state.selectedProfile.id)
                let page = URL(string: "https://example.com/")!
                for content in contents {
                    let command: Command = switch content {
                    case .temporaryTab: .openTab(url: page, at: Location(.temporary(space)))
                    case .keptTab: .openTab(url: page, at: Location(.kept(profile)))
                    case .favorite: .openTab(url: page, at: Location(.favorites(profile)))
                    case .folder: .createFolder(title: "Mine", at: Location(.kept(profile)))
                    case .secondSpace: .createSpace(profileID: profile, name: "Second")
                    case .secondProfile: .createProfile(name: "Second")
                    }
                    try store?.perform(command)
                }
                if !madeByThisBuild {
                    store?.close()
                    store = nil
                    do {
                        let raw = try RawDatabase(dir.database)
                        #expect(raw.execute("DELETE FROM meta WHERE key = 'starter_set'") == 0)
                    }
                    store = try LoonStore(url: dir.database)
                }
                let before = try #require(store?.state)
                let added = try store?.endStarterSetOffer(workSettings: Self.workSettings) != nil
                let expected = madeByThisBuild && (contents.isEmpty || contents == [.temporaryTab])
                let label = "made by this build: \(madeByThisBuild), contents: \(contents)"
                #expect(added == expected, "\(label)")
                #expect((store?.state != before) == expected, "\(label)")
                #expect(store?.starterSetDue == false, "\(label)")
                let after = try #require(store?.state)
                #expect(try store?.endStarterSetOffer(workSettings: Self.workSettings) == nil, "\(label)")
                #expect(store?.state == after, "\(label)")
            }
        }
    }

    // MARK: Imports

    /// A library holding only the starter set, its record, and the ids of its nine items.
    struct Starter {
        var state: BrowserState
        var record: StarterSet.Record
        var profile: ProfileID
        var home: SpaceID
        var work: SpaceID
        var folders: [NodeID]
        var favorites: [NodeID]
    }

    static let added = Date(timeIntervalSinceReferenceDate: 700_000_000)
    static let later = added.addingTimeInterval(60)

    static func starter() throws -> Starter {
        let initial = BrowserState.initial()
        let work = SpaceID(), folders = [NodeID(), NodeID()], favorites = StarterSet.favorites.map { _ in NodeID() }
        let commands = StarterSet.commands(for: initial, workSettings: workSettings, work: work, folders: (folders[0], folders[1]),
                                           favorites: favorites)
        let state = try initial.applying(commands, now: added).0
        let record = try #require(StarterSet.Record.of(work: work, items: folders + favorites, in: state))
        return Starter(state: state, record: record, profile: initial.selectedProfile.id, home: initial.selectedSpaceID,
                       work: work, folders: folders, favorites: favorites)
    }

    /// One of the three ways the bounded check touches each kind of starter item.
    static func touch(_ way: Int, favorite id: NodeID, in starter: Starter) -> [Command] {
        switch way {
        case 0: [.activate(id)]
        case 1: [.setCustomTitle(id, "Mine")]
        default: [.move([id], to: Location(.kept(starter.profile)))]
        }
    }

    static func touch(_ way: Int, folder id: NodeID, in starter: Starter) -> [Command] {
        switch way {
        case 0: [.renameFolder(id, title: "Mine")]
        case 1: [.openTab(url: URL(string: "https://example.com/inside")!, at: Location(.kept(starter.profile), parent: id))]
        default: [.setFolderExpanded(id, false)]
        }
    }

    static func touchWork(_ way: Int, in starter: Starter) -> [Command] {
        switch way {
        case 0: [.renameSpace(starter.work, name: "Job")]
        case 1: [.setSpaceIcon(starter.work, icon: "star")]
        default: [.openTab(url: URL(string: "https://example.com/work")!, at: Location(.temporary(starter.work)))]
        }
    }

    /// Rules: an import takes away only the starter items still unopened, unmoved and unrenamed, and its Undo puts them
    /// back as they were. Bounded check: every subset of the nine items (six favorites, two folders, Work) touched, each
    /// touched item in each of three ways in rotation, then an import that adds two favorites, a kept tab and a space.
    @Test func anImportTakesAwayOnlyUntouchedItemsAndUndoPutsThemBack() throws {
        let starter = try Self.starter()
        let items = starter.folders + starter.favorites
        var cases = 0
        for mask in 0..<(1 << 9) {
            for rotation in 0..<3 {
                let touched = Set((0..<9).filter { mask & (1 << $0) != 0 })
                var commands: [Command] = []
                for index in touched.sorted() {
                    let way = (index + rotation) % 3
                    switch index {
                    case 0, 1: commands += Self.touch(way, folder: starter.folders[index], in: starter)
                    case 2...7: commands += Self.touch(way, favorite: starter.favorites[index - 2], in: starter)
                    default: commands += Self.touchWork(way, in: starter)
                    }
                }
                let label = "touched \(touched.sorted()), rotation \(rotation)"
                let used = try starter.state.applying(commands, now: Self.later).0
                let removal = StarterSet.removal(of: starter.record, from: used)

                // Folders are items 0 and 1 and favorites 2 to 7; Work is 8 and goes only with Projects, kept to it.
                let expectedItems = Set((0..<8).filter { !touched.contains($0) }.map { items[$0].rawValue })
                let expectedSpace = !touched.contains(8) && !touched.contains(1)
                #expect(Set(removal?.items.map(\.id) ?? []) == expectedItems, "\(label)")
                #expect((removal?.space != nil) == expectedSpace, "\(label)")
                guard let removal else {
                    #expect(expectedItems.isEmpty && !expectedSpace, "\(label)")
                    continue
                }

                let a = NodeID(), b = NodeID(), c = NodeID(), arcSpace = SpaceID()
                let imported: [Command] = [
                    .openTab(id: a, url: URL(string: "https://arc.example/a")!, title: "A", at: Location(.favorites(starter.profile))),
                    .openTab(id: b, url: URL(string: "https://arc.example/b")!, title: "B", at: Location(.favorites(starter.profile))),
                    .openTab(id: c, url: URL(string: "https://arc.example/c")!, title: "C", at: Location(.kept(starter.profile))),
                    .createSpace(id: arcSpace, profileID: starter.profile, name: "From Arc"),
                ]
                let afterImport = try used.applying(removal.commands + imported, now: Self.later).0
                for id in items where expectedItems.contains(id.rawValue) {
                    #expect(afterImport.nodes[id] == nil, "\(label)")
                }
                for (index, id) in items.enumerated() where !expectedItems.contains(id.rawValue) {
                    #expect(afterImport.nodes[id] != nil, "\(label): touched item \(index) stays")
                }
                #expect((afterImport.spaces[starter.work] == nil) == expectedSpace, "\(label)")
                // The import adds after the starter favorites that stay.
                let favorites = afterImport.children(of: .favorites(starter.profile)).map(\.id)
                #expect(Array(favorites.suffix(2)) == [a, b], "\(label)")

                var undo = ArcSidebarImport.Undo(selectedSpaceID: used.selectedSpaceID)
                undo.nodes = [a, b, c]
                undo.spaces = [arcSpace]
                undo.starterSet = removal
                let undone = try afterImport.applying(undo.commands(for: afterImport), now: Self.later.addingTimeInterval(60)).0
                #expect(undone.nodes[a] == nil && undone.nodes[b] == nil && undone.nodes[c] == nil, "\(label)")
                #expect(undone.spaces[arcSpace] == nil, "\(label)")
                // Back as the library was before the import: every node in its place, every space, every folder's space.
                for node in used.nodes.values {
                    let back = undone.nodes[node.id]
                    #expect(back?.kind == node.kind && back?.container == node.container && back?.parentID == node.parentID
                                && back?.position == node.position && back?.title == node.title
                                && back?.customTitle == node.customTitle && back?.url == node.url && back?.homeURL == node.homeURL
                                && back?.isExpanded == node.isExpanded, "\(label): \(node.title)")
                }
                #expect(undone.nodes.count == used.nodes.count, "\(label)")
                #expect(undone.folderSpaces == used.folderSpaces, "\(label)")
                #expect(undone.spaces.mapValues { [$0.name, $0.icon, "\($0.position)", "\($0.settings)"] }
                            == used.spaces.mapValues { [$0.name, $0.icon, "\($0.position)", "\($0.settings)"] }, "\(label)")
                // And still untouched, so a later import takes the same items away again.
                #expect(StarterSet.removal(of: starter.record, from: undone) == removal, "\(label)")
                cases += 1
            }
        }
        // All but the two subsets that touch all eight items, where nothing goes: Work stays with its touched Projects.
        #expect(cases == 3 * 510)
    }

    /// The approved rule says unmoved: dragging YouTube to the front moves YouTube only; the others keep their order.
    @Test func reorderingAFavoriteMovesOnlyThatFavorite() throws {
        let starter = try Self.starter()
        let youTube = starter.favorites[3]
        let used = try starter.state.applying([.move([youTube], to: Location(.favorites(starter.profile), index: 0))],
                                              now: Self.later).0
        let removal = try #require(StarterSet.removal(of: starter.record, from: used))
        #expect(Set(removal.items.map(\.id)) == Set((starter.folders + starter.favorites).filter { $0 != youTube }.map(\.rawValue)))

        // Two swapped favorites: either could be the one dragged, so both stay.
        let swapped = try starter.state.applying([.move([starter.favorites[1]], to: Location(.favorites(starter.profile), index: 0))],
                                                 now: Self.later).0
        let kept = Set(starter.favorites[0...1].map(\.rawValue))
        #expect(Set(try #require(StarterSet.removal(of: starter.record, from: swapped)).items.map(\.id)).isDisjoint(with: kept))
    }
}
