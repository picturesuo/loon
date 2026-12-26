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
/// The drawing of Loon on the start tab searches a stand-in for Wikipedia. The intent is its approved plan: visitors
/// search the web in it, nothing is fetched until they do, and without JavaScript the picture stays.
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

    /// Without --sign-up nobody meets the form, by tab, key, link or address.
    func testSignUpStaysHiddenUntilTheBuildShowsIt() async throws {
        try await open("#join", signUp: false)
        try await expect(Self.openTab, "home-title")
        try await press("7")
        try await expect(Self.openTab, "home-title")
        let text = try await read(Self.shownText)
        XCTAssertFalse(text.contains("Sign up"), text)
        XCTAssertFalse(text.contains("Get an email"), text)
        try await press("5")
        try await expect("document.querySelector('.free .section-head p').innerText.includes('no account to sign up for')", "true")
    }

    func testTheShownTabOpensByKeyAndLinkAndTheSiteStillPromisesNoAccount() async throws {
        try await open("", signUp: true)
        try await press("7")
        try await expect(Self.openTab, "join-title")
        try await expect("location.hash", "#join")
        try await press("Escape")
        try await run("document.querySelector('.home a[href=\"#join\"]').click()")
        try await expect(Self.openTab, "join-title")
        try await run("document.getElementById('join-skip').click()")
        try await expect(Self.openTab, "download-title")
        try await press("5")
        try await expect("document.querySelector('.free .section-head p').innerText.includes('no ads and no account needed.')", "true")
        try await expect("document.querySelector('.free td').innerText", "$0, no subscription, no account")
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

    func testTheDrawingOfLoonFetchesNothingUntilAVisitorSearchesIt() async throws {
        try await open("", signUp: false, wikipedia: true)
        try await expect(Self.openPage, "Field notes")
        for step in ["space", "split", "peek"] { try await run("document.querySelector('[data-step=\(step)]').click()") }
        try await expect("document.querySelectorAll('.ld-step.done').length", "3")
        try await press("Escape")
        try await press("t")
        try await run("""
            const words = document.querySelector('.ld-lf input'); words.value = 'common loon'
            words.dispatchEvent(new Event('input', { bubbles: true }))
            """)
        XCTAssertEqual(sent, [])
        try await expect("performance.getEntriesByType('resource').filter(e => !e.name.startsWith(location.origin)).length", "0")

        try await run("document.querySelector('.ld-lf input').dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))")
        try await expect("[...document.querySelectorAll('.ld-hit')].map(e => e.innerText.split('\\n')[0]).join()", "Common loon,Loon")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php"])
        XCTAssertEqual(service.requests.first?.query?.contains("srsearch=common%20loon"), true)

        try await run("document.querySelector('.ld-hit').click()")
        try await expect("document.querySelector('.ld-ext')?.innerText", "The common loon or great northern diver is a large member of the loon, or diver, family of birds.")
        XCTAssertEqual(service.requests.map(\.path), ["/w/api.php", "/api/rest_v1/page/summary/Common_loon"])
    }

    func testWithoutJavaScriptThePictureOfLoonStays() async throws {
        try await open("", signUp: false, wikipedia: true, javaScript: false)
        try await expect("document.querySelector('#loon-demo img').naturalWidth > 0", "true")
        try await expect("document.querySelectorAll('.ld-win').length", "0")
    }

    // MARK: The page

    private static let openPage = "document.querySelector('.ld-side [aria-current=page] .ld-t')?.innerText"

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

    private func open(_ hash: String, signUp: Bool, answer: String = "200 OK", held: Bool = false, wikipedia: Bool = false, javaScript: Bool = true) async throws {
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
        let build = Process()
        build.executableURL = URL(filePath: "/bin/sh")
        build.arguments = [Self.root.appending(path: "site/build.sh").path, folder.path] + (signUp ? ["--sign-up"] : [])
        build.standardOutput = FileHandle.nullDevice
        try build.run()
        build.waitUntilExit()
        XCTAssertEqual(build.terminationStatus, 0)
        let base = service.base.absoluteString
        site = try FixtureServer { path in
            let name = path == "/" ? "index.html" : String(path.dropFirst())
            guard var body = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
            let outside = ["index.html": "https://join.loonbrowser.com", "demo/demo.js": "https://en.wikipedia.org"]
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

    private func press(_ key: String) async throws {
        try await run("document.body.dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', bubbles: true, cancelable: true }))")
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
