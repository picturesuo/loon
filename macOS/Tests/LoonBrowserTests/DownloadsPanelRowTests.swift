// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import ObjectiveC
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
        Motion.reducedOverride = nil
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
        // An age ("9 seconds ago") moves on by itself; a row restates it when it is configured again, and a longer one can
        // leave the site or the size no room.
        func timeless(_ row: ShelfController.RowState, beside other: ShelfController.RowState) -> ShelfController.RowState {
            func isAge(_ status: String) -> Bool { status == "Just now" || status.hasSuffix(" ago") }
            guard isAge(row.status), isAge(other.status) else { return row }
            var row = row
            if row.status != other.status { (row.site, row.details) = (nil, nil) }
            row.status = "(when)"
            return row
        }
        let again = recent.rowStates()
        let drawn = zip(shown, again).map { timeless($0, beside: $1) }
        let reloaded = zip(again, shown).map { timeless($0, beside: $1) }
        if shown.count != again.count || drawn != reloaded {
            var lines = ["\(what()): rows differ from a full reload"]
            if shown.count != again.count { lines.append("count \(shown.count) vs \(again.count)") }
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

    /// The plan's library hover, as Arc's: the rows reach both sidebar edges down to the top of the strip's buttons,
    /// over the lower tabs, with no heading or Show all. The strip keeps its spaces, uncovered, with no View Library
    /// pill (requested: "remove view library here"). Nothing shows while the sidebar is hidden.
    func testTheListRisesFromTheStripInsideTheSidebar() async throws {
        try await startDownloads(2)
        for width in [180.0, 250, 320] {
            browser.perform([.setSidebarWidth(width)], in: window)
            recent.show()
            layout()
            if width == 320 { try await saveScreenshot("recent-files-over-the-strip") }
            let rows = recent.view.surface
            let list = rows.convert(rows.bounds, to: nil)
            let bar = window.sidebar.spaceBar
            let sidebar = window.sidebar.view.convert(window.sidebar.view.bounds, to: nil)
            XCTAssertEqual(list.minX, sidebar.minX, accuracy: 0.5, "at \(width) pt")
            XCTAssertEqual(list.maxX, sidebar.maxX, accuracy: 0.5, "at \(width) pt")
            let trayFrame = bar.trayButton.convert(bar.trayButton.bounds, to: nil)
            XCTAssertEqual(list.minY, trayFrame.maxY, accuracy: 0.5, "down to the File Library button's top at \(width) pt")
            XCTAssertFalse(recent.view.subviews.contains { ($0 as? NSTextField)?.stringValue == "Recent files" }, "no heading")
            XCTAssertFalse([recent.view, bar].contains { holdsView(labelled: "View Library", in: $0) }, "no View Library pill at \(width) pt")
            XCTAssertFalse(bar.chipStrip.isHidden, "the spaces stay in the strip at \(width) pt")
            let chipTop = try XCTUnwrap(bar.chips.map { $0.convert($0.bounds, to: nil).maxY }.max())
            XCTAssertLessThanOrEqual(chipTop, list.minY + 0.5, "the list leaves the spaces uncovered at \(width) pt")
            XCTAssertEqual(window.sidebar.view.frame.width, width, "the list never widens the sidebar")
            let middle = rows.convert(NSPoint(x: rows.bounds.midX, y: rows.bounds.midY), to: nil)
            let root = try XCTUnwrap(window.window?.contentView?.superview)
            // The window's frame view has no superview, so window coordinates are its hit-test coordinates.
            XCTAssertTrue(root.hitTest(middle)?.isDescendant(of: recent.view) == true, "the list is over the tabs at \(width) pt")
            let trayMiddle = NSPoint(x: trayFrame.midX, y: trayFrame.midY)
            XCTAssertTrue(root.hitTest(trayMiddle) === bar.trayButton, "the File Library button still takes clicks at \(width) pt")
            recent.hide()
        }
        window.sidebarItem.isCollapsed = true
        layout()
        recent.show()
        XCTAssertFalse(recent.isOpen, "no list while the sidebar is hidden")
    }

    /// Four rows at most, as Arc's, downloads and captures mixed, newest first; the Library lists every file.
    func testTheFourNewestFilesShowMixedAndTheLibraryListsThemAll() async throws {
        try await startDownloads(6)
        try addCapture()
        recent.show()
        layout()
        let newest = ShelfController.items(for: window)
        XCTAssertEqual(newest.count, 7)
        XCTAssertEqual(recent.rowStates().map(\.name), newest.prefix(4).map(\.name))
        XCTAssertEqual(recent.rowStates().first?.name, "Capture 1.png", "the newest file, a capture, leads")
        XCTAssertEqual(recent.view.table.numberOfRows, 4)
        window.sidebar.spaceBar.trayButton.performClick(nil)
        XCTAssertFalse(recent.isOpen)
        XCTAssertEqual(window.shelf?.isOpen, true)
        let shelf = try XCTUnwrap(window.shelf)
        XCTAssertEqual(shelf.section, .media, "the section of the newest file, a capture")
        XCTAssertEqual(shelf.items.map(\.name), ["Capture 1.png"])
        shelf.choose(.downloads)
        XCTAssertEqual(shelf.items.map(\.name), newest.dropFirst().map(\.name), "with the six downloads beside it, the Library lists all of them")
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

    /// Return and a double-click open the chosen file, and Escape puts the list away.
    func testARowOpensAndEscapePutsTheListAway() async throws {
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
        let menu = recent.menu(for: recent.items[0])
        XCTAssertEqual(menu.items.map(\.title), ["Open", "Show in Finder"], "the row's menu stays")
        try key(53, "\u{1b}")
        XCTAssertFalse(recent.isOpen)
    }

    /// A press and drag on a row, sent through the window as the pointer's are, starts a drag of that row's own file,
    /// a screenshot's or a finished download's, which a page, Finder or another app can take (requested: "make it
    /// so you can drag and drop those screenshots and downloads from the sidebar into somewhere else inside and
    /// outside of the app"). The rows sat on a surface that answered no clicks, so no press reached them.
    func testPressingAndDraggingARowDragsItsFile() async throws {
        try await startDownloads(1)
        let shot = captureFolder.appending(path: "Screenshot 2026-12-18 at 2.11.15 PM.png")
        try png.write(to: shot)
        browser.screenshots.append(Screenshot(file: shot, takenAt: Date()))
        recent.show()
        layout()
        let download = try XCTUnwrap(center.items.first?.destination)
        XCTAssertEqual(recent.items.map(\.file), [shot, download], "the screenshot, newest, then the download")
        let table = recent.view.table

        for (row, file) in [shot, download].enumerated() {
            let drags = try pressAndDrag(row: row)
            XCTAssertEqual(drags.count, 1, "one drag starts from row \(row)")
            XCTAssertTrue(drags.first?.source === table, "the list starts it")
            XCTAssertEqual(drags.first?.files, [file], "row \(row) drags its own file")
        }
    }

    /// Sends a press on `row`'s middle and a drag 120 pt to the right through the window, and returns each drag the
    /// press started. The drags are kept from AppKit: a real one would follow the person's own pointer.
    private func pressAndDrag(row: Int) throws -> [(source: NSView, files: [URL])] {
        let nsWindow = try XCTUnwrap(window.window)
        let table = recent.view.table
        let rect = table.rect(ofRow: row)
        let start = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + x, y: start.y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let method = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.beginDraggingSession(with:event:source:))))
        let original = method_getImplementation(method)
        @MainActor final class Started { var drags: [(source: NSView, files: [URL])] = [] }
        let started = Started()
        let record: @convention(block) (NSView, [NSDraggingItem], NSEvent, NSDraggingSource) -> AnyObject? = { view, items, _, _ in
            MainActor.assumeIsolated {
                started.drags.append((view, items.compactMap { ($0.item as? NSURL).map { $0 as URL } }))
            }
            return nil
        }
        method_setImplementation(method, imp_implementationWithBlock(record))
        defer { method_setImplementation(method, original) }
        // The list follows the press from the window's queue, as it does a real one.
        for step in 1...6 { NSApp.postEvent(try mouse(.leftMouseDragged, x: CGFloat(step * 20)), atStart: false) }
        NSApp.postEvent(try mouse(.leftMouseUp, x: 120), atStart: false)
        // A hidden window drops mouse events, so the press goes where the window would send it: the view under it.
        let frameView = try XCTUnwrap(nsWindow.contentView?.superview)
        let pressed = try XCTUnwrap(frameView.hitTest(start), "a view takes the press")
        XCTAssertTrue(pressed.isDescendant(of: table), "the press reaches the list, not a view over it: \(pressed)")
        pressed.mouseDown(with: try mouse(.leftMouseDown, x: 0))
        while NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .default, dequeue: true) != nil {}
        return started.drags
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
        browser.perform([.setSidebarWidth(180)], in: window)
        recent.show()
        layout()
        let row = try cell(0)
        XCTAssertTrue(row.revealButton.isHidden)
        XCTAssertEqual(row.detailsLabel.stringValue, "4 KB")
        XCTAssertGreaterThanOrEqual(row.detailsLabel.frame.width, row.detailsLabel.intrinsicContentSize.width - 0.5, "the size is whole")
        XCTAssertGreaterThanOrEqual(row.statusLabel.frame.width, row.statusLabel.intrinsicContentSize.width - 0.5, "and so is the age")
    }

    /// The site a file came from shows whole before its age whenever the row has room for it, when the list opens
    /// and after a download in it finishes. It used to tie with the line's own hugging and lose: a row read
    /// "·Just now · 4 KB" or "1 1 second ago" in a 320 pt sidebar.
    func testTheSiteShowsWholeWhenTheRowHasRoom() async throws {
        let host = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await wait("the host page", timeout: 30) { !host.isLoading && host.committedNavigationCount > 0 }
        let webView = try XCTUnwrap(host.webView)
        let center = self.center, profile = window.profileID, page = server.url("/page/downloads-host")
        webView.startDownload(using: URLRequest(url: server.url("/file?name=site-row.bin"))) { download in
            MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: page) }
        }
        try await wait("the download to finish", timeout: 60) { center.items.first?.state == .finished }
        let download = try XCTUnwrap(center.items.first)
        savedFiles[download.id] = download.destination
        change(download) { self.writing($0, progress: 0.25) }
        nextCapture += 1
        let file = captureFolder.appending(path: "Capture \(nextCapture).png")
        try png.write(to: file)
        browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date(),
                                            pageTitle: "Page capture", pageURL: page))
        recent.show()
        func assertSitesWhole(_ when: String) throws {
            layout()
            for row in 0..<recent.items.count {
                let cell = try cell(row)
                let site = try XCTUnwrap(cell.siteLabel, "\(when): row \(row) shows its site")
                XCTAssertEqual(site.stringValue, "127.0.0.1")
                XCTAssertGreaterThanOrEqual(site.frame.width, site.intrinsicContentSize.width - 0.5,
                                            "\(when): row \(row)'s site is whole")
                XCTAssertGreaterThanOrEqual(cell.statusLabel.frame.width, cell.statusLabel.intrinsicContentSize.width - 0.5,
                                            "\(when): row \(row)'s status is whole")
            }
        }
        try assertSitesWhole("opened")
        change(download) { self.finished($0) }
        try assertSitesWhole("after the download finished")
    }

    /// The sidebar looks review: in one list two rows shortened their site to "127.…" while the rows above showed
    /// "127.0.0.1". At every width each row's site shows whole or not at all, and its age, dots and size stay whole.
    func testEachRowShowsItsSiteWholeOrNotAtAllAtEveryWidth() async throws {
        let host = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await wait("the host page", timeout: 30) { !host.isLoading && host.committedNavigationCount > 0 }
        let webView = try XCTUnwrap(host.webView)
        let center = self.center, profile = window.profileID, page = server.url("/page/downloads-host")
        for name in ["budget-2027.bin", "field-notes.bin"] {
            webView.startDownload(using: URLRequest(url: server.url("/file?name=\(name)"))) { download in
                MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: page) }
            }
        }
        try await wait("the downloads to finish", timeout: 60) { center.items.count == 2 && center.items.allSatisfy { $0.state == .finished } }
        recent.show()
        var leftOut = 0
        for width in [180.0, 220, 260, 320] {
            browser.perform([.setSidebarWidth(width)], in: window)
            layout()
            for row in 0..<recent.items.count {
                let cell = try cell(row), context = "row \(row) at \(Int(width)) pt"
                func whole(_ label: NSTextField?) -> Bool {
                    guard let label, !label.isHidden else { return true }
                    return label.frame.width >= label.intrinsicContentSize.width - 0.5
                }
                XCTAssertTrue(whole(cell.siteLabel), "\(context): the site \(cell.siteLine ?? "") is whole or hidden")
                XCTAssertTrue(whole(cell.statusLabel), "\(context): the age is whole")
                XCTAssertTrue(whole(cell.detailsLabel), "\(context): the size is whole")
                if cell.detailsLabel.isHidden, !cell.detailsLabel.stringValue.isEmpty { leftOut += 1 }
                if cell.siteLine == nil {
                    leftOut += 1
                    XCTAssertTrue(cell.detailsLabel.isHidden, "\(context): the size gives way before the site")
                } else { XCTAssertEqual(cell.siteLine, "127.0.0.1", context) }
                if width >= 260 { XCTAssertNotNil(cell.siteLine, "\(context): the default sidebar says the site each file came from") }
            }
        }
        XCTAssertGreaterThan(leftOut, 0, "a narrow sidebar leaves out a size or a site")
    }

    func testTheListRisesIntoPlaceAndOnlyFadesWithReduceMotion() {
        Motion.reducedOverride = false
        recent.show()
        let rising = recent.view.risingAnimation as? CASpringAnimation
        XCTAssertEqual(rising?.perceptualDuration ?? 0, Motion.slideDuration, accuracy: 0.001, "the list rises into place")
        recent.hide()
        Motion.reducedOverride = true
        recent.show()
        XCTAssertTrue(recent.isOpen)
        XCTAssertNil(recent.view.risingAnimation, "Reduce Motion moves nothing")
    }

    // MARK: How a row looks

    private func holdsView(labelled label: String, in view: NSView) -> Bool {
        view.accessibilityLabel() == label || view.subviews.contains { holdsView(labelled: label, in: $0) }
    }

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
