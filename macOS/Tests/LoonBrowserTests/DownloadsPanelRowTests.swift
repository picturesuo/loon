// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import WebKit
import XCTest
@testable import LoonBrowser

/// The recent files: up to four of this session's downloads and page captures, newest first, rising from the strip
/// inside the sidebar while the pointer rests on the File Library button. Its rows update in place: whatever they
/// show after a download starts, moves on, finishes, is cancelled or fails, a file goes missing, or a capture
/// comes or goes, must be what a full reload of the list shows, with the selection kept on the same item. Hidden
/// window; the downloads are real ones of small synthetic files, whose later states the tests set as the download
/// center would.
@MainActor
final class DownloadsPanelRowTests: ShellTestCase {
    var recent: RecentFilesController { window.recentFilesList }
    var center: DownloadCenter { browser.downloads }
    private var captureFolder: URL!
    private var png: Data!
    private var nextCapture = 0

    override func tearDown() async throws {
        RecentFilesController.pointerOverride = nil
        ShelfController.reduceMotionOverride = nil
        try await super.tearDown()
    }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    override func setUp() async throws {
        try await super.setUp()
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        captureFolder = dataDirectory.appending(path: "Captures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: captureFolder, withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        png = try XCTUnwrap(BrowserWindowController.png(of: image))
    }

    /// `count` finished downloads of small files, adopted as a page's download is.
    private func startDownloads(_ count: Int) async throws {
        let host = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await wait("the host page", timeout: 30) { !host.isLoading && host.committedNavigationCount > 0 }
        let webView = try XCTUnwrap(host.webView)
        let center = self.center, profile = window.profileID
        for index in 0..<count {
            let request = URLRequest(url: server.url("/file?name=row-\(index).bin"))
            webView.startDownload(using: request) { download in
                MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
        }
        try await wait("downloads to finish", timeout: 60) {
            center.items.count == count && center.items.allSatisfy { $0.state == .finished }
        }
        for item in center.items { savedFiles[item.id] = item.destination }
    }

    private func addCapture() throws {
        nextCapture += 1
        let file = captureFolder.appending(path: "Capture \(nextCapture).png")
        try png.write(to: file)
        browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date()))
        // As Capture Page does once the file is written.
        window.shelf?.reload()
        window.recentFiles?.reload()
    }

    /// The center reports a change of one item, as it does for progress and the end of a download.
    private func change(_ item: DownloadCenter.Item, _ update: (DownloadCenter.Item) -> Void) {
        update(item)
        center.onChange?(item)
    }

    /// The file each download saved, so a test can put it back in the finished phase.
    private var savedFiles: [UUID: URL] = [:]

    private func writing(_ item: DownloadCenter.Item, progress: Double) {
        item.core.phase = .writing(partial: captureFolder.appending(path: ".\(item.filename).loondownload"))
        item.core.progress = progress
    }

    private func finished(_ item: DownloadCenter.Item) {
        item.core.phase = .finished(savedFiles[item.id]!)
        item.core.progress = 1
        item.core.endedAt = Date()
    }

    private func ended(_ item: DownloadCenter.Item, _ phase: DownloadPhase) {
        item.core.phase = phase
        item.core.endedAt = Date()
    }

    /// Fails when the rows differ from what a full reload of the list shows, or the selection moved to another item.
    private func assertMatchesAFullReload(_ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        guard recent.isOpen else { return }
        layout()
        let shown = recent.rowStates(), selected = recent.selectedItem?.id
        let newest = Array(ShelfController.items(for: window).prefix(RecentFilesController.limit))
        XCTAssertEqual(shown.map(\.id), newest.map(\.id) as [UUID?], "\(what()): the rows are the four newest files in order",
                       file: file, line: line)
        // The reference: every row built again, with the same rows selected (reloadData alone drops them here).
        let table = recent.view.table, selection = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(selection, byExtendingSelection: false)
        layout()
        // A relative time ("2 minutes ago") moves on by itself; a row restates it when it is configured again.
        func timeless(_ rows: [ShelfController.RowState]) -> [ShelfController.RowState] {
            rows.map { row in
                var row = row
                if row.status == "Just now" || row.status.hasSuffix(" ago") { row.status = "(when)" }
                return row
            }
        }
        let reloaded = timeless(recent.rowStates())
        let drawn = timeless(shown)
        if drawn != reloaded {
            var lines = ["\(what()): rows differ from a full reload"]
            if drawn.count != reloaded.count { lines.append("count \(drawn.count) vs \(reloaded.count)") }
            for (a, b) in zip(drawn, reloaded) where a != b { lines.append("\(a)\n vs \(b)") }
            XCTFail(lines.joined(separator: "\n"), file: file, line: line)
        }
        XCTAssertEqual(recent.selectedItem?.id, selected, "\(what()): the selection stays on its item", file: file, line: line)
    }

