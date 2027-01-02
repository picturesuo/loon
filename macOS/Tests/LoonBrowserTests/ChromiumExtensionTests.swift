// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonExtensions
import XCTest
@testable import LoonBrowser

/// Chrome Manifest V3 extensions in a Chromium profile, added through the same Settings > Extensions window as a WebKit
/// profile's (the Chromium extensions brief: "same frontend different backend"). The fixtures are the WebKit
/// extension tests' own: each arrives off with nothing allowed, then runs in Loon's own tabs once turned on, with
/// its toolbar button and popup in Loon's extension bar and `chrome.tabs`, `chrome.windows` and `chrome.action`
/// answered from Loon's tabs and windows.
@MainActor
final class ChromiumExtensionTests: ShellTestCase {
    var settings: ExtensionsSettingsController!
    private var pageWindow: NSWindow?
    private var pages: [ChromiumServicePage] = []
    private var usualLoadSeconds = 0.0

    override func setUp() async throws {
        usualLoadSeconds = ChromiumServicePage.loadSeconds
        try await super.setUp()
        ChromiumShutdown.registerOnce()
        // scripts/test.sh assembles the runtime the test process loads Chromium from.
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        let id = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(id.rawValue)
        window.newTab()
        settings = ExtensionsSettingsController.show(for: browser, profile: id)
    }

    override func tearDown() async throws {
        pages.forEach { $0.browser?.close() }
        pages.removeAll()
        pageWindow?.close()
        coordinator?.dismissPopup()
        settings?.window?.close()
        settings = nil
        ChromiumServicePage.loadSeconds = usualLoadSeconds
        try await super.tearDown()
    }

    var store: ChromiumExtensionHost { window.context.profile.chromiumExtensions! }
    var coordinator: ChromiumExtensionCoordinator? { window.context.profile.chromiumExtensionCoordinator }

    func fixture(_ name: String) -> URL { ExtensionIntegrationTests.fixtures.appending(path: name, directoryHint: .isDirectory) }

    /// Adds a package through the settings window, switches on the given requests in its review and turns it on.
    func install(_ package: URL, allow: [String]? = nil) async throws -> ExtensionID {
        let added = await settings.installPackage(at: package)
        let id = try XCTUnwrap(added, settings.lastError ?? "not added")
        XCTAssertEqual(settings.reviewingID, id)
        XCTAssertEqual(store.installedExtension(id)?.isEnabled, false, "nothing runs before the review")
        XCTAssertNil(store.chromiumID(id), "Chromium does not hear of it before the review")
        for name in allow ?? Array(settings.reviewSwitches.keys) {
            let box = try XCTUnwrap(settings.reviewSwitches[name], "review offers \(name)")
            XCTAssertEqual(box.state, .off, "nothing is switched on for the person")
            box.performClick(nil)
        }
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(store.installedExtension(id)?.isLoaded, true)
        return id
    }

    func script(_ body: String, in tab: BrowserTab) async throws -> Any? {
        try await XCTUnwrap(tab.pageView).runScript(body, arguments: [:])
    }

