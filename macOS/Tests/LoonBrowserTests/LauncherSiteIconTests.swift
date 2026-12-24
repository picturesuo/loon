// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Requested: "things also dont have icons the second time around". A site already opened shows its icon in the
/// launcher, in its row and beside the typed text, never its letter. Pages come over HTTPS from servers on this Mac,
/// which only `CheckProxy` can reach by the sites' names.
extension CommandBarTests {
    /// Hands the tab's navigations on to it, and trusts the fixture certificate, which WebKit would refuse.
    private final class TrustingDelegate: NSObject, WKNavigationDelegate {
        private let tab: BrowserTab
        init(_ tab: BrowserTab) { self.tab = tab }
        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || tab.responds(to: selector) }
        override func forwardingTarget(for selector: Selector!) -> Any? { tab }
        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }
    }

    /// Serves each of `sites` by its real name to the open tab until the test ends.
    private func serve(_ sites: [String: FixtureServer.Routes]) async throws -> BrowserTab {
        let certificate = try FixtureCertificate(names: Array(sites.keys))
        var addresses: [String: String] = [:]
        for (host, routes) in sites {
            let site = try FixtureServer(identity: certificate.identity, routes: routes)
            addTeardownBlock { site.stop() }
            addresses[host] = "127.0.0.1:\(site.port)"
        }
        let proxy = try CheckProxy(allow: Array(sites.keys), resolve: addresses)
        addTeardownBlock { @MainActor in proxy.stop() }
        let tab = try await openTab("/page/seed", title: "Page seed"), context = tab.context
        BackgroundCheck.route(context, through: try XCTUnwrap(BackgroundCheck.proxy(port: proxy.port)), anchors: [certificate.certificate])
        let delegate = TrustingDelegate(tab)
        tab.webView?.navigationDelegate = delegate
        addTeardownBlock { @MainActor in
            context.profile.dataStore.proxyConfigurations = []
            withExtendedLifetime(delegate) {}
        }
        return tab
    }

    nonisolated private static func page(_ title: String) -> FixtureServer.Route {
        FixtureServer.Route(body: Data("<link rel='icon' href='/mark.png'><title>\(title)</title><h1>\(title)</h1>".utf8))
    }

    nonisolated private static func redirect(to address: String) -> FixtureServer.Route {
        FixtureServer.Route(status: "302 Found", headers: [("Location", address)], body: Data())
    }

    private func remember(_ sites: String...) throws {
        try browser.store.performArcImport([], siteVisits: [window.profileID: sites.map {
            SiteVisit(site: $0, visitCount: 40, typedCount: 12, lastVisit: Date())
        }])
    }

    /// Opens the launcher, types, and gives the first row's image and the one beside the typed text.
    private func launcherIcons(typing text: String, expecting title: String, shot: String) async throws -> (row: NSImage?, field: NSImage?) {
        try open()
        try type(text)
        XCTAssertEqual(bar.rows.first?.kind, .visitedSite)
        XCTAssertEqual(bar.rows.first?.title, title)
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? CommandBarCell)
        let icons = (cell.imageView?.image, bar.overlay.fieldIcon.image)
        try await saveScreenshot(shot, appearance: .darkAqua)
        bar.close(restoringFocus: true)
        return icons
    }

    /// The reported case: the launcher suggests gmail.com, whose address opens mail.google.com. Its icon is there
    /// with the mail open, and after its tab closed and Loon was opened again.
    func testASiteThatOpensAnotherSiteShowsTheIconOfThePageItOpens() async throws {
        let art = try favoriteIconArtwork()
        let tab = try await serve([
            "gmail.com": { _ in Self.redirect(to: "https://mail.google.com/mail/u/0/") },
            "mail.google.com": { path in
                path == "/mark.png" ? FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art) : Self.page("Inbox")
            },
        ])
        try remember("https://gmail.com")
        try typeAddress("gmail.com")
        try await waitForLoad(tab, title: "Inbox")
        XCTAssertEqual(tab.committedURL?.absoluteString, "https://mail.google.com/mail/u/0/")
        let icons = window.context.favoriteIcons
        try await wait("the mail page's icon") { icons.image(for: tab.committedURL) != nil }
        let mail = try XCTUnwrap(icons.image(for: tab.committedURL))
        let shown = try await launcherIcons(typing: "gm", expecting: "gmail.com", shot: "gmail-row")
        XCTAssertTrue(shown.row === mail, "gmail.com's row shows the open page's icon")
        XCTAssertTrue(shown.field === mail, "so does the typed gmail.com")

        try performMenu("File", "Close Tab")
        try relaunch()
        let kept = try XCTUnwrap(window.context.favoriteIcons.artwork(for: URL(string: "https://gmail.com/")), "read from disk")
        let again = try await launcherIcons(typing: "gm", expecting: "gmail.com", shot: "gmail-row-relaunched")
        XCTAssertTrue(again.row === kept && again.field === kept)
    }

    /// The same words read as a site opened, closed and looked for again.
    func testAClosedSiteKeepsItsIcon() async throws {
        let art = try favoriteIconArtwork()
        let tab = try await serve(["field.test": { path in
            path == "/mark.png" ? FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art) : Self.page("Field station")
        }])
        try typeAddress("https://field.test/notes")
        try await waitForLoad(tab, title: "Field station")
        let icons = window.context.favoriteIcons
        try await wait("the page's icon") { icons.image(for: tab.committedURL) != nil }
        let own = try XCTUnwrap(icons.image(for: tab.committedURL))
        try performMenu("File", "Close Tab")
        try await wait("the tab closed") { self.browser.state.nodes[tab.nodeID] == nil }
        window.newTab()
        let shown = try await launcherIcons(typing: "fie", expecting: "field.test", shot: "closed-site")
        XCTAssertTrue(shown.row === own && shown.field === own, "field.test shows its icon once its tab is closed")
        XCTAssertNotNil(FavoriteIcons(directory: icons.directory).image(for: URL(string: "https://field.test/")), "and its file stays")
    }

    /// A site shows its own icon, not another's: one it sent someone to only to sign in never replaces it, and a
    /// link that passes through a site says nothing about that site.
    func testARedirectNeverGivesASiteAnIconThatIsNotItsOwnPages() async throws {
        let art = try favoriteIconArtwork()
        let icon: @Sendable (String) -> FixtureServer.Route? = {
            $0 == "/mark.png" ? FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art) : nil
        }
        let tab = try await serve([
            "desk.test": { path in icon(path) ?? (path == "/" ? Self.redirect(to: "https://login.test/") : Self.page("Desk")) },
            "links.test": { _ in Self.redirect(to: "https://login.test/") },
            "login.test": { path in icon(path) ?? Self.page("Sign in") },
        ])
        try remember("https://desk.test", "https://links.test")
        let icons = window.context.favoriteIcons
        let desk = try XCTUnwrap(URL(string: "https://desk.test/")), links = try XCTUnwrap(URL(string: "https://links.test/"))
        try typeAddress("https://desk.test/home")
        try await waitForLoad(tab, title: "Desk")
        try await wait("the desk's icon") { icons.image(for: desk) != nil }
        let own = try XCTUnwrap(icons.image(for: desk))

        try typeAddress("https://desk.test/")
        try await waitForLoad(tab, title: "Sign in")
        try await wait("the sign-in page's icon") { icons.image(for: tab.committedURL) != nil }
        XCTAssertTrue(icons.artwork(for: desk) === own, "the desk keeps its own icon")

        try typeAddress("https://links.test/away")
        try await wait("the link's page") { tab.redirectedFrom == links.appending(path: "away") && !tab.isLoading }
        XCTAssertNil(icons.artwork(for: links), "a link through links.test gives it no icon")
        try typeAddress("https://links.test/")
        try await wait("the site's own address") { icons.artwork(for: links) != nil }
        XCTAssertTrue(icons.artwork(for: links) === icons.image(for: tab.committedURL))
    }
}
