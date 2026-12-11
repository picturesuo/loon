// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CryptoKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The built-in ad and tracker blocker, from the approved plan's ad-blocking part: on by default, View > Block Ads and
/// Trackers turns it off for every profile, and the address field's Allow Ads on This Site lets one site's ads load in
/// one profile, remembered across launches. A fixture page on 127.0.0.1 loads a script and an image from a second
/// loopback host, `localhost`, which the test list blocks.
@MainActor
final class ContentBlockingTests: ShellTestCase {
    /// EasyList's `||localhost^$script,image,third-party`, as `scripts/filter-lists-to-content-rules.py` writes it.
    nonisolated static let rule = #"[{"trigger":{"url-filter":"^[^:]+:(//)?([^/]+\\.)?localhost[^a-z0-9_.%-]","load-type":["third-party"],"resource-type":["image","script"]},"action":{"type":"block"}}]"#
    nonisolated static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
    /// The page writes its ad host's address from its own port, so one route table serves any server.
    nonisolated static let page = Data("""
        <!doctype html><title>Ad page</title>
        <script>document.write('<script src="http://localhost:' + location.port + '/ads/script.js"><\\/script>')</script>
        <img id="pixel" alt="">
        <script>document.getElementById('pixel').src = 'http://localhost:' + location.port + '/ads/pixel.png'</script>
        """.utf8)

    nonisolated static let routes: FixtureServer.Routes = { path in
        switch path {
        case "/ad-page": return FixtureServer.Route(body: page)
        case "/ads/script.js":
            return FixtureServer.Route(headers: [("Content-Type", "text/javascript"), ("Cache-Control", "no-store")],
                                       body: Data("window.adScriptRan = true".utf8))
        case "/ads/pixel.png":
            return FixtureServer.Route(headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")], body: pixel)
        default: return nil
        }
    }

    var rulesFolder: URL!
    var rulesFile: URL!
    /// A second site: the same pages on another port.
    var otherServer: FixtureServer!

    override var contentRules: URL? { rulesFile }

    /// Writes `json` into `folder` as `scripts/build-macos.sh` ships a list: compressed with LZMA (xz) and named by the
    /// first 24 hex digits of its SHA-256.
    static func writeRules(_ json: String, in folder: URL) throws -> URL {
        let data = Data(json.utf8)
        let digest = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: "\(digest).json.xz")
        try (data as NSData).compressed(using: .lzma).write(to: file)
        return file
    }

