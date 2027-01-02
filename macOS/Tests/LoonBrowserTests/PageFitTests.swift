// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// A page that cannot get as narrow as its room shrinks to stay whole, on WebKit here and on Chromium in
/// `ChromiumPageFitTests`. Intent: "when sidebar gets bigger the side shouldnt get smaller", and the approved plan
/// for it: zoom is room divided by needed width, from 75% to 100%, and the person's own zoom wins.
///
/// The window is 1,440 points wide, so a sidebar of 320 leaves a page 1,102 of the 1,188 the wide pages need.
class PageFitTests: ShellTestCase {
    class var engine: BrowserEngine { .webkit }
    var site: FixtureServer!

    override func setUp() async throws {
        try await super.setUp()
        site = try FixtureServer(routes: Self.routes)
        if Self.engine != .webkit {
            ChromiumShutdown.registerOnce()
            let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
            ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
            let id = try XCTUnwrap(window.createProfile(engine: Self.engine))
            profileIDs.insert(id.rawValue)
            window.newTab()
        }
        window.window?.setContentSize(NSSize(width: 1440, height: 900))
        layout()
    }

    override func tearDown() async throws {
        site?.stop()
        try await super.tearDown()
    }

    // MARK: Staying whole

    func testWidePagesStayWholeAtEverySidebarWidth() async throws {
        // The pinned list ends at 1,164 points, so it is whole in 1,172 without shrinking.
        for (page, zoomAt250) in [("plain", 0.9865), ("pinned", 1), ("hidden", 0.9865), ("inner", 0.9865)] {
            setSidebar(180)
            let tab = try await open(page)
            for (sidebar, zoom) in [(180.0, 1), (250, zoomAt250), (280, 0.9613), (320, 0.9276)] {
                setSidebar(sidebar)
                try await waitForZoom(zoom, of: tab, "\(page) beside a \(Int(sidebar)) point sidebar")
                try await assertWhole(tab, "\(page) at \(Int(sidebar))")
                try await waitForPaint(tab)
                if sidebar == 320 { try await saveScreenshot("fit-\(Self.engine)-\(page)-320", appearance: .aqua) }
            }
        }
        XCTAssertEqual(browser.store.pageZooms, [:], "a fit is never saved")
    }

    func testAPageOpenedBesideAWideSidebarFitsAndTheNextPageStartsAnew() async throws {
        setSidebar(320)
        let tab = try await open("plain")
        try await waitForZoom(0.9276, of: tab, "a page opened with the sidebar at its widest")
        tab.load(site.url("/fluid"))
        try await waitForLoad(tab, title: "fluid")
        try await assertStaysAtActualSize(tab, "the fluid page after it")
        tab.goBack()
        try await wait("the wide page again") { !tab.isLoading && tab.title == "plain" }
        try await waitForZoom(0.9276, of: tab, "back on the wide page")
    }

    func testDraggingTheDividerFollowsAtEachStep() async throws {
        setSidebar(320)
        let tab = try await open("plain")
        try await waitForZoom(0.9276, of: tab, "the widest sidebar")
        // Read before the run loop turns: no step shows the page at actual size first.
        for (sidebar, zoom) in [(300.0, 0.9444), (280, 0.9613), (260, 0.9781), (290, 0.9529), (240, 0.9949), (180, 1)] {
            setSidebar(sidebar)
            XCTAssertEqual(try XCTUnwrap(tab.pageZoom), zoom, accuracy: 0.0001, "at \(Int(sidebar))")
        }
        setSidebar(320)
        try await waitForZoom(0.9276, of: tab, "wide again")
        try await assertWhole(tab, "after the drag")
    }

    // MARK: Staying at actual size

    func testPagesThatNeedNoShrinkingStayAtActualSize() async throws {
        setSidebar(180)
        for page in ["fluid", "responsive", "table", "drawer", "strip", "code", "bleed"] {
            let tab = try await open(page)
            for sidebar in [250.0, 320] {
                setSidebar(sidebar)
                try await assertStaysAtActualSize(tab, "\(page) at \(Int(sidebar))")
            }
            setSidebar(180)
        }
    }

