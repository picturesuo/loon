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

    /// A player with a silent film and its own full screen button, `film` being the file's address.
    private static func page(film: String) -> String { """
        <!doctype html><title>Video</title><meta charset=utf-8>
        <style>body{margin:0}#player,#player video{width:100%;height:80vh;background:#000}#player:fullscreen video{height:100%}</style>
        <div id=player><video id=video src="\(film)" muted autoplay loop playsinline></video></div>
        <button id=full onclick="player.requestFullscreen()">Full screen</button>
        """ }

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
        // Inside the page, so that playing it does not hang on range requests, which `FixtureServer` answers whole.
        let film = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "Fixtures/film.mp4", withExtension: nil)))
        let page = Self.page(film: "data:video/mp4;base64,\(film.base64EncodedString())")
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

    private func openVideo() async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: site.url("/video")))
        await watchLoad(of: tab)
        try await waitForLoad(tab, title: "Video")
        // WebKit takes a page no display shows as hidden, and refuses it full screen. It looks again as the window comes in.
        let page = try XCTUnwrap(tab.webView), selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(page.method(for: selector), to: Set.self)(page, selector, false)
        nsWindow.orderOut(nil)
        nsWindow.orderBack(nil)
        try await waitAsync("the video to play") {
            (try? await self.js("return !document.hidden && !video.paused && video.readyState > 2", in: tab)) as? Bool == true
        }
        return tab
    }

    /// Clicks the page's full screen button; answers the window WebKit puts the page in.
    private func goFullScreen(_ page: WKWebView) async throws -> NSWindow {
        try await click(elementID: "full")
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

    // MARK: Probe

    /// The closing test again, with WebKit's network process never ended, or ended just before it.
    private func repeatClosing(ending: Bool) async throws {
        ShellTestCase.storesPerNetworkProcess = ending ? 1 : .max
        try await testClosingTheVideosTabEndsFullScreen()
    }

    /// Prints how long a page took that needs over 5 seconds to load, and what it was doing meanwhile.
    private func watchLoad(of tab: BrowserTab) async {
        func loaded() -> Bool { !tab.isLoading && tab.committedNavigationCount > 0 && tab.title == "Video" }
        let began = Date()
        func seconds() -> String { String(format: "%.1f s", Date().timeIntervalSince(began)) }
        while !loaded(), Date().timeIntervalSince(began) < 5 { try? await Task.sleep(for: .milliseconds(20)) }
        guard !loaded() else { return }
        for _ in 0..<12 where !loaded() {
            let view = tab.webView
            print("PROBE STALL \(name) \(seconds()): loading \(tab.isLoading), commits \(tab.committedNavigationCount), title '\(tab.title)', progress \(view?.estimatedProgress ?? -1), web process \(Self.number("_webProcessIdentifier", of: view)), graphics process \(Self.number("_gpuProcessIdentifier", of: view)), server saw \(site.requests.map(\.path))")
            // A page whose process is stuck never answers, so nothing waits for it.
            Task { @MainActor in
                let state = """
                    const v = document.getElementById('video');
                    return [document.readyState, document.hidden, v && ['ready', v.readyState, 'network', v.networkState, 'paused', v.paused, 'time', v.currentTime, 'error', v.error && v.error.message].join(' ')].join(' | ')
                    """
                let answer = (try? await view?.callAsyncJavaScript(state, contentWorld: .page)) as? String
                print("PROBE STALL page says \(answer ?? "nothing") at \(seconds())")
            }
            try? await Task.sleep(for: .seconds(5))
        }
        print("PROBE STALL \(name) \(loaded() ? "loaded" : "still not loaded") after \(seconds())")
        for line in await Self.mediaLog() { print("PROBE LOG \(line)") }
    }

    private static func number(_ key: String, of object: NSObject?) -> String {
        guard let object, object.responds(to: Selector((key))) else { return "unknown" }
        return "\(object.value(forKey: key) ?? "none")"
    }

    /// What macOS logged for WebKit's processes and sound in the last 90 seconds, errors and media only.
    nonisolated private static func mediaLog() async -> [String] {
        await Task.detached {
            let log = Process(), output = Pipe()
            log.executableURL = URL(filePath: "/usr/bin/log")
            log.arguments = ["show", "--last", "90s", "--style", "compact", "--info", "--predicate",
                             "process BEGINSWITH \"com.apple.WebKit\" OR process == \"coreaudiod\" OR process == \"mediaserverd\" OR process == \"xctest\" AND subsystem == \"com.apple.WebKit\""]
            log.standardOutput = output
            log.standardError = output
            log.standardInput = FileHandle.nullDevice
            do { try log.run() } catch { return ["could not read the log: \(error)"] }
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            log.waitUntilExit()
            let words = ["media", "audio", "video", "timeout", "timed out", "unresponsive", "terminat", "crash", "hang", "loading", " e ", " f "]
            let lines = text.split(separator: "\n").filter { line in words.contains { line.lowercased().contains($0) } }.map { String($0.prefix(300)) }
            return ["\(lines.count) lines kept"] + lines.prefix(150) + ["..."] + lines.suffix(250)
        }.value
    }

    func testRepeatA01() async throws { try await repeatClosing(ending: false) }
    func testRepeatA02() async throws { try await repeatClosing(ending: false) }
    func testRepeatA03() async throws { try await repeatClosing(ending: false) }
    func testRepeatA04() async throws { try await repeatClosing(ending: false) }
    func testRepeatA05() async throws { try await repeatClosing(ending: false) }
    func testRepeatA06() async throws { try await repeatClosing(ending: false) }
    func testRepeatA07() async throws { try await repeatClosing(ending: false) }
    func testRepeatA08() async throws { try await repeatClosing(ending: false) }
    func testRepeatA09() async throws { try await repeatClosing(ending: false) }
    func testRepeatA10() async throws { try await repeatClosing(ending: false) }
    func testRepeatA11() async throws { try await repeatClosing(ending: false) }
    func testRepeatA12() async throws { try await repeatClosing(ending: false) }
    func testRepeatA13() async throws { try await repeatClosing(ending: false) }
    func testRepeatA14() async throws { try await repeatClosing(ending: false) }
    func testRepeatA15() async throws { try await repeatClosing(ending: false) }
    func testRepeatA16() async throws { try await repeatClosing(ending: false) }
    func testRepeatA17() async throws { try await repeatClosing(ending: false) }
    func testRepeatA18() async throws { try await repeatClosing(ending: false) }
    func testRepeatA19() async throws { try await repeatClosing(ending: false) }
    func testRepeatA20() async throws { try await repeatClosing(ending: false) }
    func testRepeatA21() async throws { try await repeatClosing(ending: false) }
    func testRepeatA22() async throws { try await repeatClosing(ending: false) }
    func testRepeatA23() async throws { try await repeatClosing(ending: false) }
    func testRepeatA24() async throws { try await repeatClosing(ending: false) }
    func testRepeatA25() async throws { try await repeatClosing(ending: false) }
    func testRepeatA26() async throws { try await repeatClosing(ending: false) }
    func testRepeatA27() async throws { try await repeatClosing(ending: false) }
    func testRepeatA28() async throws { try await repeatClosing(ending: false) }
    func testRepeatA29() async throws { try await repeatClosing(ending: false) }
    func testRepeatA30() async throws { try await repeatClosing(ending: false) }
    func testRepeatA31() async throws { try await repeatClosing(ending: false) }
    func testRepeatA32() async throws { try await repeatClosing(ending: false) }
    func testRepeatA33() async throws { try await repeatClosing(ending: false) }
    func testRepeatA34() async throws { try await repeatClosing(ending: false) }
    func testRepeatA35() async throws { try await repeatClosing(ending: false) }
    func testRepeatA36() async throws { try await repeatClosing(ending: false) }
    func testRepeatA37() async throws { try await repeatClosing(ending: false) }
    func testRepeatA38() async throws { try await repeatClosing(ending: false) }
    func testRepeatA39() async throws { try await repeatClosing(ending: false) }
    func testRepeatA40() async throws { try await repeatClosing(ending: false) }
    func testRepeatA41() async throws { try await repeatClosing(ending: false) }
    func testRepeatA42() async throws { try await repeatClosing(ending: false) }
    func testRepeatA43() async throws { try await repeatClosing(ending: false) }
    func testRepeatA44() async throws { try await repeatClosing(ending: false) }
    func testRepeatA45() async throws { try await repeatClosing(ending: false) }
    func testRepeatA46() async throws { try await repeatClosing(ending: false) }
    func testRepeatA47() async throws { try await repeatClosing(ending: false) }
    func testRepeatA48() async throws { try await repeatClosing(ending: false) }
    func testRepeatA49() async throws { try await repeatClosing(ending: false) }
    func testRepeatA50() async throws { try await repeatClosing(ending: false) }
    func testRepeatB01() async throws { try await repeatClosing(ending: true) }
    func testRepeatB02() async throws { try await repeatClosing(ending: true) }
    func testRepeatB03() async throws { try await repeatClosing(ending: true) }
    func testRepeatB04() async throws { try await repeatClosing(ending: true) }
    func testRepeatB05() async throws { try await repeatClosing(ending: true) }
    func testRepeatB06() async throws { try await repeatClosing(ending: true) }
    func testRepeatB07() async throws { try await repeatClosing(ending: true) }
    func testRepeatB08() async throws { try await repeatClosing(ending: true) }
    func testRepeatB09() async throws { try await repeatClosing(ending: true) }
    func testRepeatB10() async throws { try await repeatClosing(ending: true) }
    func testRepeatB11() async throws { try await repeatClosing(ending: true) }
    func testRepeatB12() async throws { try await repeatClosing(ending: true) }
    func testRepeatB13() async throws { try await repeatClosing(ending: true) }
    func testRepeatB14() async throws { try await repeatClosing(ending: true) }
    func testRepeatB15() async throws { try await repeatClosing(ending: true) }
    func testRepeatB16() async throws { try await repeatClosing(ending: true) }
    func testRepeatB17() async throws { try await repeatClosing(ending: true) }
    func testRepeatB18() async throws { try await repeatClosing(ending: true) }
    func testRepeatB19() async throws { try await repeatClosing(ending: true) }
    func testRepeatB20() async throws { try await repeatClosing(ending: true) }
    func testRepeatB21() async throws { try await repeatClosing(ending: true) }
    func testRepeatB22() async throws { try await repeatClosing(ending: true) }
    func testRepeatB23() async throws { try await repeatClosing(ending: true) }
    func testRepeatB24() async throws { try await repeatClosing(ending: true) }
    func testRepeatB25() async throws { try await repeatClosing(ending: true) }
    func testRepeatB26() async throws { try await repeatClosing(ending: true) }
    func testRepeatB27() async throws { try await repeatClosing(ending: true) }
    func testRepeatB28() async throws { try await repeatClosing(ending: true) }
    func testRepeatB29() async throws { try await repeatClosing(ending: true) }
    func testRepeatB30() async throws { try await repeatClosing(ending: true) }
    func testRepeatB31() async throws { try await repeatClosing(ending: true) }
    func testRepeatB32() async throws { try await repeatClosing(ending: true) }
    func testRepeatB33() async throws { try await repeatClosing(ending: true) }
    func testRepeatB34() async throws { try await repeatClosing(ending: true) }
    func testRepeatB35() async throws { try await repeatClosing(ending: true) }
    func testRepeatB36() async throws { try await repeatClosing(ending: true) }
    func testRepeatB37() async throws { try await repeatClosing(ending: true) }
    func testRepeatB38() async throws { try await repeatClosing(ending: true) }
    func testRepeatB39() async throws { try await repeatClosing(ending: true) }
    func testRepeatB40() async throws { try await repeatClosing(ending: true) }
    func testRepeatB41() async throws { try await repeatClosing(ending: true) }
    func testRepeatB42() async throws { try await repeatClosing(ending: true) }
    func testRepeatB43() async throws { try await repeatClosing(ending: true) }
    func testRepeatB44() async throws { try await repeatClosing(ending: true) }
    func testRepeatB45() async throws { try await repeatClosing(ending: true) }
    func testRepeatB46() async throws { try await repeatClosing(ending: true) }
    func testRepeatB47() async throws { try await repeatClosing(ending: true) }
    func testRepeatB48() async throws { try await repeatClosing(ending: true) }
    func testRepeatB49() async throws { try await repeatClosing(ending: true) }
    func testRepeatB50() async throws { try await repeatClosing(ending: true) }
}
