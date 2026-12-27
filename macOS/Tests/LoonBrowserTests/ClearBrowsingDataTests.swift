// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// History > Clear Browsing Data… (⇧⌘⌫): people clear cookies, cached files, archived tabs, site suggestions and
/// History for the last hour, today, today and yesterday or all time, for the window's profile only, from one sheet.
/// A hidden run builds the sheet without showing it; these tests set its controls and press Clear as a person would.
/// The ranges' start times are the core's to test with a fixed clock; here every range is the last hour, which a
/// test's own data always falls in, and older data is made with an older date.
@MainActor
final class ClearBrowsingDataTests: ShellTestCase {
    var profile: ProfileID { window.profileID }

    /// The sheet History > Clear Browsing Data… opened on `target`.
    func openPrompt(in target: BrowserWindowController? = nil,
                    file: StaticString = #filePath, line: UInt = #line) throws -> ClearBrowsingDataPrompt {
        let target = target ?? window!
        try performMenu("History", "Clear Browsing Data…", in: target, file: file, line: line)
        return try XCTUnwrap(target.clearBrowsingDataPrompt, "the sheet opened", file: file, line: line)
    }

    /// The sheet's ticks, top to bottom, as its accessory lays them out.
    func ticks(_ prompt: ClearBrowsingDataPrompt) -> [NSButton] {
        func collect(_ view: NSView) -> [NSButton] {
            let subviews = (view as? NSStackView)?.arrangedSubviews ?? view.subviews
            return subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? collect($0) }
        }
        return (prompt.alert.accessoryView.map(collect) ?? []).filter { !($0 is NSPopUpButton) }
    }

    func tick(_ title: String, in prompt: ClearBrowsingDataPrompt, file: StaticString = #filePath,
              line: UInt = #line) throws -> NSButton {
        try XCTUnwrap(ticks(prompt).first { $0.title == title }, "the “\(title)” tick", file: file, line: line)
    }

    /// Ticks exactly `titles`, clicking each tick whose state differs, and presses Clear, then waits for the clearing.
    func clear(_ titles: Set<String>, in prompt: ClearBrowsingDataPrompt) async {
        for tick in ticks(prompt) where (tick.state == .on) != titles.contains(tick.title) { tick.performClick(nil) }
        XCTAssertTrue(prompt.clearButton.isEnabled)
        prompt.clear()
        await prompt.clearing?.value
    }

    /// Draws the sheet into the run's artifacts folder, when the run names one.
    func saveSheet(_ name: String, of prompt: ClearBrowsingDataPrompt) throws {
        // Drawn offscreen while the Mac is in the dark appearance, the sheet's labels come out white on a white
        // background, so its pictures are taken in the light one.
        let sheet = prompt.alert.window
        let kept = sheet.appearance
        sheet.appearance = NSAppearance(named: .aqua)
        defer { sheet.appearance = kept }
        prompt.alert.layout()
        try saveViewScreenshot(name, view: try XCTUnwrap(sheet.contentView))
    }

    /// A second profile shown in its own window.
    func otherProfileWindow() throws -> (ProfileID, BrowserWindowController) {
        let other = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: other, name: "Guest", firstSpaceID: space, firstSpaceName: "Elsewhere"),
                                .selectSpace(window.spaceID)])
        profileIDs.insert(other.rawValue)
        return (other, browser.openWindow(space: space))
    }

    func dataStore(_ profile: ProfileID, file: StaticString = #filePath, line: UInt = #line) throws -> WKWebsiteDataStore {
        try XCTUnwrap(browser.context(for: profile)?.profile.dataStore, file: file, line: line)
    }

    func cookies(_ profile: ProfileID) async throws -> [String] {
        try await dataStore(profile).httpCookieStore.allCookies().map { "\($0.name)=\($0.value)" }.sorted()
    }

    func cachesPages(_ profile: ProfileID) async throws -> Bool {
        let records = try await dataStore(profile).dataRecords(ofTypes: [WKWebsiteDataTypeDiskCache])
        return !records.isEmpty
    }

    // MARK: The sheet

    /// The History menu offers Clear Browsing Data… on ⇧⌘⌫ (`ArcKeysTests` checks no other item
    /// takes the key). Its sheet offers the four ranges, starting at the last hour, and the five ticks; Clear is offered
    /// only while something is ticked.
    func testHistoryMenuOpensTheSheetWithItsRangesAndTicks() throws {
        let menu = MainMenu.make()
        let history = try XCTUnwrap(menu.item(withTitle: "History")?.submenu)
        let item = try XCTUnwrap(history.item(withTitle: "Clear Browsing Data…"))
        XCTAssertEqual(item.keyEquivalent, "\u{8}")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])

        let prompt = try openPrompt()
        XCTAssertEqual(prompt.alert.messageText, "Clear Browsing Data")
        XCTAssertTrue(prompt.alert.informativeText.contains("“\(browser.state.profiles[profile]!.name)”"),
                      "it names the window's profile: \(prompt.alert.informativeText)")
        XCTAssertEqual(prompt.ranges.itemTitles, ["The last hour", "Today", "Today and yesterday", "All time"])
        XCTAssertEqual(prompt.ranges.titleOfSelectedItem, "The last hour")
        XCTAssertEqual(prompt.range, .lastHour)
        prompt.ranges.selectItem(withTitle: "Today and yesterday")
        XCTAssertEqual(prompt.range, .todayAndYesterday)
        XCTAssertEqual(ticks(prompt).map(\.title),
                       ["History", "Cookies and site data", "Cached files", "Archived tabs", "Site suggestions"])
        XCTAssertEqual(ticks(prompt).map(\.state), [.on, .on, .on, .off, .off])
        XCTAssertTrue(ticks(prompt).allSatisfy(\.isEnabled))
        XCTAssertEqual(prompt.alert.buttons.map(\.title), ["Clear", "Cancel"])
        prompt.ranges.selectItem(withTitle: "The last hour")
        try saveSheet("clear-browsing-data", of: prompt)

        XCTAssertTrue(prompt.clearButton.isEnabled)
        for tick in ticks(prompt) where tick.state == .on { tick.performClick(nil) }
        XCTAssertFalse(prompt.clearButton.isEnabled, "with nothing ticked Clear is not offered")
        prompt.clear()
        XCTAssertNil(prompt.clearing, "and clears nothing")
        try tick("Archived tabs", in: prompt).performClick(nil)
        XCTAssertTrue(prompt.clearButton.isEnabled)
    }

    /// A Chromium profile keeps its cookies and cached files in Chromium's own storage, which Loon cannot clear by
    /// time yet: the sheet says so and does not offer those two ticks.
    func testAChromiumProfilesSheetOffersOnlyWhatLoonCanClearThere() throws {
        browser.newProfileEngineHandler = { .chromium }
        window.newProfile(nil)
        XCTAssertEqual(browser.state.profiles[profile]?.engine, .chromium)
        let prompt = try openPrompt()
        XCTAssertTrue(prompt.alert.informativeText.hasSuffix(
            "This profile runs on Chromium, so Loon can’t clear its cookies, site data or cached files yet."))
        XCTAssertEqual(ticks(prompt).map(\.isEnabled), [true, false, false, true, true])
        XCTAssertEqual(ticks(prompt).map(\.state), [.on, .off, .off, .off, .off])
        try saveSheet("clear-browsing-data-chromium", of: prompt)
    }

    // MARK: Clearing

    /// Cookies and site data, then cached files, go from the window's profile's own website data store, each only when
    /// ticked; another profile's cookie and cached page stay, and the sites see the difference.
    func testCookiesAndCachedFilesGoFromThisProfileOnlyEachWhenTicked() async throws {
        let (other, otherWindow) = try otherProfileWindow()
        _ = try await openTabAlone("/set-cookie?mine", title: "Set mine")
        _ = try await openTabAlone("/set-cookie?theirs", title: "Set theirs", in: otherWindow)
        _ = try await openTabAlone("/cached", title: "Cached")
        _ = try await openTabAlone("/cached", title: "Cached", in: otherWindow)
        var mine = try await cookies(profile), theirs = try await cookies(other)
        XCTAssertEqual(mine, ["loon_private=mine"])
        XCTAssertEqual(theirs, ["loon_private=theirs"])
        try await waitAsync("this profile cached the page") { (try? await cachesPages(profile)) == true }
        try await waitAsync("the other profile cached the page") { (try? await cachesPages(other)) == true }

        try await clear(["Cookies and site data"], in: openPrompt())
        mine = try await cookies(profile)
        theirs = try await cookies(other)
        let keptCache = try await cachesPages(profile)
        XCTAssertEqual(mine, [], "this profile's cookie is gone")
        XCTAssertTrue(keptCache, "cached files were not ticked")
        XCTAssertEqual(theirs, ["loon_private=theirs"], "another profile keeps its cookie")
        XCTAssertNil(window.clearBrowsingDataPrompt)
        XCTAssertEqual(window.sidebar.noticeView.text, "Browsing data cleared for this profile.")
        _ = try await openTabAlone("/cookie", title: "Cookie none")
        _ = try await openTabAlone("/cookie", title: "Cookie loon_private=theirs", in: otherWindow)

        try await clear(["Cached files"], in: openPrompt())
        let cachesMine = try await cachesPages(profile), cachesTheirs = try await cachesPages(other)
        XCTAssertFalse(cachesMine, "this profile's cached page is gone")
        XCTAssertTrue(cachesTheirs, "another profile keeps its cached page")
    }

    /// Archived tabs, site suggestions and History go from the window's profile for the range, in the library and in
    /// the open Library and History lists; what is older, and another profile's, stays.
    func testArchivedTabsSiteSuggestionsAndHistoryGoForTheRangeInThisProfileOnly() async throws {
        let (other, otherWindow) = try otherProfileWindow()
        let space = window.spaceID, otherSpace = otherWindow.spaceID
        let threeDaysAgo = Date().addingTimeInterval(-3 * 86_400)
        let older = NodeID(), recent = NodeID(), theirs = NodeID()
        try browser.tryPerform([
            .addArchiveEntries([ArchiveEntry(id: older, profileID: profile, spaceID: space, url: server.url("/page/older"),
                                             title: "Older", archivedAt: threeDaysAgo, reason: .closed)]),
            .openTab(id: recent, url: server.url("/page/recent"), title: "Recent", at: Location(.temporary(space))),
            .closeTab(recent),
            .openTab(id: theirs, url: server.url("/page/theirs"), title: "Theirs", at: Location(.temporary(otherSpace))),
            .closeTab(theirs),
        ])
        try browser.store.performArcImport([], siteVisits: [
            profile: [SiteVisit(site: "https://older.example", visitCount: 4, typedCount: 1, lastVisit: threeDaysAgo)],
        ])
        browser.rememberVisit(to: server.url("/page/recent"), typed: true, in: profile)
        browser.rememberVisit(to: server.url("/page/theirs"), typed: true, in: other)
        browser.recordHistory(server.url("/page/recent"), title: "Recent", in: profile)
        browser.recordHistory(server.url("/page/theirs"), title: "Theirs", in: other)
        let fixtureSite = try XCTUnwrap(SiteMemory.site(of: server.url("/")))
        XCTAssertEqual(browser.store.siteVisits[profile].map { Set($0.keys) }, ["https://older.example", fixtureSite])
        window.showLibrary(nil)
        let archive = try XCTUnwrap(window.shelf?.view.archive)
        XCTAssertEqual(Set(archive.tabs.map(\.title)), ["Older", "Recent"])
        let history = browser.showHistory(for: profile)
        await history.settled()
        XCTAssertEqual(history.visits.map(\.title), ["Recent"])

        try await clear(["History", "Archived tabs", "Site suggestions"], in: openPrompt())

        XCTAssertNil(browser.state.archive[recent], "the tab archived in the last hour is gone")
        XCTAssertNotNil(browser.state.archive[older], "the tab archived three days ago stays")
        XCTAssertNotNil(browser.state.archive[theirs], "another profile's archive stays")
        XCTAssertEqual(archive.tabs.map(\.title), ["Older"], "the open Library follows")
        XCTAssertEqual(browser.store.siteVisits[profile].map { Set($0.keys) }, ["https://older.example"],
                       "a site last visited three days ago stays")
        XCTAssertEqual(browser.store.siteVisits[other].map { Set($0.keys) }, [fixtureSite])
        XCTAssertEqual(try browser.store.historyVisits(in: profile), [])
        XCTAssertEqual(try browser.store.historyVisits(in: other).map(\.title), ["Theirs"])
        await history.settled()
        XCTAssertEqual(history.emptyLabel.stringValue, "No history", "the open History window follows")
        XCTAssertEqual(window.shelf?.view.noticeView.text, "Browsing data cleared for this profile.", "said in the open Library")

        try relaunch()
        XCTAssertNil(browser.state.archive[recent])
        XCTAssertNotNil(browser.state.archive[older])
        XCTAssertEqual(browser.store.siteVisits[profile].map { Set($0.keys) }, ["https://older.example"])
    }

    /// Approved: closed sites' icons stay on this Mac until their suggestions are cleared. The icon of the page a
    /// site's address opened goes with it.
    func testClearedSiteSuggestionsTakeTheirIconsWithThem() async throws {
        func site(_ name: String) throws -> URL { try XCTUnwrap(URL(string: "https://\(name).example")) }
        let older = try site("older"), recent = try site("recent"), redirecting = try site("redirecting")
        try browser.store.performArcImport([], siteVisits: [
            profile: [SiteVisit(site: older.absoluteString, visitCount: 1, typedCount: 0, lastVisit: Date().addingTimeInterval(-3 * 86_400))]
                + [recent, redirecting].map { SiteVisit(site: $0.absoluteString, visitCount: 1, typedCount: 0, lastVisit: Date()) },
        ])
        let icons = window.context.favoriteIcons, art = try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork()))
        for url in [older, recent] { icons.store(art, origin: url.absoluteString, persistent: true) }
        XCTAssertTrue(icons.storeLanding(recent, for: redirecting.absoluteString))
        func kept(_ url: URL) -> Bool { FavoriteIcons(directory: icons.directory).artwork(for: url) != nil }
        XCTAssertTrue(kept(older) && kept(recent) && kept(redirecting))

        try await clear(["Site suggestions"], in: openPrompt())

        XCTAssertTrue(kept(older), "last visited before the range")
        XCTAssertFalse(kept(recent))
        XCTAssertFalse(kept(redirecting))
        XCTAssertNil(icons.artwork(for: redirecting), "nor is it still in memory")
    }
}
