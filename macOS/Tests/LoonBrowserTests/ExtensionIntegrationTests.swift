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

    /// Imports a fixture through the settings window, ticks the given requests in its review and turns it on.
    func install(_ name: String, allow: [String]) async throws -> ExtensionID {
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture(name)))
        XCTAssertEqual(settings.reviewingID, id)
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false, "nothing runs before the review")
        for name in allow {
            let box = try XCTUnwrap(settings.reviewCheckboxes[name], "review offers \(name)")
            XCTAssertEqual(box.state, .off, "nothing is pre-ticked")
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
        XCTAssertEqual(settings.permissionControls["storage"]?.selectedSegment, 0)
        XCTAssertEqual(settings.enableCheckbox.state, .on)
        XCTAssertEqual(settings.privateCheckbox.state, .off, "private windows are opt-in")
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
        settings.permissionControls["storage"]?.selectedSegment = 1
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
        let folder = try XCTUnwrap(browser.state.children(of: .kept(window.spaceID)).first)
        XCTAssertTrue(window.moveNodes([tab.nodeID], to: Location(.kept(window.spaceID), parent: folder.id), takeSelection: false))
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
        settings.table.selectRowIndexes(IndexSet(integer: try XCTUnwrap(host.installedExtensions.firstIndex { $0.id == broken })),
                                        byExtendingSelection: false)
        await settings.refreshTask?.value
        XCTAssertEqual(settings.selectedID, broken)
        XCTAssertTrue(ExtensionsSettingsController.status(of: brokenState, report: settings.reports[broken])
            .contains("problem"))
        try saveViewScreenshot("73-extension-startup-error", view: try XCTUnwrap(settings.window?.contentView))

        // Unsupported and withheld requests are listed, never offered for granting.
        let id = try await XCTUnwrapAsync(await settings.installPackage(at: fixture("capabilities")))
        XCTAssertNil(settings.reviewCheckboxes["nativeMessaging"], "withheld by Loon")
        XCTAssertNil(settings.reviewCheckboxes["loonMadeUpPermission"], "not recognized by WebKit")
        XCTAssertNotNil(settings.reviewCheckboxes["storage"])
        XCTAssertEqual(settings.reviewCheckboxes["<all_urls>"]?.title, "Read and change pages on all websites (optional)")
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

    /// The toolbar lives in the sidebar under the address field, compact or not, where its buttons open their
    /// popups; switching compact mode keeps it there and never reloads the page.
    func testTheToolbarLivesInTheSidebarCompactOrNot() async throws {
        let id = try await install("messenger", allow: ["storage", "http://127.0.0.1/*"])
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        let webView = try XCTUnwrap(tab.webView)
        let row = window.sidebar.extensionActionsRow
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(row.isHidden, "the sidebar holds the toolbar outside compact mode too")
        XCTAssertTrue(try XCTUnwrap(window.content.extensionActions.button(for: id)).isDescendant(of: row))

        try performMenu("Spaces", "Customize Space…")
        let panel = try XCTUnwrap(window.customization)
        panel.compactCheckbox.performClick(nil)
        XCTAssertEqual(browser.state.spaces[window.spaceID]?.settings.compactMode, true)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.peek.edge.isHidden, "the sidebar shows, so nothing offers it back")
        let button = try XCTUnwrap(window.content.extensionActions.button(for: id))
        XCTAssertTrue(button.isDescendant(of: row), "the toolbar sits in the sidebar")
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(button.visibleRect.width, 0)
        XCTAssertGreaterThan(row.frame.height, 0)
        XCTAssertEqual(button.badgeText, "1")
        try await saveScreenshot("75-extension-toolbar-compact")

        button.performClick(nil)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        XCTAssertTrue(coordinator.presentedPopups.first?.tab === tab.extensionTab, "attributed to the shown tab")
        coordinator.dismissPopup()
        XCTAssertTrue(tab.webView === webView)
        XCTAssertEqual(server.count("/page/ext"), 1, "moving the toolbar does not reload the page")

        panel.compactCheckbox.performClick(nil)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let restored = try XCTUnwrap(window.content.extensionActions.button(for: id))
        XCTAssertTrue(restored.isDescendant(of: row), "turning compact off keeps it in the sidebar")
        XCTAssertFalse(row.isHidden)
        XCTAssertGreaterThan(row.frame.height, 0)
    }

    /// In a narrow compact sidebar the actions that do not fit are listed behind an overflow button,
    /// where they still open their popups; a wider sidebar shows every button again.
    func testCompactToolbarOverflowKeepsEveryActionReachable() async throws {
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
            try XCTUnwrap(settings.reviewCheckboxes["storage"]).performClick(nil)
            await settings.approveReview()
            XCTAssertNil(settings.lastError)
            ids.append(id)
        }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        let bar = window.content.extensionActions
        try await wait("six buttons") { ids.allSatisfy { bar.button(for: $0) != nil } }

        // Compact mode in the narrowest sidebar, which cannot hold six buttons in one row.
        var settingsForSpace = try XCTUnwrap(browser.state.spaces[window.spaceID]).settings
        settingsForSpace.compactMode = true
        settingsForSpace.sidebarWidth = SpaceSettings.sidebarWidthRange.lowerBound
        browser.perform([.updateSpaceSettings(window.spaceID, settingsForSpace)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let row = window.sidebar.extensionActionsRow
        let shown = ids.filter { !(bar.button(for: $0)?.isHiddenOrHasHiddenAncestor ?? true) }
        let listed = ids.filter { bar.button(for: $0)?.isHidden == true }
        XCTAssertFalse(listed.isEmpty, "some actions do not fit")
        XCTAssertEqual(shown + listed, ids, "the first actions keep their buttons; the rest are listed in order")
        let slot = ExtensionActionButton.width + bar.spacing
        XCTAssertLessThanOrEqual(CGFloat(shown.count + 1) * slot - bar.spacing, row.bounds.width,
                                 "the shown buttons and the overflow button fit the row")
        XCTAssertGreaterThan(CGFloat(shown.count + 2) * slot - bar.spacing, row.bounds.width, "and no further button would")
        XCTAssertFalse(bar.overflowButton.isHiddenOrHasHiddenAncestor, "the rest sit behind the overflow button")
        let overflowFrame = bar.overflowButton.convert(bar.overflowButton.bounds, to: row)
        XCTAssertLessThanOrEqual(overflowFrame.maxX, row.bounds.maxX, "and nothing is cut off at the row's edge")
        for id in shown {
            let frame = try XCTUnwrap(bar.button(for: id)).convert(try XCTUnwrap(bar.button(for: id)).bounds, to: row)
            XCTAssertLessThanOrEqual(frame.maxX, row.bounds.maxX)
        }
        XCTAssertEqual(bar.overflowMenuItems().map { $0.representedObject as? ExtensionID }, listed)
        XCTAssertEqual(bar.overflowMenuItems().map(\.title), listed.map { id in "Action \(ids.firstIndex(of: id)! + 1)" })
        try await saveScreenshot("76-extension-toolbar-compact-overflow")

        // The sidebar look applies live (the approved Loon sidebar plan, piece 7): the overflow button on screen takes
        // each new look's control color in place.
        let appearance = window.sidebar.view.effectiveAppearance
        let strong = RGBAColor(sidebarHue: 24, alpha: 0.40)
        let before = SidebarChrome.make(tint: RGBAColor(sidebarHue: 232, alpha: 0.18), appearance: appearance).secondary
        let after = SidebarChrome.make(tint: strong, appearance: appearance).secondary
        XCTAssertNotEqual(before, after, "the two looks need different control colors")
        browser.setSidebarGlass(.tinted, in: window)
        XCTAssertEqual(bar.overflowButton.contentTintColor, before)
        let overflow = bar.overflowButton, action = try XCTUnwrap(shown.first.flatMap(bar.button(for:)))
        XCTAssertTrue(browser.setSidebarTint(strong, in: window))
        XCTAssertTrue(bar.overflowButton === overflow && overflow.isDescendant(of: row), "the same overflow button, still in the row")
        XCTAssertTrue(shown.first.flatMap(bar.button(for:)) === action && action.isDescendant(of: row), "the same action button")
        XCTAssertFalse(overflow.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(overflow.contentTintColor, after)

        // An overflowed action opens its popup for the shown tab, pointing at the overflow button.
        let item = try XCTUnwrap(bar.overflowMenuItems().last)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        let popup = try XCTUnwrap(coordinator.presentedPopups.first)
        XCTAssertEqual(popup.extensionID, ids[5])
        XCTAssertTrue(popup.tab === tab.extensionTab, "attributed to the shown tab")
        XCTAssertTrue(bar.anchor(for: ids[5]) === bar.overflowButton)
        try await wait("popup ready") { popup.webView.title == "ready" }
        coordinator.dismissPopup()

        // A wider sidebar shows every button again; nothing stays hidden for good.
        settingsForSpace.sidebarWidth = 320
        browser.perform([.updateSpaceSettings(window.spaceID, settingsForSpace)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(ids.allSatisfy { bar.button(for: $0)?.isHiddenOrHasHiddenAncestor == false })
        XCTAssertTrue(bar.overflowButton.isHidden)
        XCTAssertTrue(bar.overflowMenuItems().isEmpty)
        XCTAssertEqual(server.count("/page/ext"), 1, "no reloads along the way")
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
