// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import LoonCore
import LoonExtensions
import os
import WebKit
import XCTest
@testable import LoonBrowser

// Original 24-pixel two-tone field-station fixture; no real websites or icon services.
@MainActor
func favoriteIconArtwork() throws -> Data {
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 24,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let lake = NSColor(deviceRed: 0.19, green: 0.42, blue: 0.36, alpha: 1)
    let sun = NSColor(deviceRed: 0.93, green: 0.76, blue: 0.40, alpha: 1)
    for y in 0..<24 { for x in 0..<24 {
        rep.setColor(abs(x-12) + abs(y-12) < 9 ? sun : lake, atX: x, y: y)
    } }
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
}

@MainActor
final class FavoriteIconTests: ShellTestCase {
    func testVisitedFavoriteReadsItsOwnDeclarationOrBoundedFallbackAndPaintsTile() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        let cache = window.context.favoriteIcons, unchanged = server.requests.count
        // A simulated HTTPS document still goes through WebKit's real commit/finish callbacks and DOM.
        // The page's fetch is stubbed, in the isolated client world, and CSP forbids its real network
        // requests. An icon on another host goes to the shell's fetcher, here a loopback HTTPS fixture.
        let certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { _ in nil }
        defer { assets.stop() }
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        let fixture = """
        globalThis.fetch = async (url, opts) => {
          let calls = JSON.parse(document.documentElement.dataset.calls || '[]');
          calls.push([url.pathname, opts.mode, opts.credentials, opts.referrerPolicy, opts.redirect]);
          document.documentElement.dataset.calls = JSON.stringify(calls);
          const bytes = Uint8Array.from(atob('\(try favoriteIconArtwork().base64EncodedString())'), c=>c.charCodeAt(0));
          if (location.hostname === 'limits.invalid') {
            if (url.pathname === '/chunked') return new Response(new Uint8Array(131073));
            if (url.pathname === '/huge') return new Response(bytes, {headers: {'Content-Length':'9999999'}});
            return new Response('<svg/>');
          }
          return new Response(url.pathname === '/bad' ? '<svg/>' : bytes);
        };
        """
        view.configuration.userContentController.addUserScript(WKUserScript(source: fixture, injectionTime: .atDocumentStart,
                                                                            forMainFrameOnly: true, in: .defaultClient))
        func visit(_ host: String, _ links: String) async throws -> URL {
            let url = try XCTUnwrap(URL(string: "https://\(host).invalid/survey"))
            view.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\">\(links)<title>\(host)</title><h1>Field station</h1>")
            try await waitForLoad(tab, title: host)
            return url
        }
        let declared = try await visit("field", "<link rel='apple-touch-icon' type='image/png' href='/mark.png'>")
        try await wait("ordinary HTTPS tab discovers touch artwork on its first load") { cache.image(for: declared) != nil }
        let ordinary = try XCTUnwrap(window.sidebar.outlineView.view(atColumn: 0, row: window.sidebar.row(of: tab.nodeID),
                                                                     makeIfNecessary: true) as? NodeCellView)
        XCTAssertTrue(ordinary.icon.image === cache.image(for: declared))
        XCTAssertNotNil(FavoriteIcons(directory: cache.directory).image(for: declared), "stored open row can reuse its known art on relaunch")
        let neighbor = NodeID()
        try browser.tryPerform([.openTab(id: neighbor, url: declared.appending(path: "notes"), title: "Field notes",
                                         at: Location(.kept(window.profileID)))])
        try performMenu("Tabs", "Add to Favorites")
        try await wait("declared artwork displayed") { cache.image(for: declared) != nil }
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)
        XCTAssertTrue(tile.icon.image === cache.image(for: declared))
        let sidebar = window.sidebar
        let row = try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: sidebar.row(of: neighbor),
                                                        makeIfNecessary: true) as? NodeCellView)
        XCTAssertTrue(row.icon.image === tile.icon.image, "the same site is recognizable in its kept row")
        XCTAssertGreaterThan(row.icon.alphaValue, 0.8, "closed site art retains its detail")
        XCTAssertLessThan(row.icon.alphaValue, tile.icon.alphaValue, "the loaded favorite is still distinct")
        XCTAssertTrue(tile.accessibilityLabel()?.contains("field") == true)
        let calls = try await js("return JSON.parse(document.documentElement.dataset.calls)", in: tab) as? [[String]]
        // "manual": a redirect is not followed inside the page; the shell reads where it leads, under its own checks.
        XCTAssertEqual(calls, [["/mark.png", "same-origin", "omit", "no-referrer", "manual"]])
        try await saveScreenshot("favorite-declared-raster")
        let second = try await visit("tarn", "<link rel='icon' href='\(assets.url("/a"))'><link rel='icon' type='image/svg+xml' href='/vector'><link rel='icon' href='/bad'>")
        try await wait("invalid bytes fall back to same-origin ico") { cache.image(for: second) != nil }
        let paths = try await js("return JSON.parse(document.documentElement.dataset.calls).map(x=>x[0])", in: tab) as? [String]
        XCTAssertEqual(paths, ["/bad", "/favicon.ico"])
        XCTAssertEqual(assets.requests.map(\.path), ["/a"], "the other host's missing icon is one shell request")
        let failed = try await visit("limits", "<link rel='icon' href='/chunked'><link rel='icon' href='/huge'>")
        try await waitAsync("bounded requests stop at the fallback") {
            let calls = try? await self.js("return JSON.parse(document.documentElement.dataset.calls || '[]').map(x=>x[0])", in: tab) as? [String]
            return calls == ["/chunked", "/huge", "/favicon.ico"]
        }
        // Requested: a site already opened has its icon the second time around.
        XCTAssertNotNil(FavoriteIcons(directory: cache.directory).image(for: second), "a visited site keeps its icon once its tab leaves it")
        XCTAssertNil(cache.image(for: failed)); XCTAssertNotNil(tile.icon.image)
        XCTAssertTrue(tile.accessibilityLabel()?.contains("limits") == true)
        XCTAssertEqual(server.requests.count, unchanged)
        let disk = FavoriteIcons(directory: cache.directory)
        XCTAssertNotNil(disk.image(for: URL(string: "https://field.invalid/elsewhere")))
        XCTAssertNil(disk.image(for: URL(string: "https://field.invalid:8443/survey")))
        XCTAssertNil(disk.image(for: URL(string: "http://field.invalid/survey")))
        XCTAssertNil(disk.image(for: URL(string: "https://name:secret@field.invalid/survey")))
    }

    /// Replaces the page's fetch in the client world, where Loon's icon script runs, for every document the
    /// tab loads; `answer` is the body of an async function of `url` returning a Response. Calls are
    /// recorded on the root element as [hostname, pathname].
    private func stubPageFetch(_ view: WKWebView, answer: String) {
        let fixture = """
        globalThis.fetch = async (url, opts) => {
          const calls = JSON.parse(document.documentElement.dataset.calls || '[]');
          calls.push([location.hostname, url.pathname]);
          document.documentElement.dataset.calls = JSON.stringify(calls);
          \(answer)
        };
        """
        view.configuration.userContentController.addUserScript(WKUserScript(source: fixture, injectionTime: .atDocumentStart,
                                                                            forMainFrameOnly: true, in: .defaultClient))
    }

    private func visit(_ url: URL, in tab: BrowserTab, head: String = "", title: String) async throws {
        let view = try XCTUnwrap(tab.webView)
        view.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\">\(head)<title>\(title)</title><h1>Field station</h1>")
        try await waitForLoad(tab, title: title)
    }

    /// Turns a blocker off and waits until WebKit has let it go. A page still loading when WebKit unloads the last
    /// extension of its profile never shows, and these tests are about icons, not about that.
    private func turnOff(_ blocker: ExtensionID, in host: ExtensionHost) async throws {
        try host.disable(blocker)
        await host.waitForUnloads()
    }

    private func pageCalls(_ tab: BrowserTab) async -> [[String]]? {
        try? await js("return JSON.parse(document.documentElement.dataset.calls || '[]')", in: tab) as? [[String]]
    }

    private func rowIcon(_ id: NodeID) throws -> NSImage? {
        let sidebar = window.sidebar
        let cell = try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: sidebar.row(of: id), makeIfNecessary: true) as? NodeCellView)
        return cell.icon.image
    }

    nonisolated private static func route(_ body: Data, _ type: String) -> FixtureServer.Route {
        FixtureServer.Route(headers: [("Content-Type", type)], body: body)
    }

    // Approved site-icon plan (icon_source "declared"): an icon the page names on any HTTPS host is fetched
    // without cookies, referrer or a move to plain HTTP, including where an HTTPS redirect leads; favorites
    // show only the icon, 16 pt in the 46 pt tile (Arc feedback plan). Review of this change: icon requests keep the ports web
    // pages may not use closed.
    func testIconNamedOnAnotherHTTPSHostArrivesWithoutCookiesOrReferrer() async throws {
        let art = try favoriteIconArtwork(), plain = server.url("/picture").absoluteString
        let certificate = try FixtureCertificate()
        // 10080 is one of the ports the Fetch standard closes to web pages.
        let closed = try FixtureServer(identity: certificate.identity, port: 10080) { _ in Self.route(art, "image/png") }
        defer { closed.stop() }
        let shut = closed.url("/mark.png").absoluteString
        let assets = try FixtureServer(identity: certificate.identity) { path in
            path == "/mark.png" ? FixtureServer.Route(headers: [("Content-Type", "image/png"), ("Set-Cookie", "seen=1; Secure")], body: art) : nil
        }
        defer { assets.stop() }
        let moved = assets.url("/mark.png").absoluteString
        let cdn = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/to-assets": FixtureServer.Route(status: "302 Found", headers: [("Location", moved)], body: Data())
            case "/to-plain": FixtureServer.Route(status: "302 Found", headers: [("Location", plain)], body: Data())
            case "/to-closed-port": FixtureServer.Route(status: "302 Found", headers: [("Location", shut)], body: Data())
            default: nil
            }
        }
        defer { cdn.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        let cdnBase = "https://localhost:\(cdn.port)"
        // Cookies either host could be sent: the app-wide store and this profile's own WebKit store.
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        let store = view.configuration.websiteDataStore.httpCookieStore
        let cookies = try ["localhost", "127.0.0.1"].map { host in
            try XCTUnwrap(HTTPCookie(properties: [.domain: host, .path: "/", .name: "icon-fixture", .value: "secret", .secure: "TRUE"]))
        }
        for cookie in cookies {
            HTTPCookieStorage.shared.setCookie(cookie)
            await store.setCookie(cookie)
        }
        defer { cookies.forEach(HTTPCookieStorage.shared.deleteCookie) }
        let plainRequests = server.count("/picture")
        stubPageFetch(view, answer: "return new Response('<svg/>');")

        let field = try XCTUnwrap(URL(string: "https://field.invalid/survey"))
        // The page names only the first host; its HTTPS redirect leads to the second, which supplies the icon.
        try await visit(field, in: tab, head: "<link rel='icon' href='\(cdnBase)/to-plain'><link rel='icon' href='\(cdnBase)/to-assets'>", title: "Field")
        try await wait("the icon from the second host") { cache.image(for: field) != nil }
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: field), "the row shows the page's own icon")
        XCTAssertEqual(cdn.requests.map(\.path), ["/to-plain", "/to-assets"])
        XCTAssertEqual(assets.requests.map(\.path), ["/mark.png"], "the redirect is followed to the other HTTPS host")
        XCTAssertEqual(server.count("/picture"), plainRequests, "a redirect to plain HTTP is not followed")

        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)
        window.sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(tile.icon.image === cache.image(for: field))
        XCTAssertEqual(tile.icon.frame.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(tile.frame.height, 47)
        XCTAssertEqual(tile.subviews.filter { !$0.isHidden }.compactMap { $0 as? NSTextField }, [], "the tile shows only the icon")

        // A closed port, named directly or reached by a redirect: neither connects, so no icon is kept.
        let harbor = try XCTUnwrap(URL(string: "https://harbor.invalid/"))
        try await visit(harbor, in: tab, head: "<link rel='icon' href='\(shut)'><link rel='icon' href='\(cdnBase)/to-closed-port'>", title: "Harbor")
        try await waitAsync("the page's own /favicon.ico was tried last") {
            await self.pageCalls(tab) == [["harbor.invalid", "/favicon.ico"]]
        }
        XCTAssertEqual(cdn.requests.map(\.path), ["/to-plain", "/to-assets", "/to-closed-port"])
        XCTAssertEqual(closed.requests.map(\.path), [], "nothing reaches the closed port")
        XCTAssertNil(cache.image(for: harbor))

        let requests = cdn.requests + assets.requests
        XCTAssertEqual(requests.compactMap(\.cookie), [], "no cookie reaches either icon host, before or after a redirect")
        XCTAssertEqual(requests.compactMap(\.referer), [], "no page or redirecting address reaches either icon host")
        for cookie in cookies { await store.deleteCookie(cookie) }
        try await saveScreenshot("favorite-cross-host-icon")
    }

    // Review of this change: the shell asks again before following a redirect, so a read its caller stops
    // allowing makes no further request.
    func testAnIconReadAsksAgainBeforeFollowingARedirect() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/hop": FixtureServer.Route(status: "302 Found", headers: [("Location", "/mark.png")], body: Data())
            case "/mark.png": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { assets.stop() }
        let fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        @MainActor final class Asked { var count = 0 }
        let asked = Asked()
        let refused = await fetcher.fetch(assets.url("/hop"), limit: FavoriteIcons.byteLimit) {
            asked.count += 1
            return asked.count == 1
        }
        XCTAssertNil(refused)
        XCTAssertEqual(asked.count, 2, "asked before the GET and before the redirect")
        XCTAssertEqual(assets.requests.map(\.path), ["/hop"], "the refused redirect was not followed")
        // Review of this change: a page that goes away right after the ask allowed the GET cancels the read
        // before URLSession has it, and nothing goes out.
        // Its own task, so cancelling it leaves the test's later fetch alone.
        let cancelled = await Task {
            await fetcher.fetch(assets.url("/hop"), limit: FavoriteIcons.byteLimit) {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(assets.requests.map(\.path), ["/hop"], "a read cancelled after its ask sent no GET")
        let followed = await fetcher.fetch(assets.url("/hop"), limit: FavoriteIcons.byteLimit) { true }
        XCTAssertEqual(followed, art)
        XCTAssertEqual(assets.requests.map(\.path), ["/hop", "/hop", "/mark.png"])
    }

    // Your choice on this change's review: a profile with an enabled extension allowed to block requests
    // keeps its blockers in force. The shell reads no declared icon on another host there, and a read under
    // way stops when such an extension appears; the page's own icons are still read inside the page, under
    // the blockers, within the same two places. Only a miss the blocker caused is tried again once it is off.
    func testARequestBlockerKeepsIconReadsInsideThePage() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/held.png": FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art, holdKey: "held")
            case "/mark.png", "/second.png": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { assets.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        defer { cache.fetcher = SiteIconFetcher.shared }
        let host = try XCTUnwrap(window.context.profile.extensions)
        let blocker = try await host.install(from: ExtensionIntegrationTests.fixtures.appending(path: "blocker", directoryHint: .isDirectory)).id
        try await host.enable(blocker)
        XCTAssertFalse(host.mayBlockRequests, "enabled without the permission, the blocker cannot filter")
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        stubPageFetch(view, answer: """
            return url.pathname === '/own.png' ? new Response(Uint8Array.from(atob('\(art.base64EncodedString())'), c => c.charCodeAt(0))) : new Response('<svg/>');
            """)
        func settled() async throws { try await wait("the icon look ended") { self.browser.iconLooksUnderWay == 0 } }
        func link(_ path: String) -> String { "<link rel='icon' href='\(assets.url(path).absoluteString)'>" }
        let own = "<link rel='icon' href='/own.png'>"

        // A port pages may not use sends nothing, so two such icons leave the second place to the page's own.
        let cove = try XCTUnwrap(URL(string: "https://cove.invalid/"))
        let closedPort = "<link rel='icon' href='https://cove.invalid:25/a.png'><link rel='icon' href='https://cove.invalid:25/b.png'>"
        try await visit(cove, in: tab, head: closedPort + own, title: "Cove")
        try await wait("the page's own icon after two on a blocked port") { cache.image(for: cove) != nil }
        try await settled()
        let coveCalls = await pageCalls(tab)
        XCTAssertEqual(coveCalls, [["cove.invalid", "/own.png"]])

        // The look starts unprotected, so its first read goes out; the grant arrives while that read waits
        // for its body.
        let dune = try XCTUnwrap(URL(string: "https://dune.invalid/"))
        try await visit(dune, in: tab, head: link("/held.png") + link("/second.png") + own, title: "Dune")
        try await wait("the first icon read has its headers and waits for its body") { assets.sentFirstBytes("held") }
        let grant = Task { try await host.setPermission("declarativeNetRequest", .grant(), for: blocker) }
        try await wait("the blocker may filter") { host.mayBlockRequests }
        try await wait("the read under way was stopped") { assets.wasAbandoned("held") }
        let stoppedAfter = try XCTUnwrap(assets.abandonedAfter("held"))
        XCTAssertLessThan(stoppedAfter, .seconds(2), "stopped by the blocker, not by the read's 2.5 s idle timeout")
        try await grant.value
        try await wait("the page's own icon took the second place") { cache.image(for: dune) != nil }
        try await settled()
        XCTAssertEqual(assets.requests.map(\.path), ["/held.png"], "once a blocker may filter, no further read of the other host")
        let duneCalls = await pageCalls(tab)
        XCTAssertEqual(duneCalls, [["dune.invalid", "/own.png"]])

        // Protected from the start: two icons on another host come first and take no place.
        let mesa = try XCTUnwrap(URL(string: "https://mesa.invalid/"))
        try await visit(mesa, in: tab, head: link("/mark.png") + link("/second.png") + own, title: "Mesa")
        try await wait("the page's own icon, read inside the page") { cache.image(for: mesa) != nil }
        try await settled()
        XCTAssertEqual(assets.requests.map(\.path), ["/held.png"], "with a blocker allowed, the shell reads nothing from the other host")

        // Changing private-window access reloads the blocker; ExtensionEngineTests shows it counts at every
        // point of a reload, and here the profile stays protected after one.
        try await host.setPrivateBrowsingAccess(true, for: blocker)
        XCTAssertTrue(host.mayBlockRequests)

        // Approved plan: the launch fetch skips a profile whose extensions may filter requests, since its own
        // session would carry them past the blocker.
        try browser.tryPerform([.openTab(url: try XCTUnwrap(URL(string: "https://localhost:\(assets.port)/inbox")), title: "Inbox",
                                         at: Location(.kept(window.profileID)))])
        XCTAssertNil(browser.fetchMissingIcons(in: window.context), "no launch fetch for a profile a blocker may filter")

        let ridge = try XCTUnwrap(URL(string: "https://ridge.invalid/"))
        try await visit(ridge, in: tab, head: link("/mark.png"), title: "Ridge")
        try await waitAsync("the page's own /favicon.ico was tried") { await self.pageCalls(tab)?.last == ["ridge.invalid", "/favicon.ico"] }
        try await settled()
        XCTAssertNil(cache.image(for: ridge), "the site keeps its letter")
        let flat = try XCTUnwrap(URL(string: "https://flat.invalid/"))
        try await visit(flat, in: tab, title: "Flat")
        try await waitAsync("a site with no icon at all was looked at") { await self.pageCalls(tab)?.last == ["flat.invalid", "/favicon.ico"] }
        try await settled()
        // A blocked port is refused whatever the blocker allows, so this miss is not the blocker's.
        let quay = try XCTUnwrap(URL(string: "https://quay.invalid/"))
        try await visit(quay, in: tab, head: "<link rel='icon' href='https://quay.invalid:25/a.png'>", title: "Quay")
        try await waitAsync("the blocked-port site's /favicon.ico was tried") { await self.pageCalls(tab)?.last == ["quay.invalid", "/favicon.ico"] }
        try await settled()
        XCTAssertEqual(assets.requests.map(\.path), ["/held.png"])

        try await turnOff(blocker, in: host)
        let looks = browser.iconLooksStarted
        try await visit(flat, in: tab, title: "Flat again")
        try await visit(quay, in: tab, head: "<link rel='icon' href='https://quay.invalid:25/a.png'>", title: "Quay again")
        try await visit(ridge, in: tab, head: link("/mark.png"), title: "Ridge again")
        try await wait("with the blocker off, the skipped icon on the next visit") { cache.image(for: ridge) != nil }
        XCTAssertEqual(assets.requests.map(\.path), ["/held.png", "/mark.png"])
        XCTAssertEqual(browser.iconLooksStarted, looks + 1, "a miss the blocker did not cause keeps its ten-minute wait")
        try await host.uninstall(blocker)
    }

    // Rows should have a real icon wherever the site has one, as in Arc. Google's sign-in page, where a signed-out
    // Gmail tab lands, declares no icon and its /favicon.ico redirects to www.google.com, which the page's own read
    // does not follow: the shell follows it as it reads another host's icon, without cookies, and not while an
    // extension may block requests, as for any other shell read.
    func testAnOwnIconThatRedirectsElsewhereIsReadByTheShell() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { $0 == "/mark.png" ? Self.route(art, "image/png") : nil }
        defer { assets.stop() }
        let moved = assets.url("/mark.png").absoluteString
        let accounts = try FixtureServer(identity: certificate.identity) { path in
            path == "/favicon.ico" ? FixtureServer.Route(status: "301 Moved Permanently", headers: [("Location", moved)], body: Data()) : nil
        }
        defer { accounts.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        defer { cache.fetcher = SiteIconFetcher.shared }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "localhost", .path: "/", .name: "icon-fixture", .value: "secret", .secure: "TRUE"]))
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        // What WebKit's fetch answers for a same-origin read with redirect 'manual' that met a redirect.
        stubPageFetch(view, answer: """
            return url.pathname === '/favicon.ico' && opts.redirect === 'manual'
              ? {type: 'opaqueredirect', ok: false, status: 0, redirected: false, url: '', body: null, headers: new Headers()}
              : new Response('<svg/>');
            """)
        func settled() async throws { try await wait("the icon look ended") { self.browser.iconLooksUnderWay == 0 } }
        let signIn = try XCTUnwrap(URL(string: "https://localhost:\(accounts.port)/signin"))

        let host = try XCTUnwrap(window.context.profile.extensions)
        let blocker = try await host.install(from: ExtensionIntegrationTests.fixtures.appending(path: "blocker", directoryHint: .isDirectory)).id
        try await host.enable(blocker)
        try await host.setPermission("declarativeNetRequest", .grant(), for: blocker)
        XCTAssertTrue(host.mayBlockRequests)
        try await visit(signIn, in: tab, title: "Sign in")
        try await waitAsync("the page's own /favicon.ico was tried") { await self.pageCalls(tab)?.last == ["localhost", "/favicon.ico"] }
        try await settled()
        XCTAssertEqual(accounts.requests.map(\.path), [], "with a blocker allowed, the shell does not follow the redirect")
        XCTAssertNil(cache.image(for: signIn), "the site keeps its letter")

        try await turnOff(blocker, in: host)
        try await visit(signIn, in: tab, title: "Sign in again")
        try await wait("the icon the redirect leads to") { cache.image(for: signIn) != nil }
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: signIn), "the row shows it in place of the letter")
        XCTAssertEqual(accounts.requests.map(\.path), ["/favicon.ico"])
        XCTAssertEqual(assets.requests.map(\.path), ["/mark.png"], "the redirect is followed to the other HTTPS host")
        XCTAssertEqual((accounts.requests + assets.requests).compactMap(\.cookie), [], "no cookie reaches either host")
        await view.configuration.websiteDataStore.httpCookieStore.deleteCookie(cookie)
        try await host.uninstall(blocker)
    }

    // Review of this change: under a background check's --check-proxy, the shell's icon read for a page's
    // declared HTTPS icon, redirects included, reaches only the hosts its proxy allows, and no request
    // reaches a fixture when the proxy refuses or is gone. The fixtures' names resolve only at the proxy,
    // so this shows no request arrived, not that none was attempted directly.
    func testCheckProxyCarriesIconReadsOnlyToAllowedHosts() async throws {
        // The servers are named by .test names that only the proxy resolves: macOS sends loopback
        // addresses such as 127.0.0.1 and localhost around any configured proxy, so they cannot show routing.
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate(names: ["icons.test", "cdn.test", "elsewhere.test", "mirror.test"])
        let assets = try FixtureServer(identity: certificate.identity) { $0 == "/mark.png" ? Self.route(art, "image/png") : nil }
        defer { assets.stop() }
        let mirror = try FixtureServer(identity: certificate.identity) { $0 == "/mark.png" ? Self.route(art, "image/png") : nil }
        defer { mirror.stop() }
        let allowed = "https://icons.test:\(assets.port)/mark.png"
        // The direct leg and the redirect leg name different refused hosts, so each refusal is its own line
        // and either leg going missing fails on its own.
        let elsewhere = "https://elsewhere.test:\(assets.port)/mark.png", redirected = "https://mirror.test:\(mirror.port)/mark.png"
        let cdn = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/to-allowed": FixtureServer.Route(status: "302 Found", headers: [("Location", allowed)], body: Data())
            case "/to-elsewhere": FixtureServer.Route(status: "302 Found", headers: [("Location", redirected)], body: Data())
            default: nil
            }
        }
        defer { cdn.stop() }
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        stubPageFetch(view, answer: "return new Response('<svg/>');")
        let proxy = try CheckProxy(allow: ["icons.test", "cdn.test"], resolve: [
            "icons.test": "127.0.0.1", "cdn.test": "127.0.0.1", "elsewhere.test": "127.0.0.1", "mirror.test": "127.0.0.1",
        ])
        defer { proxy.stop() }
        let context = window.context, cache = context.favoriteIcons, route = try XCTUnwrap(BackgroundCheck.proxy(port: proxy.port))
        // An unresolvable fixture name cannot show this: a failed direct attempt and none at all look the same.
        XCTAssertFalse(route.allowFailover, "the check's route never falls back to a direct connection")
        BackgroundCheck.route(context, through: route, anchors: [certificate.certificate])
        defer {
            context.profile.dataStore.proxyConfigurations = []
            cache.fetcher = SiteIconFetcher.shared
        }

        let field = try XCTUnwrap(URL(string: "https://field.invalid/survey"))
        try await visit(field, in: tab, head: "<link rel='icon' href='https://cdn.test:\(cdn.port)/to-allowed'>", title: "Field")
        try await wait("the icon read through the proxy") { cache.image(for: field) != nil }
        XCTAssertEqual(Set(proxy.lines), ["tunnel cdn.test:\(cdn.port)", "tunnel icons.test:\(assets.port)"],
                       "the declared icon and its redirect both went through the proxy")

        let harbor = try XCTUnwrap(URL(string: "https://harbor.invalid/"))
        try await visit(harbor, in: tab, head: "<link rel='icon' href='\(elsewhere)'><link rel='icon' href='https://cdn.test:\(cdn.port)/to-elsewhere'>", title: "Harbor")
        try await waitAsync("the page's own /favicon.ico was tried last") { await self.pageCalls(tab)?.last == ["harbor.invalid", "/favicon.ico"] }
        XCTAssertNil(cache.image(for: harbor))
        // A client may retry a refused tunnel, so the distinct decisions are compared, not their count.
        XCTAssertTrue(Set(proxy.lines).contains("refused elsewhere.test:\(assets.port)"), "the icon named on a refused host: \(proxy.lines)")
        XCTAssertTrue(Set(proxy.lines).contains("refused mirror.test:\(mirror.port)"), "the redirect to a refused host: \(proxy.lines)")
        XCTAssertEqual(cdn.requests.map(\.path), ["/to-allowed", "/to-elsewhere"], "the redirecting read went through the proxy")
        XCTAssertEqual(assets.requests.map(\.path), ["/mark.png"], "nothing reached the refused host's server")
        XCTAssertEqual(mirror.requests.map(\.path), [], "the redirect reached nothing")

        proxy.stop()
        let cove = try XCTUnwrap(URL(string: "https://cove.invalid/"))
        try await visit(cove, in: tab, head: "<link rel='icon' href='\(allowed)'>", title: "Cove")
        try await waitAsync("the page's own /favicon.ico was tried last") { await self.pageCalls(tab)?.last == ["cove.invalid", "/favicon.ico"] }
        XCTAssertNil(cache.image(for: cove), "with the proxy gone no icon arrives")
        XCTAssertEqual(assets.requests.count, 1, "with the proxy gone no further request reached the icon's server")
    }

    // Approved site-icon plan: at most 128 KB, as PNG, ICO, WebP, JPEG or GIF, from any HTTPS host.
    // The sizes are the approved 128 KB typed out, not the code's constant, so raising the limit fails here.
    func testCrossHostIconsInEachApprovedRasterFormatAndTheSizeStop() async throws {
        let art = try favoriteIconArtwork()
        let picture = try XCTUnwrap(NSBitmapImageRep(data: art)?.cgImage)
        func encoded(_ type: String) throws -> Data {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
            CGImageDestinationAddImage(destination, picture, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return data as Data
        }
        // The same artwork made lossless with cwebp, since ImageIO cannot write WebP.
        let webp = try XCTUnwrap(Data(base64Encoded: "UklGRk4AAABXRUJQVlA4TEIAAAAvF8AFAA/wVOEPtd/Mfv5jCYwi2YozKEACUpC2JOKwEQdwzD43NET0P10P7bprUP7CmzkTM3IkZuYsvPIbdNeuwwU="))
        let formats: [(String, Data, String)] = [
            ("png", art, "image/png"), ("ico", try encoded("com.microsoft.ico"), "image/x-icon"), ("webp", webp, "image/webp"),
            ("jpeg", try encoded("public.jpeg"), "image/jpeg"), ("gif", try encoded("com.compuserve.gif"), "image/gif"),
        ]
        let limit = 131_072
        // PNG decoders stop at the image's end, so zero padding sets the size without spoiling the picture.
        var exact = Self.route(art + Data(count: limit - art.count), "image/png")
        exact.sendsLength = false
        var stream = FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art + Data(count: limit + 65_536))
        stream.sendsLength = false
        stream.holdKey = "stream"
        stream.holdAfter = limit + 1
        let oversized = art + Data(count: limit + 1 - art.count), held = stream, whole = exact
        let certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            if let (_, body, type) = formats.first(where: { "/icon.\($0.0)" == path }) { return Self.route(body, type) }
            switch path {
            case "/stream": return held
            case "/exact": return whole
            case "/large": return Self.route(oversized, "image/png")
            case "/vector": return Self.route(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), "image/svg+xml")
            default: return nil
            }
        }
        defer { assets.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        let tab = try await openTab("/page/seed", title: "Page seed")
        stubPageFetch(try XCTUnwrap(tab.webView), answer: "return new Response('<svg/>');")

        for (ext, _, _) in formats {
            let page = try XCTUnwrap(URL(string: "https://\(ext)-site.invalid/"))
            try await visit(page, in: tab, head: "<link rel='icon' href='\(assets.url("/icon.\(ext)"))'>", title: ext)
            try await wait("the \(ext) icon") { cache.image(for: page) != nil }
        }

        // Exactly 128 KB with no length is read to its end and kept.
        let brim = try XCTUnwrap(URL(string: "https://brim.invalid/"))
        try await visit(brim, in: tab, head: "<link rel='icon' href='\(assets.url("/exact"))'>", title: "Brim")
        try await wait("the 128 KB icon") { cache.image(for: brim) != nil }

        // One byte over with a length, and SVG: both refused, so the page keeps no icon.
        let bare = try XCTUnwrap(URL(string: "https://bare.invalid/"))
        try await visit(bare, in: tab, head: "<link rel='icon' href='\(assets.url("/large"))'><link rel='icon' href='\(assets.url("/vector"))'>", title: "Bare")
        try await waitAsync("the page's own /favicon.ico was tried last") { await self.pageCalls(tab)?.last == ["bare.invalid", "/favicon.ico"] }
        XCTAssertNil(cache.image(for: bare))

        // No length and one byte over 128 KB: the request is dropped there, well before the
        // fetcher's 2.5 s idle timeout would end a request still waiting on the held rest.
        let tide = try XCTUnwrap(URL(string: "https://tide.invalid/"))
        try await visit(tide, in: tab, head: "<link rel='icon' href='\(assets.url("/stream"))'><link rel='icon' href='\(assets.url("/icon.png"))'>", title: "Tide")
        try await wait("the client drops the stream") { assets.wasAbandoned("stream") }
        // Timed at the fixture, from the held bytes going out to the client's close, so a slow load cannot
        // hide a request that waited for the idle timeout.
        let dropped = try XCTUnwrap(assets.abandonedAfter("stream"), "the first 128 KB went out before the close")
        XCTAssertLessThan(dropped, .milliseconds(1500), "dropped at the limit, not at the 2.5 s idle timeout")
        try await wait("the next candidate supplies the icon") { cache.image(for: tide) != nil }
        XCTAssertEqual(assets.requests.suffix(2).map(\.path), ["/stream", "/icon.png"], "the icon came from the next candidate, not the stream")
    }

    // Requested: icons follow each page and update; approved plan: rows and favorites
    // refresh when a tab commits a page on another site.
    func testRowAndFavoriteIconsFollowTheirPageToAnotherSite() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        let lake = try favoriteIconArtwork().base64EncodedString()
        // The second site's picture: the fixture with its lake turned to heather.
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try favoriteIconArtwork()))
        for y in 0..<24 { for x in 0..<24 where rep.colorAt(x: x, y: y)?.greenComponent ?? 0 < 0.5 {
            rep.setColor(NSColor(deviceRed: 0.55, green: 0.18, blue: 0.22, alpha: 1), atX: x, y: y)
        } }
        let moor = try XCTUnwrap(rep.representation(using: .png, properties: [:])).base64EncodedString()
        stubPageFetch(view, answer: """
            const art = location.hostname === 'field.invalid' ? '\(lake)' : '\(moor)';
            return new Response(Uint8Array.from(atob(art), c => c.charCodeAt(0)));
            """)
        let cache = window.context.favoriteIcons
        let field = try XCTUnwrap(URL(string: "https://field.invalid/survey"))
        let moorland = try XCTUnwrap(URL(string: "https://moor.invalid/walks"))
        try await visit(field, in: tab, title: "Field")
        try await wait("the first site's icon") { cache.image(for: field) != nil }
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: field))
        try await visit(moorland, in: tab, title: "Moor")
        try await wait("the second site's icon in the row") {
            cache.image(for: moorland) != nil && (try? self.rowIcon(tab.nodeID)) === cache.image(for: moorland)
        }
        XCTAssertFalse(cache.image(for: moorland) === cache.image(for: field))

        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)
        XCTAssertTrue(tile.icon.image === cache.image(for: moorland))
        try await visit(field, in: tab, title: "Field again")
        try await wait("the visible favorite shows the site it moved to") {
            cache.image(for: field) != nil && tile.icon.image === cache.image(for: field)
        }
    }

    /// The color at a point given as fractions of the picture's width and height from its top left.
    private func color(of image: NSImage?, atX x: CGFloat, y: CGFloat) throws -> NSColor {
        let picture = try XCTUnwrap(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: picture)
        return try XCTUnwrap(bitmap.colorAt(x: Int(CGFloat(bitmap.pixelsWide) * x), y: Int(CGFloat(bitmap.pixelsHigh) * y))?
            .usingColorSpace(.deviceRGB))
    }

    // Approved site-icon plan: a site with no icon gets its letter on a stable color, never Loon's mark, in
    // rows and favorites; favorites show only the icon, 16 pt (Arc feedback plan), here checked centered in the 46 pt tile and
    // in the 38 pt tile of compact mode.
    func testASiteWithoutAnIconShowsTheSameColoredInitialInItsRowAndCenteredTile() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        stubPageFetch(try XCTUnwrap(tab.webView), answer: "return new Response('<svg/>');")
        let cache = window.context.favoriteIcons
        let quarry = try XCTUnwrap(URL(string: "https://quarry.invalid/"))
        try await visit(quarry, in: tab, title: "Quarry")
        try await waitAsync("the look ends at the page's own /favicon.ico") { await self.pageCalls(tab) == [["quarry.invalid", "/favicon.ico"]] }
        XCTAssertNil(cache.image(for: quarry))
        // The left edge halfway down is the initial's background, clear of the letter. The row is read
        // before Add to Favorites moves the tab out of the list.
        let inRow = try color(of: try rowIcon(tab.nodeID), atX: 0.12, y: 0.5)
        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)
        let inTile = try color(of: tile.icon.image, atX: 0.12, y: 0.5)
        XCTAssertGreaterThan(inTile.saturationComponent, 0.2, "a colored background, not a gray placeholder")
        XCTAssertEqual(inTile.hueComponent, inRow.hueComponent, accuracy: 0.02, "the tile and the row use the same color")

        let marsh = try XCTUnwrap(URL(string: "https://marsh.invalid/"))
        try await visit(marsh, in: tab, title: "Marsh")
        try await waitAsync("the second look ends too") { await self.pageCalls(tab)?.last == ["marsh.invalid", "/favicon.ico"] }
        try await wait("the tile follows the page to the other site") {
            (try? self.color(of: tile.icon.image, atX: 0.12, y: 0.5).hueComponent).map { abs($0 - inTile.hueComponent) > 0.02 } == true
        }
        try await visit(quarry, in: tab, title: "Quarry again")
        try await wait("the first site's color comes back the same") {
            (try? self.color(of: tile.icon.image, atX: 0.12, y: 0.5).hueComponent).map { abs($0 - inTile.hueComponent) <= 0.02 } == true
        }

        for (compact, height) in [(false, CGFloat(47)), (true, 38)] {
            browser.perform([.setCompactSidebar(compact)], in: window)
            window.sidebar.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(tile.frame.height, height)
            XCTAssertEqual(tile.icon.frame.size, NSSize(width: 16, height: 16))
            XCTAssertEqual(tile.icon.frame.midX, tile.bounds.midX, accuracy: 0.5, "centered across a \(height) pt tile")
            XCTAssertEqual(tile.icon.frame.midY, tile.bounds.midY, accuracy: 0.5, "centered down a \(height) pt tile")
        }
        try await saveScreenshot("favorite-initial-compact")
    }

    /// A mark in one color on a clear background, 32 pixels square: a disc covering `cover` of the picture.
    private func mark(_ ink: NSColor, cover: Double) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let radius = (cover * 32 * 32 / .pi).squareRoot(), clear = NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 0)
        for y in 0..<32 { for x in 0..<32 {
            let (dx, dy) = (Double(x) - 15.5, Double(y) - 15.5)
            rep.setColor((dx * dx + dy * dy).squareRoot() < radius ? ink : clear, atX: x, y: y)
        } }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// Read from github.com's declared 32-pixel icon: every opaque pixel is #24292E, over 43 % of the picture.
    private var gitHubInk: NSColor { NSColor(deviceRed: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x2E / 255.0, alpha: 1) }

    // Requested: in dark appearance a site icon drawn in dark colors on a clear background (GitHub's,
    // ChatGPT's) stays clearly visible. chatgpt.com's icon is black over 28 % of the picture.
    func testGitHubsAndChatGPTsMarksAreLostOnADarkSidebarAndShowOnWhite() throws {
        let sidebar = SidebarChrome.make(appearance: try XCTUnwrap(NSAppearance(named: .darkAqua))).background
        for (site, ink, cover) in [("GitHub", gitHubInk, 0.43), ("ChatGPT", NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1), 0.28)] {
            let picture = try XCTUnwrap(FavoriteIcons.thumbnail(try mark(ink, cover: cover)))
            XCTAssertFalse(SiteIconPlate.shows(picture, on: sidebar), "\(site)'s mark on the dark sidebar")
            XCTAssertTrue(SiteIconPlate.shows(picture, on: .white), "\(site)'s mark on the plate")
        }
        let twoTone = try XCTUnwrap(FavoriteIcons.thumbnail(try favoriteIconArtwork()))
        XCTAssertTrue(SiteIconPlate.shows(twoTone, on: sidebar), "an icon with a light part needs no plate")
    }

    /// A tab on a site whose saved icon is GitHub's ink on a clear background, with the address the icon is kept for.
    private func openDarkMarkSite() async throws -> (tab: BrowserTab, url: URL) {
        let tab = try await openTab("/page/seed", title: "Page seed")
        let art = try mark(gitHubInk, cover: 0.43).base64EncodedString()
        stubPageFetch(try XCTUnwrap(tab.webView), answer: "return new Response(Uint8Array.from(atob('\(art)'), c => c.charCodeAt(0)));")
        let harbor = try XCTUnwrap(URL(string: "https://harbor.invalid/"))
        try await visit(harbor, in: tab, title: "Harbor")
        try await wait("the site's icon") { self.window.context.favoriteIcons.image(for: harbor) != nil }
        return (tab, harbor)
    }

    /// The top edge's middle is the plate, clear of the mark inset in it; the picture's middle is the mark, in the
    /// color the saved icon `own` has there (reading a picture back shifts its colors a little, the same for both).
    private func assertOnPlate(_ image: NSImage?, own: NSImage?, _ place: String, line: UInt = #line) throws {
        let plate = try color(of: image, atX: 0.5, y: 0.03), ink = try color(of: image, atX: 0.5, y: 0.5)
        let kept = try color(of: own, atX: 0.5, y: 0.5)
        for part in [plate.redComponent, plate.greenComponent, plate.blueComponent, plate.alphaComponent] {
            XCTAssertEqual(part, 1, accuracy: 0.02, "a white plate in the \(place)", line: line)
        }
        XCTAssertEqual(ink.redComponent, kept.redComponent, accuracy: 0.03, "the mark keeps its color in the \(place)", line: line)
        XCTAssertEqual(ink.greenComponent, kept.greenComponent, accuracy: 0.03, "the mark keeps its color in the \(place)", line: line)
        XCTAssertEqual(ink.blueComponent, kept.blueComponent, accuracy: 0.03, "the mark keeps its color in the \(place)", line: line)
    }

    // Requested: such an icon stays clearly visible in its sidebar row and favorite tile in dark appearance;
    // the report that asked for it found both right in light appearance.
    func testADarkMarkSitsOnAWhitePlateInItsRowAndFavoriteTileInDarkAppearanceOnly() async throws {
        let (tab, harbor) = try await openDarkMarkSite()
        let own = window.context.favoriteIcons.image(for: harbor)
        defer { window.window?.appearance = nil }
        func show(_ appearance: NSAppearance.Name) {
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.contentView?.layoutSubtreeIfNeeded()
        }
        func tileIcon() throws -> NSImage? { try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first).icon.image }

        show(.darkAqua)
        try assertOnPlate(try rowIcon(tab.nodeID), own: own, "row")
        try await saveScreenshot("dark-mark-row-dark", appearance: .darkAqua)
        show(.aqua)
        XCTAssertTrue(try rowIcon(tab.nodeID) === own, "in Light the row draws the icon as it is")
        try await saveScreenshot("dark-mark-row-light", appearance: .aqua)

        try performMenu("Tabs", "Add to Favorites")
        XCTAssertTrue(try tileIcon() === own, "in Light the tile draws the icon as it is")
        try await saveScreenshot("dark-mark-tile-light", appearance: .aqua)
        show(.darkAqua)
        try assertOnPlate(try tileIcon(), own: own, "tile")
        try await saveScreenshot("dark-mark-tile-dark", appearance: .darkAqua)
    }

    // Requested: such an icon stays clearly visible in the History window in dark appearance.
    func testADarkMarkSitsOnAWhitePlateInTheHistoryWindowInDarkAppearanceOnly() async throws {
        let (_, harbor) = try await openDarkMarkSite()
        let own = window.context.favoriteIcons.image(for: harbor)
        try browser.store.recordHistoryVisit(to: harbor, title: "Harbor", in: window.profileID)
        try performMenu("History", "Show History")
        let history = try XCTUnwrap(browser.historyWindow), content = try XCTUnwrap(history.window?.contentView)
        await history.settled()
        func icon(in appearance: NSAppearance.Name) throws -> NSImage? {
            history.window?.appearance = NSAppearance(named: appearance)
            content.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(history.rows.firstIndex { if case .visit(let visit) = $0 { visit.url == harbor } else { false } })
            return try XCTUnwrap(history.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? HistoryCellView).icon.image
        }

        try assertOnPlate(try icon(in: .darkAqua), own: own, "History window")
        try saveViewScreenshot("dark-mark-history-dark", view: content)
        XCTAssertTrue(try icon(in: .aqua) === own, "in Light the History window draws the icon as it is")
        try saveViewScreenshot("dark-mark-history-light", view: content)
    }

    // Requested: such an icon stays clearly visible among the Library's archived tabs in dark appearance.
    func testADarkMarkSitsOnAWhitePlateAmongArchivedTabsInDarkAppearanceOnly() async throws {
        let (_, harbor) = try await openDarkMarkSite()
        let own = window.context.favoriteIcons.image(for: harbor)
        // The open tab keeps the site's icon; a second page of the site is closed into the archive.
        let closed = NodeID()
        try browser.tryPerform([
            .openTab(id: closed, url: harbor.appending(path: "tides"), title: "Harbor tides", at: Location(.temporary(window.spaceID))),
            .closeTab(closed),
        ])
        defer { window.window?.appearance = nil }
        window.showLibrary(nil)
        let archive = try XCTUnwrap(window.shelf).view.archive
        func icon(in appearance: NSAppearance.Name) throws -> NSImage? {
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(archive.row(of: closed))
            return try XCTUnwrap(archive.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? ArchivedTabCellView).icon.image
        }

        try assertOnPlate(try icon(in: .darkAqua), own: own, "archived tabs")
        try await saveScreenshot("dark-mark-archived-dark", appearance: .darkAqua)
        XCTAssertTrue(try icon(in: .aqua) === own, "in Light an archived tab draws the icon as it is")
        try await saveScreenshot("dark-mark-archived-light", appearance: .aqua)
    }

    // Requested: such an icon stays clearly visible in the recent tabs switcher in dark appearance. A card draws
    // it twice: beside the card's name, and large on the space's accent when the page sleeps and has no picture.
    func testADarkMarkSitsOnAWhitePlateInTheRecentTabsSwitcherInDarkAppearanceOnly() async throws {
        let (tab, harbor) = try await openDarkMarkSite()
        let own = window.context.favoriteIcons.image(for: harbor)
        _ = try await openTab("/page/b", title: "Page b")
        browser.sleep(tab.nodeID)
        // Navy: GitHub's ink has 1.2:1 against it and white 17:1, whatever the appearance.
        var settings = window.space.settings
        settings.accent = RGBAColor(red: 0.05, green: 0.08, blue: 0.3)
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        let switcher = window.recentTabs
        switcher.isControlDown = { true }
        switcher.holdDelay = 0
        defer {
            switcher.cancel()
            window.window?.appearance = nil
        }
        /// The sleeping site's card as the switcher draws it once ⌃⇥ is held in `appearance`.
        func card(in appearance: NSAppearance.Name) async throws -> RecentTabsView.Card {
            switcher.cancel()
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            switcher.begin(step: 1, holding: true)
            try await wait("the cards after ⌃ is held") { switcher.isShowingCards }
            let index = try XCTUnwrap(switcher.cards.firstIndex { $0.target == tab.nodeID })
            return switcher.cardContents()[index]
        }

        let dark = try await card(in: .darkAqua)
        try assertOnPlate(dark.icon, own: own, "card's name line")
        try assertOnPlate(dark.panes.first?.icon, own: own, "sleeping page's pane on a dark accent")
        try await saveScreenshot("dark-mark-switcher-dark", appearance: .darkAqua)
        let light = try await card(in: .aqua)
        XCTAssertTrue(light.icon === own, "in Light the card's name line draws the icon as it is")
        try await saveScreenshot("dark-mark-switcher-light", appearance: .aqua)
    }

    // Requested: such an icon stays clearly visible in the page request bar (permission requests, alerts,
    // confirms and prompts) in dark appearance, as it does in the sidebar.
    func testADarkMarkSitsOnAWhitePlateInThePageRequestBarInDarkAppearanceOnly() async throws {
        let (tab, harbor) = try await openDarkMarkSite()
        let own = window.context.favoriteIcons.image(for: harbor)
        let content = window.content, bar = content.promptBar
        defer { window.window?.appearance = nil }
        func show(_ appearance: NSAppearance.Name) {
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.contentView?.layoutSubtreeIfNeeded()
        }
        let asked: [(name: String, kind: PagePrompt.Kind, message: String)] = [
            ("permission", .permission(.camera), ""),
            ("alert", .alert, "The tide table was saved."),
            ("confirm", .confirm, "Clear the tide table?"),
            ("prompt", .textInput(defaultText: "Low tide"), "Name the tide table"),
        ]
        for (name, kind, message) in asked {
            let prompt = PagePrompt(kind: kind, origin: SiteOrigin(url: harbor), embeddingOrigin: nil, message: message) { _ in }
            // Each request arrives in Light, so the plate it gets next comes from the bar following the window.
            show(.aqua)
            tab.enqueue(prompt)
            content.refresh(tab)
            XCTAssertFalse(bar.isHidden, name)
            XCTAssertTrue(bar.iconView.image === own, "in Light the \(name)'s bar draws the icon as it is")
            if name == "permission" { try await saveScreenshot("dark-mark-request-light", appearance: .aqua) }
            show(.darkAqua)
            try assertOnPlate(bar.iconView.image, own: own, "\(name)'s bar once its window turns dark")
            if name != "prompt" { try await saveScreenshot("dark-mark-request-\(name)-dark", appearance: .darkAqua) }
            tab.answer(prompt, with: prompt.safeDefault)
            content.refresh(tab)
            XCTAssertTrue(bar.isHidden, "\(name) answered")
        }
        // The last one arrives in a window that is already dark.
        let prompt = PagePrompt(kind: .textInput(defaultText: "Low tide"), origin: SiteOrigin(url: harbor), embeddingOrigin: nil,
                                message: "Name the tide table") { _ in }
        tab.enqueue(prompt)
        content.refresh(tab)
        try assertOnPlate(bar.iconView.image, own: own, "prompt's bar shown in a dark window")
        try await saveScreenshot("dark-mark-request-prompt-dark", appearance: .darkAqua)
        tab.answer(prompt, with: prompt.safeDefault)
    }

    // Approved plan: reproduce why www.google.com fell back. A page can finish a first document and replace
    // it a moment later; the look cut short there must not count as a ten-minute miss.
    func testLookCutShortByThePageReplacingItselfIsTriedAgain() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        stubPageFetch(view, answer: """
            const icon = () => new Response(Uint8Array.from(atob('\(try favoriteIconArtwork().base64EncodedString())'), c => c.charCodeAt(0)));
            // Held by the page, which WebKit keeps for Back: this read answers only once the test lets it.
            if (location.pathname === '/search') return new Promise(done => { globalThis.answer = () => done(icon()); });
            return icon();
            """)
        let cache = window.context.favoriteIcons
        let first = try XCTUnwrap(URL(string: "https://query.invalid/search")), final = try XCTUnwrap(URL(string: "https://query.invalid/results"))
        try await visit(first, in: tab, title: "Searching")
        try await waitAsync("the first document's look is under way") { await self.pageCalls(tab) == [["query.invalid", "/favicon.ico"]] }
        try await visit(final, in: tab, title: "Results")
        try await wait("the final document supplies the icon") { cache.image(for: final) != nil }
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: final))
        XCTAssertEqual(browser.iconLooksUnderWay, 0, "no look waits for the document that went away")
        // WebKit keeps the web view for as long as the first page owes an answer.
        tab.goBack()
        try await waitForLoad(tab, title: "Searching")
        _ = try await XCTUnwrap(tab.pageView).runScript("answer()", arguments: [:])
    }

    // Review of this change: a shell read belongs to the document that declared its icon. Replacing the page
    // cancels the read before its host answers, so no redirect is sent or followed, and the replaced document's
    // look ends as superseded, so the new document still gets its icon. Refusing a redirect that does arrive is
    // the fetcher's own check, in testAnIconReadAsksAgainBeforeFollowingARedirect.
    func testAReplacedPageSendsNoFurtherIconRequest() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/hop": FixtureServer.Route(status: "302 Found", headers: [("Location", "/mark.png")], body: Data(), holdKey: "hop", holdsHead: true)
            case "/mark.png": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { assets.stop() }
        let cache = window.context.favoriteIcons
        // Far longer than any wait here, so only a cancellation can close the held request.
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate], idleTimeout: 120)
        defer { cache.fetcher = SiteIconFetcher.shared }
        let tab = try await openTab("/page/seed", title: "Page seed"), view = try XCTUnwrap(tab.webView)
        stubPageFetch(view, answer: "return new Response(Uint8Array.from(atob('\(art.base64EncodedString())'), c => c.charCodeAt(0)));")
        let first = try XCTUnwrap(URL(string: "https://bay.invalid/first")), final = try XCTUnwrap(URL(string: "https://bay.invalid/final"))
        try await visit(first, in: tab, head: "<link rel='icon' href='https://localhost:\(assets.port)/hop'>", title: "First")
        try await wait("the icon request reached the host") { assets.isHolding("hop") }
        try await visit(final, in: tab, title: "Final")
        try await wait("replacing the page cancelled its icon request before any answer") { assets.wasAbandoned("hop") }
        XCTAssertFalse(assets.release("hop"), "the request was gone before its redirect was sent")
        try await wait("the final document supplies the icon") { cache.image(for: final) != nil }
        try await wait("every icon look ended") { self.browser.iconLooksUnderWay == 0 }
        XCTAssertEqual(assets.requests.map(\.path), ["/hop"], "the cancelled request made no further request")
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: final))
    }

    // Review of this change: a navigation that starts stops the page's icon request, but one stopped before
    // it commits, or one that fails and is dismissed with Back, leaves the page in place, and that page still
    // gets its icon without a new load.
    func testAPageLeftInPlaceByAStoppedNavigationStillGetsItsIcon() async throws {
        try await checkPageLeftInPlace { tab, _ in tab.stopLoading() }
    }

    func testAPageShownAgainByBackAfterAFailedNavigationStillGetsItsIcon() async throws {
        try await checkPageLeftInPlace { tab, elsewhere in
            elsewhere.stop()
            try await self.wait("the navigation failed") { tab.pageError != nil }
            tab.goBack()
        }
    }

    private func checkPageLeftInPlace(_ leave: @escaping @MainActor (BrowserTab, FixtureServer) async throws -> Void) async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/hop": FixtureServer.Route(status: "302 Found", headers: [("Location", "/mark.png")], body: Data(), holdKey: "hop", holdsHead: true)
            case "/mark.png": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { assets.stop() }
        let elsewhere = try FixtureServer { path in
            path == "/slow" ? FixtureServer.Route(body: Data("<title>Slow</title>".utf8), holdKey: "slow", holdsHead: true) : nil
        }
        defer { elsewhere.stop() }
        let cache = window.context.favoriteIcons
        // Far longer than any wait here, so only a cancellation can close the held request.
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate], idleTimeout: 120)
        defer { cache.fetcher = SiteIconFetcher.shared }
        let tab = try await openTab("/page/seed", title: "Page seed")
        let page = try XCTUnwrap(URL(string: "https://cove.invalid/stay"))
        try await visit(page, in: tab, head: "<link rel='icon' href='https://localhost:\(assets.port)/hop'>", title: "Stay")
        try await wait("the icon request reached the host") { assets.isHolding("hop") }
        // A reload of the same address would also show `page`; only the original document may supply the icon.
        let document = tab.committedNavigationCount
        tab.load(elsewhere.url("/slow"))
        try await wait("the next page's request is under way") { elsewhere.isHolding("slow") }
        try await wait("starting the navigation closed the icon request") { assets.wasAbandoned("hop") }
        // The first look's own ending must not be what starts the next one.
        try await wait("the first look ended while the navigation is still under way") { self.browser.iconLooksUnderWay == 0 }
        XCTAssertTrue(tab.isLoading)
        try await leave(tab, elsewhere)
        try await wait("the page left in place looks for its icon again") { assets.isHolding("hop") }
        XCTAssertEqual(tab.committedURL, page)
        XCTAssertEqual(tab.committedNavigationCount, document, "the same document, not a new load of its address")
        XCTAssertTrue(assets.release("hop"))
        try await wait("the page that stayed gets its icon") { cache.image(for: page) != nil }
        XCTAssertEqual(tab.committedNavigationCount, document, "the icon came to the original document")
        XCTAssertEqual(assets.requests.map(\.path), ["/hop", "/hop", "/mark.png"])
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: page))
    }

    // Approved plan: the ten-minute miss backoff holds. Review of this change: a look that ends late, after
    // its entry was evicted and a newer look missed, must not reopen the newer miss's window.
    func testALateLookDoesNotClearANewerMiss() throws {
        let cache = window.context.favoriteIcons, origin = "https://lake.invalid", now = ContinuousClock.now
        let stale = try XCTUnwrap(cache.beginDiscovery(origin: origin, now: now))
        for n in 0...FavoriteIcons.limit { _ = cache.image(for: URL(string: "https://row-\(n).invalid/")) }
        let newer = try XCTUnwrap(cache.beginDiscovery(origin: origin, now: now.advanced(by: .seconds(1))), "eviction forgot the first look")
        cache.abandonDiscovery(origin: origin, attempt: stale)
        XCTAssertNil(cache.beginDiscovery(origin: origin, now: now.advanced(by: .seconds(2))), "the newer miss still holds")
        cache.abandonDiscovery(origin: origin, attempt: newer)
        XCTAssertNotNil(cache.beginDiscovery(origin: origin, now: now.advanced(by: .seconds(3))), "a look cut short is not a miss")
    }

    func testLocalVectorSetDecodesWithoutAnApplicationBundle() throws {
        for name in ["sidebar.left", "chevron.left", "chevron.right", "arrow.left", "arrow.right", "arrow.backward", "arrow.forward",
                     "arrow.clockwise", "tray.and.arrow.down", "plus", "xmark"] {
            let image = try XCTUnwrap(ChromeGlyph.image(name, label: name, size: 16))
            XCTAssertTrue(image.isTemplate)
            XCTAssertEqual(image.size, NSSize(width: 16, height: 16))
            XCTAssertNotNil(image.tiffRepresentation)
        }
        XCTAssertNil(ChromeGlyph.image("unknown", label: "", size: 16))
    }

    /// "Make sure the default is the size ARC's default": in the person's own 2x picture of Arc, Back and Forward draw
    /// 14.5 pt wide and 12 pt tall.
    func testBackAndForwardDrawAtArcsSize() throws {
        for button in [window.sidebar.backButton, window.sidebar.forwardButton] {
            let image = try XCTUnwrap(button.image), scale = 10
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width) * scale,
                pixelsHigh: Int(image.size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
            NSGraphicsContext.restoreGraphicsState()
            let inked = (0..<rep.pixelsHigh).flatMap { y in (0..<rep.pixelsWide).map { (x: $0, y: y) } }
                .filter { (rep.colorAt(x: $0.x, y: $0.y)?.alphaComponent ?? 0) > 0.5 }
            let columns = inked.map(\.x), rows = inked.map(\.y)
            let width = CGFloat(try XCTUnwrap(columns.max()) - XCTUnwrap(columns.min()) + 1) / CGFloat(scale)
            let height = CGFloat(try XCTUnwrap(rows.max()) - XCTUnwrap(rows.min()) + 1) / CGFloat(scale)
            XCTAssertEqual(width, 14.5, accuracy: 0.25, button.accessibilityLabel() ?? "")
            XCTAssertEqual(height, 12, accuracy: 0.25, button.accessibilityLabel() ?? "")
        }
    }

    /// "Something about these icons is slightly off": a site's full square stood sharp-cornered beside round icons.
    /// Arc rounds a square icon's corners by 4 pt in its tiles; the middle of each edge still reaches the full 16 pt.
    func testASquareIconsCornersAreRoundedInItsTile() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)
        XCTAssertEqual(tile.nodeID, tab.nodeID)
        tile.icon.image = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
            NSColor(deviceRed: 1, green: 0.99, blue: 0, alpha: 1).setFill()
            rect.fill()
            return true
        }
        window.sidebar.view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(tile.bitmapImageRepForCachingDisplay(in: tile.bounds))
        tile.cacheDisplay(in: tile.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / tile.bounds.width, icon = tile.icon.frame
        // The bitmap's rows run down from the top; the tile's y runs up from the bottom unless it is flipped. Reading y as a
        // row looked one row below a 16 pt icon on a display of 1 pixel a point, where nothing rounds that row away.
        func isYellow(_ x: CGFloat, _ y: CGFloat) throws -> Bool {
            let fromTop = tile.isFlipped ? y : tile.bounds.height - y
            let color = try XCTUnwrap(rep.shownColor(x: Int(x * scale), y: Int(fromTop * scale)))
            return color.alphaComponent > 0.9 && color.redComponent > 0.8 && color.blueComponent < 0.3
        }
        for (x, y) in [(icon.minX + 0.5, icon.minY + 0.5), (icon.maxX - 0.5, icon.minY + 0.5),
                       (icon.minX + 0.5, icon.maxY - 0.5), (icon.maxX - 0.5, icon.maxY - 0.5)] {
            XCTAssertFalse(try isYellow(x, y), "the corner at \(x), \(y)")
        }
        for (x, y) in [(icon.midX, icon.minY + 0.5), (icon.midX, icon.maxY - 0.5), (icon.minX + 0.5, icon.midY),
                       (icon.maxX - 0.5, icon.midY)] {
            XCTAssertTrue(try isYellow(x, y), "the edge at \(x), \(y)")
        }
    }

    func testUnreferencedArtAndMissesStayBounded() throws {
        let cache = window.context.favoriteIcons
        let image = try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork()))
        let now = ContinuousClock.now, miss = "https://missing.invalid"
        XCTAssertNotNil(cache.beginDiscovery(origin: miss, now: now))
        XCTAssertNil(cache.beginDiscovery(origin: miss, now: now.advanced(by: .seconds(599))))
        XCTAssertNotNil(cache.beginDiscovery(origin: miss, now: now.advanced(by: .seconds(600))))
        let transient = "https://transient.invalid"
        cache.store(image, origin: transient, persistent: false)
        XCTAssertNil(FavoriteIcons(directory: cache.directory).image(for: URL(string: transient)))
        // Approved plan: icons for up to 1,000 sites per profile; the 1,001st drops the oldest.
        for n in 0...1_000 { cache.store(image, origin: "https://site-\(n).invalid", persistent: true) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).count, 1_000)
        XCTAssertNil(FavoriteIcons(directory: cache.directory).image(for: URL(string: "https://site-0.invalid")))
        XCTAssertNotNil(FavoriteIcons(directory: cache.directory).image(for: URL(string: "https://site-1000.invalid")))
        cache.retainArtwork(for: ["https://site-1.invalid"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).count, 1)
    }

    // Goal: icon files are pruned only when rows leave or addresses change. A saved icon file stays while a row
    // names its site and goes once none does, unless the site was visited (these never load): a title change or a step within a site keeps every file.
    func testAnIconFileGoesOnceNoRowNamesItsSite() throws {
        let cache = window.context.favoriteIcons
        let image = try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork()))
        let alder = try XCTUnwrap(URL(string: "https://alder.invalid/grove"))
        let birch = try XCTUnwrap(URL(string: "https://birch.invalid/bark"))
        let cedar = try XCTUnwrap(URL(string: "https://cedar.invalid/cone"))
        let first = NodeID(), second = NodeID()
        // Open tabs, which keep no home address naming their first site.
        try browser.tryPerform([.openTab(id: first, url: alder, title: "Alder", at: Location(.temporary(window.spaceID))),
                                .openTab(id: second, url: birch, title: "Birch", at: Location(.temporary(window.spaceID)))])
        for url in [alder, birch] { cache.store(image, origin: try XCTUnwrap(FavoriteIcons.origin(url)), persistent: true) }
        func saved(_ url: URL) -> Bool { FavoriteIcons(directory: cache.directory).image(for: url) != nil }

        try browser.tryPerform([.updatePage(second, url: birch, title: "Birch renamed")])
        try browser.tryPerform([.updatePage(second, url: try XCTUnwrap(URL(string: "https://birch.invalid/leaf")), title: "Leaf")])
        XCTAssertTrue(saved(alder) && saved(birch), "a title change and a step within a site keep both files")

        try browser.tryPerform([.updatePage(second, url: cedar, title: "Cedar")])
        XCTAssertTrue(saved(alder), "a row still names alder")
        XCTAssertFalse(saved(birch), "no row names birch once its page moved to cedar")

        try browser.tryPerform([.closeTab(first)])
        XCTAssertFalse(saved(alder), "no row names alder once its tab is closed")
    }

    func testCacheIsProfileOwnedAndOnlyAcceptsBoundedRasterImages() async throws {
        XCTAssertNil(FavoriteIcons.thumbnail(Data("<svg/>".utf8)))
        XCTAssertNil(FavoriteIcons.thumbnail(Data(repeating: 0, count: FavoriteIcons.byteLimit + 1)))
        XCTAssertNil(FavoriteIcons.thumbnail(Data([0,1,2,3])))
        let image = try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork()))
        let url = try XCTUnwrap(URL(string: "https://marsh.invalid/path")), origin = try XCTUnwrap(FavoriteIcons.origin(url))
        let firstCache = window.context.favoriteIcons, other = ProfileID()
        try browser.tryPerform([.createProfile(id: other, name: "Another profile")])
        let otherCache = browser.requireContext(for: other).favoriteIcons
        otherCache.store(image, origin: origin, persistent: true)
        XCTAssertNotNil(otherCache.image(for: url))
        XCTAssertNotEqual(firstCache.directory, otherCache.directory)
        XCTAssertNil(firstCache.image(for: url))
        let directory = browser.profileDirectory(other).appending(path: "FavoriteIcons")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).count, 1)
        try browser.tryPerform([.deleteProfile(other, discardKeptItems: true)])
        await browser.waitForProfileRemovals()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// The fixture with its lake turned to heather, for a second site's picture.
    private func moorArtwork() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try favoriteIconArtwork()))
        for y in 0..<24 { for x in 0..<24 where rep.colorAt(x: x, y: y)?.greenComponent ?? 0 < 0.5 {
            rep.setColor(NSColor(deviceRed: 0.55, green: 0.18, blue: 0.22, alpha: 1), atX: x, y: y)
        } }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func rowCell(_ id: NodeID) throws -> NodeCellView {
        let sidebar = window.sidebar
        return try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: sidebar.row(of: id), makeIfNecessary: true) as? NodeCellView)
    }

    // Requested: always show a site's icon, never Loon's, on a sign-in page on another host of the same site.
    // Approved plan: a page with no icon of its own shows one saved for a
    // parent host (www. the same host) from the moment it starts loading, its own replaces it once the head
    // is parsed, and a sibling host lends nothing. Icons are 16 pt in rows and tiles.
    func testASignInPageOnASubdomainShowsItsParentsIconUntilItsOwnArrives() async throws {
        let parentArt = try favoriteIconArtwork(), ownArt = try moorArtwork(), certificate = try FixtureCertificate()
        let assets = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/parent.png": Self.route(parentArt, "image/png")
            case "/own.png": FixtureServer.Route(headers: [("Content-Type", "image/png")], body: ownArt, holdKey: "own", holdsHead: true)
            default: nil
            }
        }
        defer { assets.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        defer { cache.fetcher = SiteIconFetcher.shared }
        let tab = try await openTab("/page/seed", title: "Page seed")
        stubPageFetch(try XCTUnwrap(tab.webView), answer: "return new Response('<svg/>');")
        let field = try XCTUnwrap(URL(string: "https://www.field.invalid/"))
        try await visit(field, in: tab, head: "<link rel='icon' href='\(assets.url("/parent.png"))'>", title: "Field")
        try await wait("the parent site's icon") { cache.image(for: field) != nil }
        let parent = try XCTUnwrap(cache.image(for: field))
        // A kept row keeps the parent's icon saved once the tab moves on.
        let notes = NodeID()
        try browser.tryPerform([.openTab(id: notes, url: field.appending(path: "notes"), title: "Field notes", at: Location(.kept(window.profileID)))])
        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first)

        let signIn = try XCTUnwrap(URL(string: "https://accounts.field.invalid/signin"))
        let slow = server.url("/slow-page?signin-img").absoluteString
        try XCTUnwrap(tab.webView).loadSimulatedRequest(URLRequest(url: signIn), responseHTML: """
            <meta http-equiv='Content-Security-Policy' content="default-src 'none'; img-src \(server.url("/").absoluteString)">\
            <link rel='icon' href='\(assets.url("/own.png"))'><title>Sign in</title><h1>Sign in</h1><img src='\(slow)'>
            """)
        try await wait("the sign-in page is loading") { tab.isLoading && tab.iconURL?.host() == "accounts.field.invalid" }
        XCTAssertTrue(tile.icon.image === parent, "the favorite borrows the parent's icon at once")
        XCTAssertFalse(tile.icon.isHidden, "a saved icon shows in place of the spinner")
        try await wait("its own icon is asked for once the head is parsed") { assets.isHolding("own") }
        XCTAssertTrue(tile.icon.image === parent, "the parent's icon stands in while the page's own is read")
        assets.release("own")
        try await wait("the page's own icon replaces the borrowed one") { cache.image(for: signIn) != nil && tile.icon.image === cache.image(for: signIn) }
        XCTAssertFalse(cache.image(for: signIn) === parent)
        XCTAssertTrue(tab.isLoading, "the icon arrived while an image still held the page's finish")
        XCTAssertNotNil(NSApp.applicationIconImage)
        XCTAssertFalse(tile.icon.image === NSApp.applicationIconImage)
        server.release("slow-signin-img")
        try await waitForLoad(tab, title: "Sign in")

        // www. counts as the same host either way. A sibling lends nothing: mail.field.invalid shows the shared
        // parent's icon, never the sign-in page's. A host on another port or of another name lends nothing.
        XCTAssertTrue(cache.artwork(for: URL(string: "https://field.invalid/")) === parent)
        XCTAssertTrue(cache.artwork(for: URL(string: "https://deep.accounts.field.invalid/")) === cache.image(for: signIn))
        XCTAssertTrue(cache.artwork(for: URL(string: "https://mail.field.invalid/")) === parent)
        XCTAssertNil(cache.artwork(for: URL(string: "https://field.invalid:8443/")))
        XCTAssertNil(cache.artwork(for: URL(string: "https://notfield.invalid/")))

        // 16 pt in the tile and in a row, letters too.
        window.sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tile.icon.frame.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(tile.frame.height, 47)
        let row = try rowCell(notes)
        row.layoutSubtreeIfNeeded()
        XCTAssertTrue(row.icon.image === parent)
        XCTAssertEqual(row.icon.frame.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(Theme.monogram(for: "mail.field.invalid", size: Theme.siteIconSize).size, NSSize(width: 16, height: 16))
        try await saveScreenshot("site-icons-borrowed-16pt")
    }

    // Approved plan: an icon reads once the head is parsed, so a page whose finish is held by a slow image
    // shows its own icon before it finishes.
    func testAPageHeldByASlowImageGetsItsIconBeforeItFinishes() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        stubPageFetch(try XCTUnwrap(tab.webView), answer: "return new Response(Uint8Array.from(atob('\(try favoriteIconArtwork().base64EncodedString())'), c => c.charCodeAt(0)));")
        let cache = window.context.favoriteIcons
        let quarry = try XCTUnwrap(URL(string: "https://quarry.invalid/"))
        try XCTUnwrap(tab.webView).loadSimulatedRequest(URLRequest(url: quarry), responseHTML: """
            <meta http-equiv='Content-Security-Policy' content="default-src 'none'; img-src \(server.url("/").absoluteString)">\
            <title>Quarry</title><h1>Quarry</h1><img src='\(server.url("/slow-page?quarry-img").absoluteString)'>
            """)
        try await wait("the slow image is requested") { self.server.isHolding("slow-quarry-img") }
        try await wait("the icon before the page finishes") { cache.image(for: quarry) != nil }
        XCTAssertTrue(tab.isLoading)
        XCTAssertTrue(server.isHolding("slow-quarry-img"), "the image still holds the page's finish")
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: quarry))
        server.release("slow-quarry-img")
        try await waitForLoad(tab, title: "Quarry")
    }

    /// The links of chatgpt.com's head as a visit read them: two style sheets, 67 alternate-language pages, a
    /// canonical address and a manifest, 71 links in all, and only then its icon links, in this order.
    private static func headNamingIconsAfterItsOtherLinks(site: String) -> String {
        let alternates = (1...67).map { "<link rel='alternate' hreflang='x-lang\($0)' href='\(site)/lang\($0)/'>" }.joined()
        return """
            <link rel='stylesheet' href='/mweb/assets/root.css'><link rel='stylesheet' href='/mweb/assets/route.css'>\
            \(alternates)<link rel='canonical' href='\(site)/'><link rel='manifest' href='/mweb/manifest.webmanifest'>\
            <link rel='icon' href='/mweb/favicon.ico' sizes='any'><link rel='icon' href='/mweb/images/favicon.ico' sizes='48x48'>\
            <link rel='icon' href='/mweb/images/favicon.svg' type='image/svg+xml'><link rel='icon' href='/mweb/images/favicon.svg' type='image/svg+xml'>\
            <link rel='icon' href='/mweb/images/favicon-48x48.png' type='image/png' sizes='48x48'>\
            <link rel='apple-touch-icon' href='/mweb/apple-touch-icon.png' sizes='180x180'>
            """
    }

    // Bug fix: a visit to chatgpt.com saved no icon, so its row kept the letter C. The look read only the first
    // 64 links of the head, chatgpt.com's icon links are its 72nd to 77th, and its /favicon.ico answers 404.
    func testAVisitReadsIconLinksThatFollowManyOtherLinksInTheHead() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        stubPageFetch(try XCTUnwrap(tab.webView), answer: """
            if (url.pathname === '/favicon.ico') return new Response('', {status: 404});
            return new Response(Uint8Array.from(atob('\(try favoriteIconArtwork().base64EncodedString())'), c => c.charCodeAt(0)));
            """)
        let cache = window.context.favoriteIcons
        let marsh = try XCTUnwrap(URL(string: "https://marsh.invalid/"))
        try await visit(marsh, in: tab, head: Self.headNamingIconsAfterItsOtherLinks(site: "https://marsh.invalid"), title: "Marsh")
        try await wait("the icon the head names after its other links") { cache.image(for: marsh) != nil }
        let calls = await pageCalls(tab)
        XCTAssertEqual(calls, [["marsh.invalid", "/mweb/favicon.ico"]], "the head's first icon link, with no fall to /favicon.ico")
        XCTAssertTrue(try rowIcon(tab.nodeID) === cache.image(for: marsh))
    }

    // The same bug in the launch pass, which reads an unopened row's home page for the icon links the in-page
    // look would pick.
    func testTheLaunchPassReadsIconLinksThatFollowManyOtherLinksInTheHead() throws {
        let marsh = try XCTUnwrap(URL(string: "https://marsh.invalid/"))
        let html = "<!doctype html><html><head><title>Marsh</title>\(Self.headNamingIconsAfterItsOtherLinks(site: "https://marsh.invalid"))</head><body><h1>Marsh</h1></body></html>"
        XCTAssertEqual(FavoriteIcons.declaredIcons(inHTML: html, base: marsh).map(\.absoluteString),
                       ["https://marsh.invalid/mweb/favicon.ico", "https://marsh.invalid/mweb/images/favicon.ico"])
    }

    // Approved plan: "A saved icon shows as soon as a tab starts loading its site", before the page commits, so
    // a row and its favorite leave the page they come from as soon as they set out for a site Loon knows.
    func testASavedIconShowsAsSoonAsATabStartsLoadingItsSite() async throws {
        // Plain TCP that never answers a TLS greeting holds the navigation before it commits.
        let hole = try FixtureServer()
        defer { hole.stop() }
        let target = try XCTUnwrap(URL(string: "https://localhost:\(hole.port)/signin"))
        // A kept row on the site, so its saved icon is kept: icons of sites no row refers to are dropped.
        try browser.tryPerform([.openTab(url: target.deletingLastPathComponent().appending(path: "inbox"), title: "Inbox", at: Location(.kept(window.profileID)))])
        let cache = window.context.favoriteIcons
        cache.store(try XCTUnwrap(FavoriteIcons.thumbnail(try moorArtwork())), origin: try XCTUnwrap(FavoriteIcons.origin(target)), persistent: true)
        let saved = try XCTUnwrap(cache.image(for: target))
        let row = try await openTab("/page/seed", title: "Page seed")
        let favorite = try await openTab("/page/seed", title: "Page seed")
        try performMenu("Tabs", "Add to Favorites")
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first { $0.nodeID == favorite.nodeID })
        XCTAssertFalse(try rowIcon(row.nodeID) === saved)
        XCTAssertFalse(tile.icon.image === saved)

        let commits = [row.committedNavigationCount, favorite.committedNavigationCount]
        row.load(target)
        favorite.load(target)
        try await wait("both tabs set out for the site") { row.isLoading && favorite.isLoading }
        try await wait("the saved icon in the row and tile") { (try? self.rowIcon(row.nodeID)) === saved && tile.icon.image === saved }
        XCTAssertEqual([row.committedNavigationCount, favorite.committedNavigationCount], commits, "neither page has committed")
        XCTAssertTrue(row.isLoading && favorite.isLoading)
        XCTAssertFalse(try rowCell(row.nodeID).icon.isHidden, "the icon shows in place of the row's spinner")
        XCTAssertFalse(tile.icon.isHidden, "the icon shows in place of the tile's spinner")
        row.stopLoading()
        favorite.stopLoading()
    }

    // Review of this change: a profile removed while its launch fetch runs contacts none of its sites after that.
    func testALaunchFetchStopsWhenItsProfileIsRemoved() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        // Home pages wait only until the test releases the first four, so a pass that wrongly goes on to a
        // fifth site gets its answer at once rather than waiting out the long idle timeout below.
        let holding = OSAllocatedUnfairLock(initialState: true)
        var sites: [FixtureServer] = []
        for _ in 0..<5 {
            sites.append(try FixtureServer(identity: certificate.identity) { path in
                switch path {
                case "/inbox": FixtureServer.Route(body: Data("<title>No icon</title>".utf8),
                                                   holdKey: holding.withLock { $0 } ? "home" : nil, holdsHead: true)
                case "/favicon.ico": Self.route(art, "image/png")
                default: nil
                }
            })
        }
        defer { sites.forEach { $0.stop() } }
        let other = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([.createProfile(id: other, name: "Another profile", firstSpaceID: otherSpace)])
        for site in sites {
            try browser.tryPerform([.openTab(url: try XCTUnwrap(URL(string: "https://localhost:\(site.port)/inbox")), title: "Inbox",
                                             at: Location(.kept(other)))])
        }
        // The test holds the profile's context only in this scope: WebKit refuses to remove a store still in use.
        let pass: Task<Void, Never>
        do {
            let context = browser.requireContext(for: other)
            // As in the four-at-a-time test: the sites share the name localhost. The idle timeout outlasts any
            // removal (one took 740 s while the disk stalled), so the four requests stay under way until released.
            context.favoriteIcons.fetcher = SiteIconFetcher(anchors: [certificate.certificate], idleTimeout: 3_600, connectionsPerHost: 8)
            pass = try XCTUnwrap(browser.fetchMissingIcons(in: context))
        }
        try await wait("four home pages asked for") { sites.filter { $0.isHolding("home") }.count == 4 }
        // Removal attempts close together, all while the pass is under way, so a pass that kept the profile's
        // store would use every attempt up.
        browser.profileRemovalDelays = [.milliseconds(50), .milliseconds(50), .milliseconds(50), .milliseconds(50)]
        try browser.tryPerform([.deleteProfile(other, discardKeptItems: true)])
        await browser.waitForProfileRemovals()
        XCTAssertTrue(sites.allSatisfy { $0.requests.isEmpty || $0.isHolding("home") }, "the four home pages are still under way")
        XCTAssertNil(browser.profileRemovalFailures[other], "the profile's data was removed while its pass ran")
        XCTAssertFalse(browser.store.pendingProfileRemovals.contains(other))
        holding.withLock { $0 = false }
        for site in sites where site.isHolding("home") { site.release("home") }
        await pass.value
        XCTAssertEqual(sites.map { $0.requests.map(\.path) }.filter { !$0.isEmpty }, Array(repeating: ["/inbox"], count: 4),
                       "no favicon and no fifth site after the profile is gone")
    }

    // Review of this change: a cookie-free request for a signed-in home page often lands on a sign-in host, whose
    // icon is not the row's. The launch pass reads declarations only from a page on the row's own origin and
    // otherwise asks the row's site for /favicon.ico.
    func testLaunchFetchOfAHomePageRedirectedToAnotherSiteAsksOnlyTheRowsOwnSite() async throws {
        let art = try favoriteIconArtwork(), moor = try moorArtwork(), certificate = try FixtureCertificate()
        let signIn = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/login": FixtureServer.Route(body: Data("<link rel='icon' href='/sso.png'><title>Sign in</title>".utf8))
            case "/sso.png": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { signIn.stop() }
        let login = "https://localhost:\(signIn.port)/login"
        let site = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/inbox": FixtureServer.Route(status: "302 Found", headers: [("Location", login)], body: Data())
            case "/favicon.ico": Self.route(moor, "image/png")
            default: nil
            }
        }
        defer { site.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate])
        defer { cache.fetcher = SiteIconFetcher.shared }
        let url = try XCTUnwrap(URL(string: "https://localhost:\(site.port)/inbox"))
        try browser.tryPerform([.openTab(url: url, title: "Inbox", at: Location(.kept(window.profileID)))])

        let pass = try XCTUnwrap(browser.fetchMissingIcons(in: window.context))
        await pass.value
        XCTAssertEqual(signIn.requests.map(\.path), ["/login"], "the sign-in page's icon is never asked for")
        XCTAssertEqual(site.requests.map(\.path), ["/inbox", "/favicon.ico"])
        let pixels = { (image: CGImage?) throws -> [String] in
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image))
            return (0..<bitmap.pixelsHigh).flatMap { y in (0..<bitmap.pixelsWide).map { x in bitmap.colorAt(x: x, y: y)?.description ?? "" } }
        }
        let shown = try pixels(cache.image(for: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(shown, try pixels(FavoriteIcons.thumbnail(moor)), "the row's own favicon")
        XCTAssertNotEqual(shown, try pixels(FavoriteIcons.thumbnail(art)), "not the sign-in page's icon")
    }

    // Requested: also fetch once for kept tabs and favorites that have no icon: once per launch, at
    // most 4 sites at a time, the home page's declared icon else /favicon.ico, without cookies or referrer.
    func testLaunchFetchesMissingIconsForKeptRowsFourAtATimeWithoutCookies() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let home = "<!doctype html><html><head><link rel=\"stylesheet\" href=\"/s.css\"><LINK REL='shortcut icon' HREF='/declared.png?a=1&amp;b=2'></head><body><link rel=icon href=/late.png></body>"
        // Six sites, each its own origin; each holds its kept row's home page, /inbox, until released.
        var sites: [FixtureServer] = []
        for index in 0..<6 {
            sites.append(try FixtureServer(identity: certificate.identity) { path in
                switch path {
                case "/inbox": FixtureServer.Route(body: Data((index == 0 ? home : "<title>No icon</title>").utf8), holdKey: "home", holdsHead: true)
                case "/declared.png" where index == 0: Self.route(art, "image/png")
                case "/favicon.ico" where index != 0: Self.route(art, "image/png")
                default: nil
                }
            })
        }
        defer { sites.forEach { $0.stop() } }
        let saved = try FixtureServer(identity: certificate.identity) { _ in Self.route(art, "image/png") }
        defer { saved.stop() }
        let cache = window.context.favoriteIcons
        // The six sites share the name localhost, which URLSession would otherwise hold to two connections,
        // hiding the app's own limit of four.
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate], connectionsPerHost: 8)
        defer { cache.fetcher = SiteIconFetcher.shared }
        let store = window.context.profile.dataStore.httpCookieStore
        let cookies = try ["localhost", "127.0.0.1"].map { host in
            try XCTUnwrap(HTTPCookie(properties: [.domain: host, .path: "/", .name: "icon-fixture", .value: "secret", .secure: "TRUE"]))
        }
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie); await store.setCookie(cookie) }
        defer { cookies.forEach(HTTPCookieStorage.shared.deleteCookie) }

        let urls = sites.map { URL(string: "https://localhost:\($0.port)/") ?? $0.url("/") }
        var rows: [NodeID] = []
        for (index, url) in urls.enumerated() {
            let id = NodeID()
            let place = index == 5 ? Location(.favorites(window.profileID)) : Location(.kept(window.profileID))
            try browser.tryPerform([.openTab(id: id, url: url.appending(path: "inbox"), title: "Site \(index)", at: place)])
            rows.append(id)
        }
        let savedURL = try XCTUnwrap(URL(string: "https://localhost:\(saved.port)/"))
        try browser.tryPerform([.openTab(url: savedURL, title: "Saved", at: Location(.kept(window.profileID)))])
        cache.store(try XCTUnwrap(FavoriteIcons.thumbnail(art)), origin: try XCTUnwrap(FavoriteIcons.origin(savedURL)), persistent: true)

        let pass = try XCTUnwrap(browser.fetchMissingIcons(in: window.context))
        try await wait("four home pages asked for") { sites.filter { $0.isHolding("home") }.count == 4 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sites.filter { !$0.requests.isEmpty }.count, 4, "no fifth site is asked while four are under way")
        for site in sites where site.isHolding("home") { site.release("home") }
        try await wait("the last two home pages asked for") { sites.filter { $0.isHolding("home") }.count == 2 }
        for site in sites where site.isHolding("home") { site.release("home") }
        await pass.value

        XCTAssertEqual(sites[0].requests.map(\.path), ["/inbox", "/declared.png"], "the head's first declared icon, not one in the body")
        XCTAssertEqual(sites[0].requests.last?.query, "a=1&b=2")
        for site in sites.dropFirst() { XCTAssertEqual(site.requests.map(\.path), ["/inbox", "/favicon.ico"]) }
        XCTAssertEqual(saved.requests.count, 0, "a site with an icon is not asked")
        let requests = sites.flatMap(\.requests)
        XCTAssertEqual(requests.compactMap(\.cookie), [], "no cookie reaches any site")
        XCTAssertEqual(requests.compactMap(\.referer), [])
        for (index, url) in urls.enumerated() { XCTAssertNotNil(cache.image(for: url), "site \(index) has its icon") }
        XCTAssertTrue(try rowIcon(rows[1]) === cache.image(for: urls[1]))
        XCTAssertTrue(window.sidebar.favoritesGrid.tiles.first { $0.nodeID == rows[5] }?.icon.image === cache.image(for: urls[5]))
        XCTAssertNotNil(FavoriteIcons(directory: cache.directory).image(for: urls[2]), "kept for the next launch")

        XCTAssertNil(browser.fetchMissingIcons(in: window.context), "once per launch")
        XCTAssertEqual(sites.flatMap(\.requests).count, 12)
        for cookie in cookies { await store.deleteCookie(cookie) }
    }

    // Requested: launch without its long main-thread freeze. The launch pass runs just after the first window opens,
    // before its page is made, and read and decoded the saved icon of every kept row's site only to learn that it was
    // there: 341 ms for 1,000 sites. Whether the file is there is all it needs.
    func testTheLaunchPassReadsNoSavedIconToFindTheSitesThatHaveNone() throws {
        let art = try XCTUnwrap(FavoriteIcons.thumbnail(try favoriteIconArtwork()))
        let profile = window.profileID
        let sites = try ["https://alder.invalid/", "https://birch.invalid/"].map { try XCTUnwrap(URL(string: $0)) }
        try browser.tryPerform(sites.map { .openTab(url: $0.appending(path: "grove"), title: "Grove", at: Location(.kept(profile))) })
        for site in sites {
            window.context.favoriteIcons.store(art, origin: try XCTUnwrap(FavoriteIcons.origin(site)), persistent: true)
        }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        browser.shutDown()
        // Let go of the window while the browser it holds unowned is still there.
        window = nil
        try openBrowser()
        // No window: no row asks for its icon, so every read is the pass's own.
        let context = browser.requireContext(for: profile)

        XCTAssertNil(browser.fetchMissingIcons(in: context), "both sites have an icon saved, so none is asked")
        XCTAssertEqual(context.favoriteIcons.filesRead, 0, "the pass read no saved icon")
        XCTAssertNotNil(context.favoriteIcons.image(for: sites[0]), "the icon an earlier launch saved")
        XCTAssertEqual(context.favoriteIcons.filesRead, 1)
    }

    // Every row should carry an icon whatever its site, as Arc's do: rows an Arc import adds fetch theirs now
    // rather than at the next launch, and a site this launch already asked is not asked again.
    func testRowsAnArcImportAddsFetchTheirIconsAtOnceWithoutAskingASiteTwice() async throws {
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate()
        let bare = try FixtureServer(identity: certificate.identity) { path in
            path == "/inbox" ? FixtureServer.Route(body: Data("<title>No icon</title>".utf8)) : nil
        }
        defer { bare.stop() }
        let added = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/inbox": FixtureServer.Route(body: Data("<title>No icon</title>".utf8))
            case "/favicon.ico": Self.route(art, "image/png")
            default: nil
            }
        }
        defer { added.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate], connectionsPerHost: 8)
        defer { cache.fetcher = SiteIconFetcher.shared }
        try browser.tryPerform([.openTab(url: try XCTUnwrap(URL(string: "https://localhost:\(bare.port)/inbox")), title: "Bare",
                                         at: Location(.kept(window.profileID)))])
        browser.startFetchingMissingIcons()
        await browser.iconFetchPasses[window.profileID]?.value
        XCTAssertEqual(bare.requests.map(\.path), ["/inbox", "/favicon.ico"], "the launch pass asked the kept row's site, which has no icon")

        let addedURL = try XCTUnwrap(URL(string: "https://localhost:\(added.port)/inbox"))
        let export = dataDirectory.appending(path: "Arc Data Export.md")
        try Data("# Work\n- https://localhost:\(bare.port)/other\n- \(addedURL.absoluteString)\n".utf8).write(to: export)
        ArcImportController.previewHandler = { _ in true }
        defer { ArcImportController.previewHandler = nil }
        XCTAssertEqual(ArcImportController.importFile(at: export, in: window), .imported(links: 2, folders: 1))
        let row = try XCTUnwrap(browser.state.nodes.values.first { $0.url == addedURL }).id
        await browser.iconFetchPasses[window.profileID]?.value

        XCTAssertEqual(added.requests.map(\.path), ["/inbox", "/favicon.ico"])
        XCTAssertNotNil(cache.image(for: addedURL))
        XCTAssertTrue(try rowIcon(row) === cache.image(for: addedURL), "the imported row shows its icon")
        XCTAssertEqual(bare.requests.map(\.path), ["/inbox", "/favicon.ico"], "a site already asked is not asked again")
        XCTAssertNil(browser.liveTabs[row], "the import opened no page")
    }

}
