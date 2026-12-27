// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LocalAuthentication
import LoonCore
import XCTest
@testable import LoonBrowser

/// A site's Make a passkey and Sign in with a passkey, on WebKit here and on Chromium in `ChromiumPasskeyPageTests`,
/// with this Mac's Secure Enclave. Intent: signing in to websites with Touch ID works in Loon as it does in Arc, and
/// the approved plan for it.
///
/// No Touch ID box can show: `asked` stands in for it, and the keys need nobody (`PasskeyKeyTests` owns that a real
/// one refuses without a person).
class PasskeyPageTests: ShellTestCase {
    class var engine: BrowserEngine { .webkit }
    /// The site: a page that makes and uses passkeys and checks them itself, as a real site's server does.
    var site: FixtureServer!
    /// The reason of each Touch ID box Loon would have shown.
    var asked: [String] = []
    /// Keeps the box up, as while the person has not answered yet.
    var holdsBox = false

    override func setUp() async throws {
        try XCTSkipUnless(PasskeyKey.isAvailable, "this Mac has no Secure Enclave")
        try await super.setUp()
        site = try FixtureServer(routes: Self.routes)
        PasskeyCenter.shared.key = PasskeyKey(needsPerson: false) { [weak self] context, _, reason in
            self?.asked.append(reason)
            repeat {
                // An ended request closes its box. Asking whether a context could check anyone shows nothing.
                var problem: NSError?
                if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem),
                   problem?.code == LAError.invalidContext.rawValue { throw LAError(.invalidContext) }
                try await Task.sleep(for: .milliseconds(10))
            } while self?.holdsBox == true
        }
        if Self.engine != .webkit {
            ChromiumShutdown.registerOnce()
            let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
            ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
            let id = try XCTUnwrap(window.createProfile(engine: Self.engine))
            profileIDs.insert(id.rawValue)
            window.newTab()
        }
    }

    override func tearDown() async throws {
        guard let site else { return }
        holdsBox = false
        site.stop()
        try await super.tearDown()
        PasskeyCenter.shared.key = PasskeyKey()
        PasskeyCenter.shared.timeouts = 10...600
    }

    // MARK: Making and using

    func testASiteMakesAPasskeyAndSignsInWithIt() async throws {
        let tab = try await openSite()
        XCTAssertEqual(try store.passkeys(), [])
        let made = try await clicking("return makePasskey({}, 'sam@example.com')", in: tab)
        XCTAssertEqual(made, """
            {"attachment":"platform","attestation":"none","challenge":true,"flags":"45","instance":true,"json":true,\
            "origin":true,"residentKey":true,"sameKey":true,"site":true,"transports":"internal","type":"webauthn.create"}
            """)
        let kept = try XCTUnwrap(store.passkeys().first)
        XCTAssertEqual(kept.site, "localhost")
        XCTAssertEqual(kept.account, "sam@example.com")

        let signedIn = """
            {"account":"sam@example.com","attachment":"platform","challenge":true,"changedMessageRefused":true,"flags":"05",\
            "instance":true,"json":true,"origin":true,"signature":true,"site":true,"type":"webauthn.get"}
            """
        let named = try await clicking("return signIn({ allowCredentials: [{ type: 'public-key', id: made[0].rawId }] })", in: tab)
        XCTAssertEqual(named, signedIn)
        // A site that names no account takes any passkey of its own. Return on the button counts as a click does.
        let unnamed = try await clicking("return signIn({ rpId: 'localhost', userVerification: 'required' })", in: tab, withReturn: true)
        XCTAssertEqual(unnamed, signedIn)
        XCTAssertEqual(asked, ["make a passkey for localhost", "sign in to localhost with a passkey", "sign in to localhost with a passkey"])
    }

    /// Intent, from the approved plan: "With two accounts on one site, Loon's page prompt asks which one."
    func testWithTwoAccountsThePersonChoosesOne() async throws {
        let tab = try await openSite()
        for account in ["sam@example.com", "alex@example.com"] {
            _ = try await clicking("return makePasskey({}, '\(account)')", in: tab)
        }
        asked = []
        try await click("return signIn({})", in: tab)
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passkeyAccount(["alex@example.com", "sam@example.com"]), "newest first")
        try await savePrompt("accounts")
        let buttons = window.content.promptBar.accounts.arrangedSubviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), ["alex@example.com", "sam@example.com"])
        XCTAssertEqual(asked, [], "no box before the choice")
        try XCTUnwrap(buttons.last).performClick(nil)
        let chosen = try await result(in: tab)
        XCTAssertTrue(chosen.contains(#""account":"sam@example.com""#) && chosen.contains(#""signature":true"#), chosen)

        try await click("return signIn({})", in: tab)
        try await wait("the question again") { !tab.prompts.isEmpty }
        window.content.promptBar.secondaryButton.performClick(nil)
        let cancelled = try await result(in: tab)
        XCTAssertEqual(cancelled, "NotAllowedError")
        XCTAssertEqual(asked.count, 1, "Cancel shows no box")
    }

    /// Intent, from WebAuthn: a site that already has a passkey here for the account learns so only once the person
    /// has seen it.
    func testASiteIsToldOfAPasskeyItAlreadyHasOnceThePersonSawIt() async throws {
        let tab = try await openSite()
        // One the site has from another browser is no reason to refuse.
        let second = try await clicking(
            "return makePasskey({ excludeCredentials: [{ type: 'public-key', id: new Uint8Array([7]) }] }, 'sam@example.com')", in: tab)
        XCTAssertEqual(second.first, "{", second)
        try await click("return makePasskey({ excludeCredentials: [{ type: 'public-key', id: made[0].rawId }] }, 'sam@example.com')", in: tab)
        try await wait("the notice") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passkeyNotice(.alreadyMade(account: "sam@example.com")))
        try await savePrompt("already-made")
        window.content.promptBar.primaryButton.performClick(nil)
        let told = try await result(in: tab)
        XCTAssertEqual(told, "InvalidStateError")
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(try store.passkeys().count, 1)
    }

    /// Intent: a sign-in whose passkeys are all in another browser, as an account's second step may ask, says plainly
    /// that Loon has none and what to do, on both engines; Chromium also offers its window for a USB key. Another
    /// site's passkey in the same profile counts for nothing, even named.
    func testASiteWhosePasskeyIsElsewhereGetsANotice() async throws {
        let tab = try await openSite()
        let key = try await PasskeyCenter.shared.key.make(context: LAContext(), reason: "")
        asked = []
        try store.add(Passkey(id: Data([1, 2, 3]), site: "example.com", userID: Data([9]), account: "sam@example.com", created: Date(), key: key.sealed))
        let kind = PagePrompt.Kind.passkeyNotice(.none(takesKeys: Self.engine == .chromium))
        for allowed in ["", "allowCredentials: [{ type: 'public-key', id: new Uint8Array([1, 2, 3]) }]",
                        "allowCredentials: [{ type: 'public-key', id: new Uint8Array([7]), transports: ['internal', 'hybrid'] }]"] {
            try await click("return signIn({ \(allowed) })", in: tab)
            try await wait("the notice") { !tab.prompts.isEmpty }
            XCTAssertEqual(tab.prompts.first?.kind, kind)
            XCTAssertEqual(window.content.promptBar.secondaryButton.isHidden, Self.engine == .webkit)
            try await savePrompt("none")
            window.content.promptBar.primaryButton.performClick(nil)
            let refused = try await result(in: tab)
            XCTAssertEqual(refused, "NotAllowedError")
        }

        // Left open, it must not silence another page.
        try await click("return signIn({})", in: tab)
        try await wait("the notice to leave open") { !tab.prompts.isEmpty }

        // The page asks by itself, as a second step does when it loads: the notice needs no click there.
        let second = try XCTUnwrap(window.newTab())
        try typeAddress(url("/next").absoluteString)
        try await wait("the next page") { second.url == self.url("/next") && !second.isLoading }
        try await keepEngineWindowsAway(from: second)
        let secondStep = "signIn({ allowCredentials: [{ type: 'public-key', id: new Uint8Array([7]) }] })"
        try await unclicked(secondStep, in: second)
        try await wait("the notice there") { !second.prompts.isEmpty }
        XCTAssertEqual(second.prompts.first?.kind, kind)
        let left = try await result(in: tab)
        XCTAssertEqual(left, "NotAllowedError")
        window.content.promptBar.primaryButton.performClick(nil)
        let refused = try await result(in: second)
        XCTAssertEqual(refused, "NotAllowedError")

        // Two pages that take turns still get one each.
        window.select(node: tab.nodeID)
        try await unclicked(secondStep, in: tab)
        try await wait("this page's own") { !tab.prompts.isEmpty }
        window.content.promptBar.primaryButton.performClick(nil)
        _ = try await result(in: tab)
        window.select(node: second.nodeID)
        try await unclicked(secondStep, in: second)
        let again = try await result(in: second)
        XCTAssertEqual(again, "NotAllowedError")
        XCTAssertTrue(second.prompts.isEmpty)
        XCTAssertEqual(asked, [])

        guard Self.engine == .chromium else { return }
        // Asked of Loon's own half: the window Chromium would open is real, and no test opens one.
        for (presses, expected) in [("Escape", PasskeyAnswer.notAllowed), ("Use USB Key", .engine)] {
            async let answer = PasskeyCenter.shared.answer(1, #"{"create": false, "challenge": "AQID", "allow": ["AQID"]}"#,
                                                           gesture: true, origin: second.topOrigin, tab: second)
            try await wait("the notice again") { !second.prompts.isEmpty }
            let bar = window.content.promptBar
            if presses == "Escape" {
                let escape = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                XCTAssertTrue(bar.answer(key: escape))
            } else {
                bar.secondaryButton.performClick(nil)
            }
            let got = await answer
            XCTAssertEqual(got, expected, presses)
        }
    }

    /// Intent: a second step that asks as its page loads works with Loon's passkey, and still no Touch ID box shows
    /// before a click: the person's choice in Loon's list is that click. A page may ask so once.
    func testASignInWithoutAClickAsksThePersonFirst() async throws {
        let tab = try await openSite()
        _ = try await clicking("return makePasskey({}, 'sam@example.com')", in: tab)
        asked = []
        try await unclicked("signIn({ allowCredentials: [{ type: 'public-key', id: made[0].rawId }] })", in: tab)
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passkeyAccount(["sam@example.com"]))
        XCTAssertEqual(asked, [], "no box before the click")
        window.content.promptBar.accounts.arrangedSubviews.compactMap { $0 as? NSButton }.first?.performClick(nil)
        let signedIn = try await result(in: tab)
        XCTAssertTrue(signedIn.contains(#""signature":true"#), signedIn)
        XCTAssertEqual(asked, ["sign in to localhost with a passkey"])

        try await unclicked("signIn({})", in: tab)
        let again = try await result(in: tab)
        XCTAssertEqual(again, "NotAllowedError")
        XCTAssertEqual(asked.count, 1)
    }

    // MARK: Refusing

    /// Intent, from the approved plan: "Wrong site, frame, background tab and missing click must each be refused", with
    /// one request at a time and no IP address.
    func testRequestsFromTheWrongPlaceAreRefused() async throws {
        let tab = try await openSite()
        for wrong in ["makePasskey({ rp: { id: 'example.com', name: 'Example' } })", "signIn({ rpId: 'example.com' })",
                      "signIn({ rpId: 'a.localhost' })", "signIn({ rpId: '' })"] {
            let refused = try await clicking("return \(wrong)", in: tab)
            XCTAssertEqual(refused, "SecurityError", wrong)
        }

        // The page asks by itself. The click above was used up by the request it made.
        try await unclicked("makePasskey({})", in: tab)
        let alone = try await result(in: tab)
        XCTAssertEqual(alone, "NotAllowedError", "without a click")

        // Clicked, but another tab is in front by the time the page asks.
        try await click("return new Promise(shown => window.ask = shown).then(() => makePasskey({}))", in: tab)
        try await waitAsync("the page to hear the click") {
            (try? await self.pageScript("return typeof window.ask", in: tab)) as? String == "function"
        }
        let front = try XCTUnwrap(window.newTab())
        XCTAssertTrue(window.selectedTab === front)
        try await pageScript("window.ask(); return 1", in: tab)
        let behind = try await result(in: tab)
        XCTAssertEqual(behind, "NotAllowedError", "from behind another tab")
        window.close(front)
        window.select(node: tab.nodeID)

        // A frame of another origin, with no word from this page that it may.
        let other = try FixtureServer(routes: { _ in FixtureServer.Route(body: Data(Self.frame.utf8)) })
        defer { other.stop() }
        try await pageScript("""
            window.framed = null;
            addEventListener('message', event => { window.framed = event.data });
            const frame = document.createElement('iframe');
            frame.src = 'http://localhost:\(other.port)/frame';
            document.body.append(frame);
            return 1;
            """, in: tab)
        try await waitAsync("the frame's answer") { (try? await self.pageScript("return window.framed", in: tab)) is String }
        let framed = try await pageScript("return window.framed", in: tab) as? String
        XCTAssertEqual(framed, "NotAllowedError from the engine", "from another site's frame, where Loon answers nothing")

        XCTAssertEqual(asked, [], "none of them asked for a finger")
        XCTAssertEqual(try store.passkeys(), [])

        // One at a time: a second click while a box is up is refused, and the first goes on.
        holdsBox = true
        try await click("return makePasskey({}, 'sam@example.com')", in: tab)
        try await wait("the box") { self.asked.count == 1 }
        try await click("return makePasskey({})", in: tab, keepingResult: true)
        try await waitAsync("the second answer") { await self.answers(in: tab) == 1 }
        holdsBox = false
        try await waitAsync("both answers") { await self.answers(in: tab) == 2 }
        let order = try await pageScript("return window.results.map(r => r[0] === '{' ? 'made' : r).join()", in: tab) as? String
        XCTAssertEqual(order, "NotAllowedError,made")
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(try store.passkeys().map(\.site), ["localhost"])
    }

    func testAPageAtAnIPAddressIsRefused() async throws {
        let tab = try await openSite(host: "127.0.0.1")
        for request in ["makePasskey({})", "signIn({})", "makePasskey({ rp: { id: 'localhost', name: 'Example' } })"] {
            // Loon leaves such a page to the engine. The error's name would not show that: Loon's is the engines' own
            // too, and WebKit gives another while its window has no keyboard focus, as here.
            let engines = try await message(request, in: tab)
            XCTAssertNotEqual(engines, Self.loons, request)
            XCTAssertNotEqual(engines, "answered", request)
        }
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try store.passkeys(), [])
    }

    /// Loon opens no page whose certificate macOS does not trust, and offers no way past it, so none can ask.
    func testAPageWithACertificateErrorNeverOpens() async throws {
        let certificate = try FixtureCertificate()
        let untrusted = try FixtureServer(identity: certificate.identity, routes: Self.routes)
        defer { untrusted.stop() }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("https://localhost:\(untrusted.port)/")
        try await wait("the error") { tab.pageError != nil && !tab.isLoading }
        XCTAssertEqual(untrusted.requests.count, 0, "it was never asked for its page")
        XCTAssertNotEqual(tab.committedURL?.port, Int(untrusted.port), "and never shown")
    }

    // MARK: Ending

    /// Intent: a list or notice the person left open in one tab does not keep passkeys from the next site.
    func testANewClickReplacesAPromptLeftOpenInAnotherTab() async throws {
        let left = try await openSite()
        for account in ["sam@example.com", "alex@example.com"] {
            _ = try await clicking("return makePasskey({}, '\(account)')", in: left)
        }
        try await click("return signIn({})", in: left)
        try await wait("the question") { !left.prompts.isEmpty }

        window.newTab()
        let tab = try await openSite()
        holdsBox = true
        asked = []
        try await click("return makePasskey({}, 'ada@example.com')", in: tab)
        try await wait("the box") { self.asked.count == 1 }
        XCTAssertTrue(left.prompts.isEmpty)
        let replaced = try await result(in: left)
        XCTAssertEqual(replaced, "NotAllowedError")
        // The ended request left the new one its place: a third is refused while the box is up.
        try await click("return makePasskey({})", in: tab, keepingResult: true)
        let third = try await result(in: tab)
        XCTAssertEqual(third, "NotAllowedError")
        holdsBox = false
        try await wait("the new passkey") { (try? self.store.passkeys().last?.account) == "ada@example.com" }
        XCTAssertEqual(asked.count, 1)
    }

    func testAbortTimeoutAndLeavingEndARequest() async throws {
        let tab = try await openSite()
        holdsBox = true
        try await click("window.control = new AbortController(); return makePasskey({}, 'sam', { signal: control.signal })", in: tab)
        try await wait("the box") { self.asked.count == 1 }
        try await pageScript("control.abort(); return 1", in: tab)
        let aborted = try await result(in: tab)
        XCTAssertEqual(aborted, "AbortError")
        let late = try await clicking("return makePasskey({}, 'sam', { signal: AbortSignal.abort(new RangeError('mine')) })", in: tab)
        XCTAssertEqual(late, "RangeError", "the page's own reason, already aborted")
        XCTAssertEqual(asked.count, 1)

        PasskeyCenter.shared.timeouts = 0.2...0.3
        let timedOut = try await clicking("return makePasskey({ timeout: 60000 })", in: tab)
        XCTAssertEqual(timedOut, "NotAllowedError")
        XCTAssertEqual(asked.count, 2)

        PasskeyCenter.shared.timeouts = 10...600
        try await click("return makePasskey({})", in: tab)
        try await wait("the third box") { self.asked.count == 3 }
        try typeAddress(url("/next").absoluteString)
        try await wait("the next page") { tab.url == self.url("/next") && tab.committedNavigationCount == 2 && !tab.isLoading }
        XCTAssertEqual(try store.passkeys(), [], "nothing was made by any of them")

        // Nothing is left waiting: the next request works.
        holdsBox = false
        let made = try await clicking("return makePasskey({})", in: tab)
        XCTAssertEqual(made.first, "{", made)

        // One click may cancel a request and make the next.
        holdsBox = true
        asked = []
        try await click("window.control = new AbortController(); return makePasskey({}, 'sam', { signal: control.signal })", in: tab)
        try await wait("the box") { self.asked.count == 1 }
        try await click("control.abort(); return makePasskey({})", in: tab, keepingResult: true)
        try await wait("the next box") { self.asked.count == 2 }
        holdsBox = false
        try await waitAsync("both answers") { await self.answers(in: tab) == 2 }
        let ends = try await pageScript("return window.results.map(r => r[0] === '{' ? 'made' : r).join()", in: tab) as? String
        XCTAssertEqual(ends, "AbortError,made")
    }

    // MARK: Left to the engine

    /// Intent, from the approved plan: USB keys and phones go on as today, Loon reports Touch ID and no autofill
    /// passkeys. Each request names a site the engine itself refuses before it shows or fetches anything, so no window
    /// opens, and the message says who refused it.
    func testOtherRequestsGoToTheEngineAndTheAnswersAboutThisMacAreTrue() async throws {
        let tab = try await openSite()
        func signInWith(_ transports: String) -> String {
            "signIn({ rpId: 'com', allowCredentials: [{ type: 'public-key', id: new Uint8Array([1])\(transports) }] })"
        }
        for request in ["signIn({ rpId: 'com' })", signInWith(""), signInWith(", transports: ['internal', 'hybrid']")] {
            let platform = try await message(request, in: tab)
            XCTAssertEqual(platform, Self.loons, request)
        }
        // WebKit has no window for these in Loon, so there Loon hears of them, to say so.
        let keysOnly = try await message(signInWith(", transports: ['usb', 'nfc', 'hybrid']"), in: tab)
        XCTAssertEqual(keysOnly == Self.loons, Self.engine == .webkit, keysOnly)
        for request in [
            "makePasskey({ rp: { id: 'com', name: 'Example' }, authenticatorSelection: { authenticatorAttachment: 'cross-platform' } })",
            "makePasskey({ rp: { id: 'com', name: 'Example' }, hints: ['security-key'] })",
            "makePasskey({ rp: { id: 'com', name: 'Example' }, pubKeyCredParams: [{ type: 'public-key', alg: -257 }] })",
            "signIn({ rpId: 'com', hints: ['hybrid'] })",
            "navigator.credentials.get({ mediation: 'conditional', publicKey: { challenge: random(32), rpId: 'com' } })",
        ] {
            let engines = try await message(request, in: tab)
            XCTAssertNotEqual(engines, Self.loons, request)
            XCTAssertNotEqual(engines, "answered", request)
        }
        XCTAssertEqual(asked, [])

        let answers = try await pageScript("""
            const found = PublicKeyCredential.getClientCapabilities ? await PublicKeyCredential.getClientCapabilities() : null;
            return JSON.stringify([await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(),
                                   await PublicKeyCredential.isConditionalMediationAvailable(),
                                   !found || (found.userVerifyingPlatformAuthenticator && found.passkeyPlatformAuthenticator
                                              && !found.conditionalGet && !found.conditionalCreate)]);
            """, in: tab) as? String
        XCTAssertEqual(answers, "[true,false,true]")
    }

    // MARK: Helpers

    var store: PasskeyStore { PasskeyStore(folder: browser.profileDirectory(window.profileID)) }

    private func url(_ path: String, host: String = "localhost") -> URL { URL(string: "http://\(host):\(site.port)\(path)")! }

    func openSite(host: String = "localhost") async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.engine, Self.engine)
        try typeAddress(url("/", host: host).absoluteString)
        try await waitForLoad(tab, title: "Example")
        try await keepEngineWindowsAway(from: tab)
        return tab
    }

    /// A request that reaches Chromium itself by mistake would open its own window on the screen of whoever runs the
    /// tests. In DevTools' virtual environment Chromium looks for no real key and shows no window. Set once a page is
    /// loaded, before anything asks, and kept for the tab's later pages. Without it no test may go on.
    private func keepEngineWindowsAway(from tab: BrowserTab) async throws {
        guard Self.engine == .chromium else { return }
        let browser = try XCTUnwrap(tab.chromiumView?.browser)
        let isSet = await withCheckedContinuation { continuation in
            browser.executeDevToolsMethod("WebAuthn.enable", paramsJSON: #"{"enableUI": false}"#) { continuation.resume(returning: $1) }
        }
        XCTAssertTrue(isSet, "Chromium could still open its window")
        if !isSet { throw CancellationError() }
    }

    @discardableResult
    func pageScript(_ body: String, in tab: BrowserTab) async throws -> Any? {
        if Self.engine == .webkit { return try await js(body, in: tab) }
        return try await XCTUnwrap(tab.pageView).runScript(body, arguments: [:])
    }

    /// The page runs `request` by itself, as while it loads. Any click before was used up by the request it made.
    private func unclicked(_ request: String, in tab: BrowserTab) async throws {
        try await pageScript("window.results = []; window.next = () => \(request); return 1", in: tab)
        startScript("run()", in: tab)
    }

    private func startScript(_ body: String, in tab: BrowserTab) {
        Task { _ = try? await self.pageScript(body, in: tab) }
    }

    /// Presses the page's button, which then runs `action`.
    func click(_ action: String, in tab: BrowserTab, withReturn: Bool = false, keepingResult: Bool = false) async throws {
        try await waitForPaint(tab)
        let place = try await pageScript("""
            window.next = async () => { \(action) };
            if (!\(keepingResult)) window.results = [];
            const button = document.getElementById('go'), r = button.getBoundingClientRect();
            if (\(withReturn)) button.focus();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab)
        if withReturn {
            let nsWindow = try XCTUnwrap(window.window)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                nsWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: nsWindow.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36)))
            }
        } else if Self.engine == .webkit {
            try await click(elementID: "go", in: tab)
        } else {
            let center = try XCTUnwrap(place as? [Double])
            try XCTUnwrap(tab.chromiumView?.browser).click(at: CGPoint(x: center[0], y: center[1]), modifiers: [])
        }
    }

    /// How many requests the page has had an answer to since its last press.
    private func answers(in tab: BrowserTab) async -> Double {
        (try? await pageScript("return window.results.length", in: tab)) as? Double ?? 0
    }

    /// What the last press came to: the page's own findings as JSON with sorted names, or the error's name.
    func result(in tab: BrowserTab) async throws -> String {
        try await waitAsync("the page's answer") { await self.answers(in: tab) > 0 }
        let first = try await pageScript("return window.results[0]", in: tab)
        return try XCTUnwrap(first as? String)
    }

    func clicking(_ action: String, in tab: BrowserTab, withReturn: Bool = false) async throws -> String {
        try await click(action, in: tab, withReturn: withReturn)
        return try await result(in: tab)
    }

    /// What Loon tells a page that asks for a site it may not use.
    private static let loons = "This page can't use passkeys for that site."

    /// Clicks to make `request` and returns the refusal's message, which tells Loon's from the engine's.
    private func message(_ request: String, in tab: BrowserTab) async throws -> String {
        try await clicking("return \(request).then(() => 'answered', error => error.message)", in: tab)
    }

    private func savePrompt(_ name: String) async throws {
        try await wait("the prompt to show") { !self.window.content.promptBar.isHidden }
        try await saveScreenshot("passkey-\(name)-\(Self.engine)-light", appearance: .aqua)
        try await saveScreenshot("passkey-\(name)-\(Self.engine)-dark", appearance: .darkAqua)
    }

    // MARK: The site

    nonisolated static let routes: FixtureServer.Routes = { path in
        ["/", "/next"].contains(path) ? FixtureServer.Route(body: Data(page.utf8)) : nil
    }

    /// Asks as soon as it loads, and tells the page around it what came of it.
    nonisolated private static let frame = """
        <!doctype html><title>Frame</title><script>
        navigator.credentials.create({ publicKey: { rp: { name: 'Frame' }, user: { id: new Uint8Array(16), name: 'sam', displayName: 'Sam' },
          challenge: new Uint8Array(32), pubKeyCredParams: [{ type: 'public-key', alg: -7 }] } })
          .then(() => 'made', error => error.name)
          .then(answer => parent.postMessage(answer + (String(navigator.credentials.create).includes('[native code]') ? ' from the engine' : ' from Loon'), '*'));
        </script>
        """

    /// The site's half reads the credential as a server would: it decodes the attestation's CBOR, takes the public key
    /// from it and checks each signature with the page's own `crypto.subtle`.
    nonisolated private static let page = #"""
        <!doctype html><html><head><meta charset="utf-8"><title>Example</title><style>
        :root { color-scheme: light dark } body { font: 15px -apple-system, sans-serif; margin: 160px auto; width: 320px; text-align: center }
        button { font: inherit; width: 100%; padding: 10px; border-radius: 8px; border: 0; background: #2463eb; color: #fff }
        </style></head><body><h1>Example</h1><p>Welcome back.</p><button id="go">Continue with a passkey</button><script>
        window.made = []; window.results = [];
        const text = bytes => new TextDecoder().decode(bytes), random = count => crypto.getRandomValues(new Uint8Array(count));
        const sha = async data => new Uint8Array(await crypto.subtle.digest('SHA-256', data));
        const same = (a, b) => { a = new Uint8Array(a); b = new Uint8Array(b); return a.length === b.length && a.every((x, i) => x === b[i]) };
        const url = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
        const sorted = found => JSON.stringify(Object.fromEntries(Object.entries(found).sort(([a], [b]) => a < b ? -1 : 1)));

        // Reads one CBOR value: the whole numbers, bytes, text and maps an attestation holds.
        function cbor(bytes, at = { i: 0 }) {
          const first = bytes[at.i++], kind = first >> 5, low = first & 31;
          let count = low;
          if (low === 24) count = bytes[at.i++];
          else if (low === 25) { count = bytes[at.i] * 256 + bytes[at.i + 1]; at.i += 2 }
          else if (low > 25) throw new Error('a length this reader does not know');
          if (kind === 0) return count;
          if (kind === 1) return -1 - count;
          if (kind === 2 || kind === 3) { const part = bytes.slice(at.i, at.i += count); return kind === 2 ? part : text(part) }
          if (kind !== 5) throw new Error('a kind this reader does not know');
          const map = {};
          for (let n = 0; n < count; n++) { const key = cbor(bytes, at); map[key] = cbor(bytes, at) }
          return map;
        }
        async function common(credential, challenge, data) {
          const client = JSON.parse(text(credential.response.clientDataJSON)), flags = data[32].toString(16).padStart(2, '0');
          const json = JSON.parse(JSON.stringify(credential));
          return { type: client.type, challenge: client.challenge === url(challenge), origin: client.origin === location.origin && client.crossOrigin === false,
                   site: same(data.slice(0, 32), await sha(new TextEncoder().encode('localhost'))), flags,
                   instance: credential instanceof PublicKeyCredential, attachment: credential.authenticatorAttachment,
                   json: json.id === credential.id && json.type === 'public-key' && json.response.clientDataJSON === url(credential.response.clientDataJSON) };
        }

        async function makePasskey(options, name = 'sam', more = {}) {
          const challenge = random(32), user = { id: random(16), name, displayName: name };
          const credential = await navigator.credentials.create({ publicKey: {
            rp: { name: 'Example' }, user, challenge, pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }],
            extensions: { credProps: true }, ...options }, ...more });
          const response = credential.response, attestation = cbor(new Uint8Array(response.attestationObject)), data = attestation.authData;
          const length = data[53] * 256 + data[54], id = data.slice(55, 55 + length), cose = cbor(data.slice(55 + length));
          if (!same(id, credential.rawId) || url(credential.rawId) !== credential.id) throw new Error('the IDs differ');
          if (cose[1] !== 2 || cose[3] !== -7 || cose[-1] !== 1) throw new Error('not an ES256 key');
          const key = await crypto.subtle.importKey('raw', new Uint8Array([4, ...cose[-2], ...cose[-3]]), { name: 'ECDSA', namedCurve: 'P-256' }, true, ['verify']);
          made.push({ rawId: credential.rawId, key, user });
          return sorted({ ...await common(credential, challenge, data), attestation: attestation.fmt,
                          sameKey: same(await crypto.subtle.exportKey('spki', key), response.getPublicKey()) && response.getPublicKeyAlgorithm() === -7
                                   && same(response.getAuthenticatorData(), data),
                          transports: response.getTransports().join(), residentKey: credential.getClientExtensionResults().credProps.rk });
        }

        async function signIn(options) {
          const challenge = random(32), credential = await navigator.credentials.get({ publicKey: { challenge, ...options } });
          const response = credential.response, data = new Uint8Array(response.authenticatorData);
          const { key, user } = made.find(one => same(one.rawId, credential.rawId)) || {};
          // The signature comes as DER; crypto.subtle wants its two 32-byte numbers.
          const der = new Uint8Array(response.signature), numbers = [];
          for (let i = 2; i < der.length;) {
            const count = der[i + 1], number = [...der.slice(i + 2, i += 2 + count)];
            while (number.length > 32) number.shift();
            while (number.length < 32) number.unshift(0);
            numbers.push(...number);
          }
          const message = new Uint8Array([...data, ...await sha(response.clientDataJSON)]), changed = message.slice();
          changed[0] ^= 1;
          const check = bytes => crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, new Uint8Array(numbers), bytes);
          return sorted({ ...await common(credential, challenge, data), signature: await check(message), changedMessageRefused: !await check(changed),
                          account: same(response.userHandle, user.id) ? user.name : 'another account' });
        }

        function run() { return window.next().then(found => results.push(found), error => results.push(error.name)) }
        document.getElementById('go').addEventListener('click', run);
        </script></body></html>
        """#
}

/// The same on Chromium, in a Chromium profile.
final class ChromiumPasskeyPageTests: PasskeyPageTests {
    override class var engine: BrowserEngine { .chromium }
}