    func dataset(_ tab: BrowserTab) async throws -> [String: String] {
        let json = try await script("return JSON.stringify(document.documentElement.dataset)", in: tab) as? String
        return (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8)) as? [String: String]) ?? [:]
    }

    /// Opens one of the extension's own pages, where `chrome.*` is available, in a window off screen.
    func extensionPage(_ id: ExtensionID, _ path: String = "probe.html") async throws -> ChromiumServicePage {
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        let context = try XCTUnwrap(window.context.profile.chromiumContext)
        let window = pageWindow ?? NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                                            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        pageWindow = window
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView?.addSubview(container)
        let page = ChromiumServicePage()
        let browser = try XCTUnwrap(LCBrowser(context: context, parentView: container,
                                              url: "chrome-extension://\(chromiumID)/\(path)", delegate: page))
        page.attach(browser)
        pages.append(page)
        try await page.waitUntilLoaded(seconds: usualLoadSeconds)
        return page
    }

    func json(_ value: Any?) -> Any? {
        (value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    }

    // MARK: Tests

    /// A content script, its service worker, storage, the toolbar button with the badge the worker set for the tab,
    /// and the popup, whose `chrome.tabs.query` finds the Loon tab and whose `chrome.tabs.create` opens one.
    func testAnExtensionArrivesOffThenRunsInLoonTabsWithItsToolbarButtonAndPopup() async throws {
        let tab = try await openTab("/page/ext", title: "Page ext")
        let id = try await install(fixture("messenger"), allow: ["storage", "http://127.0.0.1/*"])
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        let report = try await store.capabilityReport(for: id)
        XCTAssertEqual(report.permissions.first { $0.name == "storage" }?.status, .granted)
        XCTAssertEqual(report.hostAccess.first { $0.pattern == "http://127.0.0.1/*" }?.status, .granted)

        tab.reload()
        try await waitForLoad(tab, title: "Page ext")
        try await waitAsync("content script reply") { (try? await self.dataset(tab))?["loonMessenger"] != nil }
        let message = try await dataset(tab)["loonMessenger"]!
        let reply = try XCTUnwrap(json(message) as? [String: Any])["reply"] as? [String: Any]
        XCTAssertEqual(reply?["from"] as? String, "service-worker")
        XCTAssertEqual(reply?["extensionId"] as? String, chromiumID)
        let senderTab = try XCTUnwrap(reply?["senderTabId"] as? Int, "the worker sees the sending tab: \(message)")

        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        let button = try XCTUnwrap(window.content.extensionActions.button(for: id))
        XCTAssertEqual(button.toolTip, "Loon Messenger")
        try await saveScreenshot("chromium-extension-toolbar")

        button.performClick(nil)
        let coordinator = try XCTUnwrap(coordinator)
        try await wait("popup") { coordinator.presentedPopup?.id == id }
        let popup = try XCTUnwrap(coordinator.presentedPopup?.page)
        try await popup.waitUntilLoaded()
        try await waitAsync("popup ready") {
            ((try? await popup.evaluate("return document.title;")) as? String) == "ready"
        }
        let state = try await popup.evaluate("return document.getElementById('state').textContent;") as? String
        let popupState = try XCTUnwrap(json(state) as? [String: Any], state ?? "")
        XCTAssertEqual(popupState["popup"] as? Bool, true)
        XCTAssertEqual(popupState["visits"] as? Int, 1, "the popup reads what the worker stored")
        // Test windows stay off screen, where Loon opens the popup in a window of its own rather than a popover; at
        // either place Chromium must lay the page out at the view's size.
        let popupView = try XCTUnwrap(popup.browser?.parentView)
        XCTAssertNotNil(popupView.window, "the popup's view is in a window")
        XCTAssertGreaterThan(popupView.frame.width, 0)
        XCTAssertGreaterThan(popupView.frame.height, 0)
        let laidOut = try await popup.evaluate("""
            const box = document.body.getBoundingClientRect();
            return [window.innerWidth, window.innerHeight, box.width, box.height];
            """) as? [Double]
        let size = try XCTUnwrap(laidOut, "the popup reports its size")
        XCTAssertEqual(size[0], Double(popupView.frame.width), accuracy: 1, "the page is as wide as the popup's view")
        XCTAssertEqual(size[1], Double(popupView.frame.height), accuracy: 1, "the page is as tall as the popup's view")
        XCTAssertGreaterThan(size[2], 0, "the popup's content has width")
        XCTAssertGreaterThan(size[3], 0, "the popup's content has height")

        let found = try await popup.evaluate("""
            const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
            return JSON.stringify(tabs);
            """)
        let tabs = try XCTUnwrap(json(found) as? [[String: Any]], "\(String(describing: found))")
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.first?["url"] as? String, server.url("/page/ext").absoluteString)
        XCTAssertEqual(tabs.first?["title"] as? String, "Page ext")
        XCTAssertEqual(tabs.first?["id"] as? Int, senderTab, "the tab has the id the worker saw it by")
        XCTAssertEqual(tabs.first?["active"] as? Bool, true)

        let windows = try await popup.evaluate("return JSON.stringify(await chrome.windows.getAll({ populate: true }));")
        let listed = try XCTUnwrap(json(windows) as? [[String: Any]])
        XCTAssertEqual(listed.count, browser.windows.filter { $0.profileID == window.profileID }.count)
        XCTAssertTrue(listed.contains { ($0["tabs"] as? [[String: Any]])?.contains { $0["id"] as? Int == senderTab } == true })

        let tabsBefore = browser.liveTabs.count
        _ = try await popup.evaluate("""
            await chrome.tabs.create({ url: "\(server.url("/page/two").absoluteString)" });
            return null;
            """)
        try await wait("the extension's tab") { self.window.selectedTab?.url == self.server.url("/page/two") }
        XCTAssertEqual(browser.liveTabs.count, tabsBefore + 1)
        coordinator.dismissPopup()
    }

    func storedCommands(_ id: ExtensionID) async throws -> [[String: Any]] {
        let page = try await extensionPage(id)
        let stored = try await page.evaluate("return JSON.stringify((await chrome.storage.local.get('commands')).commands || []);")
        return json(stored) as? [[String: Any]] ?? []
    }

    /// An extension's keyboard shortcut runs its command for the selected tab, as Bitwarden's fill shortcut needs, but
    /// one that is Loon's own never does: ⇧⌘L is Show Library. Chromium runs shortcuts only in its own windows.
    func testAnExtensionShortcutRunsItsCommandButNeverOneOfLoonsOwn() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let id = try await install(fixture("commands"), allow: ["storage", "tabs", "http://127.0.0.1/*"])
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        // A command sent before the worker listens is lost, as in Chrome.
        try await wait("the worker listens") { self.coordinator?.listens(chromiumID, to: "commands.onCommand") == true }
        try pressExtensionShortcut(37, [.maskCommand, .maskShift], in: window)
        try pressExtensionShortcut(32, [.maskCommand, .maskShift], in: window)
        try await waitAsync("the free shortcut's command ran") {
            (try? await self.storedCommands(id))?.contains { $0["name"] as? String == "mark-page" } == true
        }
        let commands = try await storedCommands(id)
        XCTAssertEqual(commands.map { $0["name"] as? String }, ["mark-page"], "only the free shortcut ran, once: ⇧⌘L, pressed first, did not")
        XCTAssertEqual(commands.first?["url"] as? String, tab.url?.absoluteString, "it ran for the selected tab")
    }

    /// Bitwarden asks for an optional permission from its popup (to become the default password manager), which
    /// Chromium's own question cannot show in Loon. Loon asks instead: only for a page the person has in front of them,
    /// with the question naming the extension and what it asks for, and only a yes grants it, after which the
    /// extension runs with it and its popup opens again.
    func testAnOptionalPermissionIsAskedForFromThePopupAndGrantedOnlyByAYes() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let id = try await install(fixture("commands"), allow: ["storage", "tabs", "http://127.0.0.1/*"])
        var asked: [ExtensionPermissionRequest] = []
        var answer = ExtensionPermissionResponse.denyAll
        browser.extensionPromptHandler = { request in
            asked.append(request)
            return answer
        }
        defer { browser.extensionPromptHandler = nil }
        let request = "chrome.permissions.request({ permissions: ['privacy'] })"

        // A page of the extension's that is not in front of the person cannot ask.
        let unseen = try await extensionPage(id)
        let refused = try await unseen.evaluate("""
            try { await \(request); return "asked"; } catch (error) { return error.message; }
            """) as? String
        XCTAssertEqual(refused, "This function must be called during a user gesture")
        XCTAssertTrue(asked.isEmpty, "nothing was asked")

        let coordinator = try XCTUnwrap(coordinator)
        coordinator.performAction(for: id, in: tab)
        try await wait("popup") { coordinator.presentedPopup?.id == id }
        let popup = try XCTUnwrap(coordinator.presentedPopup?.page)
        try await popup.waitUntilLoaded()
        try await waitAsync("popup ready") { ((try? await popup.evaluate("return document.title;")) as? String) == "ready" }
        // A no grants nothing and is not kept: the same request asks again.
        _ = try await popup.evaluate("\(request).then(granted => { document.title = 'answered ' + granted; }); return null;")
        try await waitAsync("the no") { ((try? await popup.evaluate("return document.title;")) as? String) == "answered false" }
        XCTAssertEqual(asked.map(\.permissions), [["privacy"]])
        XCTAssertEqual(asked.first?.extensionName, "Loon Fixture Commands")
        XCTAssertNotEqual(try store.capabilityReportNow(for: id).permissions.first { $0.name == "privacy" }?.status, .granted)

        answer = ExtensionPermissionResponse(allowedPermissions: ["privacy"])
        _ = try await popup.evaluate("\(request); return null;")
        try await wait("granted") {
            (try? self.store.capabilityReportNow(for: id).permissions.first { $0.name == "privacy" }?.status) == .granted
        }
        XCTAssertEqual(asked.count, 2)
        try await wait("the popup opens again") { coordinator.presentedPopup?.id == id && coordinator.presentedPopup?.page !== popup }
        let reopened = try XCTUnwrap(coordinator.presentedPopup?.page)
        try await reopened.waitUntilLoaded()
        try await waitAsync("the extension runs with the permission") {
            ((try? await reopened.evaluate("return typeof chrome.privacy;")) as? String) == "object"
        }
        let again = try await reopened.evaluate("return await \(request);") as? Bool
        XCTAssertEqual(again, true, "a permission already granted is not asked for again")
        XCTAssertEqual(asked.count, 2)
        coordinator.dismissPopup()
    }

    func testADeclarativeNetRequestRuleBlocksARequest() async throws {
        let tab = try await openTab("/dnr?before", title: "DNR page")
        try await waitAsync("script settled") { (try? await self.script("return window.__dnr", in: tab) as? String) != "pending" }
        let before = try await script("return window.__dnr", in: tab) as? String
        XCTAssertEqual(before, "loaded", "the script loads before the rule")

        // The goal installs from a folder or a ZIP; this one arrives as a ZIP.
        let archive = dataDirectory.appending(path: "blocker.zip")
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", fixture("blocker").path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        let id = try await install(archive, allow: ["declarativeNetRequest"])
        XCTAssertEqual(store.installedExtension(id)?.sourceIsArchive, true)
        try typeAddress(server.url("/dnr?after").absoluteString)
        try await waitForLoad(tab, title: "DNR page")
        try await waitAsync("script settled") { (try? await self.script("return window.__dnr", in: tab) as? String) != "pending" }
        let after = try await script("return window.__dnr", in: tab) as? String
        XCTAssertEqual(after, "blocked")
    }

    /// `chrome.tabs` events reach a worker from Loon's own tabs.
    func testTabEventsReachTheExtensionsWorker() async throws {
        let id = try await install(fixture("observer"), allow: ["tabs", "storage"])
        let probe = try await extensionPage(id)
        // The worker starts with the extension, and an event sent before its listeners register is lost.
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        let coordinator = try XCTUnwrap(coordinator)
        try await wait("the worker listens for tab events") {
            coordinator.listens(chromiumID, to: "tabs.onCreated") && coordinator.listens(chromiumID, to: "tabs.onActivated")
                && coordinator.listens(chromiumID, to: "tabs.onRemoved")
        }
        let opened = try await openTab("/page/one", title: "Page one")
        let found = try await probe.evaluate("""
            const tabs = await chrome.tabs.query({ url: "\(server.url("/page/one").absoluteString)" });
            return tabs.map((tab) => tab.id);
            """) as? [Int]
        let tabID = try XCTUnwrap(found?.first, "tabs.query found the opened tab")
        var events: [[String: Any]] = []
        try await waitAsync("the worker records the new tab") {
            let stored = try? await probe.evaluate("return JSON.stringify((await chrome.storage.local.get('events')).events || []);")
            events = (self.json(stored) as? [[String: Any]]) ?? []
            return events.contains { $0["type"] as? String == "created" && $0["tabId"] as? Int == tabID }
                && events.contains { $0["type"] as? String == "activated" && $0["tabId"] as? Int == tabID }
        }
        XCTAssertTrue(window.selectedTab === opened)
        window.closeTab(nil)
        try await waitAsync("the worker records the closed tab") {
            let stored = try? await probe.evaluate("return JSON.stringify((await chrome.storage.local.get('events')).events || []);")
            events = (self.json(stored) as? [[String: Any]]) ?? []
            return events.contains { $0["type"] as? String == "removed" && $0["tabId"] as? Int == tabID }
        }
    }

    /// A bug found while looking into slow page loads on a busy Mac: when Loon's hidden bridge page took longer than
    /// the load limit, Settings said "On and loaded" but `chrome.tabs` got no answer until every extension was off.
    func testTabRequestsAreAnsweredWhenTheBridgePageLoadsAfterTheLimit() async throws {
        let id = try await install(fixture("observer"), allow: ["tabs", "storage"])
        await settings.setEnabled(false, for: id)
        // Turning it on opens a new bridge page, which no longer loads in time. The page that turns extensions on
        // is still open from the line above, so it has nothing to load.
        ChromiumServicePage.loadSeconds = 0
        await settings.setEnabled(true, for: id)
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(store.installedExtension(id)?.isLoaded, true)

        let probe = try await extensionPage(id)
        _ = try await probe.evaluate("chrome.tabs.query({}).then((tabs) => { window.found = tabs.length; }); return null;")
        try await waitAsync("Loon answers chrome.tabs.query") {
            (try? await probe.evaluate("return window.found ?? null;")) as? Int == self.browser.liveTabs.count
        }
    }

    /// The same slow loads: an approval that misses the limit says so and leaves the extension off, turning it on
    /// again works without a restart, and the page that missed the limit does not stay open until Loon quits.
    func testAnApprovalThatMissesTheLimitCanBeTriedAgainAndLeavesNoPageOpen() async throws {
        let added = await settings.installPackage(at: fixture("marker"))
        let id = try XCTUnwrap(added)
        let windowsBefore = NSApp.windows
        ChromiumServicePage.loadSeconds = 0
        await settings.approveReview()
        XCTAssertEqual(settings.lastError, "Chromium could not load the extension: its page did not load")
        XCTAssertEqual(store.installedExtension(id)?.isLoaded, false)

        ChromiumServicePage.loadSeconds = usualLoadSeconds
        await settings.setEnabled(true, for: id)
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(store.installedExtension(id)?.isLoaded, true)
        // Each chrome://extensions page has a hidden window of this Chromium class. macOS lists a closed window until
        // it lets go of it, which with the display asleep can take minutes; by then Chromium has emptied it.
        try await wait("only the second try's page is open") {
            NSApp.windows.filter {
                !windowsBefore.contains($0) && $0.className == "CefNSWindow" && $0.contentView != nil
            }.count == 1
        }
    }

    /// A bug found on main: Chromium showed its own Extensions page in front of Loon for 20 seconds after each change to
    /// an extension, and asked macOS to make Loon the front app and give that window the keyboard.
    func testChangingAnExtensionShowsNoWindowAndTakesNoFocus() async throws {
        let asks = WindowAsks()
        defer { asks.stop() }
        let id = try await install(fixture("marker"), allow: ["http://127.0.0.1/*"])
        try await store.setHostAccess("http://127.0.0.1/*", .deny(), for: id)
        await settings.setEnabled(false, for: id)
        browser.confirmationHandler = { $0.kind == .uninstallExtension }
        await settings.uninstall(id)
        XCTAssertNil(settings.lastError)
        XCTAssertNil(store.installedExtension(id))
        XCTAssertEqual(asks.seen, [])
    }

    /// The plan's careful reason: extensions run beside pages and sign-ins, so the bridge shows an extension
    /// without the `tabs` permission or site access no tab's address or title, and opens no address that could
    /// run script in a page, read the disk or reach Chromium's own pages.
    func testTheBridgeHidesTabsWithoutAccessAndRefusesUnsafeAddresses() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let id = try await install(fixture("marker"), allow: [])
        let probe = try await extensionPage(id)
        let found = try await probe.evaluate("return JSON.stringify(await chrome.tabs.query({}));")
        let tabs = try XCTUnwrap(json(found) as? [[String: Any]], "\(String(describing: found))")
        XCTAssertFalse(tabs.isEmpty)
        XCTAssertTrue(tabs.allSatisfy { $0["url"] == nil && $0["title"] == nil }, "\(tabs)")
        let windows = try await probe.evaluate("return JSON.stringify(await chrome.windows.getAll({ populate: true }));")
        let listed = try XCTUnwrap(json(windows) as? [[String: Any]])
        XCTAssertTrue(listed.flatMap { $0["tabs"] as? [[String: Any]] ?? [] }.allSatisfy { $0["url"] == nil && $0["title"] == nil })

        let tabsBefore = browser.liveTabs.count
        for address in ["javascript:document.title='taken'", "file:///etc/hosts", "chrome://version", "data:text/html,x"] {
            let refused = try await probe.evaluate("""
                for (const call of [() => chrome.tabs.create({ url: address }), () => chrome.tabs.update({ url: address }),
                                    () => chrome.windows.create({ url: address })]) {
                  try { await call(); return 'opened'; } catch (error) { if (!String(error.message).includes('does not open')) return String(error.message); }
                }
                return 'refused';
                """, arguments: ["address": address]) as? String
            XCTAssertEqual(refused, "refused", address)
        }
        XCTAssertEqual(browser.liveTabs.count, tabsBefore)
        XCTAssertEqual(tab.url, server.url("/page/one"))
        let title = try await script("return document.title", in: tab) as? String
        XCTAssertEqual(title, "Page one")
    }

    /// The review's chosen answer on updates: a new copy of an extension keeps its Chromium id, and with it what
    /// the extension stored, as an update does in WebKit profiles.
    func testAnUpdateKeepsTheExtensionsIdAndStorage() async throws {
        let id = try await install(fixture("observer"), allow: ["tabs", "storage"])
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        let before = try await extensionPage(id)
        _ = try await before.evaluate("await chrome.storage.local.set({ kept: 'from the first copy' }); return null;")
        before.browser?.close()

        // The new copy differs in its version, so the check below sees Chromium running the new files.
        let newCopy = FileManager.default.temporaryDirectory.appending(path: "loon-observer-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: newCopy) }
        try FileManager.default.copyItem(at: fixture("observer"), to: newCopy)
        let manifestURL = newCopy.appending(path: "manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertNotEqual(manifest["version"] as? String, "2.0.0")
        manifest["version"] = "2.0.0"
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)

        let updated = try await store.install(from: newCopy, origin: nil, replacing: id)
        XCTAssertFalse(updated.isEnabled, "the new copy arrives off")
        for name in ["tabs", "storage"] { try await store.setPermission(name, .grant(), for: id) }
        try await store.enable(id)
        XCTAssertEqual(store.chromiumID(id), chromiumID)
        let after = try await extensionPage(id)
        let version = try await after.evaluate("return chrome.runtime.getManifest().version;") as? String
        XCTAssertEqual(version, "2.0.0",
                       "Chromium runs the new copy")
        let kept = try await after.evaluate("return (await chrome.storage.local.get('kept')).kept ?? null;") as? String
        XCTAssertEqual(kept, "from the first copy")
    }

    /// An extension runs in its own profile only, stops when turned off and leaves Chromium when uninstalled.
    func testAnExtensionStaysInItsProfileAndTurningOffAndUninstallingStopIt() async throws {
        let profile = window.profileID
        let tab = try await openTab("/page/ext", title: "Page ext")
        let id = try await install(fixture("marker"), allow: ["http://127.0.0.1/*"])
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        let key = "marker_\(chromiumID)"
        tab.reload()
        try await waitForLoad(tab, title: "Page ext")
        try await waitAsync("the marker runs") { (try? await self.dataset(tab))?[key] == "1" }

        // Another Chromium profile shares the engine but not the extension.
        let other = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(other.rawValue)
        let otherTab = try await openTab("/page/ext", title: "Page ext")
        XCTAssertEqual(otherTab.context.profile.id, other)
        let otherMarks = try await dataset(otherTab)
        XCTAssertNil(otherMarks[key], "\(otherMarks)")
        window.show(space: try XCTUnwrap(browser.state.profiles[profile]).lastSelectedSpaceID)
        XCTAssertEqual(window.profileID, profile)

        await settings.setEnabled(false, for: id)
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(store.installedExtension(id)?.isLoaded, false)
        let reloaded = try await openTab("/page/ext", title: "Page ext")
        let offMarks = try await dataset(reloaded)
        XCTAssertNil(offMarks[key], "it does not run while off")

        browser.confirmationHandler = { $0.kind == .uninstallExtension }
        await settings.uninstall(id)
        XCTAssertNil(settings.lastError)
        XCTAssertNil(store.installedExtension(id))
        let manager = try XCTUnwrap(window.context.profile.chromiumExtensionManager)
        let loaded = try await manager.loadedExtensions()
        XCTAssertFalse(loaded.contains { $0.id == chromiumID }, "Chromium no longer has it: \(loaded)")
        // Removing it once left a hidden Chromium window on the New Tab Page, which asks www.google.com for its
        // doodle and suggestions. Chromium writes its network log in batches, so the pause lets any request reach it.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(try ChromiumNetLog.hosts().subtracting(["127.0.0.1", "localhost"]), [],
                       "turning it off and removing it contacts no one")
    }

    /// Options opens a Chromium extension's own settings page in a window of its own, as in a WebKit profile, and
    /// turning the extension off or ⌘W closes it.
    func testOptionsOpensTheExtensionsOwnSettingsPageInItsOwnWindow() async throws {
        let id = try await install(fixture("options"), allow: [])
        let chromiumID = try XCTUnwrap(store.chromiumID(id))
        XCTAssertEqual(store.optionsPageURL(for: id)?.absoluteString, "chrome-extension://\(chromiumID)/options.html")
        XCTAssertTrue(settings.optionsButton.isDescendant(of: settings.detailPage))
        settings.optionsButton.performClick(nil)
        let options = try XCTUnwrap(ExtensionOptionsWindowController.shown(in: browser).first)
        let page = try XCTUnwrap(options.chromiumPage)
        try await page.waitUntilLoaded()
        let title = try await page.evaluate("return document.title") as? String
        XCTAssertEqual(title, "Options of Loon Fixture Options", "the extension's own page, with its runtime")

        // Chromium hands back a key its page left. The menu names the window, since a hidden run has no window in front.
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        let file = NSMenu()
        file.addItem(withTitle: "Close Tab", action: #selector(ExtensionOptionsWindowController.closeTab(_:)), keyEquivalent: "w").target = options
        let menu = NSMenu()
        menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
        NSApp.mainMenu = menu
        let commandW = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        page.browser(try XCTUnwrap(page.browser), unhandledKeyEvent: commandW)
        XCTAssertTrue(ExtensionOptionsWindowController.shown(in: browser).isEmpty, "⌘W closes the window from its page")
        settings.optionsButton.performClick(nil)
        XCTAssertEqual(ExtensionOptionsWindowController.shown(in: browser).count, 1)

        await settings.setEnabled(false, for: id)
        XCTAssertNil(store.optionsPageURL(for: id))
        XCTAssertTrue(ExtensionOptionsWindowController.shown(in: browser).isEmpty, "turning it off closes the window")
    }

    /// uBlock Origin Lite, as released, blocks an ad request with its default lists. The package comes from
    /// LOON_UBLOCK_LITE_PATH, an unpacked Chromium release; the test is skipped without it.
    func testUBlockOriginLiteBlocksAnAdRequest() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_UBLOCK_LITE_PATH"], !path.isEmpty else {
            throw XCTSkip("set LOON_UBLOCK_LITE_PATH to an unpacked uBlock Origin Lite release")
        }
        let page = "/ad-page?\(server.url("/").port ?? 0)"
        let tab = try await openTab(page, title: "Ad page")
        try await waitAsync("ad settled") { (try? await self.script("return window.__ad", in: tab) as? String) != "pending" }
        let before = try await script("return window.__ad", in: tab) as? String
        XCTAssertEqual(before, "loaded", "the ad loads without a blocker, from the fixture server")

        let id = try await install(URL(filePath: path, directoryHint: .isDirectory))
        XCTAssertEqual(store.installedExtension(id)?.displayName, "uBlock Origin Lite")
        let requests = server.count("/ad.js")
        let after = try await openTab(page, title: "Ad page")
        try await waitAsync("ad settled") { (try? await self.script("return window.__ad", in: after) as? String) != "pending" }
        let blocked = try await script("return window.__ad", in: after) as? String
        XCTAssertEqual(blocked, "blocked")
        XCTAssertEqual(server.count("/ad.js"), requests, "the request never reached the server")
        try await saveScreenshot("chromium-extension-ublock-lite")
    }
}

