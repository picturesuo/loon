// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// People choose, per profile, which engine their typed searches go to: Google, DuckDuckGo, Bing, Brave Search,
/// Ecosia, Kagi, Startpage, Perplexity or an https address of their own with %s. Google stays the default for
/// existing and new profiles, the choice is kept in the library's meta table, and deleting a profile removes it.
@MainActor
@Suite struct SearchEngineStoreTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @Test func theEightNamedEnginesAndWhereEachSearches() {
        #expect(SearchEngine.builtIn.map(\.name) == ["Google", "DuckDuckGo", "Bing", "Brave Search", "Ecosia", "Kagi",
                                                     "Startpage", "Perplexity"])
        #expect(SearchEngine.builtIn.map(\.template) == [
            "https://www.google.com/search?q=%s", "https://duckduckgo.com/?q=%s", "https://www.bing.com/search?q=%s",
            "https://search.brave.com/search?q=%s", "https://www.ecosia.org/search?q=%s", "https://kagi.com/search?q=%s",
            "https://www.startpage.com/do/dsearch?query=%s", "https://www.perplexity.ai/search?q=%s",
        ])
        #expect(SearchEngine.builtIn.allSatisfy { !$0.isCustom })
    }

    /// Intent: the launcher shows each engine's own suggestions, as Arc's bar shows Google's, and the typed words go
    /// only over https (docs/privacy.md, Searches). Each address was checked to answer in the OpenSearch format.
    @Test func whereEachNamedEngineSuggestsSearchesFrom() throws {
        #expect(SearchEngine.builtIn.map(\.suggestionTemplate) == [
            "https://www.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&q=%s",
            "https://duckduckgo.com/ac/?q=%s&type=list", "https://api.bing.com/osjson.aspx?query=%s",
            "https://search.brave.com/api/suggest?q=%s", "https://ac.ecosia.org/autocomplete?q=%s&type=list",
            "https://kagi.com/api/autosuggest?q=%s", "https://www.startpage.com/osuggestions?q=%s", nil,
        ])
        #expect(try SearchEngine.custom("https://search.example/?q=%s").suggestionTemplate == nil,
                "a custom address names no place to ask")
    }

    @Test func aProfileSearchesWithGoogleUntilItsEngineIsChosen() throws {
        let store = try LoonStore(url: dir.database)
        let first = store.profile
        let second = ProfileID()
        try store.perform(.createProfile(id: second, name: "Work"))
        #expect(store.searchEngine(for: first) == .google)
        #expect(store.searchEngine(for: second) == .google)
        #expect(store.searchEngines.isEmpty)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key LIKE 'search_engine:%'") == 0, "nothing chosen, nothing stored")
    }

    @Test func eachProfileKeepsItsOwnEngineAcrossReopening() throws {
        let store = try LoonStore(url: dir.database)
        let first = store.profile
        let second = ProfileID()
        try store.perform(.createProfile(id: second, name: "Work"))
        let custom = try SearchEngine.custom("https://search.example/find?q=%s&safe=off")
        try store.setSearchEngine(.duckDuckGo, for: first)
        try store.setSearchEngine(custom, for: second)
        #expect(store.searchEngine(for: first) == .duckDuckGo)
        #expect(store.searchEngine(for: second) == custom)
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.searchEngines == [first: .duckDuckGo, second: custom])
        try reopened.setSearchEngine(.google, for: first)
        #expect(reopened.searchEngine(for: first) == .google)
        reopened.close()

        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'search_engine:\(first)' AND value = 'google'") == 1,
                "choosing Google again is kept as a choice")
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'search_engine:\(second)' AND value = 'custom:https://search.example/find?q=%s&safe=off'") == 1)
        #expect(raw.scalar("PRAGMA user_version") == currentSchemaVersion, "the schema version is unchanged")
    }

    @Test func deletingAProfileRemovesItsEngine() throws {
        let store = try LoonStore(url: dir.database)
        let kept = store.profile
        let deleted = ProfileID()
        try store.perform(.createProfile(id: deleted, name: "Work"))
        try store.setSearchEngine(.kagi, for: kept)
        try store.setSearchEngine(.ecosia, for: deleted)
        try store.perform(.deleteProfile(deleted))
        #expect(store.searchEngines == [kept: .kagi])
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'search_engine:\(deleted)'") == 0)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE key = 'search_engine:\(kept)'") == 1)
    }

    @Test func onlyAPresentProfileOfAnOpenLibraryTakesAnEngine() throws {
        let store = try LoonStore(url: dir.database)
        let missing = ProfileID()
        expectError(.notFound("profile \(missing)")) { () throws(CoreError) in try store.setSearchEngine(.bing, for: missing) }
        #expect(store.searchEngines.isEmpty)
        let profile = store.profile
        store.close()
        expectError(.closed) { () throws(CoreError) in try store.setSearchEngine(.bing, for: profile) }
    }

    /// A row this build cannot read only loses that choice: the library opens, the row stays as it was and the
    /// profile searches with Google.
    @Test func rowsThisBuildCannotReadAreIgnoredAndLeftUntouched() throws {
        let store = try LoonStore(url: dir.database)
        let profile = store.profile
        let other = ProfileID()
        try store.perform(.createProfile(id: other, name: "Work"))
        try store.setSearchEngine(.startpage, for: other)
        store.close()
        let raw = try RawDatabase(dir.database)
        #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('search_engine:\(profile)', 'askjeeves')") == SQLITE_OK)
        for (key, value) in [("search_engine:\(ProfileID())", "bing"), ("search_engine:not-a-uuid", "bing"),
                             ("search_engine:", "bing")] {
            #expect(raw.execute("INSERT INTO meta (key, value) VALUES ('\(key)', '\(value)')") == SQLITE_OK)
        }
        let rows = raw.scalar("SELECT count(*) FROM meta")
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.searchEngines == [other: .startpage])
        #expect(reopened.searchEngine(for: profile) == .google)
        reopened.close()
        #expect(raw.scalar("SELECT count(*) FROM meta") == rows)
        #expect(raw.scalar("SELECT count(*) FROM meta WHERE value = 'askjeeves'") == 1)

        for refused in ["custom:http://search.example/?q=%s", "custom:https://search.example/", "custom:"] {
            #expect(raw.execute("UPDATE meta SET value = '\(refused)' WHERE key = 'search_engine:\(other)'") == SQLITE_OK)
            let again = try LoonStore(url: dir.database)
            #expect(again.searchEngine(for: other) == .google, "\(refused) is not used")
            again.close()
        }
    }

    @Test func aCustomAddressMustBeHTTPSWithThePlaceholderAfterTheSite() throws {
        let engine = try SearchEngine.custom("  https://www.search.example:8443/find?q=%s  ")
        #expect(engine.template == "https://www.search.example:8443/find?q=%s", "blanks around it are dropped")
        #expect(engine.name == "search.example")
        #expect(engine.isCustom)
        #expect(try SearchEngine.custom("HTTPS://Search.Example/%s").name == "search.example")

        let refused: [(String, SearchEngine.CustomAddressProblem)] = [
            ("", .empty), ("   ", .empty),
            ("http://search.example/?q=%s", .notHTTPS), ("search.example/?q=%s", .notHTTPS),
            ("ftp://search.example/%s", .notHTTPS), ("javascript://x/%s", .notHTTPS),
            ("https://search.example/?q=", .noPlaceholder),
            ("https://%s.example/", .placeholderInSite), ("https://search.example%s", .placeholderInSite),
            ("https://search .example/?q=%s", .notAnAddress), ("https:///?q=%s", .notAnAddress),
            ("https://name:secret@search.example/?q=%s", .notAnAddress),
        ]
        for (text, problem) in refused {
            #expect(throws: problem, "\(text)") { try SearchEngine.custom(text) }
        }

        #expect(SearchEngine.CustomAddressProblem.notHTTPS.description
                == "The address must start with https://, so what you search for is encrypted on its way.")
        #expect(SearchEngine.CustomAddressProblem.noPlaceholder.description
                == "The address must contain %s, which Loon replaces with the words you search for.")
        #expect(SearchEngine.CustomAddressProblem.placeholderInSite.description
                == "%s must come after the site’s name, where the search words go.")
        #expect(SearchEngine.CustomAddressProblem.notAnAddress.description
                == "That isn’t a web address Loon can use. Check for spaces or a missing site name.")
        #expect(SearchEngine.CustomAddressProblem.empty.description
                == "Type the address searches go to, with %s where the search words go.")
    }
}
