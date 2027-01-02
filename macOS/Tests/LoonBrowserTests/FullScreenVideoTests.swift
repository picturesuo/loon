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
final class FullScreenVideoTests: WebKitVideoTestCase {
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

    /// A remote view anywhere in the test process watches for this once, and throws when it is told again.
    func testAVideosWindowTakesTheKeyboardWithoutTheAppBeingCalledActive() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        nonisolated(unsafe) var told = 0
        let watch = NSApplication.shared.observe(\.isActive) { _, _ in told += 1 }
        defer { watch.invalidate() }
        let video = try await goFullScreen(page)
        try await wait("the video's window to have the keyboard") { self.keyWindow === video }
        _ = try await js("await document.exitFullscreen()", in: tab)
        try await waitForTheEnd(of: page, in: video)
        XCTAssertEqual(told, 0, "the app is never called active")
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

    /// From the video's way into full screen until WebKit is done with it.
    private enum Moment: CaseIterable { case onTheWayIn, inFullScreen, onTheWayOut, asMacOSEndsIt, justAsThePageIsBack, justAfterAnotherPageTookItsPlace }

    /// The goal: "Closing a tab whose video is in full screen always leaves only the next page in Loon's window." Once the
    /// page was gone, WebKit's stand-in for it stayed. Nothing here may hold the page, which would hide that. A closed page
    /// that Loon still holds fails the teardown, which cannot delete the profile's storage.
    func testClosingTheVideosTabAtAnyMomentLeavesOnlyTheNextPage() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        for moment in Moment.allCases {
            let tab = try await openVideo()
            let video = moment == .onTheWayIn ? nil : try await goFullScreen(XCTUnwrap(tab.webView))
            let close = { @MainActor in
                XCTAssertTrue(self.area.subviews.contains { !($0 is any PageView) }, "\(moment): WebKit's stand-in is up")
                self.window.close(tab)
            }
            let exit = { _ = try await self.js("document.exitFullscreen(); return null", in: tab) }
            switch moment {
            case .onTheWayIn:
                try await act(close, once: { $0.fullscreenState == .enteringFullscreen }, in: tab) { try await self.click(elementID: "full") }
            case .inFullScreen:
                close()
            case .onTheWayOut:
                try await act(close, once: { $0.fullscreenState == .exitingFullscreen }, in: tab, after: exit)
            case .asMacOSEndsIt:
                // Control-Command-F: WebKit says it is out as the slide starts, and puts the page back as it ends.
                let video = try XCTUnwrap(video)
                try await act(close, once: { $0.fullscreenState == .notInFullscreen && $0.window === video }, in: tab) {
                    video.toggleFullScreen(nil)
                }
            case .justAsThePageIsBack:
                try await act(close, once: { $0.fullscreenState == .notInFullscreen && $0.window === self.nsWindow }, in: tab, after: exit)
            case .justAfterAnotherPageTookItsPlace:
                // WebKit's state says nothing more once the slide has started; Loon hears of the page's return itself.
                let closed = expectation(description: "closed"), loonsPart = (tab.webView as? PageWebView)?.onFullScreenReturn
                (tab.webView as? PageWebView)?.onFullScreenReturn = {
                    loonsPart?()
                    DispatchQueue.main.async {
                        XCTAssertNil(tab.webView?.superview, "Loon has taken the page out")
                        close()
                        closed.fulfill()
                    }
                }
                window.select(other)
                await fulfillment(of: [closed], timeout: 15)
            }
            XCTAssertTrue(window.selectedTab === other)
            try await wait("only the next page to be shown, closed \(moment)") { self.area.subviews == [other.webView] }
        }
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

    // MARK: The small video window

