// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Clear Browsing Data clears what a person ticks, for one profile, from the start of a range (the last hour, today,
/// today and yesterday, or all time) until now. In the library that is History visits, the sites site completion
/// remembers and archived tabs, which go through the core's delete command with their saved back and forward
/// history. Each tick is its own: clearing all History keeps site suggestions unless they are ticked too.
@MainActor
@Suite struct BrowsingDataClearTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// Noon, 8 December 2026 in UTC.
    static let noon = ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z")!

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Opens a tab at `path` in `profile`'s first space, saves its navigation state and closes it, which archives it
    /// at the clock's time. Returns its id, which its archive entry keeps.
    func archive(_ path: String, in store: LoonStore, profile: ProfileID) throws -> NodeID {
        let id = NodeID()
        let space = store.state.spaces(in: profile)[0].id
        try store.perform(.openTab(id: id, url: page(path), title: path, at: Location(.temporary(space))))
        try store.setSessionState(Data(path.utf8), for: id)
        try store.perform(.closeTab(id))
        return id
    }

    @Test func todayTakesTheTickedPartsOfOneProfileFromMidnightAndKeepsTheRest() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let home = store.profile, work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        clock.now = Self.noon.addingTimeInterval(-2 * 86_400)
        let oldTab = try archive("old", in: store, profile: home)
        try store.recordHistoryVisit(to: page("old"), title: "old", in: home)
        try store.recordSiteVisit(to: URL(string: "https://old.example/")!, typed: false, in: home)
        clock.now = Self.noon.addingTimeInterval(-30 * 60)
        let newTab = try archive("new", in: store, profile: home)
        let workTab = try archive("work", in: store, profile: work)
        try store.recordHistoryVisit(to: page("new"), title: "new", in: home)
        try store.recordHistoryVisit(to: page("work"), title: "work", in: work)
        try store.recordSiteVisit(to: URL(string: "https://new.example/")!, typed: false, in: home)
        try store.recordSiteVisit(to: URL(string: "https://work.example/")!, typed: false, in: work)
        clock.now = Self.noon

        try store.clearBrowsingData([.archivedTabs, .history], from: .today, in: home, calendar: utc)

        #expect(store.state.archiveEntries(in: home).map(\.id) == [oldTab], "the tab closed two days ago stays")
        #expect(store.state.archiveEntries(in: work).map(\.id) == [workTab], "another profile keeps its archive")
        #expect(try store.historyVisits(in: home).map(\.title) == ["old"])
        #expect(try store.historyVisits(in: work).map(\.title) == ["work"])
        #expect(store.siteVisits[home].map { Set($0.keys) } == ["https://old.example", "https://new.example"],
                "site suggestions were not ticked")
        store.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM tab_sessions WHERE node_id = '\(newTab)'") == 0,
                "a deleted archived tab's back and forward history goes with it")
        #expect(raw.scalar("SELECT count(*) FROM tab_sessions WHERE node_id = '\(oldTab)'") == 1)
        let reopened = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(reopened.state.archive[newTab] == nil)
        #expect(reopened.state.archive[oldTab] != nil)
        reopened.close()
    }

    @Test func siteSuggestionsGoByWhenTheirSiteWasLastVisited() throws {
        let clock = TestClock()
        let store = try LoonStore(url: dir.database, clock: { clock.now })
        let home = store.profile, work = ProfileID()
        try store.perform(.createProfile(id: work, name: "Work"))
        clock.now = Self.noon.addingTimeInterval(-2 * 86_400)
        try store.recordSiteVisit(to: URL(string: "https://old.example/")!, typed: false, in: home)
        // Visited two days ago and again yesterday evening: its last visit falls in today and yesterday.
        try store.recordSiteVisit(to: URL(string: "https://again.example/")!, typed: false, in: home)
        clock.now = Self.noon.addingTimeInterval(-16 * 3_600)
        try store.recordSiteVisit(to: URL(string: "https://again.example/")!, typed: false, in: home)
        try store.recordSiteVisit(to: URL(string: "https://work.example/")!, typed: false, in: work)
        clock.now = Self.noon

        try store.clearBrowsingData([.siteSuggestions], from: .todayAndYesterday, in: home, calendar: utc)

        #expect(store.siteVisits[home].map { Set($0.keys) } == ["https://old.example"])
        #expect(store.siteCompletion(for: "aga", in: home) == nil)
        #expect(store.siteVisits[work].map { Set($0.keys) } == ["https://work.example"], "another profile keeps its sites")
        store.close()
        let reopened = try LoonStore(url: dir.database, clock: { clock.now })
        #expect(reopened.siteVisits[home].map { Set($0.keys) } == ["https://old.example"])
        reopened.close()
    }

    @Test func allTimeHistoryLeavesSiteSuggestionsToTheirOwnTick() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        try store.recordHistoryVisit(to: page("kept"), title: "kept", in: home)
        try store.recordSiteVisit(to: URL(string: "https://kept.example/")!, typed: true, in: home)

        try store.clearBrowsingData([.history], from: .all, in: home)
        #expect(try store.historyVisits(in: home).isEmpty)
        #expect(store.siteVisits[home] != nil, "History alone keeps site suggestions, unlike Clear History's all")

        try store.clearBrowsingData([.siteSuggestions], from: .all, in: home)
        #expect(store.siteVisits[home] == nil)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM site_visits") == 0)
        #expect(raw.scalar("SELECT count(*) FROM history_visits") == 0)
    }
}
