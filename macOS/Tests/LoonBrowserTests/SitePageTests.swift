// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit
import XCTest

/// Builds the website with `site/build.sh` and uses it in WebKit.
///
/// The Sign up tab runs against a stand-in for the service at join.loonbrowser.com on another origin. The intent is
/// the approved plan for the tab: release emails only, no account, and nothing of it shown until the service answers.
///
/// The page is Loon's own window. The intent is its approved plan: visitors switch spaces, open the launcher, split, peek
/// and search the web in it, nothing is fetched until they search, and without JavaScript every page is there to read.
/// Its maker asked that Command-T work in it, and that the download and the support email each be a page of its own.
///
/// The Christmas look's intent is its approved plan: it shows only for the season, and the page names its maker as a
/// student without saying Harvard backs Loon.
@MainActor
final class SitePageTests: XCTestCase {
    private var service: FixtureServer!
    private var site: FixtureServer!
    private var page: WKWebView!

    override func tearDown() async throws {
        page?.stopLoading()
        site?.stop()
        service?.stop()
        (page, site, service) = (nil, nil, nil)
    }

    /// Without --sign-up nobody meets the form, by row, launcher, link or address.
    func testSignUpStaysHiddenUntilTheBuildShowsIt() async throws {
        try await open("#join", signUp: false)
        try await expect(Self.openTab, "home-title")
        let text = try await read(Self.shownText)
        XCTAssertFalse(text.contains("Sign up"), text)
        XCTAssertFalse(text.contains("Get an email"), text)
        try await press("t")
        try await type("sign up")
        try await expect(Self.launcherRows, "Search Wikipedia for “sign up”")
    }

    func testTheShownSignUpOpensFromTheSidebarTheLauncherAndTheWelcomePage() async throws {
        try await open("", signUp: true)
        for way in ["document.querySelector('.row[href=\"#join\"]').click()", "document.querySelector('.home .about a[href=\"#join\"]').click()"] {
            try await run(way)
            try await expect(Self.openTab, "join-title")
            try await expect("location.hash", "#join")
            try await run("document.querySelector('.row[href=\"#home\"]').click()")
            try await expect(Self.openTab, "home-title")
        }
        try await press("t")
        try await type("sign up")
        try await press("Enter", in: "document.getElementById('typed')")
        try await expect(Self.openTab, "join-title")
        try await run("document.getElementById('join-skip').click()")
        try await expect(Self.openTab, "download-title")
    }

    func testABadEmailIsRefusedOnThePageAndAGoodOneJoinsThenUndoDeletesIt() async throws {
        try await open("#join", signUp: true)
        for bad in ["ada@lake", "ada.byron@lake", "ada,bob@example.com", String(repeating: "a", count: 243) + "@example.com"] {
            try await submit(bad)
            try await expect(Self.error, "That email doesn’t look right.")
        }
        XCTAssertEqual(sent, [])

        try await submit("ada@example.com")
        try await expect(Self.title, "You’re on the list")
        try await expect("document.getElementById('join-line').innerText", "The next Loon goes to ada@example.com.")
        XCTAssertEqual(sent, ["POST /join email=ada%40example.com&website="])

        try await run("document.getElementById('join-undo').click()")
        try await expect(Self.title, "Sign up for Loon")
        XCTAssertEqual(sent.last, "POST /leave email=ada%40example.com&website=")
        XCTAssertEqual(sent.count, 2)
    }

    func testLeavingDeletesTheEmail() async throws {
        try await open("#join", signUp: true)
        try await run("document.getElementById('join-leave').click()")
        try await expect(Self.title, "Leave the list")
        try await submit("ada@example.com")
        try await expect(Self.title, "You’re off the list")
        XCTAssertEqual(sent, ["POST /leave email=ada%40example.com&website="])
    }

    /// A slow service shows the wait and takes one post however often the button is pressed.
    func testWaitingSendsOnceAndAFailureKeepsTheEmailToTryAgain() async throws {
        try await open("#join", signUp: true, answer: "503 Service Unavailable", held: true)
        try await submit("ada@example.com")
        try await expect(Self.send, "Signing up…")
        try await run("document.getElementById('join-send').click()")
        try await wait("the service holds the post") { self.service.isHolding("post") }
        service.release("post")
        try await expect(Self.error, "Couldn’t sign you up. Try again.")
        try await expect(Self.send, "Sign up")
        try await expect("document.getElementById('join-email').value", "ada@example.com")
        XCTAssertEqual(sent.count, 1)
    }