    /// The owner's report: leaving a full screen video for another page ended full screen and opened no small window.
    func testChoosingAnotherPageSendsAFullScreenVideoToTheSmallWindow() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        let (tab, video) = try await playFilmInFullScreen()
        // The page can go out only once the slide out of full screen has ended.
        let slide = Self.slide
        Self.slide = 0.9
        defer { Self.slide = slide }
        window.select(other)
        try await wait("the slide to end") {
            XCTAssertFalse(self.isSliding && self.browser.smallVideo.panel.isVisible, "out during the slide")
            return !self.isSliding
        }
        try await waitForTheEnd(of: XCTUnwrap(tab.webView), in: video)
        try await waitUntilOut(tab)
        clickRow(of: tab)
        try await waitUntilBack(tab)
    }

    func testAnotherDesktopSendsAFullScreenVideoToTheSmallWindow() async throws {
        let (tab, video) = try await playFilmInFullScreen()
        try changeDesktop(away: true)
        try await waitUntilOut(tab)
        try await waitForTheEnd(of: XCTUnwrap(tab.webView), in: video)
        try changeDesktop(away: false)
        try await waitUntilBack(tab)
    }

    /// Here because the page counts as visible to WebKit, as it does on a display: it must never learn that it left.
    func testTheReturnButtonShowsTheVideosSpaceAndTabStillPlaying() async throws {
        let tab = try await playFilm(), home = window.spaceID
        _ = try await js("window.hidings = 0; document.addEventListener('visibilitychange', () => hidings++); return null", in: tab)
        window.show(space: try XCTUnwrap(window.createSpace(in: window.profileID, name: "Elsewhere")))
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        try await waitUntilOut(tab)
        browser.smallVideo.panel.controls.back.performClick(nil)
        try await waitUntilBack(tab)
        XCTAssertEqual(window.spaceID, home)
        XCTAssertEqual(window.selectedNodeID, tab.nodeID)
        let hidings = try await js("return hidings", in: tab) as? Int
        XCTAssertEqual(hidings, 0)
    }

    private func playFilm() async throws -> BrowserTab {
        try skipWhileTheSpeakerIsOff()
        let tab = try XCTUnwrap(window.newTab(url: server.url("/film/full")))
        try await letWebKitShow(tab)
        try await waitForLoad(tab)
        try await waitAsync("the film to arrive") { (try? await self.js("return film.readyState > 2", in: tab)) as? Bool == true }
        try await click(elementID: "play", in: tab)
        try await wait("Loon to hear of the film") { tab.smallVideo != nil }
        return tab
    }

    private func playFilmInFullScreen() async throws -> (BrowserTab, NSWindow) {
        let tab = try await playFilm()
        let video = try await goFullScreen(XCTUnwrap(tab.webView))
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertFalse(browser.smallVideo.panel.isVisible, "going full screen keeps the video there")
        return (tab, video)
    }

    private func waitUntilOut(_ tab: BrowserTab, line: UInt = #line) async throws {
        try await wait("the small window", line: line) {
            tab.webView?.window === self.browser.smallVideo.panel && self.browser.smallVideo.state.out == tab.nodeID
        }
        let plays = try await js("return !film.paused", in: tab) as? Bool
        XCTAssertEqual(plays, true, "still playing", line: line)
    }

    private func waitUntilBack(_ tab: BrowserTab, line: UInt = #line) async throws {
        try await wait("the video to be back", line: line) { !self.browser.smallVideo.panel.isVisible && self.browser.smallVideo.state.out == nil }
        let plays = try await js("return !film.paused", in: tab) as? Bool
        XCTAssertEqual(plays, true, "still playing", line: line)
    }

    /// Every window is on the desktop swiped away, or on the one in use.
    private func changeDesktop(away: Bool) throws {
        replace("isOnActiveSpace", { _ in !away } as @convention(block) (NSWindow) -> Bool)
        let visible = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isVisible)))
        let real = method_setImplementation(visible, imp_implementationWithBlock({ _ in true } as @convention(block) (NSWindow) -> Bool))
        defer { method_setImplementation(visible, real) }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
    }

    // MARK: Helpers

    /// Runs `start`, then `action` once WebKit says the full screen state of `tab`'s page changed and `isNow` is true: two
    /// turns later, as Loon answers in the next one.
    private func act(_ action: @escaping @MainActor () -> Void, once isNow: @escaping @MainActor (WKWebView) -> Bool,
                     in tab: BrowserTab, after start: () async throws -> Void) async throws {
        let acted = expectation(description: "the moment to act")
        var isDue = false
        let watch = try XCTUnwrap(tab.webView).observe(\.fullscreenState) { page, _ in
            MainActor.assumeIsolated {
                guard !isDue, isNow(page) else { return }
                isDue = true
                DispatchQueue.main.async {
                    DispatchQueue.main.async {
                        action()
                        acted.fulfill()
                    }
                }
            }
        }
        try await start()
        await fulfillment(of: [acted], timeout: 15)
        watch.invalidate()
    }

    private func assertTheDockedSidebarIsWhole(_ when: String, line: UInt = #line) {
        let sidebar = window.sidebar
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(sidebar.outlineView.window === nsWindow, when, line: line)
        XCTAssertFalse(sidebar.outlineView.isHiddenOrHasHiddenAncestor, when, line: line)
        XCTAssertEqual(sidebar.contentView.convert(sidebar.contentView.bounds, to: nil), sidebar.view.convert(sidebar.view.bounds, to: nil), when, line: line)
    }
}
