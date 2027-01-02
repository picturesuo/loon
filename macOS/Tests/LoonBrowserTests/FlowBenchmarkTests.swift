// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Darwin
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Times everyday flows in a hidden window on a synthetic library: switching between loaded tabs, opening
/// an unloaded kept tab, opening a four-page split view, a narrow sidebar with many favorites, and the
/// downloads panel. Each sample is the action plus the window's layout, on the wall clock; FlowTrace's
/// intervals and the main-thread stall watchdog run alongside. Runs only with LOON_FLOW_BENCH_OUT set,
/// and writes every sample to `flows.json` in that folder (LOON_FLOW_BENCH_ITERATIONS samples per flow,
/// 20 by default). Only the pages a flow names are ever loaded.
@MainActor
final class FlowBenchmarkTests: ShellTestCase {
    // MARK: Setup

    private var outputDirectory: URL!
    private var iterations = 20
    private var recorded: [FlowTrace.Event] = []
    private var isRecording = false
    private var measuredStart = ContinuousClock.now
    private var loadAverageAtStart = 0.0

    private func startFlow() throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_FLOW_BENCH_OUT"], !path.isEmpty else {
            throw XCTSkip("set LOON_FLOW_BENCH_OUT to a folder to time the flows")
        }
        outputDirectory = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        if let text = ProcessInfo.processInfo.environment["LOON_FLOW_BENCH_ITERATIONS"], let count = Int(text), count > 0 {
            iterations = count
        } else {
            iterations = 20
        }
        loadAverageAtStart = Self.loadAverage()
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        layout()
        recorded = []
        isRecording = false
        FlowTrace.sink = { [weak self] event in
            guard let self, self.isRecording else { return }
            self.recorded.append(event)
        }
        FlowTrace.startWatchdog()
        addTeardownBlock { @MainActor in
            FlowTrace.stopWatchdog()
            FlowTrace.sink = nil
        }
    }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    /// Wall milliseconds of `action` and the layout it leaves.
    private func measure(_ action: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try action()
        layout()
        return Self.milliseconds(clock.now - start)
    }

    /// Lets the run loop turn between samples, so what one leaves behind is not counted in the next.
    private func turn() async throws {
        try await Task.sleep(for: .milliseconds(30))
    }

    private func beginMeasuring() {
        recorded = []
        isRecording = true
        measuredStart = ContinuousClock.now
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func waitUntilLoaded(_ tab: BrowserTab) async throws {
        try await wait("a page to load", timeout: 30) { !tab.isLoading && tab.committedNavigationCount > 0 }
    }

    // MARK: The library

    struct Library {
        var kept: [NodeID] = []
        var temporary: [NodeID] = []
        var favorites: [NodeID] = []
    }

    /// In the window's space, 300 kept tabs over 20 folders with two subfolders each (five in each folder
    /// and subfolder), 40 temporary tabs, and `favorites` favorites of the profile. None is loaded.
    private func makeLibrary(favorites: Int) throws -> Library {
        let space = window.spaceID, profile = window.profileID
        var library = Library()
        var commands: [Command] = []
        func addKept(to folder: NodeID) {
            for _ in 0..<5 {
                let id = NodeID()
                let number = String(format: "%04d", library.kept.count + 1)
                commands.append(.openTab(id: id, url: server.url("/page/kept-\(number)"), title: "Kept tab \(number)",
                                         at: Location(.kept(window.profileID), parent: folder)))
                library.kept.append(id)
            }
        }
        for index in 0..<20 {
            let folder = NodeID()
            commands.append(.createFolder(id: folder, title: "Folder \(index + 1)", at: Location(.kept(window.profileID))))
            addKept(to: folder)
            for sub in 0..<2 {
                let subfolder = NodeID()
                commands.append(.createFolder(id: subfolder, title: "Folder \(index + 1).\(sub + 1)",
                                              at: Location(.kept(window.profileID), parent: folder)))
                addKept(to: subfolder)
            }
        }
        for index in 0..<40 {
            let id = NodeID()
            let number = String(format: "%02d", index + 1)
            commands.append(.openTab(id: id, url: server.url("/page/temporary-\(number)"), title: "Temporary tab \(number)",
                                     at: Location(.temporary(space))))
            library.temporary.append(id)
        }
        for index in 0..<favorites {
            let id = NodeID()
            let number = String(format: "%02d", index + 1)
            commands.append(.openTab(id: id, url: server.url("/page/favorite-\(number)"), title: "Favorite \(number)",
                                     at: Location(.favorites(profile))))
            library.favorites.append(id)
        }
        try browser.tryPerform(commands)
        XCTAssertEqual(library.kept.count, 300)
        return library
    }

    /// Selects each node in turn and waits for its page.
    private func load(_ ids: [NodeID]) async throws -> [BrowserTab] {
        var tabs: [BrowserTab] = []
        for id in ids {
            window.select(node: id)
            let tab = try XCTUnwrap(window.selectedTab)
            try await waitUntilLoaded(tab)
            tabs.append(tab)
        }
        try await turn()
        return tabs
    }

    // MARK: Flows

    func testTabSwitchWarm() async throws {
        try startFlow()
        let library = try makeLibrary(favorites: 12)
        let ids = Array(library.temporary.prefix(6))
        let tabs = try await load(ids)
        var samples: [Double] = []
        beginMeasuring()
        for index in 0..<iterations {
            let id = ids[index % ids.count]
            samples.append(measure { window.select(node: id) })
            XCTAssertTrue(window.selectedTab === tabs[index % ids.count])
            try await turn()
        }
        try write("tab_switch_warm", ["select": samples])
        for (tab, count) in zip(tabs, tabs.map(\.committedNavigationCount)) {
            XCTAssertEqual(tab.committedNavigationCount, count, "switching did not reload a page")
        }
    }

    func testTabOpenUnloaded() async throws {
        try startFlow()
        let library = try makeLibrary(favorites: 12)
        // A loaded page to come back to, so closing the measured tab selects nothing else.
        let home = library.temporary[0]
        _ = try await load([home])
        var sync: [Double] = [], total: [Double] = []
        var candidates = library.kept.makeIterator()
        beginMeasuring()
        for _ in 0..<iterations {
            var next = candidates.next()
            while let id = next, browser.liveTabs[id] != nil { next = candidates.next() }
            let id = try XCTUnwrap(next, "an unloaded kept tab is left")
            let clock = ContinuousClock()
            let start = clock.now
            window.select(node: id)
            layout()
            sync.append(Self.milliseconds(clock.now - start))
            let tab = try XCTUnwrap(window.selectedTab)
            XCTAssertEqual(tab.nodeID, id)
            let deadline = start.advanced(by: .seconds(30))
            while tab.isLoading || tab.committedNavigationCount == 0 {
                if clock.now > deadline {
                    XCTFail("timed out waiting for the kept tab to load")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            total.append(Self.milliseconds(clock.now - start))
            window.select(node: home)
            window.closeNode(id)
            XCTAssertNil(browser.liveTabs[id], "closing a kept tab unloads it")
            try await turn()
        }
        try write("tab_open_unloaded", ["sync": sync, "total": total])
    }

    func testSplitOpenFour() async throws {
        try startFlow()
        let library = try makeLibrary(favorites: 12)
        let ids = Array(library.temporary.prefix(4))
        _ = try await load(ids)
        let first = ids[0], others = Array(ids.dropFirst())
        var samples: [Double] = []
        beginMeasuring()
        for _ in 0..<iterations {
            window.select(node: first)
            XCTAssertNil(browser.state.splitViews[window.spaceID], "each sample starts without a split")
            layout()
            try await turn()
            let clock = ContinuousClock()
            let start = clock.now
            // As a background check with --split opens one: the first page with each other beside it.
            for other in others {
                window.select(node: first)
                window.openSplitView(with: other)
            }
            window.select(node: first)
            layout()
            let deadline = start.advanced(by: .seconds(10))
            while !(window.pageArea.panes.count == 4 && window.pageArea.panes.allSatisfy({ $0.shownTab != nil })) {
                if clock.now > deadline {
                    XCTFail("timed out waiting for four panes")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(1))
                layout()
            }
            samples.append(Self.milliseconds(clock.now - start))
            window.closeSplitView()
            try await turn()
        }
        try write("split_open_4", ["open": samples])
    }

    /// Each split action a person takes, timed alone: split_open_4 times three opens in one main-thread block, so
    /// its watchdog stalls add several clicks together. `<action>_stall` is the longest stall the watchdog saw from
    /// the action's start until the run loop turned after it, 0 when none passed FlowTrace's threshold.
    func testSplitActions() async throws {
        try startFlow()
        let library = try makeLibrary(favorites: 12)
        try await timeSplitActions("split_actions", Array(library.temporary.prefix(4)))
    }

    /// The same actions in a library of about 5,000 items: two spaces of 1,700 and 1,600 in another profile.
    func testSplitActionsLargeLibrary() async throws {
        try startFlow()
        let library = try ResponsivenessTests.makeLibrary(
            ResponsivenessTests.Shape(name: "large", folders: 50, tabsPerFolder: 10, temporaryTabs: 50, unrelated: 1600), in: self)
        window.show(space: library.alpha)
        layout()
        try await timeSplitActions("split_actions_large", Array(try XCTUnwrap(library.openTabs[library.alpha]).prefix(4)))
    }

    private func timeSplitActions(_ flow: String, _ ids: [NodeID]) async throws {
        _ = try await load(ids)
        var samples: [String: [Double]] = [:]
        func timeAction(_ name: String, _ action: () -> Void) async throws {
            let begin = FlowTrace.uptimeNanos
            samples[name, default: []].append(measure(action))
            try await turn()
            let stalls = recorded.filter { $0.name == "MainThreadStall" && $0.uptimeNanos >= begin }
            samples[name + "_stall", default: []].append(stalls.compactMap(\.durationNanos).map { Double($0) / 1e6 }.max() ?? 0)
        }
        beginMeasuring()
        for _ in 0..<iterations {
            window.select(node: ids[0])
            XCTAssertNil(browser.state.splitViews[window.spaceID], "each sample starts without a split")
            layout()
            try await turn()
            // Split With Open Tab, then two more pages beside it, as an Option-click on each row does.
            try await timeAction("open_two") { window.openSplitView(with: ids[1]) }
            try await timeAction("add_third") { window.openSplitView(with: ids[2]) }
            try await timeAction("add_fourth") { window.openSplitView(with: ids[3]) }
            XCTAssertEqual(window.pageArea.panes.count, 4)
            XCTAssertEqual(window.selectedNodeID, ids[3], "the added page has the keyboard")
            try await timeAction("close_focused") { window.removeFromSplitView(ids[3]) }
            let other = try XCTUnwrap(browser.state.splitViews[window.spaceID]?.members.first { $0 != window.selectedNodeID })
            try await timeAction("close_other") { window.removeFromSplitView(other) }
            XCTAssertEqual(window.pageArea.panes.count, 2)
            try await timeAction("close_split") { window.closeSplitView() }
            XCTAssertNil(browser.state.splitViews[window.spaceID])
        }
        try write(flow, samples, notes: ["nodes": browser.state.nodes.count])
    }

    private func setSidebarWidth(_ width: Double) throws {
        try browser.tryPerform([.setSidebarWidth(width)])
    }

    /// Overflow used to grow the window on divider placement and materialize the entire imported tree.
    func testOverflowingFavoritesLeaveTabsVisibleAndKeyboardCanReachTheLastTile() throws {
        let host = try XCTUnwrap(window.window)
        host.setContentSize(NSSize(width: 1280, height: 820))
        let library = try makeLibrary(favorites: 48)
        let outline = window.sidebar.outlineView
        let grid = window.sidebar.favoritesGrid
        for height: CGFloat in [820, 450] {
            host.setContentSize(NSSize(width: 1280, height: height))
            for width in [180.0, 260.0] {
                try setSidebarWidth(width)
                layout()
                window.syncWithState()
                layout()
                XCTAssertEqual(host.contentView?.bounds.height, height)
                XCTAssertGreaterThanOrEqual(outline.visibleRect.height, 3 * Theme.rowHeight)
                var realized = 0
                outline.enumerateAvailableRowViews { _, _ in realized += 1 }
                XCTAssertGreaterThan(realized, 0)
                XCTAssertLessThanOrEqual(realized, outline.rows(in: outline.visibleRect).length + 2)
            }
        }
        XCTAssertTrue(host.makeFirstResponder(grid))
        for _ in library.favorites.dropFirst() { grid.moveFocus(by: 1) }
        let last = try XCTUnwrap(grid.tiles.last)
        XCTAssertTrue(grid.visibleRect.contains(last.frame))
        XCTAssertFalse(grid.visibleRect.intersects(try XCTUnwrap(grid.tiles.first).frame))
    }

    func testSidebarManyFavoritesNarrow() async throws {
        try startFlow()
        let initialSize = window.window?.contentView?.bounds.size
        let library = try makeLibrary(favorites: 48)
        try setSidebarWidth(180)
        layout()
        let favorites = Array(library.favorites.prefix(6))
        _ = try await load(favorites)
        var reloads: [Double] = [], syncs: [Double] = [], resizes: [Double] = [], selects: [Double] = []
        beginMeasuring()
        for _ in 0..<iterations {
            reloads.append(measure { window.sidebar.reload() })
            try await turn()
        }
        for _ in 0..<iterations {
            syncs.append(measure { window.syncWithState() })
            try await turn()
        }
        for _ in 0..<iterations {
            for width in [260.0, 180.0] {
                resizes.append(try measure { try setSidebarWidth(width) })
                // Reject timings from an expanded window, which would measure hundreds of offscreen rows.
                XCTAssertEqual(window.window?.contentView?.bounds.size, initialSize)
                // As SidebarPressureTests reads it: the narrowest the sidebar column can be shown at.
                let narrowest = window.sidebarItem.minimumThickness + window.sidebarWidth - window.sidebar.view.frame.width
                XCTAssertEqual(window.sidebarWidth, max(width, narrowest), accuracy: 0.5)
                try await turn()
            }
        }
        for index in 0..<iterations {
            let id = favorites[index % favorites.count]
            selects.append(measure { window.select(node: id) })
            XCTAssertEqual(window.selectedNodeID, id)
            try await turn()
        }
        try write("sidebar_many_favorites_narrow", ["sidebar_reload": reloads, "window_sync": syncs,
                                                    "sidebar_resize": resizes, "favorite_select": selects])
    }

    func testDownloadsPanel() async throws {
        try startFlow()
        _ = try makeLibrary(favorites: 12)
        let host = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await waitUntilLoaded(host)
        let webView = try XCTUnwrap(host.webView)
        // Real downloads of small synthetic files, adopted as a page's download is.
        let downloads = 200
        for index in 0..<downloads {
            let request = URLRequest(url: server.url("/file?name=bench-\(String(format: "%03d", index)).bin"))
            // Adopted in the completion handler: WebKit asks the delegate for a destination right after it.
            let center = browser.downloads, profile = window.profileID
            webView.startDownload(using: request) { download in
                MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
            if index % 20 == 19 {
                try await wait("downloads to finish", timeout: 60) {
                    self.browser.downloads.items.count == index + 1
                        && !self.browser.downloads.items.contains { $0.state == .inProgress }
                }
            }
        }
        try await wait("downloads to finish", timeout: 60) {
            self.browser.downloads.items.filter { $0.state == .finished }.count == downloads
        }
        // Captures, as Capture Page lists them: small synthetic PNG files.
        let folder = dataDirectory.appending(path: "Captures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let png = try XCTUnwrap(BrowserWindowController.png(of: image))
        for index in 0..<20 {
            let file = folder.appending(path: "Capture \(String(format: "%02d", index + 1)).png")
            try png.write(to: file)
            browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date()))
        }
        let items = browser.downloads.items(for: window.profileID)
        XCTAssertEqual(ShelfController.items(for: window).count, downloads + 20)
        try await turn()

        var shows: [Double] = [], reloads: [Double] = [], ticks: [Double] = []
        var recentShows: [Double] = [], recentReloads: [Double] = []
        beginMeasuring()
        for _ in 0..<iterations {
            XCTAssertNotEqual(window.shelf?.isOpen, true)
            shows.append(measure { window.library.show(.downloads) })
            XCTAssertEqual(window.shelf?.isOpen, true)
            window.shelf?.close(restoringFocus: false)
            try await turn()
        }
        let shelf = window.library
        shelf.show(.media)
        XCTAssertEqual(shelf.items.filter { if case .capture = $0 { true } else { false } }.count, 20, "Media lists every capture")
        let tileReloads = shelf.view.grid.reloadDataCount
        shelf.reload()
        XCTAssertEqual(shelf.view.grid.reloadDataCount, tileReloads, "an unchanged Media keeps its tiles")
        shelf.show(.downloads)
        XCTAssertEqual(shelf.items.count, downloads, "Downloads lists every download")
        let libraryRows = shelf.view.downloads.reloadDataCount
        try await turn()
        for _ in 0..<iterations {
            reloads.append(measure { shelf.reload() })
            try await turn()
        }
        for index in 0..<iterations {
            let item = items[index % items.count]
            ticks.append(measure { window.downloadDidChange(item) })
            try await turn()
        }
        XCTAssertEqual(shelf.view.downloads.reloadDataCount, libraryRows, "unchanged lists and progress keep their rows")
        shelf.close(restoringFocus: false)

        // The recent files the pointer's rest shows: the four newest of the same 220.
        let recent = window.recentFilesList
        for _ in 0..<iterations {
            recentShows.append(measure { recent.show() })
            XCTAssertEqual(recent.view.table.numberOfRows, RecentFilesController.limit)
            recent.hide()
            try await turn()
        }
        recent.show()
        let rowReloads = recent.view.table.reloadDataCount
        for _ in 0..<iterations {
            recentReloads.append(measure { recent.reload() })
            try await turn()
        }
        XCTAssertEqual(recent.view.table.reloadDataCount, rowReloads, "an unchanged list keeps its rows")
        recent.hide()
        try write("downloads_panel", ["panel_show": shows, "panel_reload": reloads, "download_tick": ticks,
                                      "recent_show": recentShows, "recent_reload": recentReloads],
                  notes: ["downloads": downloads, "captures": 20])
    }

    /// The Library's Archived Tabs with 500 archived tabs in two spaces: opening it from History > Show
    /// Library, listing again with nothing changed (as every command does while it is open), and a search
    /// keystroke, to set beside downloads_panel's panel_show and panel_reload.
    func testArchivedTabs() async throws {
        try startFlow()
        _ = try makeLibrary(favorites: 12)
        let home = window.spaceID, other = SpaceID()
        try browser.tryPerform([.createSpace(id: other, profileID: window.profileID, name: "Elsewhere"), .selectSpace(home)])
        let archived = 500
        for batch in 0..<(archived / 50) {
            var commands: [Command] = []
            for index in (batch * 50)..<((batch + 1) * 50) {
                let id = NodeID()
                commands += [.openTab(id: id, url: server.url("/page/archived-\(index)"), title: "Archived page \(index)",
                                      at: Location(.temporary(index % 2 == 0 ? home : other))), .closeTab(id)]
            }
            try browser.tryPerform(commands)
        }
        XCTAssertEqual(browser.state.archiveEntries(in: window.profileID).count, archived)
        try await turn()

        var shows: [Double] = [], reloads: [Double] = [], searches: [Double] = []
        beginMeasuring()
        for _ in 0..<iterations {
            XCTAssertNotEqual(window.shelf?.isOpen, true)
            shows.append(measure { window.showLibrary(nil) })
            XCTAssertEqual(window.shelf?.isOpen, true)
            window.shelf?.close(restoringFocus: false)
            try await turn()
        }
        window.showLibrary(nil)
        let shelf = try XCTUnwrap(window.shelf), archive = shelf.view.archive
        XCTAssertEqual(archive.tabs.count, archived)
        let rowReloads = archive.reloadDataCount
        for _ in 0..<iterations {
            reloads.append(measure { shelf.reload() })
            try await turn()
        }
        XCTAssertEqual(archive.reloadDataCount, rowReloads, "an unchanged archive keeps its rows")
        for index in 0..<iterations {
            archive.search.stringValue = index % 2 == 0 ? "page 4" : "page"
            searches.append(measure { shelf.reload() })
            try await turn()
        }
        shelf.close(restoringFocus: false)
        try write("archived_tabs", ["library_show": shows, "library_reload": reloads, "search_keystroke": searches],
                  notes: ["archived_tabs": archived])
    }

    /// A large library as a long-kept workspace grows: 5,000 kept tabs in 250 open folders of 20, 50 temporary
    /// tabs and 12 favorites. Times a switch between two loaded temporary tabs and a full sidebar reload, the two
    /// sidebar passes that grew with the library (a launch measured them at 20 ms and 105 ms). At most 10
    /// iterations.
    func testLargeLibrarySidebar() async throws {
        try startFlow()
        iterations = min(iterations, 10)
        let space = window.spaceID, profile = window.profileID
        var commands: [Command] = []
        for folderIndex in 0..<250 {
            let folder = NodeID()
            commands.append(.createFolder(id: folder, title: "Folder \(folderIndex + 1)", at: Location(.kept(window.profileID))))
            for tab in 0..<20 {
                commands.append(.openTab(url: server.url("/page/kept-\(folderIndex)-\(tab)"), title: "Kept tab \(folderIndex)-\(tab)",
                                         at: Location(.kept(window.profileID), parent: folder)))
            }
        }
        var temporary: [NodeID] = []
        for index in 0..<50 {
            let id = NodeID()
            commands.append(.openTab(id: id, url: server.url("/page/temporary-\(index)"), title: "Temporary tab \(index + 1)",
                                     at: Location(.temporary(space))))
            temporary.append(id)
        }
        for index in 0..<12 {
            commands.append(.openTab(url: server.url("/page/favorite-\(index)"), title: "Favorite \(index + 1)", at: Location(.favorites(profile))))
        }
        try browser.tryPerform(commands)
        layout()
        let ids = Array(temporary.prefix(2))
        let tabs = try await load(ids)
        var switches: [Double] = [], reloads: [Double] = []
        let outlineReloads = window.sidebar.outlineView.reloadDataCount
        beginMeasuring()
        for index in 0..<iterations {
            switches.append(measure { window.select(node: ids[index % 2]) })
            XCTAssertTrue(window.selectedTab === tabs[index % 2])
            try await turn()
        }
        XCTAssertEqual(window.sidebar.outlineView.reloadDataCount, outlineReloads, "a switch restates its rows only")
        for _ in 0..<iterations {
            reloads.append(measure { window.sidebar.reload() })
            try await turn()
        }
        try write("large_library_sidebar", ["tab_switch": switches, "sidebar_reload": reloads],
                  notes: ["nodes": browser.state.nodes.count, "sidebar_rows": window.sidebar.outlineView.numberOfRows])
    }

    /// One store command and the redraw it leaves, as every rename, move or keep runs it, on the large library
    /// of ResponsivenessTests (two spaces of 1,700 items, 1,600 more in another profile): before the sidebar
    /// Library was opened in the iteration, and again after it was opened on Archived tabs and closed. At most 10
    /// iterations.
    func testCommandLargeLibrary() async throws {
        try startFlow()
        iterations = min(iterations, 10)
        let library = try ResponsivenessTests.makeLibrary(
            ResponsivenessTests.Shape(name: "large", folders: 50, tabsPerFolder: 10, temporaryTabs: 50, unrelated: 1600), in: self)
        window.show(space: library.alpha)
        layout()
        let tabs = Array(try XCTUnwrap(library.openTabs[library.alpha]).prefix(2))
        _ = try await load(tabs)
        var next = 0
        func activateAnother() throws {
            next += 1
            try browser.tryPerform([.activate(tabs[next % tabs.count])])
        }
        // One unmeasured command, so the first sample does not pay for what runs only once.
        try activateAnother()
        layout()
        try await turn()
        var neverOpened: [Double] = [], closed: [Double] = []
        beginMeasuring()
        for _ in 0..<iterations {
            // Each iteration starts with no Library made in the window.
            window.shelf = nil
            neverOpened.append(try measure { try activateAnother() })
            try await turn()
            window.showLibrary(nil)
            let shown = try XCTUnwrap(window.shelf)
            XCTAssertTrue(shown.isOpen && shown.section == .archived)
            shown.close(restoringFocus: false)
            try await turn()
            closed.append(try measure { try activateAnother() })
            try await turn()
        }
        try write("command_large_library", ["activate_library_never_opened": neverOpened, "activate_library_closed": closed],
                  notes: ["nodes": browser.state.nodes.count, "sidebar_rows": window.sidebar.outlineView.numberOfRows])
    }

    // MARK: Output

    /// Adds one flow's samples, its FlowTrace intervals and its main-thread stalls to `flows.json`. A file
    /// written by an earlier run (another process) is started over.
    private func write(_ flow: String, _ metrics: [String: [Double]], notes: [String: Any] = [:]) throws {
        isRecording = false
        let measuredSeconds = Self.milliseconds(ContinuousClock.now - measuredStart) / 1000
        let file = outputDirectory.appending(path: "flows.json")
        var report: [String: Any] = [:]
        if let data = try? Data(contentsOf: file), let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (existing["meta"] as? [String: Any])?["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier) {
            report = existing
        }
        if report["meta"] == nil { report["meta"] = meta() }
        var flows = report["flows"] as? [String: Any] ?? [:]
        var entry: [String: Any] = [:]
        for (metric, samples) in metrics { entry[metric] = ["unit": "ms", "samples": samples] }
        var intervals: [String: [Double]] = [:]
        for event in recorded where event.kind == .end {
            guard let duration = event.durationNanos else { continue }
            intervals[event.name, default: []].append(Double(duration) / 1e6)
        }
        entry["intervals"] = intervals.mapValues { ["count": $0.count, "samples_ms": $0] }
        entry["stalls_ms"] = recorded.filter { $0.name == "MainThreadStall" }.compactMap(\.durationNanos).map { Double($0) / 1e6 }
        entry["measured_wall_s"] = measuredSeconds
        entry["iterations"] = iterations
        entry["load_average_start"] = loadAverageAtStart
        for (key, value) in notes { entry[key] = value }
        flows[flow] = entry
        report["flows"] = flows
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
        let line = metrics.keys.sorted().map { key -> String in
            let sorted = metrics[key]!.sorted()
            return String(format: "%@ median %.2f ms", key, sorted.isEmpty ? -1 : sorted[sorted.count / 2])
        }.joined(separator: ", ")
        FileHandle.standardError.write(Data("flow \(flow): \(line)\n".utf8))
    }

    private func meta() -> [String: Any] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let formatter = ISO8601DateFormatter()
        return [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "git_head": Self.run("/usr/bin/git", ["-C", root.path(percentEncoded: false), "rev-parse", "HEAD"]) ?? "unknown",
            "git_dirty": !(Self.run("/usr/bin/git", ["-C", root.path(percentEncoded: false), "status", "--porcelain"]) ?? "").isEmpty,
            "date": formatter.string(from: Date()),
            "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "hw_model": Self.sysctlString("hw.model") ?? "unknown",
            "cpu_count": ProcessInfo.processInfo.activeProcessorCount,
            "build_configuration": Self.buildConfiguration,
            "iterations": iterations,
            "load_average_start": loadAverageAtStart,
        ]
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func loadAverage() -> Double {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) > 0 ? loads[0] : -1
    }

    #if DEBUG
    private static let buildConfiguration = "debug"
    #else
    private static let buildConfiguration = "release"
    #endif
}
