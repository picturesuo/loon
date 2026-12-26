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
/// WebKit's own part of full screen, which moves the page to a window it makes, is the real one. macOS's part, which
/// takes over the display, is a stand-in that only tells WebKit the window is in or out, and every window stays off the
/// displays and unseen. AppKit's own tracking is told where the pointer is.
@MainActor
final class FullScreenVideoTests: ShellTestCase {
    private static var pointer = NSPoint(x: 640, y: 420)
    private var replaced: [(Method, IMP)] = []
    private var site: FixtureServer!
    private var nsWindow: NSWindow { window.window! }
    private var peek: SidebarPeek { window.peek }
    private var area: NSView { window.content.webContainer }

    /// A player with a silent moving picture and its own full screen button.
    private static let page = """
        <!doctype html><title>Video</title><meta charset=utf-8>
        <style>body{margin:0}#player,#player video{width:100%;height:80vh;background:#000}#player:fullscreen video{height:100%}</style>
        <canvas id=film width=640 height=360 hidden></canvas>
        <div id=player><video id=video muted playsinline></video></div>
        <button id=full onclick="player.requestFullscreen()">Full screen</button>
        <script>
        const pen = film.getContext('2d'); let t = 0;
        setInterval(() => { t += 1; pen.fillStyle = '#123'; pen.fillRect(0, 0, 640, 360);
            pen.fillStyle = '#fc6'; pen.beginPath(); pen.arc(320 + 200 * Math.cos(t / 20), 180, 60, 0, 7); pen.fill() }, 40);
        video.srcObject = film.captureStream(25);
        </script>
        """

    override func setUp() async throws {
        try await super.setUp()
        replace("constrainFrameRect:toScreen:", { _, frame, _ in frame } as @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect)
        replace("isKeyWindow", { _ in true } as @convention(block) (NSWindow) -> Bool)
        replace("isOnActiveSpace", { _ in true } as @convention(block) (NSWindow) -> Bool)
        replace("mouseLocationOutsideOfEventStream", { _ in MainActor.assumeIsolated { Self.pointer } } as @convention(block) (NSWindow) -> NSPoint)
        replace("makeKeyAndOrderFront:", { _, _ in } as @convention(block) (NSWindow, AnyObject?) -> Void)
        replace("enterFullScreenMode:", { window, _ in
            DispatchQueue.main.async {
                window.delegate?.windowDidEnterFullScreen?(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
            }
        } as @convention(block) (NSWindow, AnyObject?) -> Void)
        replace("exitFullScreenMode:", { window, _ in
            DispatchQueue.main.async {
                window.delegate?.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            }
        } as @convention(block) (NSWindow, AnyObject?) -> Void)
        peek.pressedMouseButtons = { 0 }
        nsWindow.setFrame(NSRect(x: -30000, y: -30000, width: 1440, height: 900), display: false)
        nsWindow.alphaValue = 0
        nsWindow.ignoresMouseEvents = true
        nsWindow.orderBack(nil)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(nsWindow.frame) }, "the window stays off every display")
        let page = Self.page
        site = try FixtureServer(routes: { path in
            path == "/video" ? .init(body: Data(page.utf8)) : path == "/other" ? .init(body: Data("<title>Other</title>".utf8)) : nil
        })
    }

    override func tearDown() async throws {
        nsWindow.orderOut(nil)
        site.stop()
        try await super.tearDown()
        for (method, old) in replaced.reversed() { method_setImplementation(method, old) }
        replaced = []
    }

    private func replace(_ name: String, _ block: Any) {
        guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { return XCTFail("no \(name)") }
        replaced.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
    }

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

        await rest(at: 1, in: video) { self.peek.phase == .shown }
        XCTAssertEqual(peek.phase, .shown, "resting at the video's left edge brings the sidebar out")
        let list = window.sidebar.outlineView
        XCTAssertTrue(list.window === video, "over the video")
        XCTAssertFalse(list.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(peek.hover.panel.convert(peek.hover.panel.bounds, to: nil).minX, 5, accuracy: 0.5)
        try await saveVideoPicture("full-screen-video-sidebar-\(hidingSidebar ? "hidden" : "docked")", of: page)
        await rest(at: 900, in: video) { self.peek.phase == .hidden }
        XCTAssertEqual(peek.phase, .hidden, "and it goes once the pointer leaves")
        XCTAssertTrue(page.window === video, "the video stays in full screen")
        if !hidingSidebar { assertTheDockedSidebarIsWhole("in Loon's window, which another display can show meanwhile") }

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
        try await waitForLoad(tab, title: "Video")
        // WebKit takes a page no display shows as hidden, and refuses it full screen.
        let page = try XCTUnwrap(tab.webView), selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(page.method(for: selector), to: Set.self)(page, selector, false)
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

    /// Moves the pointer to `x`, halfway down `target`, and rests there until `done`, for 3 seconds at most.
    private func rest(at x: CGFloat, in target: NSWindow, until done: () -> Bool) async {
        guard let manager = target.value(forKey: "_trackingAreaManager") as? NSObject else { return XCTFail("no tracking manager") }
        let selector = NSSelectorFromString("_updateActiveTrackingAreasForWindowLocation:modifierFlags:")
        typealias Update = @convention(c) (AnyObject, Selector, NSPoint, UInt) -> Void
        let update = unsafeBitCast(manager.method(for: selector), to: Update.self)
        let end = Date(timeIntervalSinceNow: 3)
        for place in [640, x] {
            Self.pointer = NSPoint(x: place, y: 450)
            repeat {
                update(manager, selector, Self.pointer, 0)
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                try? await Task.sleep(for: .milliseconds(10))
            } while place == x && !done() && Date() < end
        }
    }

    /// The video's window as a person sees it: the page, with the floating sidebar where it is over it.
    private func saveVideoPicture(_ name: String, of page: WKWebView) async throws {
        guard let directory = artifactsDirectory(), let host = page.window?.contentView else { return }
        let picture = try await page.takeSnapshot(configuration: nil)
        host.layoutSubtreeIfNeeded()
        // The panel's glass is not drawn off the display, so its content goes over a flat stand-in, as in `WindowSnapshot`.
        let content = window.sidebar.contentView!, frame = content.convert(content.bounds, to: host)
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let image = NSImage(size: host.bounds.size, flipped: false) { bounds in
            picture.draw(in: bounds)
            guard content.window === host.window else { return true }
            NSBezierPath(roundedRect: frame, xRadius: SidebarPeek.cornerRadius, yRadius: SidebarPeek.cornerRadius).addClip()
            NSColor.windowBackgroundColor.setFill()
            frame.fill()
            return rep.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(name).png"))
    }
}
