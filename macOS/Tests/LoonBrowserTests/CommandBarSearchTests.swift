// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import LoonCore
import XCTest
@testable import LoonBrowser

/// What the launcher lists and in which order (`CommandBarSearch`), on a small library with known times.
/// Intent: the launcher is a grouped list that puts recent tabs first with nothing typed, and with text
/// typed the top hit, the typed text's row, then groups of at most four ranked by word-prefix and recency
/// (docs/command-bar.md, "With nothing typed" and "Typed").
final class CommandBarSearchTests: XCTestCase {
    let profile = ProfileID(), home = SpaceID(), work = SpaceID(), studio = SpaceID()
    let birds = NodeID(), tides = NodeID(), weather = NodeID(), budget = NodeID(), standup = NodeID()
    let research = NodeID(), reading = NodeID(), calendar = NodeID(), mail = NodeID(), blank = NodeID()
    let elsewhere = NodeID()
    /// Noon on a fixed day; each tab was last active a whole number of minutes before it.
    let noon = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func minutesAgo(_ minutes: Double) -> Date { noon.addingTimeInterval(-minutes * 60) }

    /// Home: three open tabs and a folder with a kept tab, plus a kept calendar. Work: two open tabs. Studio:
    /// nothing. A favorite, a blank tab, and another profile's tab. Each was last active at its own minute:
    /// birds 0, budget 1, standup 2, tides 3, reading 4, weather 5, mail 6, calendar 7 minutes before noon.
    func library() throws -> BrowserState {
        var state = BrowserState.initial(profileID: profile, spaceID: home, spaceName: "Home")
        func apply(_ commands: [Command], minutes: Double) throws {
            state = try state.applying(commands, now: minutesAgo(minutes)).0
        }
        let other = ProfileID(), otherSpace = SpaceID()
        try apply([
            .createSpace(id: work, profileID: profile, name: "Work"),
            .createSpace(id: studio, profileID: profile, name: "Studio"),
            .createFolder(id: research, title: "Research", at: Location(.kept(home))),
            .createProfile(id: other, name: "Guest", firstSpaceID: otherSpace, firstSpaceName: "Elsewhere"),
            .openTab(id: elsewhere, url: URL(string: "https://tides.example/guest")!, title: "Tide tables for guests",
                     at: Location(.temporary(otherSpace))),
            .openTab(id: blank, url: URL(string: "about:blank")!, at: Location(.temporary(home))),
        ], minutes: 60)
        try apply([.openTab(id: calendar, url: URL(string: "https://calendar.example/week")!, title: "Team calendar",
                            at: Location(.kept(home)))], minutes: 7)
        try apply([.openTab(id: mail, url: URL(string: "https://mail.example/inbox")!, title: "Mail",
                            at: Location(.favorites(profile)))], minutes: 6)
        try apply([.openTab(id: weather, url: URL(string: "https://weather.example/forecast/inverness-ca")!,
                            title: "Weather – Inverness", at: Location(.temporary(home)))], minutes: 5)
        try apply([.openTab(id: reading, url: URL(string: "https://readlater.example/list")!, title: "Reading list",
                            at: Location(.kept(home), parent: research))], minutes: 4)
        try apply([.openTab(id: tides, url: URL(string: "https://tides.example/stations/9415020")!,
                            title: "Tide tables – Point Reyes", at: Location(.temporary(home)))], minutes: 3)
        try apply([.openTab(id: standup, url: URL(string: "https://docs.example/standup")!, title: "Standup notes",
                            at: Location(.temporary(work)))], minutes: 2)
        try apply([.openTab(id: budget, url: URL(string: "https://sheets.example/trip")!, title: "Trip budget",
                            at: Location(.temporary(work)))], minutes: 1)
        try apply([.openTab(id: birds, url: URL(string: "https://fieldguide.example/coastal-birds")!,
                            title: "Coastal birds of the Pacific shore", at: Location(.temporary(home)))], minutes: 0)
        return state
    }

    let everyCommand = LauncherCommand.allCases

    func empty(_ state: BrowserState, order: CommandBarSearch.EmptyOrder, shown: NodeID? = nil,
               commands: [LauncherCommand]? = nil) -> [CommandBarSection] {
        CommandBarSearch.emptySections(in: state, profile: profile, currentSpace: home, shown: shown,
                                       commands: commands ?? everyCommand, order: order)
    }

    /// The typed list over the whole library; `site` names a visited site completed in the field.
    func typed(_ state: BrowserState, _ query: String, site: String? = nil, shown: NodeID? = nil) -> [CommandBarSection] {
        let entries = CommandBarSearch.entries(in: state, profile: profile, currentSpace: home, commands: everyCommand)
        let visit = site.map { SiteVisit(site: $0, visitCount: 1, typedCount: 0, lastVisit: noon) }
        let row = visit.flatMap { SiteMemory.completion(for: query, among: [$0]) }.map(CommandBarSearch.siteEntry(for:))
        return CommandBarSearch.typedSections(entries, query: query, site: row,
                                              action: CommandBarSearch.action(for: query, input: AddressInput()), shown: shown) { entry in
            guard let site, case .node(let id) = entry.target else { return false }
            return SiteMemory.site(of: state.nodes[id]?.url) == site
        }
    }