    // MARK: Characterization

    func testEachEventDrawsWhatAFullReloadDraws() async throws {
        try await startDownloads(3)
        try addCapture()
        recent.show()
        XCTAssertTrue(recent.isOpen)
        assertMatchesAFullReload("showing the list")
        let items = center.items
        change(items[0]) { self.writing($0, progress: 0.25) }
        assertMatchesAFullReload("a download in progress")
        change(items[0]) { $0.core.progress = 0.75 }
        assertMatchesAFullReload("a progress tick")
        change(items[0]) { self.finished($0) }
        assertMatchesAFullReload("a download finished")
        change(items[1]) { self.ended($0, .cancelled) }
        assertMatchesAFullReload("a download cancelled")
        change(items[2]) { self.ended($0, .failed("The server went away")) }
        assertMatchesAFullReload("a download failed")
        try FileManager.default.removeItem(at: try XCTUnwrap(browser.captures.first).file)
        recent.reload()
        assertMatchesAFullReload("a file moved away")
        recent.view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let selected = recent.selectedItem?.id
        try addCapture()
        XCTAssertEqual(recent.selectedItem?.id, selected)
        assertMatchesAFullReload("a capture added above the selection")
        browser.captures.removeFirst()
        recent.reload()
        assertMatchesAFullReload("a capture removed")
    }

    // MARK: Random journeys

    func testRandomEventsDrawWhatAFullReloadDraws() async throws {
        try await startDownloads(6)
        let seeds = journeySeedCount(of: 30, variable: "LOON_SHELF_SEEDS")
        for seed in 0..<seeds {
            var random = SplitMix64(seed: UInt64(seed) &* 104_729 &+ 11)
            for step in 0..<60 {
                let what = try takeRandomStep(&random)
                assertMatchesAFullReload("seed \(seed) step \(step) (\(what))")
            }
        }
    }

    private func takeRandomStep(_ random: inout SplitMix64) throws -> String {
        let items = center.items
        switch random.next(10) {
        case 0:
            try addCapture()
            return "capture added"
        case 1:
            guard let item = random.pick(items) else { return "no download" }
            change(item) { self.writing($0, progress: Double(random.next(100)) / 100) }
            return "progress \(item.filename)"
        case 2:
            guard let item = random.pick(items) else { return "no download" }
            change(item) { self.finished($0) }
            return "finished \(item.filename)"
        case 3:
            guard let item = random.pick(items) else { return "no download" }
            change(item) { self.ended($0, .cancelled) }
            return "cancelled \(item.filename)"
        case 4:
            guard let item = random.pick(items) else { return "no download" }
            change(item) { self.ended($0, .failed("Failed \(random.next(3))")) }
            return "failed \(item.filename)"
        case 5:
            guard let capture = random.pick(browser.captures) else { return "no capture" }
            try? FileManager.default.removeItem(at: capture.file)
            recent.reload()
            return "file moved \(capture.file.lastPathComponent)"
        case 6:
            guard !browser.captures.isEmpty else { return "no capture" }
            let removed = browser.captures.remove(at: random.next(browser.captures.count))
            recent.reload()
            return "capture removed \(removed.file.lastPathComponent)"
        case 7:
            if recent.isOpen { recent.hide() } else { recent.show() }
            return recent.isOpen ? "list shown" : "list hidden"
        case 8:
            guard recent.isOpen, recent.view.table.numberOfRows > 0 else { return "nothing to select" }
            recent.view.table.selectRowIndexes(IndexSet(integer: random.next(recent.view.table.numberOfRows)),
                                               byExtendingSelection: false)
            return "row selected"
        default:
            window.syncWithState()
            return "window redrawn"
        }
    }

    // MARK: Counts

    func testAProgressTickAndAnUnchangedReloadKeepTheRows() async throws {
        try await startDownloads(3)
        try addCapture()
        recent.show()
        layout()
        let table = recent.view.table
        let before = table.reloadDataCount
        change(center.items[0]) { self.writing($0, progress: 0.4) }
        recent.reload()
        window.syncWithState()
        layout()
        XCTAssertEqual(table.reloadDataCount, before, "a tick and a reload with the same items keep the rows")
        assertMatchesAFullReload("after the tick and the reloads")
    }

