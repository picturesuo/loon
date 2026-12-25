// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import XCTest
@testable import LoonBrowser

/// Intent: the launcher lists the search engine's suggestions as Arc's bar does (the owner, setting Loon's two rows
/// for "hello" beside Arc's hello, hellbent meaning, hellenistic and more). These read the engines' own answers,
/// recorded from their suggestion addresses for "hello", and check where the question goes.
final class SearchSuggestionsTests: XCTestCase {
    /// Google's answer from its suggestion address for "hello", as recorded.
    static let googleHello = #"""
        ["hello",["hello","hello fresh","hello kitty","hello pizza","hellomillions","hello molly","hello neighbor","hello adorn","hello sugar","hello neighbor 3"],[],{"google:suggestsubtypes":[[512,433],[512,433],[512,433],[512,433],[512,650,433,131],[512],[512,433,131],[512,433],[512,433,131],[512,433,131]]}]
        """#
    /// DuckDuckGo's answer for "hello", as recorded.
    static let duckDuckGoHello = #"["hello",["helloworld","hello","hello kitty","hello fresh","hellocare","hellodata","hello kitty coloring pages","hellosign"]]"#

    func testAnEnginesAnswerReadsAsItsSuggestionsInOrder() {
        XCTAssertEqual(SearchSuggestions.parse(Data(Self.googleHello.utf8)),
                       ["hello", "hello fresh", "hello kitty", "hello pizza", "hellomillions", "hello molly", "hello neighbor",
                        "hello adorn"], "at most eight, Google's extra fields ignored")
        XCTAssertEqual(SearchSuggestions.parse(Data(Self.duckDuckGoHello.utf8)),
                       ["helloworld", "hello", "hello kitty", "hello fresh", "hellocare", "hellodata", "hello kitty coloring pages",
                        "hellosign"])
    }

    func testAnAnswerInAnotherShapeSuggestsNothing() {
        for body in ["", "<html>Sorry</html>", #"{"q":"hello"}"#, #"["hello"]"#, #"["hello","hello fresh"]"#] {
            XCTAssertEqual(SearchSuggestions.parse(Data(body.utf8)), [], body)
        }
        XCTAssertEqual(SearchSuggestions.parse(Data(#"["hello",[" hello fresh ","Hello Fresh","",7,"hello kitty"]]"#.utf8)),
                       ["hello fresh", "hello kitty"], "blanks trimmed, repeats and non-text left out")
    }

    /// Typed words go to the engine the profile chose, percent-encoded as a search is, over https only; a search
    /// address given at launch names no suggestion address, so nothing goes anywhere.
    func testTheQuestionGoesToTheProfilesEngineOverHTTPS() throws {
        XCTAssertEqual(AddressInput(engine: .google).suggestionURL(for: "café near")?.absoluteString,
                       "https://www.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&q=caf%C3%A9%20near")
        XCTAssertEqual(AddressInput(engine: .duckDuckGo).suggestionURL(for: "a&b")?.absoluteString,
                       "https://duckduckgo.com/ac/?q=a%26b&type=list")
        XCTAssertNil(AddressInput(engine: .perplexity).suggestionURL(for: "hello"))
        XCTAssertNil(AddressInput(engine: try SearchEngine.custom("https://search.example/?q=%s")).suggestionURL(for: "hello"))
        XCTAssertNil(AddressInput(searchTemplate: "https://search.example/?q=%s").suggestionURL(for: "hello"))
        XCTAssertNil(AddressInput(searchTemplate: "https://search.example/?q=%s", suggestionTemplate: "http://search.example/s?q=%s")
            .suggestionURL(for: "hello"), "never over plain http")
    }
}