    /// Each group as its heading and its rows' titles, the way the list reads top to bottom.
    func outline(_ sections: [CommandBarSection]) -> [String] {
        sections.map { "\($0.title ?? "-"): \($0.entries.map(\.rowTitle).joined(separator: " | "))" }
    }

    // MARK: Nothing typed

    func testTheRecentOrderListsRecentTabsThenOtherSpacesThenThreeActions() throws {
        let sections = empty(try library(), order: .recent, shown: birds)
        XCTAssertEqual(outline(sections), [
            "Recent tabs: Trip budget | Standup notes | Tide tables – Point Reyes | Reading list | Weather – Inverness",
            "Spaces: Work | Studio",
            "Actions: New Space | Reopen Closed Tab | Open in Split View",
        ], "the five newest open or kept tabs of every space without the shown one, the other spaces, three actions")
        XCTAssertEqual(sections[0].entries.map(\.detail), ["Work", "Work", "Home", "Home · kept", "Home"],
                       "a recent tab says its space, and that it is kept")
    }

    func testTheRecentOrderLeavesOutWhatCannotActAndEmptyGroups() throws {
        var state = BrowserState.initial(profileID: profile, spaceID: home, spaceName: "Home")
        state = try state.applying([.openTab(id: birds, url: URL(string: "https://fieldguide.example/coastal-birds")!,
                                             title: "Coastal birds of the Pacific shore", at: Location(.temporary(home)))], now: noon).0
        let commands = everyCommand.filter { $0 != .reopenClosedTab }
        XCTAssertEqual(outline(empty(state, order: .recent, shown: birds, commands: commands)),
                       ["Actions: New Space | Open in Split View"],
                       "no other tab, no other space and nothing to reopen: only the actions that can act")
    }

    func testRecentTabsLeaveOutFavoritesBlankTabsAndAnotherProfile() throws {
        let recent = CommandBarSearch.recentTabs(in: try library(), profile: profile, currentSpace: home, shown: nil)
        XCTAssertEqual(recent.map(\.title), ["Coastal birds of the Pacific shore", "Trip budget", "Standup notes",
                                             "Tide tables – Point Reyes", "Reading list"],
                       "with no tab shown the newest five, the shown-tab rule aside")
        let all = Set(recent.map(\.target))
        XCTAssertFalse(all.contains(.node(mail)), "a favorite belongs to no space")
        XCTAssertFalse(all.contains(.node(blank)))
        XCTAssertFalse(all.contains(.node(elsewhere)))
    }

    func testTabsActiveAtTheSameMomentAreListedByTitle() throws {
        var state = BrowserState.initial(profileID: profile, spaceID: home, spaceName: "Home")
        // One command batch stamps all three with the same moment, as restoring a window does.
        state = try state.applying([
            .openTab(id: weather, url: URL(string: "https://weather.example/forecast/inverness-ca")!, title: "Weather – Inverness",
                     at: Location(.temporary(home))),
            .openTab(id: birds, url: URL(string: "https://fieldguide.example/coastal-birds")!,
                     title: "Coastal birds of the Pacific shore", at: Location(.temporary(home))),
            .openTab(id: tides, url: URL(string: "https://tides.example/stations/9415020")!, title: "Tide tables – Point Reyes",
                     at: Location(.temporary(home))),
        ], now: noon).0
        XCTAssertEqual(CommandBarSearch.recentTabs(in: state, profile: profile, currentSpace: home, shown: nil).map(\.title),
                       ["Coastal birds of the Pacific shore", "Tide tables – Point Reyes", "Weather – Inverness"])
        // Typed, equally recent matches of one tier keep the order the sidebar lists them in.
        let inSidebarOrder = state.children(of: .temporary(home)).map(\.title)
        XCTAssertEqual(Set(inSidebarOrder).count, 3)
        XCTAssertEqual(typed(state, "example").flatMap(\.entries).filter { $0.kind == .tab }.map(\.title), inSidebarOrder)
    }

    func testTheCommandsOrderListsEverySpaceThenEveryAction() throws {
        let sections = empty(try library(), order: .commands, shown: birds)
        XCTAssertEqual(sections.map(\.title), ["Spaces", "Actions"])
        XCTAssertEqual(sections[0].entries.map(\.title), ["Home", "Work", "Studio"], "the current space too")
        XCTAssertEqual(sections[1].entries.map(\.title), everyCommand.map(\.title))
    }

    // MARK: Typed