    /// The page asks for 40 points more than any width it gets, so no zoom shows it whole.
    func testAPageThatShrinkingDoesNotHelpGoesBackToActualSize() async throws {
        setSidebar(180)
        let tab = try await open("always-wider")
        _ = try await run("window.widths = []; addEventListener('resize', () => widths.push(innerWidth))", in: tab)
        setSidebar(320)
        try await waitAsync("the page to be tried smaller and put back") {
            let widths = (try? await self.run("return window.widths", in: tab)) as? [Double] ?? []
            return widths.contains { $0 > 1130 } && widths.last == 1102
        }
        try await assertStaysAtActualSize(tab, "once put back")
    }

    func testAPageGoesBackToActualSizeOnceWhatMadeItWideIsGone() async throws {
        setSidebar(320)
        let tab = try await open("sheet")
        try await waitForZoom(0.9276, of: tab, "the page with a wide sheet")
        try await assertWhole(tab, "with its sheet")
        try await waitUntilFitterLooked(at: tab)
        try await run("document.querySelector('.sheet').remove()", in: tab)
        try await waitForZoom(1, of: tab, "the page without it")
        try await assertStaysAtActualSize(tab, "without its sheet")
    }

    // MARK: The person's own zoom

    func testAZoomThePersonPicksWinsAndActualSizeFitsAgain() async throws {
        setSidebar(320)
        let tab = try await open("plain")
        try await waitForZoom(0.9276, of: tab, "the fitted page")
        let origin = "http://127.0.0.1:\(site.port)"

        window.sidebar.addressField.securityIcon.performClick(nil)
        let panel = try XCTUnwrap(window.sitePanel, "the site panel opened")
        XCTAssertEqual(panel.zoomRow.stateText, "93%", "the Zoom row shows the size on screen")
        XCTAssertTrue(panel.zoomRow.choose("Zoom In"))
        XCTAssertEqual(tab.pageZoom, 1.1, "zooming in steps from the person's 100%")
        XCTAssertEqual(panel.zoomRow.stateText, "110%")
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [origin: 1.1]])
        window.sitePanel?.close()

        setSidebar(250)
        XCTAssertEqual(tab.pageZoom, 1.1, "the person's zoom ignores the divider")
        setSidebar(320)
        try performMenu("View", "Actual Size")
        XCTAssertEqual(browser.store.pageZooms, [:])
        try await waitForZoom(0.9276, of: tab, "Actual Size leaves the page to fit")
        XCTAssertEqual(browser.store.pageZooms, [:], "a fit is never saved")
    }

    // MARK: The rest of Loon on a fitted page

    func testFindFindsOnAFittedPage() async throws {
        setSidebar(320)
        let tab = try await open("plain")
        try await waitForZoom(0.9276, of: tab, "the fitted page")
        let page = try XCTUnwrap(tab.pageView)
        let found = await withCheckedContinuation { continuation in
            page.findString("FUND 12", backwards: false, fromMatchStart: false) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(found, true)
        XCTAssertEqual(try XCTUnwrap(tab.pageZoom), 0.9276, accuracy: 0.0001)
    }

    func testZapPicksWhatIsUnderThePointerOnAFittedPage() async throws {
        try XCTSkipIf(Self.engine == .chromium, "Boosts work on WebKit pages")
        setSidebar(320)
        let tab = try await open("plain")
        try await waitForZoom(0.9276, of: tab, "the fitted page")
        try await assertWhole(tab, "before Zap")
        window.sidebar.addressField.securityIcon.performClick(nil)
        XCTAssertTrue(try XCTUnwrap(window.sitePanel).boostRow.choose("Zap"))
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        layout()
        let zap = try XCTUnwrap(editor.zap)
        // The middle of the banner on screen, and the banner's 37 points of height at 93%.
        let point = zap.convert(NSPoint(x: 300, y: 17), to: nil)
        zap.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: zap.window!.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        try await wait("the banner to be outlined") {
            zap.highlight.minX == 0 && abs(zap.highlight.width - 1102) < 2 && abs(zap.highlight.height - 34.3) < 2
        }
    }

    func testAPeekFitsItsPage() async throws {
        setSidebar(180)
        let tab = try await open("fluid")
        // On another host, since pages of one host share a zoom on Chromium.
        window.openPeek(otherHost("/plain"), from: tab)
        let peek = try XCTUnwrap(window.linkPeek?.tab)
        try await waitForLoad(peek, title: "plain")
        layout()
        // Nine tenths of the 1,260 points beside the sidebar.
        try await waitForZoom(0.9545, of: peek, "the Peek's page")
        try await assertWhole(peek, "in a Peek")
        try await assertStaysAtActualSize(tab, "the page under the Peek")
    }

    func testAWebAppWindowFitsItsPage() async throws {
        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: site.url("/plain"), title: "Funds",
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(appID))
        let app = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(app, title: "plain")
        appWindow.window?.setContentSize(NSSize(width: 1010, height: 700))
        appWindow.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(app.pageView).bounds.width, 1010)
        try await waitForZoom(0.8502, of: app, "the web app's page")
        try await assertWhole(app, "in a web app window")
    }

    func testEachSideOfASplitViewFitsItsOwnPage() async throws {
        setSidebar(180)
        let left = try await open("medium"), right = try await open(otherHost("/fluid"), title: "fluid")
        window.select(node: left.nodeID)
        window.openSplitView(with: right.nodeID)
        layout()
        let room = try XCTUnwrap(left.pageView).bounds.width
        XCTAssertGreaterThan(room, 540, "the page needs 720 points and is given at least 75% of them")
        XCTAssertLessThan(room, 720)
        try await waitForZoom(Double(room) / 720, of: left, "the left page")
        try await assertWhole(left, "in a split view")
        try await assertStaysAtActualSize(right, "the right page")
    }

    /// Chromium keeps one zoom for a site, which must not shrink the site's other pages.
    func testAnotherTabOfTheSiteKeepsItsOwnSize() async throws {
        setSidebar(320)
        let wide = try await open("plain")
        try await waitForZoom(0.9276, of: wide, "the wide page")
        let fluid = try await open("fluid")
        try await assertStaysAtActualSize(fluid, "a second tab of the site")
        window.select(node: wide.nodeID)
        layout()
        try await waitForZoom(0.9276, of: wide, "the wide page again")
        try await assertWhole(wide, "shown again")
        window.select(node: fluid.nodeID)
        layout()
        try await assertStaysAtActualSize(fluid, "the second tab again")
    }

    // MARK: Sleeping

    /// The ask: "A Loon tab that went to sleep comes back at the exact place the person was reading." WebKit scrolls
    /// a page from its saved history in whatever zoom it shows then, during its load or as it ends, from a position
    /// recorded in the zoom it was saved at. A fitted page whose script kept it busy as it loaded came back short by
    /// its fit, at 2,226 of 2,399 points here; one whose picture came late must not land past the place either.
    func testAFittedPageThatSleptComesBackWhereItWasRead() async throws {
        try XCTSkipIf(Self.engine != .webkit, "a Chromium page keeps no saved history and comes back at its top")
        try await sleepAndWake("tall", at: 2400)
        try await sleepAndWake("tall-picture", at: 3100)
        // Woken beside a narrower sidebar, the page takes its new fit only once its load has finished.
        try await sleepAndWake("tall", at: 2400, wakeBeside: 280)
    }

    private func sleepAndWake(_ name: String, at scroll: Int, wakeBeside sidebar: CGFloat = 320,
                              file: StaticString = #filePath, line: UInt = #line) async throws {
        setSidebar(320)
        let page = try XCTUnwrap(window.newTab(url: site.url("/\(name)")))
        window.select(node: page.nodeID)
        if name.hasSuffix("picture") { try await releasePicture() }
        try await waitForLoad(page, title: name)
        layout()
        try await waitForZoom(0.9276, of: page, "\(name) shrunk")
        try await run("window.scrollTo(0, \(scroll))", in: page)
        let scrolled = try await run("return Math.round(scrollY)", in: page) as? Int
        let read = try XCTUnwrap(scrolled)
        let onScreen = page.sessionStateData
        let other = try await open("fluid")
        // WebKit records the scroll position in the page's history once the page has left the window.
        try await wait("the scroll position to reach the saved history") { page.sessionStateData != onScreen }
        browser.sleep(page.nodeID)

        setSidebar(sidebar)
        window.select(node: page.nodeID)
        layout()
        let back = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(back === page, "\(name) loads anew", file: file, line: line)
        if name.hasSuffix("picture") {
            // A picture that comes late holds the load open after the page has drawn, as on many sites.
            try await waitAsync("\(name) to draw") {
                (try? await self.run("return document.readyState", in: back)) as? String == "interactive"
            }
            try await releasePicture()
        }
        try await waitForLoad(back, title: name)
        try await waitForZoom(sidebar == 320 ? 0.9276 : 0.9613, of: back, "\(name) woken")
        try await assertWhole(back, "\(name) woken")
        let now = try await run("return Math.round(scrollY)", in: back) as? Int
        XCTAssertEqual(now, read, "\(name) back where it was read", file: file, line: line)
        window.closeNode(other.nodeID)
        window.closeNode(back.nodeID)
    }

    /// The same ask for the page Back goes to. When only the shown page kept its fit, Back to a fitted page that loads
    /// again landed short by its fit: here at 2,226 of 2,399 after the tab woke, then 2,065 on Forward and Back again.
    func testAFittedPageKeepsItsPlaceOnBackAndForward() async throws {
        try XCTSkipIf(Self.engine != .webkit, "a Chromium page keeps no saved history and comes back at its top")
        setSidebar(320)
        let page = try await open("tall")
        try await waitForZoom(0.9276, of: page, "the fitted page")
        try await run("window.scrollTo(0, 2400)", in: page)
        let read = try await run("return Math.round(scrollY)", in: page) as? Int
        page.load(site.url("/fluid"))
        try await waitForLoad(page, title: "fluid")
        let other = try await open("medium")
        browser.sleep(page.nodeID)
        window.select(node: page.nodeID)
        layout()
        let back = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(back === page, "the tab slept")
        try await waitForLoad(back, title: "fluid")
        for step in ["Back after waking", "Back once more"] {
            back.goBack()
            try await wait("the fitted page") { !back.isLoading && back.title == "tall" }
            try await waitForZoom(0.9276, of: back, step)
            try await assertWhole(back, step)
            let now = try await run("return Math.round(scrollY)", in: back) as? Int
            XCTAssertEqual(now, read, step)
            back.goForward()
            try await wait("the fluid page") { !back.isLoading && back.title == "fluid" }
        }
        window.closeNode(other.nodeID)
        window.closeNode(back.nodeID)
    }

    private func releasePicture() async throws {
        try await wait("the page to ask for its picture") { self.site.release("picture") }
    }

    // MARK: Helpers

    func otherHost(_ path: String) -> URL { URL(string: "http://localhost:\(site.port)\(path)")! }

    func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    /// Moves the sidebar's divider as a drag does.
    func setSidebar(_ width: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        let split = window.splitController.splitView
        split.setPosition(width, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: split,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        layout()
        window.sidebar.fireWidthTimer()
        layout()
        XCTAssertEqual(window.sidebarWidth, width, file: file, line: line)
    }

    func open(_ page: String) async throws -> BrowserTab { try await open(site.url("/\(page)"), title: page) }

    func open(_ url: URL, title: String) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: url))
        window.select(node: tab.nodeID)
        try await waitForLoad(tab, title: title)
        layout()
        return tab
    }

    @discardableResult
    func run(_ script: String, in tab: BrowserTab) async throws -> Any? {
        try await XCTUnwrap(tab.pageView).runScript(script, arguments: [:])
    }

    func waitForZoom(_ zoom: Double, of tab: BrowserTab, _ what: String,
                     file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("\(what) to show at \(zoom)", file: file, line: line) {
            abs((tab.pageZoom ?? 0) - zoom) < 0.0001
        }
    }

    /// The page has laid out in its room at its zoom, and nothing it holds ends past the view's right edge.
    func assertWhole(_ tab: BrowserTab, _ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let room = Double(try XCTUnwrap(tab.pageView, file: file, line: line).bounds.width)
        let zoom = try XCTUnwrap(tab.pageZoom, file: file, line: line)
        try await waitAsync("\(what) to lay out at its zoom", file: file, line: line) {
            guard let width = (try? await self.run("return innerWidth", in: tab)) as? Double else { return false }
            return abs(width * zoom - room) < 2
        }
        let edges = try await run("""
            return ['side', 'account'].map(id => document.getElementById(id).getBoundingClientRect().right);
            """, in: tab) as? [Double]
        for edge in try XCTUnwrap(edges, file: file, line: line) {
            XCTAssertLessThanOrEqual(edge * zoom, room + 0.5, what, file: file, line: line)
        }
    }

    /// The page has been measured in its present room, and nothing shrank it.
    func assertStaysAtActualSize(_ tab: BrowserTab, _ what: String,
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let room = Double(try XCTUnwrap(tab.pageView, file: file, line: line).bounds.width)
        try await waitAsync("\(what) to lay out at actual size", file: file, line: line) {
            guard let width = (try? await self.run("return innerWidth", in: tab)) as? Double else { return false }
            return abs(width - room) < 2
        }
        try await waitUntilFitterLooked(at: tab)
        XCTAssertEqual(tab.pageZoom, 1, what, file: file, line: line)
    }

    /// Waits until Loon has looked at the page as it is laid out now.
    func waitUntilFitterLooked(at tab: BrowserTab) async throws {
        // A page tells its size observers of one layout together, oldest first, so Loon's has been told before this one.
        try await run("""
            await new Promise(told => new ResizeObserver(told).observe(document.documentElement));
            await new Promise(done => setTimeout(done, 0));
            """, in: tab)
    }
}

