// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import Synchronization
import XCTest
@testable import LoonBrowser

/// The offer of Touch ID after a password sign-in, on WebKit here and on Chromium in `ChromiumPasskeyOfferTests`.
/// Intent: "see if you can make it a default option to set one with every new app", and the approved plan for it.
///
/// The site is served on `localhost`, whose published file no test can serve at its real address, so `fetch` answers
/// for it; `PasskeySiteRuleTests` owns which address is asked and opened.
class PasskeyOfferTests: ShellTestCase {
    class var engine: BrowserEngine { .webkit }
    private var site: FixtureServer!
    /// The addresses Loon asked for a published file.
    private let asked = Asked()
    private let original = (fetch: PasskeyOffer.fetch, hasTouchID: PasskeyOffer.hasTouchID)
    private static let setupPage = "https://localhost/account/passkeys"

    override func setUp() async throws {
        try XCTSkipUnless(PasskeyKey.isAvailable, "this Mac has no Secure Enclave")
        try await super.setUp()
        site = try FixtureServer(routes: Self.routes)
        PasskeyOffer.settle = .milliseconds(200)
        PasskeyOffer.hasTouchID = { true }
        publish(#"{"enroll": "\#(Self.setupPage)"}"#)
        if Self.engine == .chromium {
            ChromiumShutdown.registerOnce()
            let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
            ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
            let id = try XCTUnwrap(window.createProfile(engine: .chromium))
            profileIDs.insert(id.rawValue)
            window.newTab()
        }
        try keepPasswordsQuiet(in: window.profileID)
    }

    /// The sign-ins here send a password, which Loon asks to save before it offers Touch ID; `PasswordManagerTests`
    /// owns the two together, so these profiles never save one for the site.
    private func keepPasswordsQuiet(in profile: ProfileID) throws {
        try XCTUnwrap(browser.passwordStore(for: profile)).setNever("localhost")
    }

    override func tearDown() async throws {
        guard let site else { return }
        site.stop()
        try await super.tearDown()
        PasskeyOffer.settle = .seconds(1.5)
        PasskeyOffer.seen = .seconds(3)
        (PasskeyOffer.fetch, PasskeyOffer.hasTouchID) = original
    }

    func testAFinishedPasswordSignInOffersTouchIDOnceAndSetUpOpensTheSitesPage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.engine, Self.engine)
        try await visit("/home", "Harbor", in: tab)
        try await expectNoOffer(in: tab, "nobody signed in")
        try await visit("/enter", "Sign in", in: tab)
        try await send("wrong", leadingTo: "Try again", in: tab)
        try await expectNoOffer(in: tab, "a wrong password")
        try await send("right, with a code", leadingTo: "Enter the code", in: tab)
        try await expectNoOffer(in: tab, "a code step")
        try await go(to: "/challenge/phone", "Check your phone", in: tab)
        try await expectNoOffer(in: tab, "a step on the phone, which shows no field")
        XCTAssertEqual(asked.addresses, [], "and the site was asked for nothing")

        try await go(to: "/home", "Harbor", in: tab)
        try await wait("the offer") { !tab.prompts.isEmpty }
        let prompt = try XCTUnwrap(tab.prompts.first), bar = window.content.promptBar
        XCTAssertEqual(prompt.kind, .passkeyOffer)
        XCTAssertEqual(prompt.title, "http://localhost:\(site.port) can sign you in with Touch ID.")
        XCTAssertEqual([bar.secondaryButton.title, bar.primaryButton.title], ["Not Now", "Set Up"])
        try await savePrompt("offer")
        XCTAssertEqual(asked.addresses, ["https://localhost/.well-known/passkey-endpoints"])

        try press("\r", keyCode: 36)
        XCTAssertFalse(prompt.isResolved, "Return presses neither button")

        bar.primaryButton.performClick(nil)
        let opened = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(opened === tab, "in a new tab, in front")
        XCTAssertEqual(opened.url?.absoluteString, Self.setupPage)
        XCTAssertEqual(try store.contents().offered, ["localhost"])

