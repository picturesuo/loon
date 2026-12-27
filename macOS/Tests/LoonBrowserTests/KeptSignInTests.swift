// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The ask: "Stay signed in to sites after Loon restarts." A site that gives its sign-in no end date used to sign the
/// person out at every quit, since WebKit never saves such a cookie.
@MainActor
final class KeptSignInTests: ShellTestCase {
    private var replies: [Bool] = []

    private func appDelegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        delegate.replyToTerminate = { [unowned self] in replies.append($0) }
        return delegate
    }

    /// Signed in on the fixture server in a profile and in a private window, then quit as the app does and opened
    /// again: the profile is still signed in, for 30 days, and nothing of the private window's sign-in is left.
    func testASignInWithNoEndDateIsStillThereAfterAQuitAndAPrivateWindowKeepsNothing() async throws {
        _ = try await openTab("/set-cookie?profile", title: "Set profile")
        // The next launch loads the tab left selected, so that tab must not be the one that signs in.
        _ = try await openTab("/cookie", title: "Cookie loon_private=profile")
        try performMenu("File", "New Private Window")
        var privateWindow: BrowserWindowController? = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        _ = try await openTab("/set-cookie?private", title: "Set private", in: privateWindow)
        privateWindow = nil

        XCTAssertEqual(appDelegate().applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertEqual(replies, [], "AppKit is answered only after it was told to wait")
        try await wait("Loon to let the quit go on") { !self.replies.isEmpty }
        XCTAssertEqual(replies, [true])
        try relaunch()

        _ = try await openTab("/cookie", title: "Cookie loon_private=profile")
        let kept = await window.context.profile.dataStore.httpCookieStore.allCookies()
        XCTAssertEqual(kept.map(\.value), ["profile"])
        let end = try XCTUnwrap(kept.first?.expiresDate, "the cookie has an end date")
        XCTAssertEqual(end.timeIntervalSinceNow, 30 * 24 * 60 * 60, accuracy: 10 * 60)
        try performMenu("File", "New Private Window")
        _ = try await openTab("/cookie", title: "Cookie none", in: browser.privateBrowsers.last?.windows.first)
    }

    /// A WebKit that does not answer holds the quit for a second at most, and its late answer does not reply again.
    func testAQuitGoesOnWhenWebKitDoesNotAnswer() async throws {
        _ = try await openTab("/set-cookie?stuck", title: "Set stuck")
        let store = window.context.profile.dataStore
        let networkProcess = try XCTUnwrap(store.value(forKey: "_networkProcessIdentifier") as? pid_t)
        XCTAssertGreaterThan(networkProcess, 0)
        XCTAssertEqual(kill(networkProcess, SIGSTOP), 0)
        defer { kill(networkProcess, SIGCONT) }

        XCTAssertEqual(appDelegate().applicationShouldTerminate(NSApp), .terminateLater)
        try await wait("Loon to give up waiting", timeout: 3) { !self.replies.isEmpty }
        kill(networkProcess, SIGCONT)
        _ = await store.httpCookieStore.allCookies()
        XCTAssertEqual(replies, [true])
    }

    /// What a site chose for its cookie stays as it was; only the end date is new. A cookie with an end date, or tied to
    /// the site that embeds it, is left alone.
    func testOnlyACookiesEndDateChanges() throws {
        let end = Date(timeIntervalSinceNow: 1000)
        func cookie(_ header: String) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header],
                                             for: XCTUnwrap(URL(string: "https://bank.test/in"))).first)
        }
        for header in ["a=1; Path=/; Secure; HttpOnly; SameSite=Lax", "a=1; Path=/in; SameSite=Strict",
                       "a=1; Path=/; Domain=bank.test", "a="] {
            let before = try cookie(header)
            let after = try XCTUnwrap(BrowserProfile.sessionCookie(before, keptUntil: end), header)
            XCTAssertFalse(after.isSessionOnly, header)
            XCTAssertEqual(try XCTUnwrap(after.expiresDate).timeIntervalSince(end), 0, accuracy: 1, header)
            XCTAssertEqual([after.name, after.value, after.domain, after.path],
                           [before.name, before.value, before.domain, before.path], header)
            XCTAssertEqual([after.isSecure, after.isHTTPOnly], [before.isSecure, before.isHTTPOnly], header)
            XCTAssertEqual(after.sameSitePolicy, before.sameSitePolicy, header)
        }
        XCTAssertNil(BrowserProfile.sessionCookie(try cookie("a=1; Path=/; Max-Age=60"), keptUntil: end))

        // As WebKit hands over a frame's `Partitioned` cookie.
        let embedded = try XCTUnwrap(HTTPCookie(properties: [
            .name: "a", .value: "1", .domain: "widget.test", .path: "/", .secure: "TRUE", .discard: "TRUE",
            HTTPCookiePropertyKey("StoragePartition"): "https://bank.test",
        ]))
        XCTAssertTrue(embedded.isSessionOnly)
        XCTAssertNil(BrowserProfile.sessionCookie(embedded, keptUntil: end))
    }
}
