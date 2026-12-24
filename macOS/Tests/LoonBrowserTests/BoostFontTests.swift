// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit
import XCTest
@testable import LoonBrowser
@testable import LoonCore

/// The Boost sharing goal: a Boost someone else made cannot make a page fetch any font it declared, whatever it does
/// to letter case or generated content. A loopback server counts the font files WebKit asks for while a page that
/// declares fonts it never uses takes each look a shared Boost may carry.
@MainActor
final class BoostFontTests: ShellTestCase {
    var fonts: FixtureServer!

    override func setUp() async throws {
        try await super.setUp()
        let page = Data(Self.page.utf8)
        let font = try Data(contentsOf: URL(filePath: "/System/Library/Fonts/Supplemental/Georgia.ttf"))
        fonts = try FixtureServer { path in
            path.hasSuffix("/") ? .init(body: page) : .init(headers: [("Content-Type", "font/ttf"), ("Cache-Control", "max-age=600")], body: font)
        }
    }

    override func tearDown() async throws {
        fonts?.stop()
        try await super.tearDown()
    }

    /// Its text holds only lowercase letters and spaces, which `used` covers. Every font under `unused` waits for
    /// something the page does not do: draw another character, weight or style, show what it hides or keeps empty, or
    /// use a family it only declares.
    ///
    /// It leaves out what a page itself does when its layout changes, as when a window is resized: an ellipsis or a
    /// hyphen where words no longer fit, a tab character WebKit measures only in some layouts, a container query. Any
    /// Boost that hides or moves a part of a page can cause those.
    static let page = """
        <!doctype html><html lang="en"><meta charset="utf-8"><title>Fonts</title>
        <style>
        @font-face { font-family: Page; src: url(used/page); unicode-range: U+20, U+61-7A }
        @font-face { font-family: Page; src: url(unused/characters); unicode-range: U+0-1F, U+21-60, U+7B-10FFFF }
        @font-face { font-family: Page; font-weight: 900; src: url(unused/heavy) }
        @font-face { font-family: Page; font-style: italic; src: url(unused/italic) }
        \((["Root", "Empty", "Hidden", "Declared", "Last"] + Boost.genericFonts)
            .map { "@font-face { font-family: '\($0)'; src: url(unused/\($0)) }" }.joined(separator: "\n"))
        html { font-family: Root } body, input, textarea, button, select { font-family: Page }
        ul { list-style: none } q { quotes: none }
        </style><body><p>plain words that go on for a while</p><a href="#">a link</a><ul><li>an item</li><li>another item</li></ul><q>quoted words</q><input value="typed words"><input placeholder="placeholder words"><textarea>more typed words</textarea><button>a button</button><select><option>an option</option></select><table><tr><td>a cell</td><td>another cell</td></tr></table><svg width="200" height="30"><text y="20">drawn words</text></svg><div style="font-family: Empty"></div><div style="font-family: Hidden; display: none">hidden words</div></body></html>
        """

