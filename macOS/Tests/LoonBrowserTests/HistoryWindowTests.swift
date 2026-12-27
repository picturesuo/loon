// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// History > Show History (⌘Y), as Arc's: the pages the window's profile visited, newest first under day headings,
/// searched by every word ignoring case and accents; Return or a double-click opens one as a new tab, Delete
/// removes it, and Clear History… clears a range. Driven hidden through the real menu, field editor and table.
@MainActor
final class HistoryWindowTests: ShellTestCase {
    var profile: ProfileID { window.profileID }

    func showHistory() async throws -> HistoryWindowController {
        try performMenu("History", "Show History")
        let history = try XCTUnwrap(browser.historyWindow)
        await history.settled()
        return history
    }

    func titles(_ history: HistoryWindowController) -> [String] { history.visits.map(\.title) }

    /// The address the window's selected tab was opened at, as the library holds it.
    var selectedAddress: URL? { window.selectedNodeID.flatMap { browser.state.nodes[$0]?.url } }

    /// How many of the window's tabs are open at `path`.
    func tabs(at path: String) -> Int { temporaryNodes.filter { $0.url == server.url(path) }.count }

    /// Types into the search through its field editor, as a person would, and waits for the listing.
    func type(_ text: String, in history: HistoryWindowController) async throws {
        let editor = try XCTUnwrap(history.search.currentEditor() as? NSTextView, "the search field is editing")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await history.settled()
    }

    func key(_ characters: String, keyCode: UInt16, in history: HistoryWindowController) throws {
        let nsWindow = try XCTUnwrap(history.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        nsWindow.sendEvent(event)
    }

    /// Visits recorded in the store a minute apart, oldest first.
    func record(_ pages: [(String, String)], in profile: ProfileID? = nil) throws {
        for (path, title) in pages {
            try browser.store.recordHistoryVisit(to: server.url(path), title: title, in: profile ?? self.profile)
        }
    }

    // MARK: Ways in and recording

    func testCommandYShowsTheProfilesVisitedPagesNewestFirstWithItsSearchFocused() async throws {
        let menu = MainMenu.make()
        let historyMenu = try XCTUnwrap(menu.item(withTitle: "History")?.submenu)
        let item = try XCTUnwrap(historyMenu.item(withTitle: "Show History"))
        XCTAssertEqual(item.keyEquivalent, "y")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(historyMenu.items.map(\.title).filter { $0.hasPrefix("Clear") }, ["Clear Browsing Data…"],
                       "one item clears what a profile keeps; History has its own Clear History… button")
        var onCommandY: [String] = []
        func collect(_ menu: NSMenu) {
            for entry in menu.items {
                if entry.keyEquivalent == "y", entry.keyEquivalentModifierMask == [.command] { onCommandY.append(entry.title) }
                if let submenu = entry.submenu { collect(submenu) }
            }
        }
        collect(menu)
        XCTAssertEqual(onCommandY, ["Show History"], "no other item takes ⌘Y")

        // Pages committed in tabs are recorded with their titles; the blank tab is not.
        _ = try await openTabAlone("/page/alpha", title: "Page alpha")
        _ = try await openTabAlone("/page/beta", title: "Page beta")
        try await wait("titles recorded") {
            (try? browser.store.historyVisits(in: profile).map(\.title)) == ["Page beta", "Page alpha"]
        }

        let history = try await showHistory()
        XCTAssertEqual(titles(history), ["Page beta", "Page alpha"])
        XCTAssertEqual(history.rows.first, .heading("Today"))
        XCTAssertEqual(history.selectedVisit?.title, "Page beta", "the newest is selected")
        XCTAssertNotNil(history.search.currentEditor(), "the search holds the keyboard")
        XCTAssertFalse(history.window?.isVisible ?? true, "a hidden run never shows it")

        // A page visited while it is open joins the list.
        _ = try await openTabAlone("/page/gamma", title: "Page gamma")
        try await wait("the new visit listed") { titles(history).first == "Page gamma" }
    }

    func testAWebAppWindowsPagesAreRecordedInItsProfile() async throws {
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/app"), title: "App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        clickRow(of: app)
        let appWindow = try XCTUnwrap(browser.appWindows[app])
        let tab = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(tab, title: "Page app")
        try await wait("the web app's page recorded") {
            (try? browser.store.historyVisits(in: profile).map(\.title)) == ["Page app"]
        }
    }

    // MARK: Search

    func testSearchMatchesEveryWordIgnoringCaseAndAccents() async throws {
        try record([("/page/menu", "Café Menu"), ("/page/zurich", "Zürich Weather"), ("/page/docs", "Swift docs")])
        let history = try await showHistory()
        XCTAssertEqual(titles(history), ["Swift docs", "Zürich Weather", "Café Menu"])
        let content = try XCTUnwrap(history.window?.contentView)
        try saveViewScreenshot("history-list", view: content)

        try await type("CAFE menu", in: history)
        XCTAssertEqual(titles(history), ["Café Menu"])
        try saveViewScreenshot("history-search", view: content)
        try await type("zurich", in: history)
        XCTAssertEqual(titles(history), ["Zürich Weather"])
        try await type("page/docs", in: history)
        XCTAssertEqual(titles(history), ["Swift docs"], "the address counts")
        try await type("swift weather", in: history)
        XCTAssertEqual(titles(history), [])
        XCTAssertEqual(history.emptyLabel.stringValue, "No matching pages")
        XCTAssertFalse(history.emptyLabel.isHidden)
    }

    // MARK: Opening and deleting

    func testReturnOrADoubleClickOpensTheVisitAsANewTab() async throws {
        try record([("/page/first", "First"), ("/page/second", "Second")])
        let history = try await showHistory()

        // Return in the search opens the selected (newest) visit.
        let editor = try XCTUnwrap(history.search.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(history.selectedVisit?.title, "First", "Down moves past the heading to the next visit")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(selectedAddress, server.url("/page/first"))
        XCTAssertEqual(tabs(at: "/page/first"), 1, "one new tab")

        // A double-click on a row opens that row's visit.
        let nsWindow = try XCTUnwrap(history.window)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(history.rows.firstIndex { if case .visit(let v) = $0 { v.title == "Second" } else { false } })
        let rect = history.table.rect(ofRow: row)
        let point = history.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 2, pressure: 1))
        history.table.mouseDown(with: event)
        XCTAssertEqual(selectedAddress, server.url("/page/second"))
        XCTAssertEqual(tabs(at: "/page/second"), 1, "one new tab")
        XCTAssertEqual(tabs(at: "/page/first"), 1)
    }