    func testTheFormJoinsAndLeavesWithoutJavaScript() async throws {
        for (button, path) in [("join-send", "/join"), ("join-leave", "/leave")] {
            try await open("#join", signUp: true, javaScript: false)
            try await run("document.getElementById('join-email').value = 'ada@example.com'; document.getElementById('\(button)').click()")
            try await expect("location.pathname", path)
            XCTAssertEqual(sent, ["POST \(path) email=ada%40example.com&website="])
        }
    }

    func testCommandTAndTOpenTheLauncherAndTStaysALetterInAMessage() async throws {
        try await open("", signUp: false)
        let launcher = "document.getElementById('scrim').hidden ? 'shut' : document.activeElement.id"
        for command in [true, false] {
            try await press("t", command: command)
            try await expect(launcher, "typed")
            try await press("Escape")
            try await expect(launcher, "shut")
        }
        // T opens it again at once, before the browser has moved the focus out of the closed launcher by itself.
        try await press("t")
        try await expect(launcher, "typed")
        try await run("""
            for (const key of ['Escape', 't']) {
              document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
            }
            """)
        try await expect(launcher, "typed")
        try await press("Escape")
        try await run("document.querySelector('.fav[href=\"#email\"]').click(); document.getElementById('words').focus()")
        try await press("t", in: "document.getElementById('words')")
        try await expect(launcher, "shut")
        try await press("t", in: "document.getElementById('words')", command: true)
        try await expect(launcher, "typed")
    }

    func testTheWindowFetchesNothingUntilAVisitorSearchesIt() async throws {
        try await open("", signUp: false, wikipedia: true)
        try await run("document.querySelector('[data-step=space]').click()")
        try await expect(Self.openTab, "notes-title")
        try await run("document.querySelector('[data-step=split]').click()")
        try await expect("[...document.querySelectorAll('.pane.on')].map(p => p.id).join()", "notes,map")
        try await run("document.querySelector('[data-step=peek]').click()")
        try await expect("document.querySelector('.peeked')?.id", "calls")
        try await press("Escape")
        try await expect("document.querySelector('.peeked')?.id", "undefined")
        try await press("t")
        try await type("common loon")
        try await expect("[...document.querySelectorAll('.try .done')].map(b => b.dataset.step).join()", "space,launcher,split,peek")
        XCTAssertEqual(sent, [])
        try await expect("performance.getEntriesByType('resource').filter(e => !e.name.startsWith(location.origin)).length", "0")

        try await press("Enter", in: "document.getElementById('typed')")
        try await expect("[...document.querySelectorAll('.hits b')].map(e => e.innerText).join()", "Common loon,Loon")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php"])
        XCTAssertEqual(service.requests.first?.query?.contains("srsearch=common%20loon"), true)

        try await run("document.querySelector('.hits button').click()")
        try await expect("document.querySelector('.article p')?.innerText", "The common loon or great northern diver is a large member of the loon, or diver, family of birds.")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php", "/api/rest_v1/page/summary/Common_loon"])
    }

    func testTheSampleArcSpaceComesOverAndUndoTakesItBack() async throws {
        try await open("#arc", signUp: false)
        let sidebar = "[...document.querySelectorAll('.space:not([hidden]) .space-name, .space:not([hidden]) .row:not([hidden])')].map(e => e.innerText.trim()).join()"
        try await run("document.getElementById('bring').click()")
        try await expect(sidebar, "North Shore,Lake weekend,Trip notes,Lake map")
        try await run("document.getElementById('undo').click()")
        try await expect(Self.openTab, "arc-title")
        try await run("document.querySelector('[data-to=lake]').click()")
        try await expect(sidebar, "Sample tabs,Trip notes,Lake map")
    }

    func testWithoutJavaScriptEveryPageIsThereToRead() async throws {
        try await open("", signUp: false, wikipedia: true, javaScript: false)
        try await expect("document.querySelector('.still img').naturalWidth > 0", "true")
        try await expect("[...document.querySelectorAll('.pane')].filter(p => !p.offsetHeight).map(p => p.id).join()", "join")
        try await expect("document.getElementById('write').getAttribute('href')", "mailto:support@loonbrowser.com?subject=Feature%20request")
    }

    func testTheSupportPageWritesTheEmailTheVisitorSends() async throws {
        try await open("#email", signUp: false)
        try await run("""
            document.querySelector('[value="Bug report"]').click()
            const words = document.getElementById('words'); words.value = 'Tabs & folders\\nWhere?'
            words.dispatchEvent(new Event('input', { bubbles: true }))
            """)
        try await expect("document.getElementById('write').getAttribute('href')",
                         "mailto:support@loonbrowser.com?subject=Bug%20report&body=Tabs%20%26%20folders%0D%0AWhere%3F")
    }