    func testTypedListsTheTopHitThenTheSearchRowThenTheGroupsInOrder() throws {
        XCTAssertEqual(outline(typed(try library(), "wo")), [
            "Top hit: Work | Search the web for “wo”",
        ], "one match: the space, then the typed text's row")
        // "st" starts Standup notes and Studio; Coastal, Reading list and Customize Space contain it; the tide
        // and weather addresses (stations, forecast) and the keywords of Reopen Closed Tab (restore) and
        // Library (history) hold it.
        XCTAssertEqual(outline(typed(try library(), "st")), [
            "Top hit: Standup notes | Search the web for “st”",
            "Tabs: Coastal birds of the Pacific shore | Tide tables – Point Reyes | Weather – Inverness",
            "Kept and favorites: Reading list",
            "Spaces: Studio",
            "Actions: Customize Space | Reopen Closed Tab | Library",
        ], "the top hit, the search row second, then Tabs, Kept and favorites, Spaces and Actions")
    }

    func testAGroupListsAtMostFourAndLeavesTheRestToTyping() throws {
        let actions = try XCTUnwrap(typed(try library(), "e").last)
        XCTAssertEqual(actions.title, "Actions")
        XCTAssertEqual(actions.entries.count, 4, "\(everyCommand.count) commands have an e in their title or keywords")
    }

    func testWordPrefixComesBeforeContainsBeforeAddressOnlyThenTheNewest() throws {
        // "re" starts Reading list (4 minutes ago), Research (an hour ago) and Reopen Closed Tab; it starts a
        // later word of Point Reyes; the Pacific shore, Capture Page and Share only contain it; the weather address
        // (forecast) and the keywords of New Space (create), File Library (screenshots), Copy Link as Markdown
        // (address), Customize Space (preferences) and About Loon (credits) hold it.
        XCTAssertEqual(outline(typed(try library(), "re")), [
            "Top hit: Reading list | Search the web for “re”",
            "Tabs: Tide tables – Point Reyes | Coastal birds of the Pacific shore | Weather – Inverness",
            "Kept and favorites: Research",
            "Actions: Reopen Closed Tab | Capture Page | Share | New Space",
        ], "a word starting with the text wins over a newer tab that only contains it, and that over an address")
        // "example" is in every address and no title: all address-only, so the newest first.
        XCTAssertEqual(outline(typed(try library(), "example")), [
            "Top hit: Coastal birds of the Pacific shore | Search the web for “example”",
            "Tabs: Trip budget | Standup notes | Tide tables – Point Reyes | Weather – Inverness",
            "Kept and favorites: Reading list | Mail | Team calendar",
        ])
    }

    func testTheShownTabRanksAfterTheOthersOfItsTier() throws {
        XCTAssertEqual(outline(typed(try library(), "example", shown: birds)), [
            "Top hit: Trip budget | Search the web for “example”",
            "Tabs: Standup notes | Tide tables – Point Reyes | Weather – Inverness | Coastal birds of the Pacific shore",
            "Kept and favorites: Reading list | Mail | Team calendar",
        ], "the tab on screen is the newest and the one nobody is looking for")
    }

    func testAnOpenTabOnTheVisitedSiteIsTheTopHitWithTheSiteNext() throws {
        XCTAssertEqual(outline(typed(try library(), "tid", site: "https://tides.example")), [
            "Top hit: Tide tables – Point Reyes | tides.example | Search the web for “tid”",
        ], "the open tab on the completed site, the site's row next, then the search row")
    }

    func testTheVisitedSiteIsTheTopHitWithNoOpenTabOnIt() throws {
        // The reading list is on its site but kept, not an open tab, and stays in its group.
        XCTAssertEqual(outline(typed(try library(), "read", site: "https://readlater.example")), [
            "Top hit: readlater.example | Search the web for “read”",
            "Kept and favorites: Reading list",
        ])
        XCTAssertEqual(outline(typed(try library(), "tid", site: "https://tides.example", shown: tides)), [
            "Top hit: tides.example | Search the web for “tid”",
            "Tabs: Tide tables – Point Reyes",
        ], "the tab the window shows does not take the top from its site")
    }

    func testTextThatMatchesNothingListsOnlyItsOwnRowWithoutAHeading() throws {
        XCTAssertEqual(outline(typed(try library(), "zzzzqq")), ["-: Search the web for “zzzzqq”"])
        XCTAssertEqual(outline(typed(try library(), "nowhere.example/path")), ["-: Open nowhere.example/path"])
        XCTAssertEqual(outline(typed(try library(), "http://")), ["-: Search the web for “http://”"],
                       "a bare scheme has no word to search for")
    }

    // MARK: Shortcuts

    /// Intent: the launcher shows New Folder with the key the menu bar gives it, not ⌥⌘N, which opens a little
    /// window (docs/command-bar.md, "Commands"). The key is read from the menu item, so the two cannot drift again.
    @MainActor
    func testNewFolderShowsTheShortcutItsMenuItemHas() throws {
        // Building the menu bar sets the application's Window and Help menus, so it needs the shared application,
        // kept from ever showing in the Dock.
        NSApplication.shared.setActivationPolicy(.prohibited)
        let item = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "New Folder"))
        // Apple's order for modifier symbols in a menu: Control, Option, Shift, Command.
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let menuKey = symbols.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined()
            + item.keyEquivalent.uppercased()
        XCTAssertEqual(CommandBarSearch.entry(for: .newFolder).address, menuKey)
    }
}
