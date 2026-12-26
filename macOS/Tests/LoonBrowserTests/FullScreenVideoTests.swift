// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The person's report: "There's a problem when running video and you going into full screen where the sidebar never
/// comes out and it goes to a different space."
///
/// WebKit shows the page in a window it makes.
@MainActor
final class FullScreenVideoTests: FullScreenTestCase {
    // MARK: The journeys

    func testTheSidebarComesOutOverAFullScreenVideoAndAfterIt() async throws { try await journey(hidingSidebar: true) }
    func testADockedSidebarComesOutOverAFullScreenVideoAndIsThereAfterIt() async throws { try await journey(hidingSidebar: false) }

    private func journey(hidingSidebar: Bool) async throws {
        let space = window.spaceID
        XCTAssertNotNil(window.createSpace(in: window.profileID, name: "Other"))
        window.show(space: space)
        if hidingSidebar { window.splitController.toggleSidebar(nil) }
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        addTitleBarWindow(to: video)

        await rest(at: 1, in: video) { self.peek.phase == .shown }
        XCTAssertEqual(peek.phase, .shown, "resting at the video's left edge brings the sidebar out")
        let list = window.sidebar.outlineView
        XCTAssertTrue(list.window === video, "over the video")
        XCTAssertFalse(list.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(peek.hover.panel.convert(peek.hover.panel.bounds, to: nil).minX, 5, accuracy: 0.5)
        try await saveVideoPicture("full-screen-video-sidebar-\(hidingSidebar ? "hidden" : "docked")", of: XCTUnwrap(tab.pageView))
        await rest(at: 900, in: video) { self.peek.phase == .hidden }
        XCTAssertEqual(peek.phase, .hidden, "and it goes once the pointer leaves")
        XCTAssertTrue(page.window === video, "the video stays in full screen")
        if !hidingSidebar { assertTheDockedSidebarIsWhole("in Loon's window, which another display can show meanwhile") }

        removeTitleBarWindow(from: video)
        _ = try await js("await document.exitFullscreen()", in: tab)
        try await waitForTheEnd(of: page, in: video)
        XCTAssertTrue(page.superview === area, "the page is back")
        XCTAssertEqual(window.spaceID, space, "in the same space")
        XCTAssertEqual(browser.state.selectedSpaceID, space)
        XCTAssertEqual(window.sidebarItem.isCollapsed, hidingSidebar, "with the sidebar as it was")
        XCTAssertTrue(window.sidebar.outlineView.window === nsWindow)
        guard hidingSidebar else { return }
        await rest(at: 1, in: nsWindow) { self.peek.phase == .shown }
        XCTAssertEqual(peek.phase, .shown, "resting at Loon's left edge brings it out as before")
    }

    /// The person's words: "make it so it doesnt need to be fully out for me to move the size of it". The floating sidebar
    /// is the only one over a full screen page.
    func testDraggingTheSidebarsEdgeOverAFullScreenVideoMovesOnlyTheSidebar() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        await rest(at: 1, in: video) { self.peek.phase == .shown }
        let panel = peek.hover.panel, place = page.convert(page.bounds, to: nil)
        let edge = NSPoint(x: panel.convert(panel.bounds, to: nil).maxX, y: 450)
        peek.pressedMouseButtons = { 1 }
        try drag(from: edge, by: 50, in: video) { pointer in
            video.layoutIfNeeded()
            XCTAssertEqual(panel.convert(panel.bounds, to: nil).maxX, pointer.x, accuracy: 1, "the edge follows the pointer")
        }
        peek.pressedMouseButtons = { 0 }
        XCTAssertEqual(browser.state.sidebar.width, 300, "250 pt and the 50 it was dragged")
        XCTAssertEqual(peek.phase, .shown)
        XCTAssertTrue(page.window === video, "the video stays in full screen")
        XCTAssertEqual(page.convert(page.bounds, to: nil), place, "where it was")
        try await saveVideoPicture("full-screen-video-sidebar-dragged", of: XCTUnwrap(tab.pageView))
        _ = try await js("await document.exitFullscreen()", in: tab)
        try await waitForTheEnd(of: page, in: video)
        XCTAssertEqual(window.sidebarWidth, 300, accuracy: 0.5, "the docked sidebar has the same width")
    }