    /// The Download page says what the latest release is, read when the site is built.
    func testTheDownloadPageFollowsTheLatestRelease() async throws {
        let button = "document.querySelector('#get .size').innerText + ' ' + document.getElementById('get').getAttribute('href')"
        let needs = "document.querySelector('.download .fine').innerText"
        let warned = "['Open Anyway', 'Chromium'].filter(w => document.querySelector('.download').innerText.includes(w)).join()"
        let dmg = "https://github.com/picturesuo/loon/releases/download/v0.1.1/Loon-0.1.1-566.dmg"

        try await open("#download", signUp: false, flags: ["--release"], release: Self.release())
        try await expect(button, "149 MB \(dmg)")
        try await expect(needs, "Apple silicon (M1 or later) · macOS 15.4 or later")
        try await expect(warned, "Open Anyway,Chromium")

        try await open("#download", signUp: false, flags: ["--release"], release: Self.release(notarized: true, minimum: "16.0", notes: "Faster."))
        try await expect(needs, "Apple silicon (M1 or later) · macOS 16.0 or later")
        try await expect(warned, "")

        // Nothing readable, and an address outside this project's releases: the page keeps its warnings and links to the list.
        for answer in [[:], Self.release(dmg: "https://example.com/Loon.dmg")] {
            try await open("#download", signUp: false, flags: ["--release"], release: answer)
            try await expect(button, " https://github.com/picturesuo/loon/releases/latest")
            try await expect(warned, "Open Anyway,Chromium")
        }
    }

    func testTheChristmasLookShowsOnlyWhenTheBuildAsksForIt() async throws {
        let usual = "Bring your Arc sidebar home."
        let christmas = "Arc left us a Christmas present: it shut down."
        let picture = "performance.getEntriesByType('resource').some(e => e.name.endsWith('/christmas.png'))"
        for (flags, shown, hidden) in [([], usual, christmas), (["--christmas"], christmas, usual)] {
            try await open("", signUp: false, flags: flags)
            let text = try await read(Self.shownText)
            XCTAssertTrue(text.contains(shown), text)
            XCTAssertFalse(text.contains(hidden), text)
            XCTAssertTrue(text.contains("A Harvard College student from Minnesota builds Loon"), text)
            XCTAssertTrue(text.contains("Not affiliated with Arc, The Browser Company or Harvard University."), text)
            try await expect(picture, flags.isEmpty ? "false" : "true")
        }
    }

    /// The donation button waits for GitHub Sponsors; until then the page offers an email.
    func testTheSponsorPageLinksToGitHubSponsorsOnlyOnceTheBuildSaysItExists() async throws {
        let give = "document.querySelector('.cards .button').checkVisibility() + ' ' + [...document.querySelectorAll('.cards .box:first-child .button')].filter(b => b.checkVisibility()).map(b => b.getAttribute('href')).join()"
        try await open("#sponsor", signUp: false)
        try await expect(give, "false mailto:support@loonbrowser.com?subject=Sponsoring%20Loon")
        try await open("#sponsor", signUp: false, flags: ["--sponsors"])
        try await expect(give, "true https://github.com/sponsors/picturesuo")
    }

    // MARK: The page

    private static let launcherRows = "[...document.querySelectorAll('.hit b')].map(e => e.innerText).join()"

