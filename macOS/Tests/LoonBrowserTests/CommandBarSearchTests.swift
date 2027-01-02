// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import LoonCore
import LoonCoreTestSupport
import XCTest
@testable import LoonBrowser

/// What the launcher lists and in which order (`CommandBarSearch`), on a small library with known times.
/// Intent: as in Arc's ⌘T bar (the approved plan to match it, with its "up to five recent tabs" answer), the
/// launcher lists at most five rows with no headings: with nothing typed the five most recent tabs and nothing
/// else; with text typed the top hit, the typed text's row, then the best other matches ranked by word-prefix
/// and recency (docs/command-bar.md, "With nothing typed" and "Typed").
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
            .createFolder(id: research, title: "Research", at: Location(.kept(profile))),
            .createProfile(id: other, name: "Guest", firstSpaceID: otherSpace, firstSpaceName: "Elsewhere"),
            .openTab(id: elsewhere, url: URL(string: "https://tides.example/guest")!, title: "Tide tables for guests",
                     at: Location(.temporary(otherSpace))),
            .openTab(id: blank, url: URL(string: "about:blank")!, at: Location(.temporary(home))),
        ], minutes: 60)
        try apply([.openTab(id: calendar, url: URL(string: "https://calendar.example/week")!, title: "Team calendar",
                            at: Location(.kept(profile)))], minutes: 7)
        try apply([.openTab(id: mail, url: URL(string: "https://mail.example/inbox")!, title: "Mail",
                            at: Location(.favorites(profile)))], minutes: 6)
        try apply([.openTab(id: weather, url: URL(string: "https://weather.example/forecast/inverness-ca")!,
                            title: "Weather – Inverness", at: Location(.temporary(home)))], minutes: 5)
        try apply([.openTab(id: reading, url: URL(string: "https://readlater.example/list")!, title: "Reading list",
                            at: Location(.kept(profile), parent: research))], minutes: 4)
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

    /// The typed list over the whole library; `site` names a visited site completed in the field and `suggested` the
    /// engine's answer.
    func typed(_ state: BrowserState, _ query: String, site: String? = nil, shown: NodeID? = nil,
               suggested: [String] = []) -> [CommandBarEntry] {
        let entries = CommandBarSearch.entries(in: state, profile: profile, currentSpace: home, commands: everyCommand)
        let visit = site.map { SiteVisit(site: $0, visitCount: 1, typedCount: 0, lastVisit: noon) }
        let row = visit.flatMap { SiteMemory.completion(for: query, among: [$0]) }.map(CommandBarSearch.siteEntry(for:))
        return CommandBarSearch.typedRows(entries, query: query, site: row,
                                          action: CommandBarSearch.action(for: query, input: AddressInput()),
                                          suggestions: CommandBarSearch.suggestionEntries(suggested, query: query), shown: shown) { entry in
            guard let site, case .node(let id) = entry.target else { return false }
            return SiteMemory.site(of: state.nodes[id]?.url) == site
        }
    }

    /// The rows' titles, the way the list reads top to bottom.
    func titles(_ rows: [CommandBarEntry]) -> [String] { rows.map(\.rowTitle) }

    // MARK: Nothing typed

    func testNothingTypedListsTheFiveNewestTabsAndNothingElse() throws {
        let recent = CommandBarSearch.recentTabs(in: try library(), profile: profile, currentSpace: home, shown: birds)
        XCTAssertEqual(titles(recent), ["Trip budget", "Standup notes", "Tide tables – Point Reyes", "Reading list",
                                        "Weather – Inverness"],
                       "the five newest open or kept tabs of every space without the shown one; no space or action")
        XCTAssertEqual(recent.map(\.detail), ["Work", "Work", "Home", "Kept tab", "Home"],
                       "a recent tab says its space, or that it is kept, which is in every space")
    }

    func testNothingTypedWithNoOtherTabListsNothing() throws {
        var state = BrowserState.initial(profileID: profile, spaceID: home, spaceName: "Home")
        state = try state.applying([.openTab(id: birds, url: URL(string: "https://fieldguide.example/coastal-birds")!,
                                             title: "Coastal birds of the Pacific shore", at: Location(.temporary(home)))], now: noon).0
        XCTAssertEqual(CommandBarSearch.recentTabs(in: state, profile: profile, currentSpace: home, shown: birds), [],
                       "the shown tab is the only one, and the actions are found by typing")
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
        XCTAssertEqual(typed(state, "example").filter { $0.kind == .tab }.map(\.title), inSidebarOrder)
    }

    // MARK: Typed

    func testTypedListsTheTopHitThenTheSearchRowThenTheBestMatches() throws {
        XCTAssertEqual(titles(typed(try library(), "wo")), ["Work", "Search the web for “wo”"],
                       "one match: the space, then the typed text's row")
        // "st" starts Standup notes, open in Work, and Studio; Coastal and Reading list contain it; the tide and
        // weather addresses (stations, forecast) hold it. Five rows: the best of them, whatever their kind.
        XCTAssertEqual(titles(typed(try library(), "st")), [
            "Studio", "Search the web for “st”", "Standup notes", "Coastal birds of the Pacific shore", "Reading list",
        ], "the top hit, here the space as the tab is in another space, the search row second, then the best matches")
    }

    func testTheListHasAtMostFiveRows() throws {
        let rows = typed(try library(), "e")
        XCTAssertEqual(rows.count, 5, "\(everyCommand.count) commands and most tabs have an e in them")
        XCTAssertEqual(rows[1].rowTitle, "Search the web for “e”")
    }

    func testWordPrefixComesBeforeContainsBeforeAddressOnlyThenTheNewest() throws {
        // "re" starts Reading list (4 minutes ago), Research (an hour ago), Reopen Closed Tab and Remove from Split
        // View (no time of their own); it starts a later word of Point Reyes, sixth and so past the five rows; the
        // Pacific shore only contains it.
        XCTAssertEqual(titles(typed(try library(), "re")), [
            "Reading list", "Search the web for “re”", "Research", "Reopen Closed Tab", "Remove from Split View",
        ], "a word starting with the text wins over a newer tab that only contains it")
        // "example" is in every address and no title: all address-only, so the newest first.
        XCTAssertEqual(titles(typed(try library(), "example")), [
            "Coastal birds of the Pacific shore", "Search the web for “example”", "Trip budget", "Standup notes",
            "Tide tables – Point Reyes",
        ])
    }

    func testTheShownTabRanksAfterTheOthersOfItsTier() throws {
        // Trip budget and Standup notes are newer but in Work, so the newest match in Home takes the top.
        XCTAssertEqual(titles(typed(try library(), "example", shown: birds)), [
            "Tide tables – Point Reyes", "Search the web for “example”", "Trip budget", "Standup notes", "Reading list",
        ], "the tab on screen is the newest and the one nobody is looking for")
    }

    /// Intent: the owner's "i dont want you to be able to search and transfer as the main thing into a tab already
    /// open in another space that shouldnt be the default go to". A tab open in another space is
    /// listed below the typed text's row, never chosen first, and a match in the window's space still is.
    func testAMatchInAnotherSpaceNeverTakesTheTop() throws {
        let state = try library()
        XCTAssertEqual(titles(typed(state, "standup")), ["Search the web for “standup”", "Standup notes"],
                       "an open tab of Work: the search row leads, the tab one arrow down")
        XCTAssertEqual(titles(typed(state, "trip")), ["Search the web for “trip”", "Trip budget"])
        XCTAssertEqual(titles(typed(state, "tide")), ["Tide tables – Point Reyes", "Search the web for “tide”"],
                       "a tab of the window's space still leads")
        XCTAssertEqual(titles(typed(state, "sheets", site: "https://sheets.example")),
                       ["sheets.example", "Search the web for “sheets”", "Trip budget"],
                       "an open tab of another space on the completed site leaves the top to the site")
    }

    /// Intent: the owner's "folders follow you like bookmarks, but every space shows the same ones". A kept tab or
    /// folder is in the window's space whichever that is, so it leads and says no space.
    func testKeptItemsLeadInEverySpace() throws {
        let state = try library()
        for space in [home, work, studio] {
            let entries = CommandBarSearch.entries(in: state, profile: profile, currentSpace: space)
            for (query, title, detail) in [("reading", "Reading list", "Kept tab · Research"), ("team", "Team calendar", "Kept tab"),
                                           ("research", "Research", "Folder")] {
                let rows = CommandBarSearch.typedRows(entries, query: query, site: nil,
                                                      action: CommandBarSearch.action(for: query, input: AddressInput())) { _ in false }
                XCTAssertEqual(rows.first?.title, title)
                XCTAssertEqual(rows.first?.detail, detail)
            }
        }
    }

    /// Intent: the engine's suggestions follow the search row as in Arc's bar, and the best matches keep two rows so
    /// a tab elsewhere is still listed. The answer is Google's recorded one for "hello".
    func testSuggestionsFollowTheSearchRowAndLeaveRoomForTheBestMatches() throws {
        let google = SearchSuggestions.parse(Data(SearchSuggestionsTests.googleHello.utf8))
        var state = try library()
        let hello = NodeID(), helloAgain = NodeID()
        XCTAssertEqual(titles(typed(state, "hello", suggested: google)), [
            "Search the web for “hello”", "hello fresh", "hello kitty", "hello pizza", "hellomillions",
        ], "nothing matches: four suggestions, without the one that only repeats the typed text")
        state = try state.applying([.openTab(id: hello, url: URL(string: "https://www.google.com/search?q=hello")!,
                                             title: "hello - Google Search", at: Location(.temporary(work)))], now: noon).0
        XCTAssertEqual(titles(typed(state, "hello", suggested: google)), [
            "Search the web for “hello”", "hello fresh", "hello kitty", "hello pizza", "hello - Google Search",
        ], "the case in the owner's picture: the tab in Work is not chosen and stays in the list")
        state = try state.applying([.openTab(id: helloAgain, url: URL(string: "https://hello.example/")!,
                                             title: "Hello there", at: Location(.temporary(studio)))], now: noon).0
        XCTAssertEqual(titles(typed(state, "hello", suggested: google)), [
            "Search the web for “hello”", "hello fresh", "hello kitty", "hello - Google Search", "Hello there",
        ], "two matches keep two rows")
        XCTAssertEqual(titles(typed(state, "hello")), [
            "Search the web for “hello”", "hello - Google Search", "Hello there",
        ], "with no answer from the engine, the matches alone")
    }

    func testAnOpenTabOnTheVisitedSiteIsTheTopHitWithTheSiteNext() throws {
        XCTAssertEqual(titles(typed(try library(), "tid", site: "https://tides.example")), [
            "Tide tables – Point Reyes", "tides.example", "Search the web for “tid”",
        ], "the open tab on the completed site, the site's row next, then the search row")
    }

    func testTheVisitedSiteIsTheTopHitWithNoOpenTabOnIt() throws {
        // The reading list is on its site but kept, not an open tab, and follows the search row.
        XCTAssertEqual(titles(typed(try library(), "read", site: "https://readlater.example")), [
            "readlater.example", "Search the web for “read”", "Reading list",
        ])
        XCTAssertEqual(titles(typed(try library(), "tid", site: "https://tides.example", shown: tides)), [
            "tides.example", "Search the web for “tid”", "Tide tables – Point Reyes",
        ], "the tab the window shows does not take the top from its site")
    }

    func testACommandIsFoundOnlyByTheStartsOfItsWords() throws {
        XCTAssertEqual(titles(typed(try library(), "loc")), ["Search the web for “loc”"],
                       "not Privacy Settings through its keyword blocking, so Return searches")
        XCTAssertEqual(titles(typed(try library(), "ark")), ["Search the web for “ark”"], "not Copy Link as Markdown")
        XCTAssertEqual(titles(typed(try library(), "mark"))[0], "Copy Link as Markdown", "a word of the title starts so")
        XCTAssertEqual(titles(typed(try library(), "block"))[0], "Privacy Settings", "and so does a keyword")
        XCTAssertEqual(titles(typed(try library(), "sett"))[0], "Settings")
    }

    func testTextThatMatchesNothingListsOnlyItsOwnRow() throws {
        XCTAssertEqual(titles(typed(try library(), "zzzzqq")), ["Search the web for “zzzzqq”"])
        XCTAssertEqual(titles(typed(try library(), "nowhere.example/path")), ["Open nowhere.example/path"])
        XCTAssertEqual(titles(typed(try library(), "http://")), ["Search the web for “http://”"],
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

    /// Intent: "Make a 10,000-item library as quick as a small one" (fix 4 of the owner's smoothness review). The launcher
    /// searches ASCII text byte by byte. Rule: for every row's folded title and address and every word typed, it finds
    /// a word exactly where Foundation's `contains` does: each start and end of every word of the library, in either case, and
    /// text where one character has two spellings, which only Foundation's comparison treats as equal.
    func testTheLaunchersTextSearchFindsWhatFoundationFinds() throws {
        let state = try library()
        let rows = CommandBarSearch.list(in: state, profile: profile, currentSpace: home).rows(with: everyCommand).map { $0 }
        var pieces = Set<String>()
        for row in rows {
            for word in (row.title + " " + row.other).split(separator: " ") {
                for count in 1...word.count { pieces.formUnion([String(word.prefix(count)), String(word.suffix(count))]) }
            }
        }
        pieces.formUnion(pieces.map { $0.uppercased() })
        var found = 0, checked = 0
        for row in rows {
            for piece in pieces {
                for (text, isASCII) in [(row.title, row.titleIsASCII), (row.other, row.otherIsASCII)] {
                    let expected = text.contains(piece)
                    if CommandBarSearch.holds(text, isASCII: isASCII, piece) != expected { XCTFail("“\(piece)” in “\(text)”") }
                    if expected { found += 1 }
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(found, 1000, "of \(checked)")
        // "é" as one character and as "e" with an accent: Foundation finds either in the other.
        let decomposed = "ecole e\u{301}cole", composed = "\u{e9}cole"
        XCTAssertEqual(CommandBarSearch.holds(decomposed, isASCII: false, composed), decomposed.contains(composed))
        XCTAssertEqual(CommandBarSearch.holds(composed, isASCII: false, "e\u{301}"), composed.contains("e\u{301}"))
        // An ASCII word whose bytes run into an accent that follows them: Foundation does not find it there.
        let accented = "cafe\u{301}"
        XCTAssertEqual(CommandBarSearch.holds(accented, isASCII: false, "cafe"), accented.contains("cafe"))
    }

    /// Intent: "Make a 10,000-item library as quick as a small one" (fix 4 of the owner's smoothness review). A letter
    /// typed on searches only the rows the text before it matched. Rule: whichever text came before, the launcher lists
    /// for the text now exactly the rows a search of every row lists, so a narrowed search never loses or adds a row.
    /// Checked on every ordered pair of steps of typing seeded random texts drawn from the library's own titles,
    /// addresses and command names, forward (typing on) and back (deleting, editing earlier words).
    func testASearchOfTheRowsTheTextBeforeMatchedListsWhatASearchOfEveryRowLists() throws {
        let state = try library()
        let rows = CommandBarSearch.list(in: state, profile: profile, currentSpace: home).rows(with: everyCommand).map { $0 }
        var wordSet = Set<String>()
        for row in rows {
            let text: String = [row.entry.title, row.entry.address ?? "", row.entry.keywords].joined(separator: " ")
            for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) { wordSet.insert(String(word)) }
        }
        let words = wordSet.sorted()
        var rng = SeededGenerator(seed: 1079)
        func search(_ query: String, among candidates: [Int]?) -> (rows: [CommandBarEntry], matched: [Int]) {
            var matched: [Int] = []
            let found = CommandBarSearch.typedRows(rows, among: candidates, query: query, site: nil,
                                                   action: CommandBarSearch.action(for: query, input: AddressInput()),
                                                   shown: tides, matched: &matched) { _ in false }
            return (found, matched)
        }
        var narrowed = 0, compared = 0
        for _ in 0..<150 {
            // One to three words, each a library word, its start or a piece of it, in the case and accents people type.
            let text = (0..<Int.random(in: 1...3, using: &rng)).map { _ -> String in
                let word = words.randomElement(using: &rng)!
                let start = Int.random(in: 0..<word.count, using: &rng)
                let piece = String(word.dropFirst(Bool.random(using: &rng) ? 0 : start).prefix(Int.random(in: 1...word.count, using: &rng)))
                return Int.random(in: 0..<4, using: &rng) == 0 ? piece.uppercased() : piece
            }.joined(separator: " ")
            let steps = (1...text.count).map { String(text.prefix($0)) }
            let full = steps.map { search($0, among: nil) }
            for (earlier, before) in zip(steps, full) {
                for (later, expected) in zip(steps, full) {
                    let narrows = CommandBarSearch.narrows(CommandBarSearch.searchWords(earlier), to: CommandBarSearch.searchWords(later))
                    let found = search(later, among: narrows ? before.matched : nil)
                    XCTAssertEqual(found.rows, expected.rows, "“\(later)” after “\(earlier)”")
                    XCTAssertEqual(found.matched, expected.matched, "“\(later)” after “\(earlier)”")
                    compared += 1
                    if narrows, before.matched.count < rows.count { narrowed += 1 }
                }
            }
        }
        XCTAssertGreaterThan(narrowed, 500, "searches read fewer rows than the library holds, of \(compared)")
    }
}