    func testDeleteRemovesTheSelectedVisitAndSelectsTheNext() async throws {
        try record([("/page/one", "One"), ("/page/two", "Two"), ("/page/three", "Three")])
        let history = try await showHistory()
        XCTAssertTrue(history.window!.makeFirstResponder(history.table))
        history.selectVisit(from: -1, step: 1)
        history.selectVisit(from: history.table.selectedRow, step: 1)
        XCTAssertEqual(history.selectedVisit?.title, "Two")
        try key("\u{7f}", keyCode: 51, in: history)
        XCTAssertEqual(titles(history), ["Three", "One"])
        XCTAssertEqual(history.selectedVisit?.title, "One")
        XCTAssertEqual(try browser.store.historyVisits(in: profile).map(\.title), ["Three", "One"], "removed from the library")

        // Relaunching lists what the library kept.
        try relaunch()
        let reopened = try await showHistory()
        XCTAssertEqual(titles(reopened), ["Three", "One"])
    }

    // MARK: Clearing

    func testClearHistoryOffersEachRangeAndAllAlsoClearsSiteSuggestions() async throws {
        try record([("/page/kept", "Kept")])
        browser.rememberVisit(to: server.url("/page/kept"), typed: true, in: profile)
        XCTAssertNotNil(browser.store.siteVisits[profile])
        try performMenu("History", "Show History")
        let history = try XCTUnwrap(browser.historyWindow)
        history.clearButton.performClick(nil)
        let prompt = try XCTUnwrap(history.clearPrompt, "its Clear History… button asks which range")
        let ranges = try XCTUnwrap(prompt.accessoryView as? NSPopUpButton)
        XCTAssertEqual(ranges.itemTitles, ["The last hour", "Today", "Today and yesterday", "All history"])
        XCTAssertEqual(prompt.buttons.map(\.title), ["Clear History", "Cancel"])

        history.confirmClear(.lastHour)
        await history.settled()
        XCTAssertEqual(titles(history), [])
        XCTAssertEqual(history.emptyLabel.stringValue, "No history")
        XCTAssertNotNil(browser.store.siteVisits[profile], "a range short of all keeps site suggestions")

        try record([("/page/again", "Again")])
        // Approved: a closed site's icon stays until its suggestion is cleared.
        let closed = try XCTUnwrap(URL(string: "https://closed.example/")), icons = window.context.favoriteIcons
        browser.rememberVisit(to: closed, typed: false, in: profile)
        icons.store(try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork())), origin: "https://closed.example", persistent: true)
        history.clearHistory(nil)
        history.confirmClear(.all)
        await history.settled()
        XCTAssertEqual(titles(history), [])
        XCTAssertNil(browser.store.siteVisits[profile], "all history also clears site suggestions")
        XCTAssertNil(FavoriteIcons(directory: icons.directory).image(for: closed), "and their icons")
    }

    func testEachWindowListsOnlyItsOwnProfilesHistory() async throws {
        let other = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: other, name: "Guest", firstSpaceID: space, firstSpaceName: "Elsewhere"),
                                .selectSpace(window.spaceID)])
        profileIDs.insert(other.rawValue)
        try record([("/page/home", "Home page")])
        try record([("/page/guest", "Guest page")], in: other)

        let history = try await showHistory()
        XCTAssertEqual(titles(history), ["Home page"])
        XCTAssertEqual(history.window?.title, "History — \(browser.state.profiles[profile]!.name)")

        let guestWindow = browser.openWindow(space: space)
        try performMenu("History", "Show History", in: guestWindow)
        await history.settled()
        XCTAssertEqual(titles(history), ["Guest page"])
        XCTAssertEqual(history.window?.title, "History — Guest")
        history.confirmClear(.all)
        await history.settled()
        XCTAssertEqual(try browser.store.historyVisits(in: profile).map(\.title), ["Home page"], "clearing one profile keeps the other's")
    }
}