/// The same on Chromium, in a Chromium profile.
final class ChromiumPageFitTests: PageFitTests {
    override class var engine: BrowserEngine { .chromium }

    /// Chromium cannot give two pages of one site their own zooms, so neither side is cut off when both show.
    func testPagesOfOneSiteSideBySideShareTheSmallerFitUntilTheyPart() async throws {
        setSidebar(180)
        let left = try await open("medium"), right = try await open("fluid")
        window.select(node: left.nodeID)
        window.openSplitView(with: right.nodeID)
        layout()
        let room = Double(try XCTUnwrap(left.pageView).bounds.width)
        try await waitForZoom(room / 720, of: left, "the left page")
        try await assertWhole(left, "beside a page of its site")
        try await waitAsync("the right page to share the left one's fit") {
            guard let width = (try? await self.run("return innerWidth", in: right)) as? Double else { return false }
            return abs(width - 720) < 2
        }
        window.close(left)
        layout()
        try await assertStaysAtActualSize(right, "the right page alone")
    }
}

// MARK: - Pages

extension PageFitTests {
    /// Laid out as the account page in the report: a banner, a bar of links ending in Account, a main column and a
    /// list down the right side.
    nonisolated static func page(_ title: String, css: String, body: String = account) -> FixtureServer.Route {
        .init(body: Data("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><style>
            *{box-sizing:border-box} html,body{margin:0;background:#0b0d0c;color:#fff;font:14px -apple-system,sans-serif}
            .banner{background:#cdfb52;color:#111;text-align:center;padding:10px;font-weight:600}
            .wrap{padding:24px} .nav{display:flex;gap:28px;align-items:center;margin-bottom:32px;font-weight:600}
            .search{width:216px;height:36px;border:1px solid #444;border-radius:4px;color:#999;padding:8px 12px;font-weight:400}
            .space{flex:1} .columns{display:flex;gap:48px} .main{flex:1;min-width:0}
            .side{width:276px;flex:none;border:1px solid #333;border-radius:4px;padding:8px 24px}
            .row{display:flex;justify-content:space-between;padding:12px 0} .up{color:#58c936}
            h1{font-size:32px;margin:0 0 8px} .chart{height:260px;border-bottom:1px dotted #777;margin:24px 0}
            .card{border:1px solid #333;border-radius:4px;padding:24px;margin-top:24px}
            \(css)</style></head><body>\(body)</body></html>
            """.utf8))
    }

    nonisolated static let funds = (1...12).map {
        "<div class=row><span>FUND \($0)<br>0.05 shares</span><span>$\($0 * 3).40<br><span class=up>+2.\($0)%</span></span></div>"
    }.joined()

    nonisolated static let account = """
        <div class="banner">A full-width banner</div><div class="wrap"><div class="nav"><b>Heron</b><div class="search">Search</div>
        <span>Refer</span><span>Investing</span><span>Retirement</span><div class="space"></div><span id="account">Account</span></div>
        <div class="columns"><div class="main"><h1>Individual</h1><h1>$20.07</h1><span class="up">+$0.17 (0.84%)</span>
        <div class="chart"></div><div class="row"><b>Buying power</b><b>$5.61</b></div>
        <div class="card">Markets close early on December 24.</div></div><div class="side" id="side">\(funds)</div></div></div>
        """

    nonisolated static let routes: FixtureServer.Routes = { path in
        switch path {
        case "/plain": page("plain", css: ".wrap{min-width:1188px}")
        case "/hidden": page("hidden", css: "html,body{overflow-x:hidden} .wrap{min-width:1188px}")
        case "/inner": page("inner", css: "html,body{height:100%} #app{height:100%;overflow:auto} .wrap{min-width:1188px}",
                            body: "<div id=app>\(account)</div>")
        // The list is pinned where the main column ends, so nothing on the page scrolls sideways.
        case "/pinned": page("pinned", css: ".main{flex:none;width:816px} .holder{width:0} .side{position:fixed;width:276px}",
                             body: account.replacing("<div class=\"side\" id=\"side\">", with: "<div class=holder><div class=side id=side>")
                                 + "</div>")
        case "/sheet": page("sheet", css: ".sheet{width:1188px;padding:24px;background:#234}",
                            body: "<div class=sheet>Holdings by month</div>" + account)
        case "/medium": page("medium", css: ".wrap{min-width:720px} .search{width:60px}")
        case "/fluid": page("fluid", css: "")
        case "/tall": page("tall", css: ".wrap{min-width:1188px} .main{min-height:6000px}",
                           body: account + "<script>for (const end = Date.now() + 400; Date.now() < end;);</script>")
        case "/tall-picture": page("tall-picture", css: ".wrap{min-width:1188px} .main{min-height:6000px}",
                                   body: account + "<img src=/picture width=40 height=40>")
        case "/picture": .init(headers: [("Content-Type", "image/svg+xml"), ("Cache-Control", "no-store")],
                               body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"/>"#.utf8),
                               holdKey: "picture", holdsHead: true)
        case "/responsive": page("responsive", css: """
            .wrap{min-width:1188px} @media (max-width:1187px){.wrap{min-width:800px} .side{display:none}}
            """)
        case "/table": page("table", css: ".wrap{min-width:2400px}")
        case "/always-wider": page("always-wider", css: ".wrap{width:calc(100vw + 40px)}")
        case "/drawer": page("drawer", css: """
            html,body{overflow-x:hidden} .drawer{position:fixed;top:0;left:100%;width:300px;height:100%;background:#234}
            """, body: account + "<div class=drawer>Menu</div>")
        case "/strip": page("strip", css: """
            .strip{overflow:hidden} .track{display:flex;gap:16px} .track div{flex:none;width:400px;height:220px;background:#234}
            """, body: "<div class=strip><div class=track><div>1</div><div>2</div><div>3</div><div>4</div></div></div>" + account)
        case "/code": page("code", css: "pre{overflow-x:auto;background:#234}",
                           body: "<pre>" + String(repeating: "wide ", count: 260) + "</pre>" + account)
        case "/bleed": page("bleed", css: """
            body{overflow-x:hidden} .glow{position:absolute;top:80px;left:40%;width:75vw;height:400px;background:#234;opacity:.4}
            """, body: "<div class=glow></div>" + account)
        default: nil
        }
    }
}