/// Records every request in this process to put a window on screen, give one the keyboard or make the app the front
/// one, and still passes each on. Test processes are never the front app, so the requests are the only trace.
@MainActor
private final class WindowAsks {
    private(set) var seen: [String] = []
    private var originals: [(Method, IMP)] = []

    init() {
        // Every way of showing a window ends in this one.
        replace(NSWindow.self, "orderWindow:relativeTo:") { original, selector in
            typealias Call = @convention(c) (NSWindow, Selector, Int, Int) -> Void
            let call = unsafeBitCast(original, to: Call.self)
            let block: @convention(block) (NSWindow, Int, Int) -> Void = { [weak self] window, place, other in
                if place != NSWindow.OrderingMode.out.rawValue { self?.seen.append("show \(window.className)") }
                call(window, selector, place, other)
            }
            return imp_implementationWithBlock(block)
        }
        replace(NSWindow.self, "makeKeyWindow") { original, selector in
            typealias Call = @convention(c) (NSWindow, Selector) -> Void
            let call = unsafeBitCast(original, to: Call.self)
            let block: @convention(block) (NSWindow) -> Void = { [weak self] window in
                self?.seen.append("keyboard to \(window.className)")
                call(window, selector)
            }
            return imp_implementationWithBlock(block)
        }
        replace(NSApplication.self, "activate") { original, selector in
            typealias Call = @convention(c) (NSApplication, Selector) -> Void
            let call = unsafeBitCast(original, to: Call.self)
            let block: @convention(block) (NSApplication) -> Void = { [weak self] app in
                self?.seen.append("app to front")
                call(app, selector)
            }
            return imp_implementationWithBlock(block)
        }
        replace(NSApplication.self, "activateIgnoringOtherApps:") { original, selector in
            typealias Call = @convention(c) (NSApplication, Selector, Bool) -> Void
            let call = unsafeBitCast(original, to: Call.self)
            let block: @convention(block) (NSApplication, Bool) -> Void = { [weak self] app, others in
                self?.seen.append("app to front")
                call(app, selector, others)
            }
            return imp_implementationWithBlock(block)
        }
    }

    func stop() {
        for (method, original) in originals { method_setImplementation(method, original) }
        originals = []
    }

    private func replace(_ owner: AnyClass, _ name: String, with make: (IMP, Selector) -> IMP) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(owner, selector) else { return XCTFail("\(owner) has no \(name)") }
        let original = method_getImplementation(method)
        originals.append((method, original))
        method_setImplementation(method, make(original, selector))
    }
}
