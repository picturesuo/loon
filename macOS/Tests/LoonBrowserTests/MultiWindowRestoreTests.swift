// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// After a quit with several browser windows open, the next launch reopens every one, not just one: each on its
/// space, at its frame and with the tab it showed, the front one in front, and creates their pages once they show,
/// the front window's selected page first. Little and private windows are never recorded; a frame no screen shows
/// any more moves onto the main screen; a window whose space was deleted is left out. In safe mode every reopened
/// window waits for a click or Continue Normally. Hidden windows: a hidden run orders no window in, so the window
/// opened last counts as the front one.
@MainActor
final class MultiWindowRestoreTests: ShellTestCase {
    private var events: [String] = []
    private var created: [NodeID] = []
    private var watched: [NodeID] = []

    override func tearDown() async throws {
        FlowTrace.sink = nil
        try await super.tearDown()
    }

    struct Placed: Equatable {
        var space: SpaceID
        var selected: NodeID?
        var frame: NSRect
    }

    private func placed(_ controller: BrowserWindowController) -> Placed {
        Placed(space: controller.spaceID, selected: controller.selectedNodeID, frame: controller.window?.frame ?? .zero)
    }

    /// Two different frames inside the main screen's visible area.
    private func twoFrames() throws -> (back: NSRect, front: NSRect) {
        let screen = try XCTUnwrap(NSScreen.main?.visibleFrame, "a screen to place the windows on")
        return (NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 900, height: 600),
                NSRect(x: screen.minX + 160, y: screen.minY + 110, width: 1000, height: 640))
    }

    /// A page in the test's window, and a second window opened after it, so in front, on a new space with a page of
    /// its own; each at one of `twoFrames()`. Returns the two windows as they are, front first.
    private func openTwoWindowsOnTwoSpaces() async throws -> [Placed] {
        let frames = try twoFrames()
        let home = try await openTabAlone("/page/home", title: "Page home")
        window.window?.setFrame(frames.back, display: false)
        let work = SpaceID()
        try browser.tryPerform([.createSpace(id: work, profileID: window.profileID, name: "Work")])
        let second = browser.openWindow(space: work)
        let workTab = try await openTabAlone("/page/work", title: "Page work", in: second)
        second.window?.setFrame(frames.front, display: false)
        let expected = [Placed(space: work, selected: workTab.nodeID, frame: frames.front),
                        Placed(space: window.spaceID, selected: home.nodeID, frame: frames.back)]
        XCTAssertNotEqual(expected[0].space, expected[1].space)
        XCTAssertEqual(browser.windowsFrontToBack.map(placed), expected)
        return expected
    }

    /// Quits as the app does and launches again on the same library the way the app's launch does, reopening the
    /// recorded windows, in safe mode with `shiftHeld`. `beforeRestoring` runs on the library once it is open, before
    /// the windows reopen. Records FlowTrace events and the order the pages of `ids` are created in.
    private func relaunchRestoringWindows(watching ids: [NodeID] = [], shiftHeld: Bool = false,
                                          beforeRestoring: () throws -> Void = {}) throws {
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        checkFinishedDownloadsWereRecorded()
        browser.shutDown()
        try openBrowser()
        try beforeRestoring()
        events = []
        created = []
        watched = ids
        FlowTrace.sink = { [weak self] event in
            guard let self else { return }
            if event.kind != .begin { self.events.append(event.name) }
            // When its interval ends, the page that was just created is on its tab.
            if event.name == "WebViewCreate", event.kind == .end {
                for id in self.watched where !self.created.contains(id) && self.browser.liveTabs[id]?.webView != nil {
                    self.created.append(id)
                }
            }
        }
        // Settles long after the test: a settled launch writes nothing these tests read.
        window = browser.openLaunchWindow(urls: [], recovery: LaunchRecovery(directory: dataDirectory, shiftHeld: shiftHeld,
                                                                             settleDelay: .seconds(600)))
    }

    /// Saves the browser windows as they stand on the main screen: each drawn offscreen at its frame, back to front,
    /// over a plain gray desktop.
    private func saveScreenScreenshot(_ name: String) async throws {
        guard let directory = artifactsDirectory() else { return }
        let screen = try XCTUnwrap(NSScreen.main?.frame)
        var drawn: [(image: NSImage, frame: NSRect)] = []
        for controller in browser.windowsFrontToBack.reversed() {
            let png = try await WindowSnapshot.png(of: controller)
            let image = try XCTUnwrap(NSImage(data: png))
            drawn.append((image, try XCTUnwrap(controller.window?.frame)))
        }
        let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(screen.width), pixelsHigh: Int(screen.height),
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        canvas.size = screen.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        NSColor(white: 0.62, alpha: 1).setFill()
        NSRect(origin: .zero, size: screen.size).fill()
        for (image, frame) in drawn { image.draw(in: frame.offsetBy(dx: -screen.minX, dy: -screen.minY)) }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(canvas.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(name).png"))
    }

    func testTwoWindowsOnTwoSpacesReopenOnTheirSpacesAtTheirFramesWithTheFrontOneInFront() async throws {
        let expected = try await openTwoWindowsOnTwoSpaces()

        try relaunchRestoringWindows()
        XCTAssertEqual(browser.windows.count, 2, "both windows reopen")
        XCTAssertEqual(browser.windowsFrontToBack.map(placed), expected)
        XCTAssertTrue(browser.frontWindow === window, "the window that was in front is in front again")
        XCTAssertEqual(window.spaceID, expected[0].space)
        for (placed, title) in zip(expected, ["Page work", "Page home"]) {
            try await waitForLoad(try XCTUnwrap(placed.selected.flatMap { browser.liveTabs[$0] }), title: title)
        }
        try await saveScreenScreenshot("two-windows-reopened")

        // Reopened windows are recorded as they reopened: the launch after this one opens them the same way.
        try relaunchRestoringWindows()
        XCTAssertEqual(browser.windowsFrontToBack.map(placed), expected)
    }

    func testTheFrontWindowsSelectedPageIsCreatedFirstThenTheOneBehindIt() async throws {
        let expected = try await openTwoWindowsOnTwoSpaces()
        let ids = expected.compactMap(\.selected)

        try relaunchRestoringWindows(watching: ids)
        // Before the run loop turns.
        XCTAssertEqual(browser.windowsFrontToBack.map(placed), expected, "both windows show their tabs at once")
        XCTAssertTrue(ids.allSatisfy { browser.liveTabs[$0] != nil && browser.liveTabs[$0]?.webView == nil },
                      "no page is created before the windows show")
        XCTAssertEqual(events.filter { $0 == "WindowOpen" }.count, 2)
        XCTAssertEqual(events.filter { $0 == "WindowShown" }.count, 1)

        try await wait("both pages created") { self.created.count == ids.count }
        XCTAssertEqual(created, ids, "the front window's selected page first, then the window's behind it")
    }

    func testInSafeModeEveryReopenedWindowWaitsThenContinueNormallyCreatesTheFrontPageFirst() async throws {
        let expected = try await openTwoWindowsOnTwoSpaces()
        let ids = expected.compactMap(\.selected)

        try relaunchRestoringWindows(watching: ids, shiftHeld: true)
        XCTAssertEqual(browser.windowsFrontToBack.map(placed), expected, "both windows reopen in safe mode too")
        XCTAssertTrue(browser.windows.allSatisfy { $0.sidebar.safeModeNotice.text != nil }, "each shows the notice")
        // A staged restore creates one page per turn of the main queue: these turns would create both.
        for _ in 0..<6 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
        XCTAssertEqual(created, [], "no page until a click or Continue Normally")

        window.sidebar.safeModeNotice.continueButton.performClick(nil)
        try await wait("both pages created") { self.created.count == ids.count }
        XCTAssertEqual(created, ids, "the front window's selected page first, as at a normal launch")
        XCTAssertTrue(browser.windows.allSatisfy { $0.sidebar.safeModeNotice.text == nil }, "no window keeps the notice")
    }

    func testLittleAndPrivateWindowsAreNeverRecorded() async throws {
        _ = try await openTabAlone("/page/shown", title: "Page shown")
        XCTAssertNotNil(browser.openLittleWindow(url: server.url("/page/little")))
        let privateWindow = try XCTUnwrap(browser.openPrivateWindow())
        XCTAssertTrue(privateWindow.application.isPrivate)
        // Moved once the others are open: a record that tried to take them in too and was refused stays out of date.
        let moved = try twoFrames().front
        window.window?.setFrame(moved, display: false)

        browser.saveWindowsNow()
        XCTAssertEqual(browser.store.openWindows, [window.placement], "the browser window alone")
        XCTAssertEqual(browser.store.openWindows.map(\.frame), [moved], "where it is now")
        try relaunchRestoringWindows()
        XCTAssertEqual(browser.windows.count, 1, "one window reopens")
        XCTAssertTrue(browser.littleWindows.isEmpty)
        XCTAssertTrue(browser.privateBrowsers.isEmpty)
    }

    func testAFrameNoScreenShowsAnyMoreMovesOntoTheMainScreen() async throws {
        let screen = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let everyScreen = NSScreen.screens.map(\.frame).reduce(NSRect.null) { $0.union($1) }
        // Where a display right of every screen here, since unplugged, showed it.
        let gone = NSRect(x: everyScreen.maxX + 400, y: screen.minY + 100, width: 900, height: 600)
        window.window?.setFrame(gone, display: false)

        try relaunchRestoringWindows()
        let frame = try XCTUnwrap(window.window?.frame)
        XCTAssertEqual(frame.size, gone.size, "the window keeps its size")
        XCTAssertTrue(screen.contains(frame), "the window is on the main screen: \(frame) in \(screen)")
    }

    func testAWindowWhoseSpaceWasDeletedIsLeftOut() async throws {
        let expected = try await openTwoWindowsOnTwoSpaces()

        try relaunchRestoringWindows {
            _ = try self.browser.tryPerform([.deleteSpace(expected[0].space, discardKeptItems: true)])
        }
        XCTAssertEqual(browser.windows.map(placed), [expected[1]], "the window on the space left reopens alone")
    }

    func testAMovedWindowIsRecordedWithoutWaitingForTheQuit() async throws {
        let shown = try XCTUnwrap(window.window?.frame)
        try await wait("the window recorded as it opened") { self.browser.store.openWindows.map(\.frame) == [shown] }
        let moved = try twoFrames().front
        XCTAssertNotEqual(moved, shown)

        window.window?.setFrame(moved, display: false)
        try await wait("the moved window recorded") { self.browser.store.openWindows.map(\.frame) == [moved] }
    }

    /// Growth a waiting split pane gave the window is the pane's and goes with it, as the frame autosave held while
    /// the pane waits has it, so the window reopens at the size the person gave it.
    func testGrowthForAWaitingPaneIsNotRecorded() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let notes = try await openTab("/page/notes", title: "Page notes")
        _ = try await openTab("/page/chat", title: "Page chat")
        window.select(node: notes.nodeID)
        window.sidebarItem.isCollapsed = true
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        let narrow = nsWindow.frame
        window.openSplitView()
        // Showing the sidebar while the pane waits grows the window for it.
        window.sidebarItem.isCollapsed = false
        nsWindow.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(nsWindow.frame.width, narrow.width)

        browser.saveWindowsNow()
        XCTAssertEqual(browser.store.openWindows.map(\.frame), [narrow], "the frame before the pane's growth")
    }
}

private extension WindowPlacement {
    var frame: NSRect { NSRect(x: x, y: y, width: width, height: height) }
}