    /// What GitHub answers `gh` for release v0.1.1, shortened to what the build reads.
    private static func release(notarized: Bool = false, minimum: String = "15.4",
                                dmg: String = "https://github.com/picturesuo/loon/releases/download/v0.1.1/Loon-0.1.1-566.dmg",
                                notes: String = "The Chromium engine in this release predates the latest security updates.") -> [String: String] {
        ["latest": """
            {"tag_name": "v0.1.1", "body": "\(notes)", "assets": [
            {"name": "Loon-0.1.1-566.dmg", "browser_download_url": "\(dmg)", "size": 148669097, "url": "https://api.github.com/repos/picturesuo/loon/releases/assets/1"},
            {"name": "release.json", "browser_download_url": "", "size": 1, "url": "https://api.github.com/repos/picturesuo/loon/releases/assets/2"}]}
            """,
         "2": #"{"minimumSystemVersion": "\#(minimum)", "notarized": \#(notarized)}"#]
    }

    /// Wikipedia's answers of December 2026 to a search for "common loon" and for its first result, shortened.
    private nonisolated static let wikipediaAnswers = [
        "/w/api.php": #"""
            {"batchcomplete":"","query":{"searchinfo":{"totalhits":1473},"search":[
            {"ns":0,"title":"Common loon","pageid":183527,"snippet":"The <span class=\"searchmatch\">common</span> <span class=\"searchmatch\">loon</span> or great northern diver (Gavia immer) is a large member of the <span class=\"searchmatch\">loon</span>, or diver, family of birds."},
            {"ns":0,"title":"Loon","pageid":68005,"snippet":"of <span class=\"searchmatch\">loons</span> by Archibald Thorburn."}]}}
            """#,
        "/api/rest_v1/page/summary/Common_loon": #"""
            {"type":"standard","title":"Common loon","description":"Species of freshwater bird",
            "content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/Common_loon"}},
            "extract":"The common loon or great northern diver is a large member of the loon, or diver, family of birds."}
            """#
    ]

    private static let openTab = "document.querySelector('.pane.on').getAttribute('aria-labelledby')"
    private static let title = "document.getElementById('join-title').innerText"
    private static let error = "document.getElementById('join-error').innerText"
    private static let send = "document.getElementById('join-send').innerText"
    private static let shownText = "document.body.innerText"

    private var sent: [String] { service.requests.map { "\($0.method) \($0.path) \($0.body)" } }

    private func open(_ hash: String, signUp: Bool, flags: [String] = [], answer: String = "200 OK", held: Bool = false, wikipedia: Bool = false, javaScript: Bool = true, release: [String: String] = [:]) async throws {
        site?.stop()
        service?.stop()
        service = try FixtureServer { path in
            if wikipedia {
                return Self.wikipediaAnswers[path].map {
                    FixtureServer.Route(headers: [("Content-Type", "application/json"), ("Access-Control-Allow-Origin", "*")], body: Data($0.utf8))
                }
            }
            return FixtureServer.Route(status: answer, headers: [("Content-Type", "text/html"), ("Access-Control-Allow-Origin", "*")],
                                body: Data("<p>Done</p>".utf8), holdKey: held ? "post" : nil, holdsHead: held)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "site-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        // Stands in for gh, so a build reads the test's release and never the network.
        let tools = folder.appendingPathExtension("tools")
        addTeardownBlock { try? FileManager.default.removeItem(at: tools) }
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for (name, answer) in release { try answer.write(to: tools.appending(path: name), atomically: true, encoding: .utf8) }
        let gh = tools.appending(path: "gh")
        try """
            #!/bin/sh
            for last in "$@"; do case "$last" in repos/*|https://*) of="${last##*/}" ;; esac; done
            exec /usr/bin/jq -r "$last" "$(dirname "$0")/$of"
            """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let build = Process()
        build.environment = ["PATH": tools.path + ":/usr/bin:/bin"]
        build.executableURL = URL(filePath: "/bin/sh")
        build.arguments = [Self.root.appending(path: "site/build.sh").path, folder.path] + (signUp ? ["--sign-up"] : []) + flags
        build.standardOutput = FileHandle.nullDevice
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0)
        let base = service.base.absoluteString
        site = try FixtureServer { path in
            let name = path == "/" ? "index.html" : String(path.dropFirst())
            guard var body = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
            let outside = ["index.html": "https://join.loonbrowser.com", "site.js": "https://en.wikipedia.org"]
            if let origin = outside[name] {
                body = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: origin, with: base).utf8)
            }
            let types = ["html": "text/html; charset=utf-8", "css": "text/css", "js": "text/javascript; charset=utf-8", "png": "image/png", "jpg": "image/jpeg"]
            return FixtureServer.Route(headers: [("Content-Type", types[(name as NSString).pathExtension] ?? "application/octet-stream")], body: body)
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = javaScript
        page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        page.load(URLRequest(url: URL(string: site.base.absoluteString + "/" + hash)!))
        try await expect("location.protocol + document.readyState", "http:complete")
    }

    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func submit(_ email: String) async throws {
        try await run("document.getElementById('join-email').value = '\(email)'; document.getElementById('join-send').click()")
    }

    private func press(_ key: String, in target: String = "document.body", command: Bool = false) async throws {
        try await run("\(target).dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', metaKey: \(command), bubbles: true, cancelable: true }))")
    }

    private func type(_ words: String) async throws {
        try await run("typed.value = '\(words)'; typed.dispatchEvent(new Event('input', { bubbles: true }))")
    }

    private func run(_ script: String) async throws { _ = try await page.evaluateJavaScript(script + "; true") }

    private func read(_ script: String) async throws -> String {
        try await page.evaluateJavaScript("String(\(script))") as? String ?? ""
    }

    private func expect(_ script: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        var last = ""
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            last = (try? await read(script)) ?? ""
            if last == value { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("\(script) is \"\(last)\", not \"\(value)\"", file: file, line: line)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