    /// The pointer only touching the video's edge moves the sidebar's content to the video's window, with no peek to
    /// bring it back.
    func testShowingTheSidebarAfterTouchingTheVideosEdgeDocksItWhole() async throws {
        window.splitController.toggleSidebar(nil)
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        peek.pointerEnteredEdge(at: NSPoint(x: 1, y: 450))
        peek.pointerExitedEdge()
        XCTAssertTrue(window.sidebar.outlineView.window === video)
        window.splitController.toggleSidebar(nil)
        try await waitForTheEnd(of: page, in: video)
        try await wait("the sidebar docked") { !self.window.sidebarItem.isCollapsed && self.peek.phase == .hidden }
        assertTheDockedSidebarIsWhole("after the video")
    }

    /// The person's report: "I can't full screen videos." The video went blank: WebKit keeps its window for the next press,
    /// and the sidebar's edge from the press before had it laid out by constraints, which shrank the page to nothing.
    func testAVideoFillsTheScreenOnEveryPress() async throws { try await fillsTheScreenTwice(try await openVideo()) }

    func testAVideoInALinkPeekFillsTheScreenOnEveryPress() async throws {
        let source = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(source, title: "Other")
        window.openPeek(site.url("/video"), from: source)
        let tab = try XCTUnwrap(window.linkPeek?.tab)
        try await play(tab)
        try await fillsTheScreenTwice(tab)
    }

    private func fillsTheScreenTwice(_ tab: BrowserTab) async throws {
        let page = try XCTUnwrap(tab.webView), home = try XCTUnwrap(page.superview)
        for press in 1...2 {
            var smallest = CGFloat.infinity
            let watch = page.observe(\.frame) { [weak nsWindow] page, _ in
                MainActor.assumeIsolated { if page.window !== nsWindow { smallest = min(smallest, page.frame.height) } }
            }
            let video = try await goFullScreen(page, in: tab), screen = try XCTUnwrap(video.contentView).bounds.size
            // The edge is in the window now; no display asks it for its layout.
            video.layoutIfNeeded()
            XCTAssertEqual(page.frame.size, screen, "press \(press): the page fills the screen")
            let width = try await js("return innerWidth", in: tab) as? Double
            XCTAssertEqual(width, screen.width, "press \(press): and lays itself out for it")
            _ = try await js("await document.exitFullscreen()", in: tab)
            try await waitForTheEnd(of: page, in: video)
            watch.invalidate()
            XCTAssertGreaterThan(smallest, screen.height / 2, "press \(press): at no moment on the way did it shrink away")
            XCTAssertTrue(page.superview === home, "press \(press): the page is back")
            home.window?.layoutIfNeeded()
            XCTAssertEqual(page.frame.size, home.bounds.size, "press \(press): at the size it had")
            try await wait("WebKit to take its placeholder away") { home.subviews == [page] }
            try await showToWebKit(tab)
        }
    }