    /// Opens a page of its own, so a font one case fetched is still unused in the next, and draws it.
    func openPage(_ name: String) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        tab.load(fonts.url("/\(name)/"))
        try await wait("the page \(name)") { tab.url == self.fonts.url("/\(name)/") && !tab.isLoading }
        try await waitForLoad(tab, title: "Fonts")
        try await draw("", in: tab)
        try await wait("the page's own font") { self.fonts.requests.contains { $0.path == "/\(name)/used/page" } }
        XCTAssertEqual(unused(name), [], "a page with no Boost")
        return tab
    }

    /// Puts `css` on the page the way a Boost's is, in an adopted sheet, and draws the page.
    func draw(_ css: String, in tab: BrowserTab) async throws {
        let text = String(decoding: try JSONEncoder().encode([css]), as: UTF8.self)
        try await js("const sheet = new CSSStyleSheet(); sheet.replaceSync(\(text)[0]); document.adoptedStyleSheets = [sheet]; return document.body?.offsetHeight ?? 0", in: tab)
        _ = try await tab.webView?.takeSnapshot(configuration: nil)
    }

    func unused(_ name: String) -> Set<String> {
        let folder = "/\(name)/unused/"
        return Set(fonts.requests.map(\.path).filter { $0.hasPrefix(folder) }.map { String($0.dropFirst(folder.count)) })
    }

    /// Values that between them give every property on the list at least one WebKit takes.
    static let values = [
        "0", "3", "9px", "-4px", "1.5em", "40%", "30vw", "2 / 3", "1fr 2fr", "9px 20px", "1 1 40px", "'a b'",
        "auto", "none", "normal", "red", "currentcolor", "center", "left", "right", "top", "bottom", "start", "end", "justify",
        "hidden", "clip", "scroll", "text", "baseline", "middle", "text-top", "super", "stretch", "space-between",
        "absolute", "fixed", "sticky", "row-reverse", "column", "wrap", "dense", "min-content", "fit-content",
        "border-box", "cover", "contain", "repeat-x", "solid", "double", "wavy", "underline", "line-through", "from-font",
        "multiply", "isolate", "thin", "all", "collapse", "separate", "break-all", "break-word", "anywhere", "nowrap", "pre",
        "underline wavy red", "1px solid red", "1px 2px 3px red", "blur(1px)", "linear-gradient(red, blue)",
        "rotate(4deg)", "scale(1.2)", "4deg",
    ]

    /// One value or more of every property on the list, on every element of the page, then each look and hidden part.
    func testASharedBoostFetchesNoFontThePageDeclares() async throws {
        let tab = try await openPage("shared")
        let names = LooksOnlyCSS.properties.sorted()
        let lists = String(decoding: try JSONEncoder().encode([names, Self.values]), as: UTF8.self)
        let supported = try await js("""
            const [names, values] = \(lists);
            return Object.fromEntries(names.map(name => [name, values.filter(value => CSS.supports(name, value))]));
            """, in: tab)
        let taken = try XCTUnwrap(supported as? [String: [String]])

        var boosts = [SharedBoost]()
        for name in names {
            let kept = name == "font-family" ? Boost.genericFonts : LooksOnlyCSS.values[name].map { [$0] } ?? taken[name] ?? []
            XCTAssertFalse(kept.isEmpty, "WebKit takes no value here for \(name), so nothing tries it")
            boosts += kept.map { SharedBoost(name: name, site: "127.0.0.1", css: "* { \(name): \($0) !important }") }
        }
        boosts += Boost.genericFonts.map { SharedBoost(name: "font", site: "127.0.0.1", look: .init(font: $0)) }
        boosts += [Boost.sizeRange.lowerBound, 20, Boost.sizeRange.upperBound].map {
            SharedBoost(name: "size", site: "127.0.0.1", look: .init(textSize: $0))
        }
        boosts.append(SharedBoost(name: "tint", site: "127.0.0.1", look: .init(tint: "#ffad33")))
        boosts.append(SharedBoost(name: "hidden", site: "127.0.0.1", hidden: ["p", "li:first-child"]))

        var fetched = Set<String>()
        for shared in boosts {
            try shared.check()
            try await draw(shared.boost(source: .shared).style, in: tab)
            let new = unused("shared").subtracting(fetched)
            XCTAssertEqual(new, [], "\(shared.css) \(shared.look) \(shared.hidden)")
            fetched.formUnion(new)
        }
        // A font asked for last arrives last, so once the server has seen it nothing above is still on its way.
        try await draw("p { font-family: Last }", in: tab)
        try await wait("the last font") { self.unused("shared").contains("Last") }
        XCTAssertEqual(unused("shared").subtracting(fetched), ["Last"])
    }

    /// The same page does fetch them for a person's own Boost, so the check above can fail; none of these is shareable.
    func testWhatASharedBoostMayNotDoFetchesThem() async throws {
        let cases: [(name: String, css: String, font: String)] = [
            ("text-transform", "p { text-transform: uppercase }", "characters"),
            ("small-caps", "p { font-variant: small-caps }", "characters"),
            ("content", "p::after { content: 'Z' }", "characters"),
            ("list-marker", "ul { list-style: decimal inside }", "characters"),
            ("weight", "p { font-weight: 900 }", "heavy"),
            ("style", "p { font-style: italic }", "italic"),
            ("family", "p { font-family: Declared }", "Declared"),
            ("quoted", "p { font-family: 'serif' }", "serif"),
            ("inherit", "body { font-family: inherit }", "Root"),
            ("display", "div { display: block !important }", "Hidden"),
            ("underline", "* { text-decoration: underline }", "Root"),
            ("unit", "div { width: 2ch }", "Hidden"),
            ("pseudo-element", "*::before { color: red }", "Empty"),
        ]
        var own = cases.map { (name: $0.name, boost: SharedBoost(name: "Own", site: "127.0.0.1", css: $0.css).boost(source: .local), font: $0.font) }
        own.append(("letter-case", SharedBoost(name: "Own", site: "127.0.0.1", look: .init(letterCase: "uppercase")).boost(source: .local), "characters"))
        for (name, boost, font) in own {
            XCTAssertThrowsError(try SharedBoost(boost).check(), name)
            let tab = try await openPage(name)
            try await draw(boost.style, in: tab)
            try await wait("\(name) to fetch \(font)") { self.unused(name).contains(font) }
        }
    }
}