    // MARK: Showing and hiding

    /// The approved design: resting the pointer 0.3 s on the File Library button shows the recent files, which stay
    /// while the pointer is on the button or the list and go once it leaves both; a click opens the Library instead.
    func testRestingOnTheButtonShowsTheListUntilThePointerLeavesBoth() async throws {
        try await startDownloads(1)
        let nsWindow = try XCTUnwrap(window.window)
        let button = window.sidebar.spaceBar.trayButton
        var pointer = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        RecentFilesController.pointerOverride = { _ in pointer }
        XCTAssertEqual(RecentFilesController.dwell, 0.3)
        let entered = Date()
        button.onHover?(true)
        XCTAssertFalse(window.recentFiles?.isOpen == true, "not before the pointer has rested")
        try await wait("the list shows after the rest", timeout: 3) { self.window.recentFiles?.isOpen == true }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(entered), 0.3)
        layout()
        // Across onto the list: the button's exit keeps it, as the pointer is on the list.
        let list = recent.view, rows = list.surface
        pointer = rows.convert(NSPoint(x: rows.bounds.midX, y: rows.bounds.midY), to: nil)
        button.onHover?(false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(recent.isOpen, "the list stays while the pointer is on it")
        // Off both: it goes.
        pointer = NSPoint(x: nsWindow.contentView!.bounds.maxX - 20, y: nsWindow.contentView!.bounds.midY)
        list.mouseExited(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: pointer, modifierFlags: [], timestamp: 0,
                                                                 windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                                 clickCount: 0, pressure: 0)))
        try await wait("the list goes once the pointer leaves both", timeout: 3) { !self.recent.isOpen }

        // A pass over the button shorter than the rest shows nothing.
        pointer = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        button.onHover?(true)
        try await Task.sleep(for: .milliseconds(100))
        pointer = NSPoint(x: nsWindow.contentView!.bounds.maxX - 20, y: nsWindow.contentView!.bounds.midY)
        button.onHover?(false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(recent.isOpen, "a passing pointer does not show the list")

        // A click opens the Library, and the list makes way for it.
        recent.show()
        button.performClick(nil)
        XCTAssertFalse(recent.isOpen)
        XCTAssertEqual(window.shelf?.isOpen, true, "a click opens the Library")
        button.onHover?(true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(recent.isOpen, "no list over an open Library")
    }

    /// The plan's library hover, as Arc's: the rows reach both sidebar edges down to the pill's top, over the lower
    /// tabs, with no heading or Show all; in the strip the View Library pill stands where the spaces were, 4 pt
    /// after the File Library button, with ⌥⌘L's keys. Nothing shows while the sidebar is hidden.
    func testTheListRisesFromTheStripInsideTheSidebar() async throws {
        try await startDownloads(2)
        for width in [180.0, 250, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            recent.show()
            layout()
            let rows = recent.view.surface
            let list = rows.convert(rows.bounds, to: nil)
            let bar = window.sidebar.spaceBar
            let sidebar = window.sidebar.view.convert(window.sidebar.view.bounds, to: nil)
            let strip = bar.convert(bar.bounds, to: nil)
            XCTAssertEqual(list.minX, sidebar.minX, accuracy: 0.5, "at \(width) pt")
            XCTAssertEqual(list.maxX, sidebar.maxX, accuracy: 0.5, "at \(width) pt")
            let trayFrame = bar.trayButton.convert(bar.trayButton.bounds, to: nil)
            XCTAssertEqual(list.minY, trayFrame.midY + 14, accuracy: 0.5, "down to the pill's top at \(width) pt")
            XCTAssertLessThan(list.minY, strip.maxY, "lower than the strip's top, as Arc's at \(width) pt")
            XCTAssertFalse(recent.view.subviews.contains { ($0 as? NSTextField)?.stringValue == "Recent files" }, "no heading")
            let pill = recent.view.libraryPill
            let pillFrame = pill.convert(pill.bounds, to: nil), tray = bar.trayButton.convert(bar.trayButton.bounds, to: nil)
            XCTAssertEqual(pillFrame.minX, tray.maxX + 4, accuracy: 0.5, "the pill follows the File Library button at \(width) pt")
            XCTAssertEqual(pillFrame.midY, tray.midY, accuracy: 0.5, "in the strip at \(width) pt")
            XCTAssertLessThanOrEqual(pillFrame.maxX, bar.createButton.convert(bar.createButton.bounds, to: nil).minX - 4 + 0.5,
                                     "clear of + at \(width) pt")
            XCTAssertTrue(bar.chipStrip.isHidden, "the pill stands where the spaces were at \(width) pt")
            XCTAssertEqual(pill.label.stringValue, "View Library")
            if width >= 250 {
                XCTAssertGreaterThanOrEqual(pill.label.frame.width, pill.label.intrinsicContentSize.width - 0.5,
                                            "the whole label shows at \(width) pt")
            }
            if width >= 250 { XCTAssertEqual(pill.shownKeys, ["⌥", "⌘", "L"], "with room the keys show at \(width) pt") }
            XCTAssertEqual(window.sidebar.view.frame.width, [180: 180, 250: 242, 320: 312][width], "the pill never widens the sidebar")
            let middle = rows.convert(NSPoint(x: rows.bounds.midX, y: rows.bounds.midY), to: nil)
            let root = try XCTUnwrap(window.window?.contentView?.superview)
            // The window's frame view has no superview, so window coordinates are its hit-test coordinates.
            XCTAssertTrue(root.hitTest(middle)?.isDescendant(of: recent.view) == true, "the list is over the tabs at \(width) pt")
            let trayMiddle = NSPoint(x: tray.midX, y: tray.midY)
            XCTAssertTrue(root.hitTest(trayMiddle) === bar.trayButton, "the File Library button still takes clicks at \(width) pt")
            recent.hide()
            XCTAssertFalse(bar.chipStrip.isHidden, "the spaces come back at \(width) pt")
        }
        window.sidebarItem.isCollapsed = true
        layout()
        recent.show()
        XCTAssertFalse(recent.isOpen, "no list while the sidebar is hidden")
    }

    /// Four rows at most, as Arc's, downloads and captures mixed, newest first; View Library opens the Library with
    /// every file.
    func testTheFourNewestFilesShowMixedAndViewLibraryOpensTheLibrary() async throws {
        try await startDownloads(6)
        try addCapture()
        recent.show()
        layout()
        let newest = ShelfController.items(for: window)
        XCTAssertEqual(newest.count, 7)
        XCTAssertEqual(recent.rowStates().map(\.name), newest.prefix(4).map(\.name))
        XCTAssertEqual(recent.rowStates().first?.name, "Capture 1.png", "the newest file, a capture, leads")
        XCTAssertEqual(recent.view.table.numberOfRows, 4)
        recent.view.libraryPill.performClick(nil)
        XCTAssertFalse(recent.isOpen)
        XCTAssertEqual(window.shelf?.isOpen, true)
        XCTAssertEqual(window.shelf?.items.count, 7, "the Library lists all of them")
    }

    /// The plan's age line, as Arc's: a file under a minute old says how many seconds ago it was saved.
    func testAFileUnderAMinuteOldShowsItsAgeInSeconds() throws {
        let file = captureFolder.appending(path: "Screenshot.png")
        try png.write(to: file)
        browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date().addingTimeInterval(-35)))
        recent.show()
        layout()
        XCTAssertEqual(try cell(0).statusLabel.stringValue, "35 seconds ago")
    }

    func testAnEmptyListSaysWhatWillShowThere() {
        recent.show()
        layout()
        XCTAssertTrue(recent.isOpen)
        XCTAssertEqual(recent.view.emptyText, "Downloads and screenshots from this session show up here.")
        XCTAssertEqual(recent.view.table.numberOfRows, 0)
    }

    /// Return and a double-click open the chosen file, a drag carries it, and Escape puts the list away.
    func testARowOpensDragsAndEscapePutsTheListAway() async throws {
        try await startDownloads(2)
        recent.show()
        layout()
        var opened: [URL] = []
        ShelfController.openOverride = { opened.append($0) }
        defer { ShelfController.openOverride = nil }
        let table = recent.view.table
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let nsWindow = try XCTUnwrap(window.window)
        func key(_ code: UInt16, _ chars: String) throws {
            table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                              windowNumber: nsWindow.windowNumber, context: nil, characters: chars,
                                                              charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)))
        }
        try key(36, "\r")
        let second = try XCTUnwrap(recent.items[1].file)
        XCTAssertEqual(opened, [second], "Return opens the chosen row's file")
        recent.openClicked()
        XCTAssertEqual(opened, [second, second], "a double-click opens it too")
        let writer = try XCTUnwrap(recent.tableView(table, pasteboardWriterForRow: 0) as? NSURL)
        XCTAssertEqual(writer as URL, recent.items[0].file, "a drag carries the file")
        let menu = recent.menu(for: recent.items[0])
        XCTAssertEqual(menu.items.map(\.title), ["Open", "Show in Finder"], "the row's menu stays")
        try key(53, "\u{1b}")
        XCTAssertFalse(recent.isOpen)
    }

    /// While a download runs its row shows its progress and a Cancel button; downloads show their size, captures
    /// do not.
    func testRowsShowProgressCancelAndADownloadsSize() async throws {
        try await startDownloads(2)
        try addCapture()
        recent.show()
        layout()
        let states = recent.rowStates()
        XCTAssertNil(states[0].details, "a capture shows no size")
        // The fixture's files are 4,096 bytes.
        XCTAssertEqual(states[1].details, "4 KB")
        let running = center.items[0]
        change(running) { self.writing($0, progress: 0.5) }
        layout()
        let row = try XCTUnwrap(recent.rowStates().first { $0.id == running.id })
        XCTAssertFalse(row.progressHidden)
        XCTAssertEqual(row.progress, 0.5)
        XCTAssertFalse(row.cancelHidden, "a running download can be cancelled from its row")
        XCTAssertTrue(row.revealHidden, "no file to show yet")
    }

    /// At 180 pt a download's size shows whole: without a Show in Finder or Cancel button showing, the row keeps
    /// no room for one and the text runs to the row's edge.
    func testADownloadsSizeShowsWholeInA180PointSidebar() async throws {
        try await startDownloads(1)
        var settings = window.space.settings
        settings.sidebarWidth = 180
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        recent.show()
        layout()
        let row = try cell(0)
        XCTAssertTrue(row.revealButton.isHidden)
        XCTAssertEqual(row.detailsLabel.stringValue, "4 KB")
        XCTAssertGreaterThanOrEqual(row.detailsLabel.frame.width, row.detailsLabel.intrinsicContentSize.width - 0.5, "the size is whole")
        XCTAssertGreaterThanOrEqual(row.statusLabel.frame.width, row.statusLabel.intrinsicContentSize.width - 0.5, "and so is the age")
    }

    func testTheListRisesIntoPlaceUnlessReduceMotionIsOn() {
        ShelfController.reduceMotionOverride = false
        recent.show()
        let rising = recent.view.risingAnimation as? CAAnimationGroup
        XCTAssertNotNil(rising, "the list rises into place")
        XCTAssertEqual(rising?.duration, 0.2)
        XCTAssertEqual(rising?.timingFunction, CAMediaTimingFunction(name: .easeOut))
        recent.hide()
        ShelfController.reduceMotionOverride = true
        recent.show()
        XCTAssertTrue(recent.isOpen)
        XCTAssertNil(recent.view.risingAnimation, "Reduce Motion shows the list at once")
    }

    // MARK: How a row looks

    private func cell(_ row: Int) throws -> ShelfRowView {
        try XCTUnwrap(recent.view.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView, "row \(row)")
    }

    private func background(_ row: Int) throws -> ShelfRowBackgroundView {
        try XCTUnwrap(recent.view.table.rowView(atRow: row, makeIfNecessary: false) as? ShelfRowBackgroundView, "row \(row)")
    }

    /// The plan's rows, as Arc's: 56 pt apart, a 40 pt picture with 6 pt corners 8 pt from the sidebar's edge, and a
    /// 14 pt title at 60 pt over a 12 pt age.
    func testRowsAre56PointsWithA40PointPicture() async throws {
        try await startDownloads(2)
        recent.show()
        layout()
        let table = recent.view.table
        XCTAssertEqual(table.rect(ofRow: 0).height, 56)
        XCTAssertEqual(table.rect(ofRow: 1).height, 56)
        let row = try cell(1)
        XCTAssertEqual(row.tile.frame.size, NSSize(width: 40, height: 40))
        XCTAssertEqual(row.tile.layer?.cornerRadius, 6)
        let sidebar = window.sidebar.view
        XCTAssertEqual(row.tile.convert(row.tile.bounds, to: sidebar).minX, 8, accuracy: 0.5)
        XCTAssertEqual(row.nameLabel.convert(row.nameLabel.bounds, to: sidebar).minX, 60, accuracy: 2, "the label's own inset aside")
        XCTAssertEqual(row.nameLabel.font?.pointSize, 14)
        XCTAssertEqual(row.statusLabel.font?.pointSize, 12)
    }

    /// Show in Finder is a 26 pt round button shown on the selected or pointed-at row only.
    func testShowInFinderShowsOnTheSelectedOrPointedAtRowOnly() async throws {
        try await startDownloads(2)
        recent.show()
        layout()
        let table = recent.view.table
        XCTAssertEqual(table.selectedRow, -1, "the pointer shows the list; it chooses nothing")
        XCTAssertTrue(try cell(0).revealButton.isHidden)
        try background(1).setHovering(true)
        XCTAssertFalse(try cell(1).revealButton.isHidden, "pointing at a row shows it")
        try background(1).setHovering(false)
        XCTAssertTrue(try cell(1).revealButton.isHidden, "and it goes with the pointer")
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertFalse(try cell(1).revealButton.isHidden, "it follows the selection")
        XCTAssertTrue(try cell(0).revealButton.isHidden)
        layout()
        let reveal = try cell(1).revealButton
        XCTAssertEqual(reveal.frame.size, NSSize(width: 26, height: 26))
        XCTAssertFalse(reveal.canBecomeKeyView, "row buttons stay out of the Tab loop")
    }

    /// A selected row is the accent at 14% (20% with the keyboard in the list) in Light and 27% (36%) in Dark,
    /// 4 pt in from the list's sides; a failure reads red, and the row's text reads at 4.5:1 on it over the sidebar.
    func testASelectedRowIsFilledWithTheAccentAndItsTextReadsOnIt() async throws {
        try await startDownloads(2)
        change(center.items[1]) { self.ended($0, .failed("The server went away")) }
        recent.show()
        layout()
        let row = try XCTUnwrap(recent.items.firstIndex { $0.id == center.items[1].id })
        recent.view.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        for (name, rest, focused) in [(NSAppearance.Name.aqua, 0.14, 0.20), (.darkAqua, 0.27, 0.36)] {
            window.window?.appearance = NSAppearance(named: name)
            layout()
            let rowView = try background(row), cell = try cell(row)
            rowView.displayIfNeeded()
            XCTAssertEqual(cell.statusLabel.stringValue, "Failed: The server went away")
            let bitmap = try XCTUnwrap(rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds))
            rowView.cacheDisplay(in: rowView.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / rowView.bounds.width
            let y = Int(rowView.bounds.height / 2 * scale)
            func pixel(_ x: CGFloat) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: y), "\(name.rawValue) x \(x)")
            }
            XCTAssertEqual(try pixel(3).alphaComponent, 0, accuracy: 0.02, "\(name.rawValue): the list's side stays clear")
            // Between the selection's edge, 4 pt in, and the picture's tile, 8 pt in.
            let fill = try pixel(6)
            let expected = rowView.isEmphasized ? focused : rest
            XCTAssertEqual(Double(fill.alphaComponent), expected, accuracy: 0.02, "\(name.rawValue): the accent's strength")
            var accent = NSColor.gray, drawnAccent = NSColor.gray, red: NSColor?, nameInk: NSColor?
            rowView.effectiveAppearance.performAsCurrentDrawingAppearance {
                accent = rowView.accent.usingColorSpace(.sRGB) ?? .gray
                drawnAccent = rowView.accent.usingColorSpace(fill.colorSpace) ?? .gray
                red = cell.statusLabel.textColor?.usingColorSpace(.sRGB)
                nameInk = cell.nameLabel.textColor?.usingColorSpace(.sRGB)
            }
            func ranking(_ c: NSColor) -> [Int] {
                let v = [c.redComponent, c.greenComponent, c.blueComponent]
                return v.indices.sorted { v[$0] > v[$1] }
            }
            XCTAssertEqual(ranking(fill), ranking(drawnAccent), "\(name.rawValue): the space's accent, drawn \(fill), accent \(drawnAccent)")
            // The list sits on the sidebar's own surface, whose solid estimate is the chrome's background.
            let card = try XCTUnwrap(window.sidebar.chrome.background.usingColorSpace(.sRGB))
            let surface = SidebarChrome.composite(accent.withAlphaComponent(CGFloat(expected)), over: card)
            let failure = try XCTUnwrap(red), title = try XCTUnwrap(nameInk)
            XCTAssertGreaterThan(failure.redComponent, failure.greenComponent + failure.blueComponent, "\(name.rawValue): a failure reads red")
            for (label, color) in [(cell.statusLabel, failure), (cell.nameLabel, title)] {
                let ink = SidebarChrome.composite(color, over: surface)
                XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(ink, surface), 4.5, "\(name.rawValue): “\(label.stringValue)”")
            }
        }
        window.window?.appearance = nil
    }
}