        window.select(node: tab.nodeID)
        try await signIn(in: tab)
        try await expectNoOffer(in: tab, "offered before")
    }

    func testNotNowEndsTheOfferForThisSiteInThisProfile() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await signIn(in: tab)
        try await wait("the offer") { !tab.prompts.isEmpty }
        window.content.promptBar.secondaryButton.performClick(nil)
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertTrue(window.selectedTab === tab, "nothing opened")
        try await signIn(in: tab)
        try await expectNoOffer(in: tab, "after Not Now")

        let other = try XCTUnwrap(window.createProfile(engine: Self.engine))
        profileIDs.insert(other.rawValue)
        try keepPasswordsQuiet(in: other)
        let elsewhere = try XCTUnwrap(window.newTab())
        try await signIn(in: elsewhere)
        try await wait("the offer in another profile") { !elsewhere.prompts.isEmpty }
    }

    /// Sites often go on by themselves right after a sign-in. An offer nobody had time to see is not spent on that.
    func testAnOfferTheNextPageTookAwayAtOnceComesBackThere() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        PasskeyOffer.seen = .seconds(600)
        try await signIn(in: tab)
        try await wait("the offer") { !tab.prompts.isEmpty }
        try await go(to: "/news", "News", in: tab)
        try await wait("the offer again") { !tab.prompts.isEmpty }
        PasskeyOffer.seen = .zero
        try await go(to: "/home", "Harbor", in: tab)
        try await expectNoOffer(in: tab, "seen, and left unanswered")
        XCTAssertEqual(try store.contents().offered, ["localhost"])
    }

    func testNoOfferWithTheSwitchOffAPasskeyOrNoPublishedPage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        browser.setOffersTouchID(false)
        try await signIn(in: tab)
        try await expectNoOffer(in: tab, "the switch is off")
        browser.setOffersTouchID(true)

        let passkey = Passkey(id: Data([1]), site: "localhost", userID: Data([2]), account: "sam@example.com", created: Date(), key: Data([3]))
        try store.add(passkey)
        try await signIn(in: tab)
        try await expectNoOffer(in: tab, "the profile has a passkey for the site")
        try store.remove(passkey.id)
        XCTAssertEqual(asked.addresses, [], "the site was asked for nothing")

        for published in [nil, "<!doctype html><title>Not found</title>", #"{"enroll": "https://example.com/passkeys"}"#] {
            publish(published)
            try await signIn(in: tab)
            try await expectNoOffer(in: tab, "published: \(published ?? "nothing")")
        }
        XCTAssertEqual(try store.contents().offered, [], "none of these spent the offer")
    }

    /// Intent, from the approved plan: no offer "when the page asks by itself".
    func testASiteThatAsksToMakeAPasskeyItselfEndsTheOffer() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await signIn(in: tab)
        try await wait("the offer") { !tab.prompts.isEmpty }
        // Refused for its missing account, before any Touch ID box.
        let answer = await PasskeyCenter.shared.answer(1, #"{"create": true, "challenge": "AQID"}"#, gesture: true,
                                                       origin: tab.topOrigin, tab: tab)
        XCTAssertEqual(answer, .notAllowed)
        XCTAssertTrue(tab.prompts.isEmpty)
        try await go(to: "/news", "News", in: tab)
        try await expectNoOffer(in: tab, "the site asked itself")
    }

    /// Intent, from the approved plan: the offer also comes "after the no-passkey notice was shown in that tab and the
    /// person got in another way".
    func testGettingInAnotherWayAfterTheNoPasskeyNoticeOffersToo() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        async let answer = PasskeyCenter.shared.answer(1, #"{"create": false, "challenge": "AQID"}"#, gesture: true,
                                                       origin: tab.topOrigin, tab: tab)
        try await wait("the notice") { !tab.prompts.isEmpty }
        XCTAssertEqual(window.content.promptBar.primaryButton.title, "Sign In Another Way")
        window.content.promptBar.primaryButton.performClick(nil)
        let refused = await answer
        XCTAssertEqual(refused, .notAllowed)
        try await go(to: "/home", "Harbor", in: tab)
        try await wait("the offer") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passkeyOffer)
    }

    func testAPrivateWindowOffersNothing() async throws {
        try XCTSkipIf(Self.engine == .chromium, "private windows run on WebKit")
        let profile = window.profileID
        let target = try XCTUnwrap(browser.openPrivateWindow(extensionsOf: window.profileID))
        let tab = try XCTUnwrap(target.newTab(url: url("/enter")))
        try await waitForLoad(tab, title: "Sign in")
        try await send("right", leadingTo: "Harbor", in: tab)
        try await expectNoOffer(in: tab, "a private window")
        XCTAssertEqual(asked.addresses, [])
        XCTAssertEqual(try PasskeyStore(folder: browser.profileDirectory(profile)).contents().offered, [])
        target.window?.performClose(nil)
    }

    // MARK: Helpers

    private var store: PasskeyStore { PasskeyStore(folder: browser.profileDirectory(window.profileID)) }

    private func url(_ path: String) -> URL { URL(string: "http://localhost:\(site.port)\(path)")! }

    private func publish(_ file: String?) {
        PasskeyOffer.fetch = { [asked] address in
            asked.add(address)
            return file.map { Data($0.utf8) }
        }
    }

    private func visit(_ path: String, _ title: String, in tab: BrowserTab) async throws {
        window.select(node: tab.nodeID)
        try typeAddress(url(path).absoluteString)
        try await wait("\(title) at \(path)") { tab.url == self.url(path) && tab.title == title && !tab.isLoading }
    }

    /// The page goes on by itself or by a click in it.
    private func go(to path: String, _ title: String, in tab: BrowserTab) async throws {
        _ = try? await XCTUnwrap(tab.pageView).runScript("setTimeout(() => location.assign(path)); return 1", arguments: ["path": path])
        try await wait("\(title) at \(path)") { tab.url == self.url(path) && tab.title == title && !tab.isLoading }
    }

    /// Types the password in its field and sends the form.
    private func send(_ password: String, leadingTo title: String, in tab: BrowserTab) async throws {
        let before = tab.committedNavigationCount
        _ = try await XCTUnwrap(tab.pageView).runScript("""
            document.querySelector('[type=password]').focus();
            document.execCommand('insertText', false, password);
            setTimeout(() => document.querySelector('form').requestSubmit());
            return 1;
            """, arguments: ["password": password])
        try await wait(title) { tab.committedNavigationCount > before && tab.title == title && !tab.isLoading }
    }

    private func signIn(in tab: BrowserTab) async throws {
        try await visit("/enter", "Sign in", in: tab)
        try await send("right", leadingTo: "Harbor", in: tab)
    }

    private func expectNoOffer(in tab: BrowserTab, _ why: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the look at the page to end", file: file, line: line) { tab.passkeyOffer.look == nil }
        XCTAssertTrue(tab.prompts.isEmpty, why, file: file, line: line)
    }

    private func press(_ key: String, keyCode: UInt16) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
        _ = window.content.promptBar.answer(key: event)
    }

    private func savePrompt(_ name: String) async throws {
        try await wait("the prompt to show") { !self.window.content.promptBar.isHidden }
        try await saveScreenshot("passkey-\(name)-\(Self.engine)-light", appearance: .aqua)
        try await saveScreenshot("passkey-\(name)-\(Self.engine)-dark", appearance: .darkAqua)
    }

    // MARK: The site

    /// Only the phone step's address says what it is: the others leave the fields to tell.
    nonisolated private static let routes: FixtureServer.Routes = { path in
        let form = """
            <form action="/home"><input type="email" value="sam@example.com"><input type="password" placeholder="Password"><button>Sign in</button></form>
            <script>document.querySelector('form').addEventListener('submit', event => {
              event.preventDefault();
              location.assign({ wrong: '/enter-again', right: '/home' }[document.querySelector('[type=password]').value] || '/step');
            })</script>
            """
        let pages = [
            "/enter": ("Sign in", form), "/enter-again": ("Try again", "<p>That password is wrong.</p>" + form),
            "/step": ("Enter the code", #"<input autocomplete="one-time-code" inputmode="numeric" placeholder="6 digits">"#),
            "/challenge/phone": ("Check your phone", "<p>Tap Yes on your phone to go on.</p>"),
            // As many sites do, the page behind the sign-in keeps a form for it that does not show.
            "/home": ("Harbor", #"<p>Good morning, Sam.</p><div hidden><input type="password"></div>"#), "/news": ("News", "<p>Nothing new.</p>"),
        ]
        return pages[path].map { title, body in
            FixtureServer.Route(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><style>
                :root { color-scheme: light dark } body { font: 15px -apple-system, sans-serif; margin: 180px auto; width: 320px; text-align: center }
                input, button { font: inherit; box-sizing: border-box; width: 100%; padding: 10px; margin: 4px 0; border-radius: 8px; border: 1px solid #8886 }
                </style></head><body><h1>\(title)</h1>\(body)</body></html>
                """.utf8))
        }
    }
}

private final class Asked: Sendable {
    private let list = Mutex<[String]>([])
    var addresses: [String] { list.withLock { $0 } }
    func add(_ address: URL) { list.withLock { $0.append(address.absoluteString) } }
}

/// The same on Chromium, in a Chromium profile.
final class ChromiumPasskeyOfferTests: PasskeyOfferTests {
    override class var engine: BrowserEngine { .chromium }
}
