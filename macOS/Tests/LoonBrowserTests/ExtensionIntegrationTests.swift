// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// Synthetic MV3 fixtures imported through the real settings window and run in the browser's
/// own tabs: explicit grants, content-script messaging and storage, the toolbar action and its
/// popup, tab events across same-profile moves, extension-opened tabs and windows, content rules,
/// startup errors, and what Loon reports as unsupported.
@MainActor
final class ExtensionIntegrationTests: ShellTestCase {
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../Packages/LoonExtensions/Tests/LoonExtensionsTests/Fixtures", directoryHint: .isDirectory)
        .standardizedFileURL

    var settings: ExtensionsSettingsController!
    private var extensionPages: [WKWebView] = []
    private var pageWindow: NSWindow?

    override func setUp() async throws {
        try await super.setUp()
        settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
    }

    override func tearDown() async throws {
        extensionPages.forEach { $0.removeFromSuperview() }
        extensionPages.removeAll()
        pageWindow?.close()
        settings?.window?.close()
        settings = nil
        try await super.tearDown()
    }

    var host: ExtensionHost { window.context.profile.extensions! }

    func fixture(_ name: String) -> URL { Self.fixtures.appending(path: name, directoryHint: .isDirectory) }

    /// Imports a fixture through the settings window, switches on the given requests in its review and turns it on.
    func install(_ name: String, allow: [String]) async throws -> ExtensionID {
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture(name)))
        XCTAssertEqual(settings.reviewingID, id)
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false, "nothing runs before the review")
        for name in allow {
            let box = try XCTUnwrap(settings.reviewSwitches[name], "review offers \(name)")
            XCTAssertEqual(box.state, .off, "nothing is switched on for the person")
            box.performClick(nil)
        }
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        return id
    }

    func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    /// Runs async JavaScript in one of the extension's own pages, where `chrome.*` is available.
    func evaluateInExtension(_ id: ExtensionID, _ body: String) async throws -> Any? {
        let context = try XCTUnwrap(host.controller.extensionContexts.first { $0.uniqueIdentifier == id.rawValue })
        let configuration = try XCTUnwrap(context.webViewConfiguration)
        let window = pageWindow ?? NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                                            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        pageWindow = window
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        window.contentView?.addSubview(webView)
        extensionPages.append(webView)
        webView.load(URLRequest(url: context.baseURL.appending(path: "probe.html")))
        try await wait("extension page") { !webView.isLoading && webView.url != nil }
        return try await webView.callAsyncJavaScript(body, contentWorld: .page)
    }

    func storage(_ id: ExtensionID) async throws -> [String: Any] {
        let json = try await evaluateInExtension(id, "return JSON.stringify(await chrome.storage.local.get(null));") as? String
        return (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8)) as? [String: Any]) ?? [:]
    }

    func dataset(_ tab: BrowserTab) async throws -> [String: String] {
        let json = try await js("return JSON.stringify(document.documentElement.dataset)", in: tab) as? String
        return (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8)) as? [String: String]) ?? [:]
    }

    // MARK: Tests

    /// An extension's keyboard shortcut runs its command for the selected tab, as Bitwarden's fill shortcut needs, but
    /// one that is Loon's own never does: ⇧⌘L is Show Library.
    func testAnExtensionShortcutRunsItsCommandButNeverOneOfLoonsOwn() async throws {
        let id = try await install("commands", allow: ["storage", "tabs", "http://127.0.0.1/*"])
        let tab = try await openTab("/page/one", title: "Page one")
        try pressExtensionShortcut(37, [.maskCommand, .maskShift], in: window)
        try pressExtensionShortcut(32, [.maskCommand, .maskShift], in: window)
        try await waitAsync("the free shortcut's command ran") {
            ((try? await self.storage(id))?["commands"] as? [[String: Any]])?.contains { $0["name"] as? String == "mark-page" } == true
        }
        let stored = try await storage(id)
        let commands = try XCTUnwrap(stored["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.map { $0["name"] as? String }, ["mark-page"], "only the free shortcut ran, once: ⇧⌘L, pressed first, did not")
        XCTAssertEqual(commands.first?["url"] as? String, tab.url?.absoluteString, "it ran for the selected tab")
    }

    /// The private-windows brief: an extension not opted into private windows does not run in one, and an opted-in one
    /// does. Both run in the profile's own window.
    func testOnlyExtensionsOptedIntoPrivateWindowsRunThere() async throws {
        let marker = try await install("marker", allow: ["http://127.0.0.1/*"])
        let messenger = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        await settings.setPrivateAccess(true, for: marker)
        XCTAssertEqual(host.installedExtension(marker)?.allowsPrivateBrowsing, true)
        XCTAssertEqual(host.installedExtension(messenger)?.allowsPrivateBrowsing, false, "private windows are opt-in")
        let markerKey = "marker_" + marker.rawValue.filter { $0.isLetter || $0.isNumber }

        // In the profile's window both run.
        let profileTab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(profileTab, title: "Page ext")
        try await waitAsync("both extensions in the profile's tab") {
            let marks = (try? await self.dataset(profileTab)) ?? [:]
            return marks[markerKey] == "1" && marks["loonMessengerInjected"] == "yes"
        }

        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.first?.windows.first)
        let privateTab = try await openTab("/page/ext", title: "Page ext", in: privateWindow)
        XCTAssertFalse(privateTab.context.profile.dataStore.isPersistent)
        try await waitAsync("the opted-in extension in the private tab") {
            (try? await self.dataset(privateTab))?[markerKey] == "1"
        }
        // The messenger runs at document_idle, before the page finishes loading; the page is loaded, so it would have run.
        let readyState = try await js("return document.readyState", in: privateTab) as? String
        XCTAssertEqual(readyState, "complete")
        let privateMarks = try await dataset(privateTab)
        XCTAssertNil(privateMarks["loonMessengerInjected"], "the extension not opted in does not run there")
        // Its toolbar shows only the opted-in extension, which has no action; the messenger's button is not there.
        XCTAssertNil(privateWindow.content.extensionActions.button(for: messenger))
        XCTAssertNotNil(window.content.extensionActions.button(for: messenger))
        // Nor can the messenger see the private window or its tab: the browser's windows API lists the profile's only.
        let listed = try await evaluateInExtension(messenger, """
            const windows = await chrome.windows.getAll({ populate: true });
            return [windows.length, windows.reduce((sum, w) => sum + w.tabs.length, 0)];
            """) as? [Int]
        let privateExtensionWindow = try XCTUnwrap(privateWindow.extensionWindows[privateWindow.profileID])
        XCTAssertTrue(privateExtensionWindow.tabs.contains { $0 === privateTab.extensionTab })
        let profileWindows = host.windows.filter { $0 !== privateExtensionWindow }
        XCTAssertEqual(profileWindows.count, browser.windows.count)
        XCTAssertEqual(listed, [profileWindows.count, profileWindows.reduce(0) { $0 + $1.tabs.count }],
                       "only the profile's windows and tabs")
    }

    /// An extension opted into private windows shows its button there, and its popup opens from the private window's
    /// button when its action is used in that window's tab, not from a profile window's.
    func testAnOptedInExtensionsPopupHangsFromThePrivateWindowsButton() async throws {
        let messenger = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        await settings.setPrivateAccess(true, for: messenger)
        _ = try await openTab("/page/one", title: "Page one")
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.first?.windows.first)
        let privateTab = try await openTab("/page/two", title: "Page two", in: privateWindow)
        XCTAssertNotNil(privateWindow.content.extensionActions.button(for: messenger))
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        let windows = coordinator.popupWindows(for: messenger, tab: privateTab.extensionTab)
        XCTAssertTrue(windows.first === privateWindow, "the private window's button comes first")
        XCTAssertTrue(windows.contains { $0 === window }, "the profile window's button is still a fallback")
    }

    func testImportReviewGrantAndRunInRealTabsWithToolbarPopup() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let installed = try XCTUnwrap(host.installedExtension(id))
        XCTAssertTrue(installed.isEnabled)
        XCTAssertTrue(installed.isLoaded)
        let report = try await host.capabilityReport(for: id)
        XCTAssertEqual(report.permissions.first { $0.name == "storage" }?.status, .granted)
        XCTAssertEqual(report.hostAccess.first { $0.pattern == "http://127.0.0.1/*" }?.status, .granted)

        // The content script runs in a real Loon tab and its service worker answers.
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        try await waitAsync("content script reply") { (try? await self.dataset(tab))?["loonMessenger"] != nil }
        let message = try await dataset(tab)["loonMessenger"]!
        let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])["reply"]
            as? [String: Any]
        XCTAssertEqual(reply?["extensionId"] as? String, id.rawValue)
        XCTAssertEqual(reply?["from"] as? String, "service-worker")
        XCTAssertNotNil(reply?["senderTabId"] as? Int, "the worker sees the sending tab")

        // Its toolbar action shows for the tab, with the badge it set; a click opens its popup.
        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        let button = try XCTUnwrap(window.content.extensionActions.button(for: id))
        XCTAssertEqual(button.toolTip, "Loon Messenger")
        try await saveScreenshot("70-extension-toolbar")
        button.performClick(nil)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        let popup = try XCTUnwrap(coordinator.presentedPopups.first)
        XCTAssertEqual(popup.extensionID, id)
        XCTAssertTrue(popup.tab === tab.extensionTab, "the popup is attributed to the tab it was opened for")
        try await wait("popup ready") { popup.webView.title == "ready" }
        let popupState = try await popup.webView.evaluateJavaScript("document.getElementById('state').textContent") as? String
        XCTAssertTrue(popupState?.contains("\"popup\":true") ?? false, popupState ?? "")
        try saveViewScreenshot("71-extension-popup", view: popup.webView)
        coordinator.dismissPopup()

        // Settings show what was granted; screenshots of the real window content.
        settings.reload()
        await settings.refreshTask?.value
        XCTAssertEqual(settings.permissionControls["storage"]?.value, "Allowed")
        XCTAssertEqual(settings.enableSwitch.state, .on)
        XCTAssertEqual(settings.privateSwitch.state, .off, "private windows are opt-in")
        try saveViewScreenshot("72-extension-settings", view: try XCTUnwrap(settings.window?.contentView))

        let stored = try await storage(id)
        XCTAssertNotNil(stored["lastNonce"], "the worker wrote storage")

        // Disable removes it from the toolbar; enabling brings it back. (Test profiles use
        // non-persistent extension storage; persistence across loads is covered by LoonExtensions.)
        await settings.setEnabled(false, for: id)
        XCTAssertNil(window.content.extensionActions.button(for: id))
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, false)
        await settings.setEnabled(true, for: id)
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, true)
        XCTAssertNotNil(window.content.extensionActions.button(for: id))

        // Denying a permission is recorded explicitly.
        await settings.decide("storage", grant: false, for: id)
        let denied = try await host.capabilityReport(for: id)
        XCTAssertEqual(denied.permissions.first { $0.name == "storage" }?.status, .denied)

        // Private opt-in is explicit and stored.
        await settings.setPrivateAccess(true, for: id)
        XCTAssertEqual(host.installedExtension(id)?.allowsPrivateBrowsing, true)

        // Uninstall asks first.
        browser.confirmationHandler = { _ in false }
        await settings.uninstall(id)
        XCTAssertNotNil(host.installedExtension(id))
        browser.confirmationHandler = { $0.kind == .uninstallExtension }
        await settings.uninstall(id)
        XCTAssertNil(host.installedExtension(id))
        XCTAssertNil(window.content.extensionActions.button(for: id))
    }

    /// Extensions run in a little window's page as in a browser window's, and see it in a window of its own.
    func testContentScriptsRunInALittleWindow() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/ext")))
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page ext")
        try await waitAsync("content script reply") { (try? await self.dataset(tab))?["loonMessenger"] != nil }
        let message = try await dataset(tab)["loonMessenger"]!
        let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])["reply"]
            as? [String: Any]
        XCTAssertEqual(reply?["extensionId"] as? String, id.rawValue)
        let extensionTab = try XCTUnwrap(tab.extensionTab)
        XCTAssertNotNil(little.extensionWindow)
        XCTAssertTrue(extensionTab.window === little.extensionWindow)

        // Shown in the browser window, the extension sees the same tab move there.
        little.openInSpace(nil)
        XCTAssertTrue(tab.extensionTab === extensionTab)
        XCTAssertTrue(extensionTab.window === window.extensionWindows[window.profileID])
    }

    func testTabEventsKeepIdentityAcrossSameProfileMovesAndExtensionOpenedTabsAreRealTabs() async throws {
        let id = try await install("observer", allow: ["tabs", "storage"])
        _ = try await storage(id)  // start the worker so its listeners exist

        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/watched").absoluteString)
        try await waitForLoad(tab, title: "Page watched")
        let extensionTab = try XCTUnwrap(tab.extensionTab)

        // Same-profile moves: into a folder (no event), into another space and another window (detach/attach).
        window.newFolder(nil)
        window.view(endRename: true)
        let folder = try XCTUnwrap(browser.state.children(of: .kept(window.profileID)).first)
        XCTAssertTrue(window.moveNodes([tab.nodeID], to: Location(.kept(window.profileID), parent: folder.id), takeSelection: false))
        let other = browser.openWindow(space: window.spaceID)
        other.select(node: tab.nodeID)
        XCTAssertTrue(tab.extensionTab === extensionTab)
        XCTAssertTrue(extensionTab.window === other.extensionWindows[other.profileID])
        XCTAssertEqual(tab.committedNavigationCount, 1)

        let events = try await waitForEvents(id) { $0.contains { $0["type"] as? String == "attached" } }
        let created = events.filter { $0["type"] as? String == "created" }.compactMap { $0["tabId"] as? Int }
        let detached = events.filter { $0["type"] as? String == "detached" }.compactMap { $0["tabId"] as? Int }
        let attached = events.filter { $0["type"] as? String == "attached" }.compactMap { $0["tabId"] as? Int }
        XCTAssertEqual(detached.count, 1, "\(events)")
        XCTAssertEqual(detached, attached, "the moved tab keeps its extension id")
        XCTAssertTrue(created.contains(detached[0]))
        XCTAssertFalse(events.contains { $0["type"] as? String == "removed" && $0["tabId"] as? Int == detached[0] })

        // chrome.tabs.create opens a real temporary tab; pinned maps to kept; tabs.remove archives.
        let made = try await evaluateInExtension(id, """
            const t = await chrome.tabs.create({ url: "\(server.url("/page/made").absoluteString)", active: false });
            return t.id;
            """) as? Int
        XCTAssertNotNil(made)
        let madeNode = try XCTUnwrap(browser.state.nodes.values.first { $0.url == server.url("/page/made") })
        XCTAssertFalse(madeNode.isKept)
        let madeTab = try XCTUnwrap(browser.liveTabs[madeNode.id])
        try await waitForLoad(madeTab, title: "Page made")
        _ = try await evaluateInExtension(id, "await chrome.tabs.update(\(made!), { pinned: true }); return true;")
        try await wait("pinned means kept") { self.browser.state.nodes[madeNode.id]?.isKept == true }
        _ = try await evaluateInExtension(id, "await chrome.tabs.update(\(made!), { pinned: false }); return true;")
        try await wait("unpinned means temporary") { self.browser.state.nodes[madeNode.id]?.isKept == false }
        _ = try await evaluateInExtension(id, "await chrome.tabs.remove(\(made!)); return true;")
        try await wait("removed tab archived") { self.browser.state.archive[madeNode.id] != nil }

        // chrome.windows.create opens a real browser window with its tab.
        let windowsBefore = browser.windows.count
        _ = try await evaluateInExtension(id, """
            await chrome.windows.create({ url: "\(server.url("/page/win").absoluteString)" }); return true;
            """)
        XCTAssertEqual(browser.windows.count, windowsBefore + 1)
        let newWindow = try XCTUnwrap(browser.windows.last)
        XCTAssertFalse(newWindow.window?.isVisible ?? true)
        let winTab = try XCTUnwrap(newWindow.selectedTab)
        try await waitForLoad(winTab, title: "Page win")

        // tabs.query agrees with the extension-visible windows the shell opened.
        let query = try await evaluateInExtension(id, "return (await chrome.tabs.query({})).length;") as? Int
        XCTAssertEqual(query, host.windows.reduce(0) { $0 + $1.tabs.count })
        XCTAssertEqual(host.windows.count, browser.windows.count, "one extension window per browser window")
    }

    func waitForEvents(_ id: ExtensionID, until done: @escaping ([[String: Any]]) -> Bool) async throws -> [[String: Any]] {
        var events: [[String: Any]] = []
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while clock.now < deadline {
            events = try await storage(id)["events"] as? [[String: Any]] ?? []
            if done(events) { return events }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("events never arrived: \(events)")
        return events
    }

    func testContentRulesBrokenWorkerAndUnsupportedRequestsAreReportedHonestly() async throws {
        // Content rules: allowed but never claimed active; they do block in a real tab.
        let blocker = try await install("blocker", allow: ["declarativeNetRequest"])
        settings.select(profile: window.profileID)
        await settings.refreshTask?.value
        guard case .permittedUnconfirmed = settings.reports[blocker]?.contentRules else {
            return XCTFail("content rules: \(String(describing: settings.reports[blocker]?.contentRules))")
        }
        let tab = try XCTUnwrap(window.selectedTab)
        var blocked = false
        for attempt in 0..<10 where !blocked {
            // WebKit compiles rules in the background and says nothing when done; retry the page.
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            try typeAddress(server.url("/dnr").absoluteString + "?\(attempt)")
            try await waitForLoad(tab, title: "DNR page")
            try await waitAsync("script settled") { (try? await self.js("return window.__dnr", in: tab) as? String) != "pending" }
            blocked = (try await js("return window.__dnr", in: tab) as? String) == "blocked"
        }
        XCTAssertTrue(blocked, "the declarative rule blocked the script in a Loon tab")

        // A broken service worker does not stall: it reports its startup error. Awake time only, as
        // in ShellTestCase's waits: a sleep of the Mac is not a stall.
        let started = SuspendingClock.now
        let broken = try await install("broken-worker", allow: [])
        XCTAssertLessThan(SuspendingClock.now - started, .seconds(15), "enable gave up waiting on the worker")
        let brokenState = try XCTUnwrap(host.installedExtension(broken))
        XCTAssertNotNil(brokenState.loadError, "the worker failure is surfaced")
        settings.select(profile: window.profileID)
        settings.showList()
        await settings.refreshTask?.value
        let row = try XCTUnwrap(settings.rows.first { $0.id == broken })
        XCTAssertEqual(row.detailLabel?.stringValue, "On and loaded, but its background script reported a problem")
        row.openButton.performClick(nil)
        XCTAssertEqual(settings.selectedID, broken)
        try saveViewScreenshot("73-extension-startup-error", view: try XCTUnwrap(settings.window?.contentView))

        // Unsupported and withheld requests are listed, never offered for granting.
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture("capabilities")))
        XCTAssertNil(settings.reviewSwitches["nativeMessaging"], "withheld by Loon")
        XCTAssertNil(settings.reviewSwitches["loonMadeUpPermission"], "not recognized by WebKit")
        XCTAssertNotNil(settings.reviewSwitches["storage"])
        XCTAssertEqual(settings.reviewSwitches["<all_urls>"]?.accessibilityLabel(), "Read and change pages on all websites (optional)")
        let unsupported = try XCTUnwrap(settings.reports[id]?.unsupportedRequests)
        XCTAssertTrue(unsupported.contains("nativeMessaging"))
        XCTAssertTrue(unsupported.contains("loonMadeUpPermission"))
        try saveViewScreenshot("74-extension-review", view: try XCTUnwrap(settings.window?.contentView))
        await settings.keepReviewOff()
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false)

        // A broken package is refused with a message and nothing is installed.
        let junk = dataDirectory.appending(path: "junk.zip")
        try Data("not a zip".utf8).write(to: junk)
        let count = host.installedExtensions.count
        let result = await settings.installPackage(at: junk)
        XCTAssertNil(result)
        XCTAssertTrue(settings.lastError?.hasPrefix("Couldn’t add that extension") ?? false)
        XCTAssertEqual(host.installedExtensions.count, count)
    }

    func testSwitchingAWindowToAnotherProfileTakesFocusFromTheOldProfilesExtensions() async throws {
        _ = try await openTab("/page/plain", title: "Page plain")
        let personal = window.profileID
        let personalWindow = try XCTUnwrap(window.extensionWindows[personal])
        XCTAssertTrue(host.focusedWindow === personalWindow)

        let personalHost = host
        window.newProfile(nil)
        XCTAssertNotEqual(window.profileID, personal)
        XCTAssertNil(personalHost.focusedWindow, "the window no longer shows the old profile")
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[personal])
        XCTAssertFalse(coordinator.browserWindow(for: personalWindow) === window,
                       "the old profile's extensions cannot open pages in a window showing another profile")
    }

    func testOldProfilesWindowActionsReachOnlyTheWindowThatOwnsIt() async throws {
        let personal = window.profileID
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[personal])

        // A window with no pages of the old profile drops its extension window on the switch.
        let empty = browser.openWindow(space: window.spaceID)
        let emptyWindow = empty.extensionWindow(for: personal)
        XCTAssertTrue(host.windows.contains(emptyWindow))
        XCTAssertTrue(emptyWindow.tabs.isEmpty)
        empty.newProfile(nil)
        XCTAssertNil(empty.extensionWindows[personal])
        XCTAssertFalse(host.windows.contains(emptyWindow), "extensions stop listing an empty window")

        // A window still holding an old-profile page keeps it, but focus and close act only on that window.
        let other = browser.openWindow(space: window.spaceID)
        _ = try await openTab("/page/plain", title: "Page plain", in: other)
        let stale = try XCTUnwrap(other.extensionWindows[personal])
        XCTAssertFalse(stale.tabs.isEmpty)
        other.show(space: try XCTUnwrap(empty.spaceID))
        XCTAssertNotEqual(other.profileID, personal)
        XCTAssertTrue(host.windows.contains(stale))
        let windowCount = browser.windows.count
        try await coordinator.focus(stale)
        XCTAssertEqual(browser.windows.count, windowCount, "focus opens no window")
        XCTAssertFalse(host.focusedWindow === stale, "a window showing another profile is not focused for this one")
        try await coordinator.close(stale)
        XCTAssertFalse(browser.windows.contains { $0 === other }, "close closed the window that owns it")
        XCTAssertTrue(browser.windows.contains { $0 === window }, "and no other window")
        XCTAssertFalse(host.windows.contains(stale))
        do {
            try await coordinator.close(stale)
            XCTFail("a closed window cannot be closed again")
        } catch ExtensionHostError.windowNotOpen {}
    }

    /// The extension buttons live in the site controls, as Arc's do (the Arc sidebar plan's site controls part): no
    /// row under the address field holds them, compact or not; each opens its popup from its tile, keeping its
    /// badge, and the popup takes the panel's place under the address field.
    func testTheExtensionButtonsLiveInTheSiteControlsNotUnderTheAddressField() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        let webView = try XCTUnwrap(tab.webView)
        let sidebar = window.sidebar.view
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(window.content.extensionActions.button(for: id))
        XCTAssertFalse(button.isDescendant(of: sidebar), "no row under the address field holds the buttons")
        XCTAssertNil(sidebar.subviews.first { $0.identifier?.rawValue == "sidebar.extensionActions" })
        XCTAssertFalse(sidebar.subviews.contains { $0 is ExtensionActionBar }, "nor any toolbar")

        window.presentSitePanel()
        var panel = try XCTUnwrap(window.sitePanel)
        XCTAssertTrue(button.isDescendant(of: panel.extensionsHost), "the site controls hold the button")
        panel.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.frame.height, SiteControlTile.height)
        XCTAssertEqual(button.frame.width, (panel.extensionsHost.bounds.width - 3 * SiteControlTile.gap) / 4, accuracy: 0.01)
        XCTAssertEqual(button.badgeText, "1")
        XCTAssertEqual(button.accessibilityLabel(), "Loon Messenger, 1", "VoiceOver reads the badge with the name")
        try await saveScreenshot("after-sidebar-without-extension-row")

        button.performClick(nil)
        XCTAssertNil(window.sitePanel, "the panel closes for the popup")
        XCTAssertFalse(button.isDescendant(of: panel.extensionsHost))
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        XCTAssertTrue(coordinator.presentedPopups.first?.tab === tab.extensionTab, "attributed to the shown tab")
        XCTAssertTrue(window.content.extensionActions.anchor(for: id) === window.sidebar.addressField,
                      "it hangs from the address field")
        coordinator.dismissPopup()
        XCTAssertTrue(tab.webView === webView)
        XCTAssertEqual(server.count("/page/ext"), 1, "opening the site controls does not reload the page")

        // Compact mode changes nothing: the buttons stay in the site controls.
        try performMenu("Spaces", "Edit Space…")
        let customization = try XCTUnwrap(window.customization)
        customization.compactCheckbox.performClick(nil)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(try XCTUnwrap(window.content.extensionActions.button(for: id)).isDescendant(of: sidebar))
        window.presentSitePanel()
        panel = try XCTUnwrap(window.sitePanel)
        XCTAssertTrue(try XCTUnwrap(window.content.extensionActions.button(for: id)).isDescendant(of: panel.extensionsHost))
        customization.compactCheckbox.performClick(nil)
    }

    /// Every action gets a tile, four to a row, with Loon's extension settings last, so none is ever out of reach;
    /// each opens its popup for the shown tab, and Tab reaches every one.
    func testEveryExtensionGetsATileFourToARowThenTheSettingsTile() async throws {
        // Six toolbar actions: copies of the messenger fixture's popup under their own names.
        let copies = FileManager.default.temporaryDirectory
            .appending(path: "loon-toolbar-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: copies) }
        var ids: [ExtensionID] = []
        for number in 1...6 {
            let folder = copies.appending(path: "action-\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in ["popup.html", "popup.js"] {
                try FileManager.default.copyItem(at: fixture("messenger").appending(path: file), to: folder.appending(path: file))
            }
            let manifest: [String: Any] = [
                "manifest_version": 3, "name": "Loon Fixture Action \(number)", "version": "1.0.0",
                "permissions": ["storage"],
                "action": ["default_title": "Action \(number)", "default_popup": "popup.html"],
            ]
            try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
            let id = try await XCTUnwrapAsync(await settings.installPackage(at: folder))
            try XCTUnwrap(settings.reviewSwitches["storage"]).performClick(nil)
            await settings.approveReview()
            XCTAssertNil(settings.lastError)
            ids.append(id)
        }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        let bar = window.content.extensionActions
        try await wait("six buttons") { ids.allSatisfy { bar.button(for: $0) != nil } }

        window.presentSitePanel()
        let panel = try XCTUnwrap(window.sitePanel)
        panel.view.layoutSubtreeIfNeeded()
        let tiles = try ids.map { try XCTUnwrap(bar.button(for: $0)) } + [bar.addButton]
        XCTAssertEqual(bar.tiles, tiles, "the extensions in toolbar order, then the settings tile")
        let host = panel.extensionsHost
        let frames = tiles.map { $0.convert($0.bounds, to: host) }
        let width = (host.bounds.width - 3 * SiteControlTile.gap) / 4
        for (index, frame) in frames.enumerated() {
            let column = CGFloat(index % 4), row = CGFloat(index / 4)
            XCTAssertEqual(frame.minX, column * (width + SiteControlTile.gap), accuracy: 0.01, "tile \(index)")
            XCTAssertEqual(frame.width, width, accuracy: 0.01)
            XCTAssertEqual(frame.height, SiteControlTile.height)
            XCTAssertTrue(host.bounds.contains(frame), "tile \(index) is inside the panel, not cut off")
            XCTAssertEqual(abs(frame.minY - frames[0].minY), row * (SiteControlTile.height + SiteControlTile.gap),
                           accuracy: 0.01, "tile \(index) is on row \(Int(row) + 1)")
        }
        XCTAssertEqual(host.bounds.height, 2 * SiteControlTile.height + SiteControlTile.gap, "two rows")
        XCTAssertEqual(Array(panel.keyViewLoop[4...10]), tiles, "Tab reaches every tile after the page actions")
        XCTAssertEqual(tiles.map { $0.accessibilityLabel() ?? "" }, (1...6).map { "Action \($0)" } + ["Extension settings"])
        try savePanelPictures(panel)

        // The last action opens its popup for the shown tab, from its tile.
        let last = try XCTUnwrap(bar.button(for: ids[5]))
        last.performClick(nil)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        let popup = try XCTUnwrap(coordinator.presentedPopups.first)
        XCTAssertEqual(popup.extensionID, ids[5])
        XCTAssertTrue(popup.tab === tab.extensionTab, "attributed to the shown tab")
        try await wait("popup ready") { popup.webView.title == "ready" }
        coordinator.dismissPopup()

        // The settings tile opens Settings on its Extensions pane, for the window's profile.
        SettingsWindowController.show(for: browser, pane: .general)
        XCTAssertEqual(SettingsWindowController.shared(for: browser)?.pane, .general)
        window.presentSitePanel()
        try XCTUnwrap(window.sitePanel?.extensionBar).addButton.performClick(nil)
        XCTAssertNil(window.sitePanel, "the panel closes for the settings")
        let shown = try XCTUnwrap(SettingsWindowController.shared(for: browser))
        XCTAssertEqual(shown.pane, .extensions)
        XCTAssertEqual(shown.profileID, window.profileID)
        XCTAssertEqual(server.count("/page/ext"), 1, "no reloads along the way")
    }

    /// The site controls with six extensions, light and dark, over Arc's sidebar color; saved when
    /// LOON_TEST_ARTIFACTS is set.
    func savePanelPictures(_ panel: SitePanelController) throws {
        guard let directory = artifactsDirectory() else { return }
        let panelWindow = try XCTUnwrap(panel.panel)
        for (look, appearance, backdrop) in [("light", NSAppearance.Name.aqua, NSColor(white: 0.9, alpha: 1)),
                                            ("dark", .darkAqua, NSColor(srgbRed: 0.08, green: 0.07, blue: 0.12, alpha: 1))] {
            panelWindow.appearance = NSAppearance(named: appearance)
            let data = try SitePanelPicture.png(of: panel.view, backdrop: backdrop)
            try data.write(to: directory.appending(path: "after-site-controls-extensions-\(look).png"))
        }
        panelWindow.appearance = nil
    }

    /// Options opens the extension's own settings page in a window of its own, made with the configuration WebKit
    /// requires for an extension's pages; a website it opens goes to a tab. An extension with no such page, or one
    /// turned off, shows no button, and turning it off closes its window.
    func testOptionsOpensTheExtensionsOwnSettingsPageInItsOwnWindow() async throws {
        let messenger = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        XCTAssertNil(host.optionsPageURL(for: messenger))
        XCTAssertFalse(settings.optionsButton.isDescendant(of: settings.detailPage), "no Options without an options page")
        let id = try await install("options", allow: [])
        XCTAssertEqual(settings.selectedID, id)
        XCTAssertTrue(settings.optionsButton.isDescendant(of: settings.detailPage), "Options shows for a running extension with a page")
        XCTAssertTrue(settings.optionsButton.superview === settings.uninstallButton.superview, "beside Uninstall")
        if artifactsDirectory() != nil {
            settings.window?.appearance = NSAppearance(named: .aqua)
            try saveViewScreenshot("after-extensions-options-button", view: settings.view)
            settings.window?.appearance = nil
        }

        let tabsBefore = browser.liveTabs.count
        settings.optionsButton.performClick(nil)
        let options = try XCTUnwrap(ExtensionOptionsWindowController.shown(in: browser).first)
        XCTAssertEqual(options.window?.title, "Loon Fixture Options Options")
        let first = try XCTUnwrap(options.webView)
        try await wait("the options page runs") { first.title == "Options of Loon Fixture Options" }
        XCTAssertEqual(first.url?.scheme, "webkit-extension", "the extension's own page, with its runtime")
        XCTAssertEqual(browser.liveTabs.count, tabsBefore, "no tab opens for it")
        XCTAssertFalse(options.window?.isVisible ?? true, "a hidden run never shows it")
        settings.optionsButton.performClick(nil)
        XCTAssertEqual(ExtensionOptionsWindowController.shown(in: browser).count, 1, "a second click keeps the one window")
        try await saveOptionsWindowPicture(options)

        XCTAssertTrue(first.tryToPerform(#selector(SettingsWindowController.closeTab(_:)), with: nil), "⌘W reaches the window")
        XCTAssertTrue(ExtensionOptionsWindowController.shown(in: browser).isEmpty, "and closes it, as it closes Settings")
        settings.optionsButton.performClick(nil)
        let reopened = try XCTUnwrap(ExtensionOptionsWindowController.shown(in: browser).first)
        let page = try XCTUnwrap(reopened.webView)
        try await wait("the options page runs again") { page.title == "Options of Loon Fixture Options" }

        // A website the page sends itself to opens as a tab; the options page stays.
        let site = server.url("/page/plain")
        _ = try await page.evaluateJavaScript("location.href = '\(site.absoluteString)'")
        try await wait("the site opens as a tab") { self.browser.liveTabs.values.contains { $0.url == site } }
        XCTAssertEqual(page.title, "Options of Loon Fixture Options")

        await settings.setEnabled(false, for: id)
        XCTAssertNil(host.optionsPageURL(for: id))
        XCTAssertFalse(settings.optionsButton.isDescendant(of: settings.detailPage), "an extension turned off has no page to open")
        XCTAssertTrue(ExtensionOptionsWindowController.shown(in: browser).isEmpty, "and its window closes")
    }

    /// Asked for as Extensions matching the rest of the app: one list, each extension with its switch, and a second line
    /// only where something is wrong or nothing was decided yet. The switch turns the extension itself on and off.
    func testTheListTurnsExtensionsOnAndOffAndSaysOnlyWhatIsWrong() async throws {
        XCTAssertFalse(settings.emptyView.isHidden, "a profile with no extensions says so")
        XCTAssertTrue(settings.rows.isEmpty)
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        settings.goBack()
        XCTAssertNil(settings.selectedID)
        XCTAssertTrue(settings.emptyView.isHidden)
        let row = try XCTUnwrap(settings.rows.first)
        XCTAssertEqual(row.titleLabel.stringValue, "Loon Fixture Messenger")
        XCTAssertEqual(row.detailLabel?.isHidden, true, "nothing is wrong with it")
        XCTAssertEqual(row.enabled.state, .on)

        row.enabled.performClick(nil)
        try await wait("the switch turns it off") { self.host.installedExtension(id)?.isLoaded == false }
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false)
        XCTAssertTrue(settings.rows.first === row, "its tile stays, with the keyboard")
        XCTAssertFalse(row.enabled.isHidden, "it was reviewed, so its switch turns it on again")
        row.enabled.performClick(nil)
        try await wait("and on again") { self.host.installedExtension(id)?.isLoaded == true }
    }

    /// Review keeps every rule: an extension the person left unreviewed offers its review and no switch, so nothing turns
    /// it on unreviewed, and Keep Off and leaving record nothing.
    func testAnUnreviewedExtensionOffersItsReviewAndNoSwitch() async throws {
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture("messenger")))
        settings.setReviewChoice("storage", true)
        settings.goBack()
        let row = try XCTUnwrap(settings.rows.first)
        XCTAssertEqual(row.detailLabel?.stringValue, "Nothing allowed yet")
        XCTAssertFalse(row.reviewButton.isHidden)
        XCTAssertTrue(row.enabled.isHidden, "no switch turns it on unreviewed")

        row.reviewButton.performClick(nil)
        XCTAssertEqual(settings.reviewingID, id)
        XCTAssertTrue(settings.enableSwitch.isHidden)
        XCTAssertTrue(settings.emptyView.isHidden, "nothing of the empty page shows through")
        XCTAssertEqual(settings.reviewSwitches["storage"]?.state, .off, "a review left behind starts over")
        await settings.keepReviewOff()
        XCTAssertNil(settings.selectedID, "Keep Off returns to the list")
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false)
        let report = try await host.capabilityReport(for: id)
        XCTAssertEqual(report.permissions.map(\.status) + report.hostAccess.map(\.status), [.notDecided, .notDecided])
    }

    /// Import from Arc adds and replaces extensions while the list shows. Until a new copy's requests are read its switch
    /// cannot act, whatever was allowed to the copy it replaced, and then it offers its review.
    func testACopyThatArrivesWhileTheListShowsWaitsForItsReview() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        settings.goBack()
        let added = try await host.install(from: fixture("messenger")).id
        _ = try await host.install(from: fixture("messenger"), replacing: id)
        browser.extensionsDidChange(in: window.profileID)
        XCTAssertEqual(Set(settings.rows.map(\.id)), [id, added])
        for row in settings.rows { XCTAssertFalse(row.enabled.isEnabled, "nothing turns it on before its requests are read") }
        await settings.refreshTask?.value
        for row in settings.rows {
            XCTAssertFalse(row.reviewButton.isHidden)
            XCTAssertTrue(row.enabled.isHidden)
        }
    }

    /// A change the extension host refuses shows as it is: the state stays what the host has, and the error shows for the
    /// extension it was asked of, never as another's or in another profile.
    func testARefusedChangeShowsOnlyForItsOwnExtension() async throws {
        let messenger = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let marker = try await install("marker", allow: ["http://127.0.0.1/*"])
        // A folder that cannot be written to refuses to record a decision.
        let folder = browser.extensionsDirectory(window.profileID).path
        func refuse() async throws {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            await settings.decide("storage", grant: false, for: messenger)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        }
        func errors(in view: NSView) -> [String] {
            if let note = view as? NSTextField, note.identifier?.rawValue == "extensions.error" {
                return note.isHiddenOrHasHiddenAncestor ? [] : [note.stringValue]
            }
            return view.subviews.flatMap(errors(in:))
        }

        settings.open(messenger)
        try await refuse()
        let refusal = try XCTUnwrap(settings.lastError)
        XCTAssertEqual(errors(in: settings.view), [refusal])
        XCTAssertEqual(settings.permissionControls["storage"]?.value, "Allowed", "not the choice that was refused")

        settings.open(marker)
        XCTAssertEqual(errors(in: settings.view), [])
        try await refuse()
        XCTAssertEqual(errors(in: settings.view), [], "not the marker's error")
        settings.goBack()
        XCTAssertEqual(errors(in: settings.view), ["Loon Fixture Messenger: \(refusal)"], "the list names whose it is")

        settings.open(marker)
        try await refuse()
        let other = try XCTUnwrap(window.createProfile())
        profileIDs.insert(other.rawValue)
        settings.select(profile: other)
        XCTAssertEqual(errors(in: settings.view), [], "nor another profile's")
    }

    /// Loon can close a library, a private window's for one, while an extension in it still starts: a background script
    /// that never answers holds the start for ten seconds, which then ends without the library it would report to.
    func testClosingTheLibraryWhileAnExtensionStartsIsHarmless() async throws {
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture("broken-worker")))
        let settings = try XCTUnwrap(settings), host = host
        let start = Task { await settings.setEnabled(true, for: id) }
        try await wait("the extension starts") { host.installedExtension(id)?.isEnabled == true }
        browser.shutDown()
        weak var closed = browser
        browser = nil
        window = nil
        try await wait("the library is gone") { closed == nil }
        await start.value
        XCTAssertNil(settings.host, "Settings reads nothing of a library that closed")
    }

    /// Asked for as three honest states: each permission and site reads Allowed, Denied or Not decided, always as the
    /// extension host has it, and its menu records each of them.
    func testEachPermissionAndSiteShowsWhichOfThreeStatesTheHostHas() async throws {
        let id = try await install("messenger", allow: [])
        let site = "http://127.0.0.1/*"
        XCTAssertEqual(settings.permissionControls.mapValues(\.value), ["storage": "Not decided", site: "Not decided"])
        let picks: [(String, ExtensionCapabilityReport.Status)] = [("Allowed", .granted), ("Denied", .denied), ("Not decided", .notDecided)]
        for name in ["storage", site] {
            for (title, status) in picks {
                let menu = try XCTUnwrap(settings.permissionControls[name])
                XCTAssertEqual(menu.choiceTitles, picks.map(\.0))
                XCTAssertTrue(menu.choose(title))
                try await wait("\(name) reads \(title)") { self.settings.permissionControls[name]?.value == title }
                let report = try await host.capabilityReport(for: id)
                XCTAssertEqual(report.permissions.first { $0.name == name }?.status ?? report.hostAccess.first { $0.pattern == name }?.status,
                               status)
                XCTAssertEqual(settings.permissionControls[name]?.choices().filter(\.isSelected).map(\.title), [title])
            }
        }
    }

    /// The controls of an extension's permissions and sites end at one line, whatever their names and states.
    func testEveryDecisionControlLinesUpInOneColumn() async throws {
        _ = try await install("messenger", allow: ["storage"])
        settings.view.layoutSubtreeIfNeeded()
        let edges = settings.permissionControls.values.map { $0.convert($0.bounds, to: settings.detailPage).maxX }
        XCTAssertEqual(edges.count, 2, "a permission and a site, one Allowed and one Not decided")
        XCTAssertEqual(Set(edges).count, 1, "\(edges)")
    }

    /// The options window with its page, light, when LOON_TEST_ARTIFACTS is set. Offscreen caching leaves a web view
    /// blank, so WebKit's own snapshot of the page is drawn over it.
    func saveOptionsWindowPicture(_ options: ExtensionOptionsWindowController) async throws {
        guard let directory = artifactsDirectory() else { return }
        let window = try XCTUnwrap(options.window), page = try XCTUnwrap(options.webView)
        window.appearance = NSAppearance(named: .aqua)
        defer { window.appearance = nil }
        let root = try XCTUnwrap(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        bitmap.size = root.bounds.size
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let picture = try await page.takeSnapshot(configuration: configuration)
        var rect = page.convert(page.bounds, to: root)
        if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        picture.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appending(path: "after-extension-options-window.png"))
    }

    func testExtensionsAreSeparatePerProfile() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let other = browser.openWindow(space: window.spaceID)
        other.newProfile(nil)
        settings.select(profile: other.profileID)
        XCTAssertTrue(settings.installed.isEmpty, "another profile has its own extension set")
        let tab = try await openTab("/page/plain", title: "Page plain", in: other)
        try await Task.sleep(for: .milliseconds(800))
        let marks = try await dataset(tab)
        XCTAssertNil(marks["loonMessengerInjected"], "the other profile's pages see no extension")
        XCTAssertNil(other.content.extensionActions.button(for: id))
    }
}

extension BrowserWindowController {
    /// Ends any inline rename with its current text (tests).
    func view(endRename: Bool) {
        window?.makeFirstResponder(nil)
    }
}