    /// Loon's ten-minute look for idle tabs redraws every window, with nobody touching anything.
    func testARedrawLeavesTheVideoInFullScreen() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        let size = page.frame.size
        browser.archiveIdleTabs()
        XCTAssertTrue(page.window === video)
        XCTAssertEqual(page.frame.size, size)
        _ = try await js("await document.exitFullscreen()", in: tab)
        try await waitForTheEnd(of: page, in: video)
        XCTAssertTrue(page.superview === area)
        XCTAssertEqual(page.frame.size, area.bounds.size)
    }

    func testChoosingAnotherPageLeavesFullScreenAndShowsIt() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        await rest(at: 1, in: video) { self.peek.phase == .shown }
        window.select(other)
        try await waitForTheEnd(of: page, in: video)
        try await wait("only the chosen page to be shown") { self.area.subviews == [other.webView] }
        XCTAssertTrue(window.sidebar.outlineView.window === nsWindow, "the sidebar is back in Loon's window")
    }

    func testClosingTheVideosTabEndsFullScreen() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        let tab = try await openVideo()
        let video = try await goFullScreen(XCTUnwrap(tab.webView))
        await rest(at: 1, in: video) { self.peek.phase == .shown }
        window.close(tab)
        XCTAssertTrue(window.selectedTab === other)
        try await wait("only the next page to be shown") { self.area.subviews == [other.webView] }
        XCTAssertTrue(window.sidebar.outlineView.window === nsWindow, "the sidebar is back in Loon's window")
        XCTAssertTrue(peek.edge.window === nsWindow)
    }

    /// The launcher shows in Loon's window, which a full screen video covers.
    func testNewTabLeavesFullScreenAndOpensTheLauncher() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        window.newTab(nil)
        try await waitForTheEnd(of: page, in: video)
        try await wait("the launcher") { self.window.commandBar?.isOpen == true }
        XCTAssertEqual(window.commandBar?.hasKeyboard, true)
        XCTAssertTrue(page.superview === area)
    }

    // MARK: Helpers

    private func assertTheDockedSidebarIsWhole(_ when: String, line: UInt = #line) {
        let sidebar = window.sidebar
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(sidebar.outlineView.window === nsWindow, when, line: line)
        XCTAssertFalse(sidebar.outlineView.isHiddenOrHasHiddenAncestor, when, line: line)
        XCTAssertEqual(sidebar.contentView.convert(sidebar.contentView.bounds, to: nil), sidebar.view.convert(sidebar.view.bounds, to: nil), when, line: line)
    }

    private func openVideo() async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: site.url("/video")))
        try await play(tab)
        return tab
    }

    private func play(_ tab: BrowserTab) async throws {
        // WebKit takes a page no display shows as hidden, and refuses it full screen.
        let page = try XCTUnwrap(tab.webView), selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(page.method(for: selector), to: Set.self)(page, selector, false)
        // It draws no video on a hidden page, whose load then sometimes waits for the first picture for good.
        nsWindow.orderOut(nil)
        nsWindow.orderBack(nil)
        try await waitForLoad(tab, title: "Video")
        try await showToWebKit(tab)
        // WebKit starts no autoplaying video in Low Power Mode; a script Loon runs counts as the user's own press.
        _ = try await js("video.play(); return null", in: tab)
        try await waitAsync("the video to play") {
            (try? await self.js("return !document.hidden && !video.paused && video.readyState > 2", in: tab)) as? Bool == true
        }
    }

    /// WebKit looks again whether a page is hidden as its window comes in, which the stand-in keeps from happening by itself
    /// after full screen.
    private func showToWebKit(_ tab: BrowserTab) async throws {
        nsWindow.orderOut(nil)
        nsWindow.orderBack(nil)
        try await waitAsync("WebKit to take the page as shown") {
            (try? await self.js("return !document.hidden && !document.fullscreenElement", in: tab)) as? Bool == true
        }
    }

    /// Clicks the page's full screen button; answers the window WebKit puts the page in.
    private func goFullScreen(_ page: WKWebView, in tab: BrowserTab? = nil) async throws -> NSWindow {
        try await click(elementID: "full", in: tab)
        try await wait("full screen") { page.fullscreenState == .inFullscreen }
        let video = try XCTUnwrap(page.window)
        XCTAssertFalse(video === nsWindow, "WebKit shows the video in a window of its own")
        XCTAssertFalse(video.isVisible, "nothing shows on the display")
        return video
    }

    /// WebKit says full screen is over twice, first while the page is still in `video`, its own window.
    private func waitForTheEnd(of page: WKWebView, in video: NSWindow) async throws {
        try await wait("full screen to end") { page.fullscreenState == .notInFullscreen && page.window !== video }
    }
}
