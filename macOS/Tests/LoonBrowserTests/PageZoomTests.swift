// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import SQLite3
import WebKit
import XCTest
@testable import LoonBrowser

/// Page zoom from the keyboard and the View menu, remembered per profile and site, in browser
/// and web app windows. Every zoom change here comes from a key press as the keyboard reports it,
/// matched by the real menu bar.
@MainActor
final class PageZoomTests: ShellTestCase {
    /// US layout virtual key codes.
    let equalsKey: CGKeyCode = 24, minusKey: CGKeyCode = 27, zeroKey: CGKeyCode = 29

    /// A key press as the keyboard produces it, by virtual key code, so AppKit derives the
    /// characters the menu matches against.
    func hardwareKey(_ keyCode: CGKeyCode, _ flags: CGEventFlags) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        event.flags = flags
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    /// Sends a key press through a fresh menu bar whose items act on `target`, the way the menu
    /// bar routes a shortcut to the key window's controller (hidden test windows are never key).
    /// Returns the titles of the enabled items that took it.
    @discardableResult
    func press(_ keyCode: CGKeyCode, _ flags: CGEventFlags = .maskCommand, to target: NSResponder? = nil) throws -> [String] {
        let target = target ?? window!
        @MainActor final class Recorder {
            var performed: [String] = []
        }
        let menu = MainMenu.make()
        let recorder = Recorder()
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu) } else if let action = item.action, target.responds(to: action) {
                    item.target = target
                }
            }
        }
        aim(menu)
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil,
                                                              queue: nil) { note in
            // Posted synchronously on the main thread by the menu that sent the action.
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { recorder.performed.append((note.userInfo?["MenuItem"] as? NSMenuItem)?.title ?? "?") }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = menu.performKeyEquivalent(with: try hardwareKey(keyCode, flags))
        return recorder.performed
    }

    func zoom(_ tab: BrowserTab?) -> Double { Double(tab?.webView?.pageZoom ?? 0) }

    var site: String { "http://127.0.0.1:\(server.port)" }
    var otherSite: String { "http://localhost:\(server.port)" }

    func url(_ path: String, on host: String = "127.0.0.1") -> URL { URL(string: "http://\(host):\(server.port)\(path)")! }

    func load(_ url: URL, in tab: BrowserTab, title: String) async throws {
        tab.load(url)
        try await wait("load of \(url)") { !tab.isLoading && tab.title == title }
    }

    // MARK: Keyboard and menu

    func testZoomShortcutsAndLimits() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        XCTAssertEqual(zoom(tab), 1)
        XCTAssertEqual(try press(equalsKey), ["Zoom In"], "⌘= zooms in")
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12)
        XCTAssertEqual(try press(equalsKey, [.maskCommand, .maskShift]), ["Zoom In"], "⌘+ (⇧⌘=) zooms in")
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        XCTAssertEqual(try press(minusKey), ["Zoom Out"], "⌘- zooms out")
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12)
        XCTAssertEqual(try press(minusKey), ["Zoom Out"])
        XCTAssertEqual(zoom(tab), 1, "stepping back returns to exactly actual size")
        XCTAssertNil(browser.store.pageZoom(forSite: site, in: window.profileID), "actual size is not remembered")
        XCTAssertEqual(try press(minusKey), ["Zoom Out"])
        XCTAssertEqual(try press(zeroKey), ["Actual Size"], "⌘0 returns to actual size")
        XCTAssertEqual(zoom(tab), 1)

        // The range stays 0.3 to 5. At a limit the item is disabled and the key does nothing.
        for _ in 0..<40 { try press(equalsKey) }
        XCTAssertEqual(zoom(tab), 5)
        XCTAssertEqual(try press(equalsKey), [])
        XCTAssertEqual(zoom(tab), 5)
        for _ in 0..<60 { try press(minusKey) }
        XCTAssertEqual(zoom(tab), 0.3)
        XCTAssertEqual(try press(minusKey), [])
        XCTAssertEqual(try press(zeroKey), ["Actual Size"])
        XCTAssertEqual(try press(zeroKey), [], "Actual Size is disabled at actual size")

        // The View menu shows one Zoom In item, labelled ⌘+, as before.
        let view = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu)
        let visible = view.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map { "\($0.title) \($0.keyEquivalent)" }
        XCTAssertEqual(Array(visible.prefix(5)), ["Reload Page r", "Stop .", "Actual Size 0", "Zoom In +", "Zoom Out -"])

        // A blank tab has no page to zoom.
        window.newTab()
        XCTAssertEqual(try press(equalsKey), [])
        XCTAssertEqual(try press(zeroKey), [])

        window.select(node: tab.nodeID)
        try performMenu("View", "Zoom In")
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12)
        // Last, so the snapshotted page stays shown until the test ends.
        try await saveScreenshot("zoom-1.1-page-one")
    }

    /// A trackpad pinch magnifies the page apart from its zoom (WebKit's magnification, the state a pinch leaves), and
    /// ⌘0 undoes it, as in Arc, also when the zoom is already 100%; it is never remembered for the site.
    func testActualSizeUndoesATrackpadPinch() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let webView = try XCTUnwrap(tab.webView)
        webView.setMagnification(2, centeredAt: NSPoint(x: webView.bounds.midX, y: webView.bounds.midY))
        XCTAssertEqual(zoom(tab), 1)
        XCTAssertEqual(try press(zeroKey), ["Actual Size"], "⌘0 is on while the page is pinched")
        XCTAssertEqual(webView.magnification, 1)
        XCTAssertEqual(try press(zeroKey), [], "nothing left to undo")

        // Pinched and zoomed: one ⌘0 undoes both, and the site forgets its zoom.
        try press(equalsKey)
        webView.setMagnification(1.5, centeredAt: .zero)
        XCTAssertEqual(try press(zeroKey), ["Actual Size"])
        XCTAssertEqual(webView.magnification, 1)
        XCTAssertEqual(zoom(tab), 1)
        XCTAssertNil(browser.store.pageZoom(forSite: site, in: window.profileID))
    }

    // MARK: Remembered per site and profile

    func testZoomIsRememberedPerSiteAndAppliedAsPagesChangeSite() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        try press(equalsKey)
        try press(equalsKey)
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: pow(1.1, 2)]], "only the site is recorded")

        // Another page of the site opens at that zoom; another site at actual size.
        let second = try await openTab("/page/two", title: "Page two")
        XCTAssertEqual(zoom(second), 1.21, accuracy: 1e-12)
        try await load(url("/page/three", on: "localhost"), in: tab, title: "Page three")
        XCTAssertEqual(zoom(tab), 1, "a different origin keeps its own zoom")
        XCTAssertEqual(zoom(second), 1.21, accuracy: 1e-12)

        // Back and forward carry each site's zoom.
        tab.goBack()
        try await wait("back to page one") { tab.title == "Page one" && !tab.isLoading }
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        tab.goForward()
        try await wait("forward to page three") { tab.title == "Page three" && !tab.isLoading }
        XCTAssertEqual(zoom(tab), 1)

        // A redirect is zoomed for where it lands, not where it started.
        let toZoomed = url("/page/landed").absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        try await load(url("/redirect?\(toZoomed)", on: "localhost"), in: tab, title: "Page landed")
        XCTAssertEqual(tab.url?.host(), "127.0.0.1")
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        let toPlain = url("/page/plain", on: "localhost").absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        try await load(url("/redirect?\(toPlain)"), in: tab, title: "Page plain")
        XCTAssertEqual(zoom(tab), 1)

        // Credentials, paths and queries share the site's zoom and are never recorded.
        try await load(URL(string: "http://someone:hunter2@127.0.0.1:\(server.port)/page/private?token=secret#frag")!,
                       in: tab, title: "Page private")
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        try press(equalsKey)
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: pow(1.1, 3)]])
        XCTAssertEqual(zoom(second), 1.331, accuracy: 1e-12, "an open page of the site follows at once")
        let rows = try metaRows()
        XCTAssertEqual(rows.keys.filter { $0.hasPrefix("page_zoom:") }, ["page_zoom:\(window.profileID):\(site)"])
        for secret in ["someone", "hunter2", "private", "token", "secret", "frag", "/page"] {
            XCTAssertFalse(rows.keys.contains { $0.contains(secret) } || rows.values.contains { $0.contains(secret) },
                           "the library holds no \(secret)")
        }

        // Actual size forgets the site everywhere in the profile.
        try press(zeroKey)
        XCTAssertEqual(zoom(tab), 1)
        XCTAssertEqual(zoom(second), 1)
        XCTAssertTrue(browser.store.pageZooms.isEmpty)
        XCTAssertFalse(try metaRows().keys.contains { $0.hasPrefix("page_zoom:") })
    }

    func testProfilesKeepTheirOwnZoom() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        try press(equalsKey)
        let otherProfile = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([.createProfile(id: otherProfile, name: "Work", firstSpaceID: otherSpace)])
        profileIDs.insert(otherProfile.rawValue)
        let other = browser.openWindow(space: otherSpace)
        let page = try await openTab("/page/one", title: "Page one", in: other)
        XCTAssertEqual(zoom(page), 1, "another profile's page of the same site is not zoomed")
        try press(minusKey, to: other)
        XCTAssertEqual(zoom(page), 1 / 1.1, accuracy: 1e-12)
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12, "and zooming it leaves the first profile alone")
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: 1.1], otherProfile: [site: pow(1.1, -1)]])

        // Deleting the profile forgets its zooms with it.
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        other.deleteProfile(otherProfile)
        XCTAssertNil(browser.state.profiles[otherProfile])
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: 1.1]])
        XCTAssertFalse(try metaRows().keys.contains { $0.contains(otherProfile.description) && $0.hasPrefix("page_zoom:") })
    }

    // MARK: The document on screen

    /// Starts a navigation of `tab` to a slow page of `host` by typing its address, and waits until
    /// the web view reports it as the URL while the response is still held, so the page on screen
    /// is still the old document.
    func startSlowNavigation(of tab: BrowserTab, to name: String, on host: String) async throws {
        try typeAddress(url("/slow-page?\(name)", on: host).absoluteString)
        try await wait("held response \(name)") { self.server.isHolding("slow-\(name)") && tab.webView?.url?.host() == host }
    }

    func testZoomKeysTheDocumentOnScreenWhileADestinationLoads() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let webView = try XCTUnwrap(tab.webView)
        try press(equalsKey)
        try press(equalsKey)
        let peer = try await openTab("/page/two", title: "Page two")
        let otherHost = try await openTab("/page/three", title: "Page three")
        window.select(node: tab.nodeID)
        try await load(url("/page/three", on: "localhost"), in: otherHost, title: "Page three")
        window.select(node: tab.nodeID)
        XCTAssertEqual(zoom(peer), 1.21, accuracy: 1e-12)
        XCTAssertEqual(zoom(otherHost), 1)
        let commits = tab.committedNavigationCount

        try await startSlowNavigation(of: tab, to: "b", on: "localhost")
        // Independent observations: B is only provisional; A is still the document on screen.
        XCTAssertEqual(webView.url?.host(), "localhost", "the web view already reports the destination")
        XCTAssertEqual(webView.backForwardList.currentItem?.url.host(), "127.0.0.1", "the committed item is still A")
        XCTAssertEqual(tab.title, "Page one", "the title shown is A's")
        XCTAssertEqual(tab.committedNavigationCount, commits)
        XCTAssertTrue(tab.isLoading)

        try press(equalsKey)
        XCTAssertEqual(zoom(tab), 1.331, accuracy: 1e-12, "A's document is zoomed")
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: pow(1.1, 3)]], "A's preference changed, B's did not")
        XCTAssertEqual(zoom(peer), 1.331, accuracy: 1e-12, "A's peers follow")
        XCTAssertEqual(zoom(otherHost), 1, "B's site peers are untouched")

        // B commits at its own zoom, and A keeps the zoom that was chosen for it.
        server.release("slow-b")
        try await wait("B commits") { tab.title == "Slow b" && !tab.isLoading }
        XCTAssertEqual(zoom(tab), 1, "B has no stored zoom")
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: pow(1.1, 3)]])
        tab.goBack()
        try await wait("back to A") { tab.title == "Page one" && !tab.isLoading }
        XCTAssertEqual(zoom(tab), 1.331, accuracy: 1e-12)
    }

    func testCancelledAndPendingHistoryNavigationsLeaveTheZoomWithTheDocumentOnScreen() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let other = try await openTab("/page/two", title: "Page two", in: nil)
        window.select(node: tab.nodeID)
        try await load(url("/page/back", on: "localhost"), in: tab, title: "Page back")
        try await load(url("/page/one"), in: tab, title: "Page one")
        try press(equalsKey)

        // A cancelled navigation never became the document on screen.
        try await startSlowNavigation(of: tab, to: "cancelled", on: "localhost")
        tab.stopLoading()
        try await wait("cancelled") { !tab.isLoading }
        server.release("slow-cancelled")
        try press(equalsKey)
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: pow(1.1, 2)]])
        XCTAssertEqual(zoom(other), 1.21, accuracy: 1e-12, "the site's other page follows")

        // A navigation that fails before committing leaves the old document zoomed for its own site.
        try typeAddress("http://localhost:1/never")
        try await wait("failed navigation") { tab.pageError != nil && !tab.isLoading }
        try press(minusKey)
        XCTAssertEqual(browser.store.pageZooms, [window.profileID: [site: 1.1]])
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12)
    }

    // MARK: Web app windows

    func testWebAppWindowsShareTheProfilesZoom() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: url("/app?\(server.port)"), title: "Fixture App",
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(appID))
        let app = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(app, title: "Fixture App")

        XCTAssertEqual(try press(equalsKey, to: appWindow), ["Zoom In"], "⌘= works in a web app window")
        XCTAssertEqual(zoom(app), 1.1, accuracy: 1e-12)
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12, "the browser tab on the same site follows")
        XCTAssertEqual(try press(equalsKey, [.maskCommand, .maskShift], to: window), ["Zoom In"])
        XCTAssertEqual(zoom(app), 1.21, accuracy: 1e-12, "and the app follows the browser window")
        XCTAssertEqual(try press(minusKey, to: appWindow), ["Zoom Out"])
        XCTAssertEqual(try press(zeroKey, to: appWindow), ["Actual Size"])
        XCTAssertEqual(zoom(app), 1)
        XCTAssertEqual(zoom(tab), 1)
        XCTAssertEqual(try press(zeroKey, to: appWindow), [])

        // Reopened later, the app comes back at its site's zoom.
        try press(equalsKey, to: appWindow)
        appWindow.window?.close()
        XCTAssertNil(browser.liveTabs[appID])
        let reopened = try XCTUnwrap(browser.openAppWindow(appID)?.tab)
        try await waitForLoad(reopened, title: "Fixture App")
        XCTAssertEqual(zoom(reopened), 1.1, accuracy: 1e-12)
        try saveViewScreenshot("zoom-1.1-web-app", view: try XCTUnwrap(browser.appWindows[appID]?.window?.contentView))
    }

    // MARK: Live page state

    func testZoomingKeepsThePageFormAndHistory() async throws {
        let tab = try await openTab("/page/start", title: "Page start")
        try await load(url("/form"), in: tab, title: "Form")
        let webView = try XCTUnwrap(tab.webView)
        try await js("document.getElementById('field').value = 'typed text'; document.getElementById('field').focus()")
        let token = try await js("return window.__token") as? String
        let commits = tab.committedNavigationCount, requests = server.count("/form")

        try press(equalsKey)
        try press(equalsKey)
        try press(minusKey)
        XCTAssertEqual(zoom(tab), 1.1, accuracy: 1e-12)
        XCTAssertTrue(tab.webView === webView)
        XCTAssertEqual(tab.committedNavigationCount, commits, "zooming did not navigate")
        XCTAssertEqual(server.count("/form"), requests, "zooming did not reload")
        let tokenAfter = try await js("return window.__token") as? String
        XCTAssertEqual(tokenAfter, token, "the document is the same")
        let value = try await js("return document.getElementById('field').value") as? String
        XCTAssertEqual(value, "typed text")
        let focused = try await js("return document.activeElement.id") as? String
        XCTAssertEqual(focused, "field")
        XCTAssertTrue(tab.canGoBack, "history is intact")
        XCTAssertEqual(webView.backForwardList.backList.map { $0.url.path() }, ["/page/start"])
    }

    // MARK: First layout

    /// The widths a `/zoom-probe` page saw: the first inline script's, then one per later resize.
    func probeWidths(_ tab: BrowserTab) async throws -> [Double] {
        try await js("return window.__widths", in: tab) as? [Double] ?? []
    }

    /// The width the probe lays out at on a site with no remembered zoom.
    func actualSizeWidth() async throws -> Double {
        let plain = try await openTab("/zoom-probe", title: "Zoom probe")
        let widths = try await probeWidths(plain)
        XCTAssertEqual(widths.count, 1)
        return try XCTUnwrap(widths.first)
    }

    func testANewTabLaysOutItsFirstDocumentAtTheRememberedZoom() async throws {
        let reference = try await openTab("/page/one", title: "Page one")
        let actual = try await actualSizeWidth()
        try press(equalsKey)
        try press(equalsKey)
        XCTAssertEqual(zoom(reference), 1.21, accuracy: 1e-12)

        let tab = try await openTab("/zoom-probe", title: "Zoom probe")
        XCTAssertEqual(zoom(tab), 1.21, accuracy: 1e-12)
        let widths = try await probeWidths(tab)
        XCTAssertEqual(widths.count, 1, "the first layout was final, with no resize after it: \(widths)")
        XCTAssertEqual(try XCTUnwrap(widths.first), actual / 1.21, accuracy: 1)
        XCTAssertEqual(server.count("/zoom-probe"), 2, "zoomed at creation, not by loading again")
    }

    /// Clicks `elementID` on the opener, as a person would, and returns the popup tab it opened
    /// once its probe page has loaded.
    func openPopup(_ elementID: String, from opener: BrowserTab, in window: BrowserWindowController? = nil) async throws -> BrowserTab {
        let window = window ?? self.window!
        let before = window.state.children(of: .temporary(window.spaceID)).count
        window.select(node: opener.nodeID)
        try await click(elementID: elementID, in: opener)
        try await wait("popup tab") { window.state.children(of: .temporary(window.spaceID)).count == before + 1 }
        let popup = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(popup === opener)
        try await wait("popup load") { popup.title == "Zoom probe" && !popup.isLoading }
        return popup
    }

    func testAPopupLaysOutItsFirstDocumentAtTheRememberedZoom() async throws {
        let actual = try await actualSizeWidth()
        let opener = try await openTab("/zoom-popup-opener?\(server.port)", title: "Zoom popup opener")
        try press(equalsKey)
        try press(equalsKey)
        XCTAssertEqual(zoom(opener), 1.21, accuracy: 1e-12)

        for element in ["link", "open"] {
            let probes = server.count("/zoom-probe")
            let popup = try await openPopup(element, from: opener)
            XCTAssertEqual(zoom(popup), 1.21, accuracy: 1e-12, element)
            let widths = try await probeWidths(popup)
            XCTAssertEqual(widths.count, 1, "\(element): the first layout was final, with no resize after it: \(widths)")
            XCTAssertEqual(try XCTUnwrap(widths.first), actual / 1.21, accuracy: 1, element)
            XCTAssertEqual(server.count("/zoom-probe"), probes + 1, "\(element): WebKit loads the popup once, nothing is replayed")
            XCTAssertEqual(zoom(opener), 1.21, accuracy: 1e-12, "the opener keeps its zoom")
        }
    }

    func testABlankPopupKeepsTheDefaultZoomWhateverItsOpenerHas() async throws {
        let opener = try await openTab("/zoom-popup-opener?\(server.port)", title: "Zoom popup opener")
        try press(equalsKey)
        let before = temporaryNodes.count
        try await click(elementID: "open-blank", in: opener)
        try await wait("popup tab") { self.temporaryNodes.count == before + 1 }
        let popup = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(zoom(popup), 1, "no site to predict from, so no zoom is borrowed from the opener")
        XCTAssertEqual(zoom(opener), 1.1, accuracy: 1e-12)
    }

    func testAPopupWithNoRememberedZoomStaysAtActualSize() async throws {
        let actual = try await actualSizeWidth()
        let opener = try await openTab("/zoom-popup-opener?\(server.port)", title: "Zoom popup opener")
        for element in ["link", "open"] {
            let popup = try await openPopup(element, from: opener)
            XCTAssertEqual(zoom(popup), 1, element)
            let widths = try await probeWidths(popup)
            XCTAssertEqual(widths, [actual], element)
        }

        // A popup to another site starts at that site's zoom, not its opener's.
        try press(equalsKey)
        XCTAssertEqual(zoom(opener), 1.1, accuracy: 1e-12)
        for element in ["link-other", "open-other"] {
            let popup = try await openPopup(element, from: opener)
            XCTAssertEqual(popup.url?.host(), "localhost")
            XCTAssertEqual(zoom(popup), 1, element)
            let widths = try await probeWidths(popup)
            XCTAssertEqual(widths, [actual], "\(element): \(widths)")
        }
    }

    func testAPopupStartsAtItsOwnProfilesZoomForTheSameHost() async throws {
        let actual = try await actualSizeWidth()
        let opener = try await openTab("/zoom-popup-opener?\(server.port)", title: "Zoom popup opener")
        try press(equalsKey)
        try press(equalsKey)
        let otherProfile = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([.createProfile(id: otherProfile, name: "Work", firstSpaceID: otherSpace)])
        profileIDs.insert(otherProfile.rawValue)
        let other = browser.openWindow(space: otherSpace)
        let otherOpener = try await openTab("/zoom-popup-opener?\(server.port)", title: "Zoom popup opener", in: other)
        XCTAssertEqual(zoom(otherOpener), 1, "the same site in another profile has no zoom")

        let plain = try await openPopup("link", from: otherOpener, in: other)
        XCTAssertEqual(zoom(plain), 1)
        let plainWidths = try await probeWidths(plain)
        XCTAssertEqual(plainWidths, [actual], "\(plainWidths)")

        try press(minusKey, to: other)
        try press(minusKey, to: other)
        try press(minusKey, to: other)
        let expected = pow(1.1, -3.0)
        XCTAssertEqual(zoom(otherOpener), expected, accuracy: 1e-12)
        let popup = try await openPopup("open", from: otherOpener, in: other)
        XCTAssertEqual(zoom(popup), expected, accuracy: 1e-12)
        let widths = try await probeWidths(popup)
        XCTAssertEqual(widths.count, 1, "\(widths)")
        XCTAssertEqual(try XCTUnwrap(widths.first), actual / expected, accuracy: 1)
        XCTAssertEqual(zoom(opener), 1.21, accuracy: 1e-12, "the first profile keeps its own zoom")
    }

    func testARedirectIsStillCorrectedWhereItLands() async throws {
        let reference = try await openTab("/page/one", title: "Page one")
        try press(equalsKey)
        XCTAssertEqual(zoom(reference), 1.1, accuracy: 1e-12)
        let toPlain = url("/zoom-probe", on: "localhost").absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let tab = try await openTab("/redirect?\(toPlain)", title: "Zoom probe")
        XCTAssertEqual(tab.url?.host(), "localhost")
        XCTAssertEqual(zoom(tab), 1, "the site it landed on has none, whatever the start had")
    }

    func testAReopenedWebAppAndARestoredTabLayOutAtTheRememberedZoom() async throws {
        let reference = try await openTab("/page/one", title: "Page one")
        window.select(node: reference.nodeID)
        try press(equalsKey)
        try press(equalsKey)

        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: url("/zoom-probe"), title: "Zoom probe",
                                           at: Location(.kept(window.profileID)))])
        let app = try XCTUnwrap(browser.openAppWindow(appID)?.tab)
        try await waitForLoad(app, title: "Zoom probe")
        let appWidths = try await probeWidths(app)
        XCTAssertEqual(appWidths.count, 1, "\(appWidths)")
        XCTAssertEqual(try XCTUnwrap(appWidths.first), try XCTUnwrap(app.webView).frame.width / 1.21, accuracy: 1)

        let tab = try await openTab("/zoom-probe", title: "Zoom probe")
        browser.flushSessionSaves()
        try relaunch()
        let restored = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(restored.nodeID, tab.nodeID)
        try await waitForLoad(restored, title: "Zoom probe")
        let restoredWidths = try await probeWidths(restored)
        XCTAssertEqual(restoredWidths.count, 1, "\(restoredWidths)")
        XCTAssertEqual(try XCTUnwrap(restoredWidths.first), try XCTUnwrap(restored.webView).frame.width / 1.21, accuracy: 1)
    }

    // MARK: Restart

    func testZoomSurvivesRelaunch() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let node = tab.nodeID
        try press(equalsKey)
        try press(equalsKey)
        try await load(url("/page/two", on: "localhost"), in: tab, title: "Page two")
        try press(minusKey)
        XCTAssertEqual(zoom(tab), 1 / 1.1, accuracy: 1e-12)
        browser.flushSessionSaves()

        try relaunch()
        let restored = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(restored.nodeID, node)
        try await waitForLoad(restored, title: "Page two")
        XCTAssertEqual(zoom(restored), 1 / 1.1, accuracy: 1e-12, "the restored page has its site's zoom")
        restored.goBack()
        try await wait("back across the relaunch") { restored.title == "Page one" && !restored.isLoading }
        XCTAssertEqual(zoom(restored), 1.21, accuracy: 1e-12)
        let fresh = try await openTab("/page/new", title: "Page new")
        XCTAssertEqual(zoom(fresh), 1.21, accuracy: 1e-12)
        try await saveScreenshot("zoom-1.21-after-relaunch")
    }

    /// The library's `meta` rows, read through a separate SQLite connection.
    func metaRows() throws -> [String: String] {
        let url = dataDirectory.appending(path: StorageNames.database)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw URLError(.cannotOpenFile) }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(handle, "SELECT key, value FROM meta", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        var rows: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            rows[String(cString: sqlite3_column_text(statement, 0))] = String(cString: sqlite3_column_text(statement, 1))
        }
        return rows
    }
}
