// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The Boost plan's share piece: a Boost travels as a versioned `.loonboost` file or a `loon://boost#` link with
/// no script field, and takes only CSS on Loon's list of looks, so nothing in it loads a file.
struct BoostShareTests {
    static let readable = SharedBoost(
        name: "Readable", site: "news.ycombinator.com", about: "Larger serif text in a centred column.", by: "Loon",
        hidden: ["#hnmain > tbody > tr:first-child img"],
        look: .init(font: "ui-serif", textSize: 18, tint: "#ffad33"),
        css: "#hnmain { max-width: 860px; margin: 0 auto; }\n.comment { line-height: 1.5; }")

    @Test func fileAndLinkCarryTheSameBoost() throws {
        let data = try Self.readable.data()
        #expect(try SharedBoost(data: data) == Self.readable)
        let link = try Self.readable.link()
        #expect(link.scheme == "loon" && link.host() == "boost")
        #expect(link.query == nil, "the Boost rides after #, which no server is sent")
        #expect(try SharedBoost(link: link) == Self.readable)
    }

    /// The format is a promise: a version 1 file written by hand reads as written, and the file names its version.
    @Test func readsAVersionOneFile() throws {
        let file = """
            {
              "loonBoost" : 1,
              "name" : "Hide Shorts",
              "site" : "youtube.com",
              "hidden" : [ "ytd-reel-shelf-renderer" ],
              "look" : { "textSize" : 18 },
              "script" : "alert(1)"
            }
            """
        let shared = try SharedBoost(data: Data(file.utf8))
        #expect(shared == SharedBoost(name: "Hide Shorts", site: "youtube.com", hidden: ["ytd-reel-shelf-renderer"],
                                      look: .init(textSize: 18)))
        let boost = shared.boost(source: .shared)
        #expect(boost.scriptText == "", "a shared script is never kept")
        #expect(boost.source == .shared)
        let written = try #require(String(data: try shared.data(), encoding: .utf8))
        #expect(written.contains("\"loonBoost\" : 1"))
        #expect(!written.contains("script"))
    }

    /// A link written by another program to the format, deflated (raw DEFLATE) and base64url without padding, opens:
    /// this one was made with Python's zlib (wbits -15), not with Loon.
    @Test func readsALinkAnotherProgramWrote() throws {
        let link = try #require(URL(string: "loon://boost#HctBCoAgEAXQqwzTNoIWQrjsBtEJQmYhqSM5QSTevbHd5_3_KwbmtDIXQQvzCJiOSBpxuz0JKhQvP9BzxBxochw76-9Urij0yO7fvpmXpo0rpe8zVHAc-LIwGGOgYfsA"))
        #expect(try SharedBoost(link: link) == SharedBoost(name: "Quiet", site: "example.com", look: .init(textSize: 18),
                                                          css: "p { color: #555 }"))
    }

    /// A link of a few hundred characters may deflate a Boost far past the file limit; Loon stops unpacking one
    /// byte past it. A link cut short is not a Boost.
    @Test func refusesALinkThatUnpacksPastTheLimitOrIsCutShort() throws {
        // 300,000 spaces in the CSS, deflated by Python's zlib to 483 characters.
        let large = "loon://boost#7cgxCoRAEADBrxwTy4Gp4f1EZAPBdYQ1EA7_rn5DqqKm_7Fkrr_MtsfQd7GOtcQQR3TR5v3Jcox1W8p3ynrPqbX7fQ"
            + String(repeating: "A", count: 386) + "4EXivAA"
        #expect(throws: SharedBoost.Problem.tooLarge) { try SharedBoost(link: try #require(URL(string: large))) }
        let whole = try Self.readable.link().absoluteString
        #expect(throws: SharedBoost.Problem.notABoost) {
            try SharedBoost(link: try #require(URL(string: String(whole.prefix(whole.count - 12)))))
        }
    }

    @Test func refusesWhatIsNotAVersionOneBoost() {
        #expect(throws: SharedBoost.Problem.newerVersion) {
            try SharedBoost(data: Data(#"{"loonBoost": 2, "name": "Later", "site": "example.com"}"#.utf8))
        }
        #expect(throws: SharedBoost.Problem.notABoost) { try SharedBoost(data: Data(#"{"name": "No version"}"#.utf8)) }
        #expect(throws: SharedBoost.Problem.notABoost) { try SharedBoost(data: Data("<html></html>".utf8)) }
        #expect(throws: SharedBoost.Problem.notABoost) { try SharedBoost(link: URL(string: "loon://boost#not-base64!")!) }
        #expect(throws: SharedBoost.Problem.notABoost) { try SharedBoost(link: URL(string: "loon://other#e30")!) }
    }

    /// Everything outside the list is refused by name, both when opened and when shared: what fetches a file, takes a
    /// value from the page, picks another face of a page's font, or draws characters or text the page did not.
    @Test(arguments: [
        ("background: url(https://example.com/a)", "url()"),
        ("background: URL( 'https://example.com/a' )", "url()"),
        ("background: \\75 rl(https://example.com/a)", "url()"),
        ("background: \\000075\\72\\6c(https://example.com/a)", "url()"),
        ("background: u\\rl(https://example.com/a)", "url()"),
        // An accent after the bracket joins it in a Swift `Character`; CSS still reads `url(`.
        ("background: url(\u{301}a)", "url()"),
        ("background: image-set('https://example.com/a.png' 1x)", "image-set()"),
        ("background: -webkit-image-set('https://example.com/a.png' 1x)", "-webkit-image-set()"),
        ("background: src('https://example.com/a.png')", "src()"),
        ("background: s\\72 c('https://example.com/a.png')", "\\"),
        ("background/* x */: VAR(--page-image)", "var()"),
        ("width: env(--page-width)", "env()"),
        ("width: attr(data-width px)", "attr()"),
        ("--page-font: PageFont", "--page-font"),
        ("-webkit-mask-box-image: none", "-webkit-mask-box-image"),
        ("animation: page-animation 1s", "animation"),
        ("font: 600 14px/1.4 serif", "font"),
        ("FONT-WEIGHT: 900", "font-weight"),
        ("font-style: italic", "font-style"),
        ("all: revert", "all"),
        ("text-transform: uppercase", "text-transform"),
        ("t\\65xt-transform: uppercase", "t\\65xt-transform"),
        ("font-variant: small-caps", "font-variant"),
        ("content: 'Z'", "content"),
        ("list-style: decimal", "list-style"),
        ("display: block", "display: block"),
        ("display: revert !important", "display: revert"),
        ("visibility: visible", "visibility: visible"),
        ("text-decoration: underline", "text-decoration: underline"),
        ("text-decoration-line: underline", "text-decoration-line"),
        ("width: 2ch", "the unit ch"),
        ("width: calc(1px + .5EX)", "the unit ex"),
        ("margin: 0 -1.5e1lh", "the unit lh"),
        ("background: inherit", "inherit"),
        ("color: red; } p { text-transform: uppercase", "text-transform"),
        ("color: red; p { color: blue }", "nested rules"),
    ])
    func refusesWhatIsNotOnTheList(declaration: String, what: String) {
        refuses("input:hover { \(declaration) }", .notLooks(what))
    }

    /// Where a rule applies may depend on the page and the pointer, never on what a field holds, and never names a
    /// pseudo-element, whose font WebKit loads. The parts a Boost hides follow the same rule.
    @Test(arguments: [
        ("input[value^='a']", "[value]"),
        ("input[ *|VALUE\n*= a ]", "[value]"),
        ("input[v\\61 lue]", "[value]"),
        ("input:checked", ":checked"),
        ("p:not(input:valid ~ p)", ":valid"),
        ("p::before", "::before"),
        ("p:first-letter", ":first-letter"),
        ("p:\\61 fter", ":\\61"),
    ])
    func refusesSelectorsPastWhereAPartIs(selector: String, what: String) {
        refuses("a { color: red } \(selector) { color: red }", .notLooks(what))
        refuses("@media print { \(selector) { color: red } }", .notLooks(what))
        var shared = Self.readable
        shared.hidden = [selector]
        #expect(throws: SharedBoost.Problem.notLooks(what)) { try shared.check() }
    }

    @Test(arguments: [
        ("@import 'https://example.com/a.css';", "@import"),
        ("a { color: red } @import 'https://example.com/a.css'", "@import"),
        ("@\\69mport 'https://example.com/a.css';", "@\\69mport"),
        ("@font-face { font-family: X; src: local(Georgia) }", "@font-face"),
        ("@media print { @font-face { font-family: X } }", "@font-face"),
        ("@counter-style page { symbols: Z }", "@counter-style"),
        ("@property --page { syntax: '*' }", "@property"),
        ("--> @import 'https://example.com/a.css';", "-->"),
    ])
    func refusesOtherAtRules(css: String, what: String) { refuses(css, .notLooks(what)) }

    /// CSS that ends a string or a bracket in a surprising place could show a CSS reader a rule Loon did not see.
    @Test(arguments: ["a { color: red } }", "a { width: calc(1px } b { color: red }", "a) { color: red }",
                      "a[title='x\n'] { color: red }", "a { color: red; red }"])
    func refusesCSSItCannotRead(css: String) { refuses(css, .unreadableCSS) }

    /// Naming a font starts the page fetching it when the page declared a web font by that name, Loon's fonts'
    /// names included, and `inherit` and its kind take the page's own font back. Only generic families pass.
    @Test(arguments: [
        ("PageFont", "PageFont"),
        ("serif, 'Page Font', serif", "'Page Font'"),
        ("\"serif\"", "\"serif\""),
        ("Georgia, serif", "Georgia"),
        ("Page serif !important", "Page serif"),
        // CSS's whitespace is space, tab and line breaks only: WebKit reads a family "serif\u{A0}" a page may declare.
        ("serif\u{A0}", "serif\u{A0}"),
        ("serif, INHERIT", "INHERIT"),
        ("revert-layer", "revert-layer"),
    ])
    func refusesFontsAPageCouldLoad(family: String, name: String) {
        refuses("p { font-family: \(family) }", .pageFont(name))
    }

    /// A comment's marks inside a string are text, so what stands between two such strings is still read.
    @Test func readsBetweenStringsThatLookLikeComments() {
        refuses("a[title='/*'] { color: red } p { font-family: PageFont } b[title='*/'] { color: red }", .pageFont("PageFont"))
        refuses("a[title=\"\\\" /*\"] { color: red } p { content: '' } b[title='*/'] { color: red }", .notLooks("content"))
    }

    func refuses(_ css: String, _ problem: SharedBoost.Problem, sourceLocation: SourceLocation = #_sourceLocation) {
        var shared = Self.readable
        shared.css = css
        #expect(throws: problem, sourceLocation: sourceLocation) { try shared.check() }
        #expect(throws: problem, sourceLocation: sourceLocation) { try shared.data() }
        #expect(throws: problem, sourceLocation: sourceLocation) { try shared.check(fonts: .loons) }
    }

    /// The refusal quotes a name short enough that the sheet saying so keeps its reason and OK on screen.
    @Test func aLongNameIsShortenedInTheRefusal() {
        let long = String(repeating: "Page", count: 2000)
        for problem in [SharedBoost.Problem.pageFont(long), .notLooks(long)] {
            #expect(problem.message.contains(long.prefix(60)))
            #expect(problem.message.count < 300)
        }
    }

    @Test(arguments: [
        "a[href*='curl'] { color: #c33 } /* not { called */ .md\\:flex:not([hidden]), .image\\{set { display: none }",
        "p { font-family: ui-serif, serif } h1 { font-family:\tui-sans-serif ,\nsans-serif !important }",
        "@media (max-width: 600px) { @supports (display: grid) { #main { width: calc((100% - 2em) * 0.5) } } } a:hover { color: rgb(0 0 0 / 50%) }",
        "#wide { max-width: none !important; background: linear-gradient(#fff, #1ec); }\r\n#end { color: red",
        "input[data-value='value'], a[title=':checked [value]'], li:nth-child(2n + 1):not(:has(img)) { margin: -.5em 1E1px; white-space: nowrap }",
        "",
    ])
    func plainStylesPass(css: String) throws {
        var shared = Self.readable
        shared.css = css
        try shared.check()
    }

    /// A hidden part becomes `part { display: none }`, so one that closes that rule could add any rule after it. An
    /// accent after a brace joins it in a Swift `Character`; CSS still reads the brace.
    @Test(arguments: ["a { background: red } b", "a {\u{301}x: y }\u{301}, b", "a; b", "a /*", "@media print", ""])
    func refusesHiddenPartsThatAreNotSelectors(part: String) {
        var shared = Self.readable
        shared.hidden = [part]
        #expect(throws: SharedBoost.Problem.badHiddenPart(part)) { try shared.check() }
    }

    @Test func refusesAHiddenPartWithAnAddress() {
        var shared = Self.readable
        shared.hidden = ["a[style*=\\75rl\\28]"]
        #expect(throws: SharedBoost.Problem.notLooks("url()")) { try shared.check() }
    }

    @Test func refusesLooksAndSitesLoonDoesNotOffer() {
        var shared = Self.readable
        shared.look.font = "Comic Sans MS"
        #expect(throws: SharedBoost.Problem.badLook) { try shared.check() }
        shared.look.font = "Charter"
        #expect(throws: SharedBoost.Problem.pageFont("Charter")) { try shared.check() }
        // Another case draws characters a page's font may not have loaded, whichever font the Boost asks for.
        shared.look = .init(font: "serif", letterCase: "uppercase")
        #expect(throws: SharedBoost.Problem.notLooks("letter case")) { try shared.check() }
        shared = Self.readable
        shared.look.tint = "red; background: url(x)"
        #expect(throws: SharedBoost.Problem.badLook) { try shared.check() }
        for site in ["www.youtube.com", "YouTube.com", "youtube.com/feed", "localhost:8080", ""] {
            shared = Self.readable
            shared.site = site
            #expect(throws: SharedBoost.Problem.badSite) { try shared.check() }
        }
    }

    @Test func refusesWhatIsOverItsLimits() throws {
        var shared = Self.readable
        shared.name = String(repeating: "n", count: SharedBoost.nameLimit + 1)
        #expect(throws: SharedBoost.Problem.badName) { try shared.check() }
        shared = Self.readable
        shared.name = "  "
        #expect(throws: SharedBoost.Problem.badName) { try shared.check() }
        shared = Self.readable
        shared.css = String(repeating: "a{}", count: SharedBoost.cssLimit / 3 + 1)
        #expect(throws: SharedBoost.Problem.tooLarge) { try shared.check() }
        shared = Self.readable
        shared.hidden = (0...SharedBoost.hiddenLimit).map { "#part\($0)" }
        #expect(throws: SharedBoost.Problem.tooManyHidden) { try shared.check() }
        #expect(throws: SharedBoost.Problem.tooLarge) {
            try SharedBoost(data: Data(count: SharedBoost.fileLimit + 1))
        }
        // Within every text limit, but each control character is six bytes in the file (`\u0001`): over the file
        // limit, which Loon would refuse to open, so it refuses to write it.
        shared = Self.readable
        shared.css = "/*" + String(repeating: "\u{1}", count: SharedBoost.cssLimit - 4) + "*/"
        shared.hidden = (0..<SharedBoost.hiddenLimit).map { "#p\($0)" + String(repeating: "\u{1}", count: SharedBoost.selectorLimit - 8) }
        try shared.check()
        #expect(throws: SharedBoost.Problem.tooLarge) { try shared.data() }
        #expect(throws: SharedBoost.Problem.tooLarge) { try shared.link() }
    }

    /// A person's own Boost keeps the font they chose; its shared copy carries the generic family nearest it.
    @Test(arguments: [("Charter", "serif"), ("Georgia", "serif"), ("Helvetica Neue", "sans-serif"),
                      ("Futura", "sans-serif"), ("Menlo", "monospace")])
    func aLoonFontSharesAsItsGenericFamily(font: String, generic: String) throws {
        var boost = try #require(Boost(name: "Calm", url: URL(string: "https://example.com/")!))
        boost.look.font = font
        let shared = SharedBoost(boost)
        #expect(shared.look.font == generic)
        #expect(try SharedBoost(data: try shared.data()).look.font == generic)
    }

    /// The ready-made Boosts inside Loon are Loon's own, so their look may name its fonts.
    @Test func readyMadeBoostsMayNameLoonsFonts() throws {
        let file = Data(#"{"loonBoost": 1, "name": "Readable", "site": "news.ycombinator.com", "look": {"font": "Charter"}}"#.utf8)
        #expect(try SharedBoost(data: file, fonts: .loons).look.font == "Charter")
        #expect(throws: SharedBoost.Problem.pageFont("Charter")) { try SharedBoost(data: file) }
    }

    @Test func aLibraryBoostSharesWithoutItsScript() throws {
        var boost = try #require(Boost(name: "Calm", url: URL(string: "https://www.example.com/a")!))
        boost.css = "body { color: #333 }"
        boost.scriptText = "document.title = 'x'"
        let shared = SharedBoost(boost)
        #expect(shared.site == "example.com")
        let back = try SharedBoost(link: try shared.link()).boost(source: .shared)
        #expect(back.css == boost.css && back.scriptText.isEmpty && back.site == "example.com")
    }

    @Test func namesBoostAddresses() {
        #expect(SharedBoost.isBoostAddress(URL(string: "loon://boost#e30")!))
        #expect(SharedBoost.isBoostAddress(URL(fileURLWithPath: "/tmp/Readable.loonboost")))
        #expect(!SharedBoost.isBoostAddress(URL(fileURLWithPath: "/tmp/Readable.json")))
        #expect(!SharedBoost.isBoostAddress(URL(string: "https://loonbrowser.com/boost#e30")!))
    }
}
