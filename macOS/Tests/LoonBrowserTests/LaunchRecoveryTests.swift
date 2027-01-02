// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import XCTest
@testable import LoonBrowser

/// Safe mode after launches that never settled (`LaunchRecovery`). The intent: when Loon crashes twice in a row
/// while it restores the last session, the next launch opens with its rows but no page loaded until clicked and no
/// extension started, so the person can close the tab or turn off the extension that caused it instead of being
/// locked out; Shift held at launch does the same, and once a launch settles the next one restores as before.
/// Each test stages the earlier launches only through the marker file in the library folder, then launches the way
/// `AppDelegate.openLibrary` does, with hidden windows.
@MainActor
final class LaunchRecoveryTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }

    private struct Library {
        var weather: NodeID
        var recipes: NodeID
        var notes: NodeID
        var messenger: ExtensionID
        var all: [NodeID] { [weather, recipes, notes] }
    }

    /// Page creations seen since the last launch, by node.
    private var created: [NodeID] = []
    private var watched: [NodeID] = []

    override func tearDown() async throws {
        FlowTrace.sink = nil
        // A restore still running when the browser is released would report to it (see `quit()`).
        for restore in browser?.extensionRestores.values ?? [:].values { await restore.value }
        try await super.tearDown()
    }

    private var marker: URL { dataDirectory.appending(path: LaunchRecovery.markerName) }
    private var host: ExtensionHost { window.context.profile.extensions! }

    /// Three loaded tabs, Weather and Recipes in a split with Recipes focused, and the messenger extension turned on.
    private func makeLibrary() async throws -> Library {
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        let messenger = try await host.install(from: ExtensionIntegrationTests.fixtures.appending(path: "messenger", directoryHint: .isDirectory))
        try await host.setPermission("storage", .grant(), for: messenger.id)
        try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: messenger.id)
        try await host.enable(messenger.id)
        XCTAssertEqual(host.installedExtension(messenger.id)?.isLoaded, true)
        let weather = try await openTab("/page/Weather", title: "Page Weather").nodeID
        let recipes = try await openTab("/page/Recipes", title: "Page Recipes").nodeID
        let notes = try await openTab("/page/Notes", title: "Page Notes").nodeID
        window.select(node: weather)
        window.openSplitView(with: recipes)
        window.select(node: recipes)
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members, [weather, recipes])
        browser.flushSessionSaves()
        return Library(weather: weather, recipes: recipes, notes: notes, messenger: messenger.id)
    }

    /// What two launches in a row that crashed while restoring leave in the library folder.
    private func plantMarker(unsettledLaunches: Int) throws {
        try Data(#"{"unsettledLaunches":\#(unsettledLaunches)}"#.utf8).write(to: marker)
    }

    private func markedLaunches() throws -> Int? {
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return nil }
        return try JSONDecoder().decode(LaunchRecovery.Marker.self, from: Data(contentsOf: marker)).unsettledLaunches
    }

    /// Quits cleanly and launches again on the same library as `AppDelegate.openLibrary` does, recording which pages
    /// are created from then on.
    @discardableResult
    private func launch(shiftHeld: Bool = false, settleDelay: Duration = .seconds(600), watching ids: [NodeID]) async throws -> LaunchRecovery {
        try await quit()
        try openBrowser()
        created = []
        watched = ids
        FlowTrace.sink = { [weak self] event in
            guard let self, event.name == "WebViewCreate", event.kind == .end else { return }
            for id in self.watched where !self.created.contains(id) && self.browser.liveTabs[id]?.webView != nil {
                self.created.append(id)
            }
        }
        let recovery = LaunchRecovery(directory: dataDirectory, shiftHeld: shiftHeld, settleDelay: settleDelay)
        window = browser.openLaunchWindow(urls: [], recovery: recovery)
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        return recovery
    }

    /// Quits as the app does. A restore still joining its extensions' loads would outlive the released browser it
    /// reports to, which the app never releases, so the quit waits for it.
    private func quit() async throws {
        for restore in browser.extensionRestores.values { await restore.value }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        checkFinishedDownloadsWereRecorded()
        browser.shutDown()
    }

    /// Lets the main queue run `count` turns: a staged restore creates one page per turn.
    private func turnMainQueue(_ count: Int = 6) async {
        for _ in 0..<count {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }

    private func waitForPages(_ ids: [NodeID]) async throws {
        try await wait("pages created and loaded", timeout: 30) {
            ids.allSatisfy { id in
                guard let tab = self.browser.liveTabs[id], tab.hasPageView else { return false }
                return !tab.isLoading && tab.committedNavigationCount > 0
            }
        }
    }

    private func assertRestoredAsUsual(_ library: Library, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitForPages([library.weather, library.recipes])
        await browser.extensionRestores[window.profileID]?.value
        XCTAssertEqual(host.installedExtension(library.messenger)?.isLoaded, true, "the extension runs", file: file, line: line)
        XCTAssertNil(window.sidebar.safeModeNotice.text, "no safe-mode notice", file: file, line: line)
    }

    /// Clicks a half of the split row, as the person does, also when it is the selected one.
    private func clickSplitHalf(_ id: NodeID) throws {
        let sidebar = window.sidebar
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let half = try XCTUnwrap(sidebar.nodeCell(of: id))
        sidebar.outlineView.clickedPointForTesting = sidebar.outlineView.convert(NSPoint(x: half.bounds.midX, y: half.bounds.midY), from: half)
        sidebar.outlineView.clickedRowForTesting = sidebar.row(of: id)
        defer {
            sidebar.outlineView.clickedPointForTesting = nil
            sidebar.outlineView.clickedRowForTesting = nil
        }
        sidebar.outlineClicked()
    }

    // MARK: Safe mode

    func testTwoUnsettledLaunchesInARowOpenWithRowsButNoPageAndNoExtension() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        let recovery = try await launch(watching: library.all)
        await turnMainQueue()

        XCTAssertEqual(recovery.reason, .unsettledLaunches(2))
        let rows = window.sidebar.rowStates()
        for id in library.all { XCTAssertTrue(rows.contains { $0.id == id }, "every tab keeps its row") }
        XCTAssertEqual(rows.first { $0.isSelected }?.id, library.recipes, "the remembered tab is still the selected row")
        XCTAssertEqual(window.shownSplit?.members, [library.weather, library.recipes], "the split shows its panes")
        XCTAssertEqual(created, [], "no page is created")
        XCTAssertTrue(library.all.allSatisfy { browser.liveTabs[$0]?.webView == nil })

        XCTAssertNil(browser.extensionRestores[window.profileID], "the extension restore never starts")
        let messenger = try XCTUnwrap(host.installedExtension(library.messenger))
        XCTAssertFalse(messenger.isLoaded, "the extension is not running")
        XCTAssertTrue(messenger.isEnabled, "and is still turned on")

        let notice = window.sidebar.safeModeNotice
        XCTAssertEqual(notice.text?.hasPrefix("Loon quit unexpectedly twice in a row while reopening."), true, notice.text ?? "hidden")
        XCTAssertEqual(notice.continueButton.title, "Continue Normally")
        XCTAssertEqual(try markedLaunches(), 3, "this launch counts itself too, until it settles")
    }

    func testOneUnsettledLaunchRestoresAsUsual() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 1)
        let recovery = try await launch(watching: library.all)
        XCTAssertNil(recovery.reason)
        try await assertRestoredAsUsual(library)
        XCTAssertEqual(try markedLaunches(), 2)
    }

    func testShiftHeldAtLaunchOpensInSafeMode() async throws {
        let library = try await makeLibrary()
        let recovery = try await launch(shiftHeld: true, watching: library.all)
        await turnMainQueue()
        XCTAssertEqual(recovery.reason, .shiftHeld)
        XCTAssertEqual(created, [])
        XCTAssertNil(browser.extensionRestores[window.profileID])
        XCTAssertEqual(host.installedExtension(library.messenger)?.isLoaded, false)
        XCTAssertEqual(window.sidebar.safeModeNotice.text?.hasPrefix("Shift was held as Loon opened."), true)
    }

    func testAClickLoadsOnlyThePageClicked() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: library.all)
        await turnMainQueue()

        // The selected row: AppKit sends no selection change for it, so the outline's click action loads it.
        try clickSplitHalf(library.recipes)
        try await waitForPages([library.recipes])
        await turnMainQueue()
        XCTAssertEqual(created, [library.recipes], "the other half of the split waits for its own click")
        XCTAssertNotNil(window.focusedPane.shownTab?.webView?.superview, "the clicked page shows in its pane")

        window.removeFromSplitView(library.recipes)
        await turnMainQueue()
        XCTAssertEqual(window.selectedNodeID, library.weather, "the other half takes the place of the page taken out")
        XCTAssertEqual(created, [library.recipes], "and still waits for its own click")

        clickRow(of: library.notes)
        try await waitForPages([library.notes])
        // A redraw after any change leaves the held pages as they are.
        window.syncWithState()
        await turnMainQueue()
        XCTAssertEqual(created, [library.recipes, library.notes])
        XCTAssertNil(browser.extensionRestores[window.profileID], "a page loaded by a click starts no extension")

        let behind = try XCTUnwrap(window.newTab(url: server.url("/page/behind"), activate: false))
        XCTAssertFalse(behind.hasPageView, "a link opened behind waits for its own click")
    }

    /// A Chromium profile's restored pages wait for their clicks the same way, so a Chromium page that crashes Loon
    /// while it is restored can be closed before Chromium loads it.
    func testAChromiumProfilesPagesWaitForTheirClicksToo() async throws {
        ChromiumShutdown.registerOnce()
        // scripts/test.sh assembles the runtime the test process loads Chromium from.
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        let profile = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(profile.rawValue)
        let first = try await openTab("/page/First", title: "Page First")
        let second = try await openTab("/page/Second", title: "Page Second")
        XCTAssertEqual([first.engine, second.engine], [.chromium, .chromium])
        browser.flushSessionSaves()
        let (firstLoads, secondLoads) = (server.count("/page/First"), server.count("/page/Second"))

        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: [])
        await turnMainQueue()
        XCTAssertEqual(window.profileID, profile)
        XCTAssertEqual(window.selectedNodeID, second.nodeID, "the remembered tab is still the selected row")
        XCTAssertNotNil(window.sidebar.safeModeNotice.text)
        XCTAssertFalse(browser.liveTabs[second.nodeID]?.hasPageView ?? false, "the selected Chromium page is not created")

        clickRow(of: first.nodeID)
        try await waitForPages([first.nodeID])
        XCTAssertEqual(browser.liveTabs[first.nodeID]?.engine, .chromium)
        XCTAssertEqual(server.count("/page/First"), firstLoads + 1, "the page clicked loads")
        XCTAssertFalse(browser.liveTabs[second.nodeID]?.hasPageView ?? false, "the page not clicked still waits")
        XCTAssertEqual(server.count("/page/Second"), secondLoads, "and was never requested")
    }

    /// A Chromium profile's extensions wait for Continue Normally too, though Chromium starts the extensions on its own
    /// list with the engine (the Chromium extensions brief, following safe mode's rule for WebKit's).
    func testAChromiumProfilesExtensionsWaitForContinueNormally() async throws {
        ChromiumShutdown.registerOnce()
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        let profile = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(profile.rawValue)
        let store = try XCTUnwrap(window.context.profile.chromiumExtensions)
        let marker = try await store.install(from: ExtensionIntegrationTests.fixtures.appending(path: "marker", directoryHint: .isDirectory))
        try await store.setHostAccess("http://127.0.0.1/*", .grant(), for: marker.id)
        try await store.enable(marker.id)
        let key = "marker_\(try XCTUnwrap(store.chromiumID(marker.id)))"
        func marks(_ tab: BrowserTab) async throws -> [String: String] {
            let json = try await XCTUnwrap(tab.pageView).runScript("return JSON.stringify(document.documentElement.dataset)", arguments: [:]) as? String
            return (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8)) as? [String: String]) ?? [:]
        }
        let page = try await openTab("/page/ext", title: "Page ext")
        try await waitAsync("the marker runs") { (try? await marks(page))?[key] == "1" }
        browser.flushSessionSaves()

        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: [])
        await turnMainQueue()
        XCTAssertEqual(window.profileID, profile)
        XCTAssertNil(browser.extensionRestores[profile], "the extension restore never starts")
        let held = try XCTUnwrap(window.context.profile.chromiumExtensions)
        XCTAssertEqual(held.installedExtension(marker.id)?.isEnabled, true, "Loon's list keeps it on")
        XCTAssertEqual(held.installedExtension(marker.id)?.isLoaded, false)

        // A click creates the page, which starts Chromium, and Chromium starts the extension with it. Safe mode
        // turns it off in Chromium before the page loads, so even this first load runs without it.
        // It is the selected row, for which AppKit sends no selection change, so the outline's click action loads it.
        XCTAssertEqual(window.selectedNodeID, page.nodeID)
        let outline = window.sidebar.outlineView
        outline.clickedRowForTesting = window.sidebar.row(of: page.nodeID)
        window.sidebar.outlineClicked()
        outline.clickedRowForTesting = nil
        try await waitForPages([page.nodeID])
        let tab = try XCTUnwrap(browser.liveTabs[page.nodeID])
        // Chromium starts, then the hidden extensions page turns the extension off, before this load.
        try await wait("the first load in safe mode", timeout: 30) { !tab.isLoading && tab.committedNavigationCount > 0 && tab.title == "Page ext" }
        let manager = try XCTUnwrap(window.context.profile.chromiumExtensionManager)
        let listed = try await manager.loadedExtensions().first { $0.id == held.chromiumID(marker.id) }
        XCTAssertEqual(listed?.isEnabled, false, "Chromium lists it off")
        let heldMarks = try await marks(tab)
        XCTAssertNil(heldMarks[key], "the first page in safe mode loads without it")

        window.sidebar.safeModeNotice.continueButton.performClick(nil)
        await browser.extensionRestores[profile]?.value
        XCTAssertEqual(held.installedExtension(marker.id)?.isLoaded, true)
        tab.reload()
        try await waitForLoad(tab, title: "Page ext")
        try await waitAsync("the marker runs again") { (try? await marks(tab))?[key] == "1" }
    }

    func testTheTabAndTheExtensionCanBeTurnedOffBeforeContinuing() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: library.all)
        await turnMainQueue()
        XCTAssertEqual(host.installedExtension(library.messenger)?.isLoaded, false)
        let settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        await settings.refreshTask?.value
        let row = try XCTUnwrap(settings.rows.first { $0.id == library.messenger })
        XCTAssertEqual(row.detailLabel?.stringValue, "On, waiting for Continue Normally", "not listed as failed to start")
        await settings.setEnabled(false, for: library.messenger)
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(host.installedExtension(library.messenger)?.isEnabled, false)
        // The tab the launch was restoring closes without its page ever being created.
        window.closeNode(library.recipes)
        XCTAssertFalse(window.sidebar.rowStates().contains { $0.id == library.recipes })
        XCTAssertEqual(window.selectedNodeID, library.weather, "the other half of the split takes its place")
        await turnMainQueue()
        XCTAssertEqual(created, [], "and waits for its own click: it may be the page at fault")
        // ⌘W on chosen rows hands the selection on the same way.
        window.closeChosen([library.weather])
        XCTAssertEqual(window.selectedNodeID, library.notes)
        await turnMainQueue()
        XCTAssertEqual(created, [], "the tab after the closed rows waits for its own click")

        window.sidebar.safeModeNotice.continueButton.performClick(nil)
        await browser.extensionRestores[window.profileID]?.value
        XCTAssertNotNil(browser.extensionRestores[window.profileID], "Continue Normally ran the restore")
        XCTAssertEqual(host.installedExtension(library.messenger)?.isLoaded, false, "the extension turned off stays off")
        XCTAssertFalse(created.contains(library.recipes))
        SettingsWindowController.forget(browser)
        settings.window?.close()
        await settings.refreshTask?.value
    }

    func testContinueNormallyRestoresThePagesAndTheExtensions() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: library.all)
        await turnMainQueue()
        XCTAssertEqual(created, [])

        window.sidebar.safeModeNotice.continueButton.performClick(nil)
        try await assertRestoredAsUsual(library)
        XCTAssertEqual(created, [library.recipes, library.weather], "the split's pages, the focused one first")
        XCTAssertTrue(window.pageArea.panes.allSatisfy { $0.shownTab?.webView?.superview != nil }, "every pane hosts its page")
        XCTAssertEqual(host.installedExtension(library.messenger)?.isEnabled, true)
        // Not locked out again: a crash in what Continue Normally restored brings safe mode back next time.
        XCTAssertEqual(try markedLaunches(), LaunchRecovery.threshold)
    }

    /// With Easel hidden, restoring the adjacent tab in safe mode must still wait for a click to load it.
    func testRestoringAHiddenEaselLeavesThePageBesideItWaiting() async throws {
        let library = try await makeLibrary()
        window.toggleKeep(library.notes)
        browser.testsLegacyCanvas = true
        window.newEasel(nil)
        let easel = try XCTUnwrap(window.selectedEaselID, "the new easel, below the kept tab, is selected")
        browser.flushSessionSaves()
        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: library.all)
        await turnMainQueue()
        XCTAssertNotEqual(window.selectedNodeID, easel)
        XCTAssertTrue(library.all.contains(try XCTUnwrap(window.selectedNodeID)))
        await turnMainQueue()
        XCTAssertEqual(created, [], "and waits for its own click")
    }

    // MARK: Settling

    /// A page a click creates in safe mode may be the one that crashed the launches before, so a crash before it has
    /// stayed up as long as a launch must brings safe mode back at the next launch, even after this launch settled.
    func testAPageAClickCreatesInSafeModeWritesTheMarkerAgain() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        try await launch(settleDelay: .milliseconds(300), watching: library.all)
        try await wait("the safe-mode launch to settle") { (try? self.markedLaunches()) == .some(nil) }

        clickRow(of: library.notes)
        XCTAssertEqual(browser.liveTabs[library.notes]?.hasPageView, true, "the click created the page")
        XCTAssertEqual(try markedLaunches(), LaunchRecovery.threshold, "a crash now brings safe mode back")
        try await wait("the marker to clear once the page has stayed up") { (try? self.markedLaunches()) == .some(nil) }
    }

    func testARunThatSettlesOrQuitsCleanlyClearsTheMarker() async throws {
        let library = try await makeLibrary()
        try await launch(settleDelay: .milliseconds(300), watching: library.all)
        XCTAssertEqual(try markedLaunches(), 1, "the launch marks itself before it restores")
        try await wait("the marker to clear once the window has settled") { (try? self.markedLaunches()) == .some(nil) }

        try await launch(watching: library.all)
        XCTAssertEqual(try markedLaunches(), 1)
        try await waitForPages([library.weather, library.recipes])
        try await quit()
        XCTAssertNil(try markedLaunches(), "a clean quit clears it at once")
        // Quit already: teardown has nothing left to close.
        browser = nil
        window = nil
    }

    func testTheLaunchAfterASettledSafeModeLaunchRestoresAsUsual() async throws {
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        let safe = try await launch(settleDelay: .milliseconds(300), watching: library.all)
        XCTAssertNotNil(safe.reason)
        try await wait("the safe-mode launch to settle") { (try? self.markedLaunches()) == .some(nil) }
        XCTAssertEqual(created, [])

        let next = try await launch(watching: library.all)
        XCTAssertNil(next.reason)
        try await assertRestoredAsUsual(library)
        XCTAssertEqual(host.installedExtension(library.messenger)?.isEnabled, true)
    }

    // MARK: Screens

    /// With LOON_TEST_ARTIFACTS set: the window in safe mode (light and dark) and after Continue Normally.
    func testScreensOfSafeMode() async throws {
        guard artifactsDirectory() != nil else { throw XCTSkip("set LOON_TEST_ARTIFACTS to write the screens") }
        let library = try await makeLibrary()
        try plantMarker(unsettledLaunches: 2)
        try await launch(watching: library.all)
        window.window?.setContentSize(NSSize(width: 1100, height: 700))
        await turnMainQueue()
        try await saveScreenshot("safe-mode-light", appearance: .aqua)
        try await saveScreenshot("safe-mode-dark", appearance: .darkAqua)
        window.sidebar.safeModeNotice.continueButton.performClick(nil)
        try await assertRestoredAsUsual(library)
        try await Task.sleep(for: .milliseconds(500))
        try await saveScreenshot("safe-mode-continued-light", appearance: .aqua)
    }
}