    override func setUp() async throws {
        rulesFolder = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rulesFolder, withIntermediateDirectories: true)
        rulesFile = try Self.writeRules(Self.rule, in: rulesFolder)
        try await super.setUp()
        server.stop()
        server = try FixtureServer(routes: Self.routes)
        otherServer = try FixtureServer(routes: Self.routes)
    }

    override func tearDown() async throws {
        otherServer?.stop()
        try await super.tearDown()
        try? FileManager.default.removeItem(at: rulesFolder)
    }

    struct Loaded: Equatable {
        var scriptRan: Bool
        var imageShown: Bool
        var adRequests: Int
    }

    /// What the ad page in `tab` loaded from its ad host: whether the script ran and the image drew, and how many
    /// requests for either reached the server, which a blocked load never does.
    func loaded(_ tab: BrowserTab, from server: FixtureServer) async throws -> Loaded {
        let ran = try await js("return window.adScriptRan === true", in: tab) as? Bool
        let width = try await js("return document.getElementById('pixel').naturalWidth", in: tab) as? Int
        return Loaded(scriptRan: ran == true, imageShown: (width ?? 0) > 0,
                      adRequests: server.requests.filter { $0.path.hasPrefix("/ads/") }.count)
    }

    func openAdPage(on server: FixtureServer? = nil, in target: BrowserWindowController? = nil) async throws -> BrowserTab {
        let target = target ?? window!
        let tab = try XCTUnwrap(target.newTab(url: (server ?? self.server).url("/ad-page")))
        try await waitForLoad(tab, title: "Ad page")
        return tab
    }

    func reloadAndWait(_ tab: BrowserTab) async throws {
        let before = tab.committedNavigationCount
        tab.reload()
        try await wait("reload") { !tab.isLoading && tab.committedNavigationCount > before }
    }

    /// The View menu's item, as validated for `target`.
    func blockingItem(in target: NSMenuItemValidation? = nil) throws -> NSMenuItem {
        let view = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu)
        let item = try XCTUnwrap(view.items.first { $0.action == #selector(BrowserWindowController.toggleContentBlocking(_:)) })
        _ = (target ?? window).validateMenuItem(item)
        return item
    }

    /// Chooses the address field's Allow Ads on This Site, after its validation, as a secondary click on the field does.
    func chooseAllowAds(file: StaticString = #filePath, line: UInt = #line) throws {
        let field = window.sidebar.addressField
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(field.textField.menu(for: click), "the resting field has a menu", file: file, line: line)
        let item = try XCTUnwrap(menu.item(withTitle: "Allow Ads on This Site"), file: file, line: line)
        XCTAssertTrue(window.validateMenuItem(item), "Allow Ads on This Site is enabled", file: file, line: line)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: window, from: item), file: file, line: line)
    }

    func allowAdsState() throws -> NSControl.StateValue {
        let item = try XCTUnwrap(window.sidebar.addressField.restingMenu.item(withTitle: "Allow Ads on This Site"))
        _ = window.validateMenuItem(item)
        return item.state
    }

    // MARK: On by default, and off for all

    func testTheTestListBlocksTheSecondHostUntilBlockingIsTurnedOff() async throws {
        await browser.contentBlocking.prepare().value
        XCTAssertEqual(browser.contentBlocking.status, .ready)
        let item = try blockingItem()
        XCTAssertEqual(item.title, "Block Ads and Trackers")
        XCTAssertEqual(item.state, .on, "blocking starts on")

        let tab = try await openAdPage()
        let blocked = try await loaded(tab, from: server)
        XCTAssertEqual(blocked, Loaded(scriptRan: false, imageShown: false, adRequests: 0))

        try performMenu("View", "Block Ads and Trackers")
        XCTAssertEqual(try blockingItem().state, .off)
        XCTAssertFalse(browser.store.blocksAdsAndTrackers)
        XCTAssertEqual(try allowAdsState(), .off)
        XCTAssertFalse(window.validateMenuItem(window.sidebar.addressField.restingMenu.items[0]),
                       "with blocking off there is nothing to allow")
        try await reloadAndWait(tab)
        let open = try await loaded(tab, from: server)
        XCTAssertEqual(open, Loaded(scriptRan: true, imageShown: true, adRequests: 2))

        // The other way, also for a page opened while blocking was off.
        try performMenu("View", "Block Ads and Trackers")
        XCTAssertTrue(browser.store.blocksAdsAndTrackers)
        try await reloadAndWait(tab)
        let again = try await loaded(tab, from: server)
        XCTAssertEqual(again, Loaded(scriptRan: false, imageShown: false, adRequests: 2), "no new ad request")
        try await saveScreenshot("content-blocking-on")
    }

    /// Turning blocking off is kept for the library, so a relaunch opens with it off.
    func testBlockingOffSurvivesARelaunch() async throws {
        try performMenu("View", "Block Ads and Trackers")
        try relaunch()
        await browser.contentBlocking.prepare().value
        XCTAssertEqual(try blockingItem().state, .off)
        let tab = try await openAdPage()
        let open = try await loaded(tab, from: server)
        XCTAssertEqual(open, Loaded(scriptRan: true, imageShown: true, adRequests: 2))
    }

    // MARK: Allow Ads on This Site

    func testAllowingASiteLoadsItsAdsInItsProfileOnlyAndSurvivesARelaunch() async throws {
        await browser.contentBlocking.prepare().value
        let tab = try await openAdPage()
        XCTAssertEqual(try allowAdsState(), .off)
        let commits = tab.committedNavigationCount
        try chooseAllowAds()
        XCTAssertEqual(try allowAdsState(), .on)
        // The page reloads so its ads show.
        try await wait("the reload") { !tab.isLoading && tab.committedNavigationCount > commits }
        let allowed = try await loaded(tab, from: server)
        XCTAssertEqual(allowed, Loaded(scriptRan: true, imageShown: true, adRequests: 2))
        let site = "http://127.0.0.1:\(server.port)"
        XCTAssertEqual(browser.store.adsAllowedSites, [window.profileID: [site]])

        // Another site, the same pages on another port, stays blocked.
        let other = try await openAdPage(on: otherServer)
        let otherLoaded = try await loaded(other, from: otherServer)
        XCTAssertEqual(otherLoaded, Loaded(scriptRan: false, imageShown: false, adRequests: 0))
        try await saveScreenshot("content-blocking-allow-menu")

        // After a relaunch the site's ads still load, and the other site's are still blocked.
        try relaunch()
        await browser.contentBlocking.prepare().value
        let reopened = try await openAdPage()
        let reopenedLoaded = try await loaded(reopened, from: server)
        XCTAssertEqual(reopenedLoaded, Loaded(scriptRan: true, imageShown: true, adRequests: 4))
        XCTAssertEqual(try allowAdsState(), .on)
        let otherAgain = try await openAdPage(on: otherServer)
        let otherAgainLoaded = try await loaded(otherAgain, from: otherServer)
        XCTAssertEqual(otherAgainLoaded.adRequests, 0)

        // Choosing it again blocks the site once more.
        window.select(node: reopened.nodeID)
        let before = reopened.committedNavigationCount
        try chooseAllowAds()
        try await wait("the reload") { !reopened.isLoading && reopened.committedNavigationCount > before }
        XCTAssertEqual(browser.store.adsAllowedSites, [:])
        XCTAssertEqual(try allowAdsState(), .off)
        let blockedAgain = try await loaded(reopened, from: server)
        XCTAssertEqual(blockedAgain, Loaded(scriptRan: false, imageShown: false, adRequests: 4))

        // Another profile does not share the choice.
        try chooseAllowAds()
        try await wait("the reload") { self.server.requests.filter { $0.path.hasPrefix("/ads/") }.count == 6 }
        let profile = try XCTUnwrap(window.createProfile())
        profileIDs.insert(profile.rawValue)
        let elsewhere = try await openAdPage()
        let elsewhereLoaded = try await loaded(elsewhere, from: server)
        XCTAssertEqual(elsewhereLoaded, Loaded(scriptRan: false, imageShown: false, adRequests: 6))
        XCTAssertEqual(try allowAdsState(), .off)
    }

    // MARK: Private windows

    /// Private windows (approved plan's private-windows part, and the answer that Allow Ads on This Site works in a
    /// private window for that window only, forgotten on close): ads stay blocked there, an allowed site's ads load
    /// in that window alone and no library keeps the site, and the View menu's switch is the library's one.
    func testAPrivateWindowAllowsAdsForItselfOnlyAndFollowsTheSwitch() async throws {
        await browser.contentBlocking.prepare().value
        try performMenu("File", "New Private Window")
        let privateBrowser = try XCTUnwrap(browser.privateBrowsers.last)
        let privateWindow = try XCTUnwrap(privateBrowser.windows.first)
        let tab = try await openAdPage(in: privateWindow)
        let blocked = try await loaded(tab, from: server)
        XCTAssertEqual(blocked, Loaded(scriptRan: false, imageShown: false, adRequests: 0))
        XCTAssertEqual(try blockingItem(in: privateWindow).state, .on)

        let allow = try XCTUnwrap(privateWindow.sidebar.addressField.restingMenu.item(withTitle: "Allow Ads on This Site"))
        XCTAssertTrue(privateWindow.validateMenuItem(allow), "a private window offers Allow Ads on This Site")
        XCTAssertEqual(allow.state, .off)
        let commits = tab.committedNavigationCount
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(allow.action), to: privateWindow, from: allow))
        try await wait("the reload") { !tab.isLoading && tab.committedNavigationCount > commits }
        let allowed = try await loaded(tab, from: server)
        XCTAssertEqual(allowed, Loaded(scriptRan: true, imageShown: true, adRequests: 2))
        _ = privateWindow.validateMenuItem(allow)
        XCTAssertEqual(allow.state, .on)
        let site = "http://127.0.0.1:\(server.port)"
        XCTAssertEqual(privateBrowser.store.adsAllowedSites, [privateWindow.profileID: [site]])
        XCTAssertEqual(browser.store.adsAllowedSites, [:], "the library keeps no site allowed in a private window")

        // The profile's window still blocks the site.
        let profileTab = try await openAdPage()
        let profileLoaded = try await loaded(profileTab, from: server)
        XCTAssertEqual(profileLoaded.adRequests, 2, "no ad request from the profile's window")
        XCTAssertFalse(profileLoaded.scriptRan)

        // Closed, the window forgets it: the next private window blocks the site again.
        privateWindow.window?.performClose(nil)
        try performMenu("File", "New Private Window")
        let nextWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        XCTAssertFalse(nextWindow === privateWindow)
        let nextTab = try await openAdPage(in: nextWindow)
        let nextLoaded = try await loaded(nextTab, from: server)
        XCTAssertEqual(nextLoaded, Loaded(scriptRan: false, imageShown: false, adRequests: 2))

        // The switch, used in a private window, turns blocking off for the library and so for the profile's window.
        let item = try blockingItem(in: nextWindow)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: nextWindow, from: item))
        XCTAssertFalse(browser.store.blocksAdsAndTrackers)
        XCTAssertEqual(try blockingItem(in: nextWindow).state, .off)
        XCTAssertEqual(try blockingItem().state, .off)
        try await reloadAndWait(nextTab)
        let open = try await loaded(nextTab, from: server)
        XCTAssertEqual(open, Loaded(scriptRan: true, imageShown: true, adRequests: 4))
    }

    // MARK: While the list compiles

    /// Pages opened before the first compile ends load, unblocked, and the View menu says the list is being prepared;
    /// once it is ready the same page is blocked at its next load.
    func testAPageOpenedWhileTheListCompilesLoadsAndTheMenuSaysSo() async throws {
        browser.shutDown()
        // Other rules than the ones the first launch compiled, so this launch compiles them.
        rulesFile = try Self.writeRules(Self.rule + " ", in: rulesFolder)
        try openBrowser()
        @MainActor final class Gate { var open: CheckedContinuation<Void, Never>?; var reached = false }
        let gate = Gate()
        // Set in the turn that made the browser, before its preparation runs.
        browser.contentBlocking.beforeCompile = {
            gate.reached = true
            await withCheckedContinuation { gate.open = $0 }
        }
        window = browser.openWindow()
        try await wait("the compile to be about to start") { gate.reached }
        XCTAssertEqual(browser.contentBlocking.status, .preparing)
        XCTAssertEqual(try blockingItem().title, "Block Ads and Trackers (Preparing List…)")

        let tab = try await openAdPage()
        let early = try await loaded(tab, from: server)
        XCTAssertEqual(early, Loaded(scriptRan: true, imageShown: true, adRequests: 2), "the page loaded, unblocked")
        XCTAssertEqual(browser.contentBlocking.status, .preparing, "still compiling")

        gate.open?.resume()
        await browser.contentBlocking.prepare().value
        XCTAssertEqual(browser.contentBlocking.status, .ready)
        XCTAssertEqual(try blockingItem().title, "Block Ads and Trackers")
        try await reloadAndWait(tab)
        let later = try await loaded(tab, from: server)
        XCTAssertEqual(later.scriptRan, false)
        XCTAssertEqual(later.adRequests, 2)
    }

    /// The list compiles once: a relaunch finds it compiled by the name the build gave the file, and blocks with it
    /// without reading the file, which the approved plan's smaller-app part leaves to WebKit's compiles alone.
    func testAListCompiledOnceIsFoundAtTheNextLaunchWithoutReadingTheFile() async throws {
        await browser.contentBlocking.prepare().value
        XCTAssertNotNil(browser.contentBlocking.compileDuration)
        // Bytes that do not decompress, under the same name: a launch that read them would fail to prepare the list.
        try Data("not xz".utf8).write(to: rulesFile)
        try relaunch()
        await browser.contentBlocking.prepare().value
        XCTAssertEqual(browser.contentBlocking.status, .ready)
        XCTAssertNil(browser.contentBlocking.compileDuration, "found compiled, not compiled again")
        let tab = try await openAdPage()
        let blocked = try await loaded(tab, from: server)
        XCTAssertEqual(blocked, Loaded(scriptRan: false, imageShown: false, adRequests: 0))
    }
}
