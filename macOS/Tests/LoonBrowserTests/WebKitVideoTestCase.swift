// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit
import XCTest
@testable import LoonBrowser

/// WebKit shows a full screen page in a window it makes. macOS's part is a stand-in in AppKit's order: a slide each way,
/// said as it begins and as it ends, and one window with the keyboard.
@MainActor
class WebKitVideoTestCase: FullScreenTestCase {
    static var slide = 0.3
    /// WebKit never starts a canvas's `captureStream` on GitHub's macOS 27. Inside the page, as playing a file hangs on range
    /// requests, which `FixtureServer` answers whole.
    override class var film: String? {
        get throws {
            let file = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/film.mp4", withExtension: nil))
            return try "data:video/mp4;base64,\(Data(contentsOf: file).base64EncodedString())"
        }
    }
    /// The windows macOS has in full screen.
    private static var inFullScreen: Set<ObjectIdentifier> = []
    /// WebKit's windows that are up, full screen or not.
    private static var up: Set<ObjectIdentifier> = []
    /// Whether macOS is on its way in or out; it ignores a request made meanwhile.
    private static var isChanging = false
    private static weak var key: NSWindow?
    var keyWindow: NSWindow? { Self.key }
    var isSliding: Bool { Self.isChanging }

    func isUp(_ video: NSWindow) -> Bool { Self.up.contains(ObjectIdentifier(video)) }

    private static func isWebKits(_ window: NSWindow) -> Bool { NSStringFromClass(type(of: window)) == "WebCoreFullScreenWindow" }

    private static func makeKey(_ window: NSWindow?) {
        guard key !== window else { return }
        let old = key
        key = window
        old?.resignKey()
        window?.becomeKey()
    }

    private static func change(_ window: NSWindow, entering: Bool) {
        let id = ObjectIdentifier(window), center = NotificationCenter.default
        guard !isChanging, inFullScreen.contains(id) != entering else { return }
        isChanging = true
        if entering {
            inFullScreen.insert(id)
            if isWebKits(window) { up.insert(id) }
        }
        center.post(name: entering ? NSWindow.willEnterFullScreenNotification : NSWindow.willExitFullScreenNotification, object: window)
        // WebKit draws its slide itself, and does part of its work as it starts.
        let slides = NSSelectorFromString("window:startCustomAnimationTo\(entering ? "Enter" : "Exit")FullScreenWithDuration:")
        if isWebKits(window), let delegate = window.delegate as? NSObject, delegate.responds(to: slides) {
            typealias Start = @convention(c) (AnyObject, Selector, NSWindow, TimeInterval) -> Void
            unsafeBitCast(delegate.method(for: slides), to: Start.self)(delegate, slides, window, slide)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + slide) {
            MainActor.assumeIsolated {
                if entering { makeKey(window) } else { inFullScreen.remove(id) }
                isChanging = false
                center.post(name: entering ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification, object: window)
            }
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        Self.inFullScreen = []
        Self.up = []
        Self.isChanging = false
        Self.key = nsWindow
        typealias IsKey = @convention(block) (NSWindow) -> Bool
        typealias Action = @convention(block) (NSWindow, AnyObject?) -> Void
        replace("isKeyWindow", { window in MainActor.assumeIsolated { Self.key === window } } as IsKey)
        replace("makeKeyAndOrderFront:", { window, _ in MainActor.assumeIsolated { Self.makeKey(window) } } as Action)
        replace("enterFullScreenMode:", { window, _ in MainActor.assumeIsolated { Self.change(window, entering: true) } } as Action)
        replace("exitFullScreenMode:", { window, _ in MainActor.assumeIsolated { Self.change(window, entering: false) } } as Action)
        replace("toggleFullScreen:", { window, _ in
            MainActor.assumeIsolated { Self.change(window, entering: !Self.inFullScreen.contains(ObjectIdentifier(window))) }
        } as Action)
        let styleMask = try original("styleMask", as: (@convention(c) (NSWindow, Selector) -> UInt).self)
        replace("styleMask", { window in
            let mask = styleMask(window, NSSelectorFromString("styleMask"))
            // WebKit's printing asks off the main thread.
            guard Thread.isMainThread, MainActor.assumeIsolated({ Self.inFullScreen.contains(ObjectIdentifier(window)) }) else { return mask }
            return mask | NSWindow.StyleMask.fullScreen.rawValue
        } as @convention(block) (NSWindow) -> UInt)
        let orderOut = try original("orderOut:", as: (@convention(c) (NSWindow, Selector, AnyObject?) -> Void).self)
        replace("orderOut:", { [weak nsWindow] window, sender in
            MainActor.assumeIsolated {
                Self.up.remove(ObjectIdentifier(window))
                // AppKit gives the keyboard to the next window.
                if window !== nsWindow, Self.key === window { Self.makeKey(nsWindow) }
            }
            orderOut(window, NSSelectorFromString("orderOut:"), sender)
        } as Action)
        // The menu bar sends its commands to the window with the keyboard, then to Loon's.
        typealias AppWindow = @convention(block) (NSApplication) -> NSWindow?
        replace("keyWindow", of: NSApplication.self, { _ in MainActor.assumeIsolated { Self.key } } as AppWindow)
        replace("mainWindow", of: NSApplication.self, { [weak nsWindow] _ in nsWindow } as AppWindow)
        // For a panel like the small video window AppKit takes the real keyboard from whoever is at the Mac. Where it cannot,
        // as on GitHub's Macs, it calls the hidden app active, which a remote view's one-time watch can answer by throwing.
        replace("_isNonactivatingPanel", of: SmallVideoPanel.self, { _ in false } as @convention(block) (NSWindow) -> Bool)
    }

    override func tearDown() async throws {
        // A closed window gives the keyboard up; it would keep its page alive.
        nsWindow.makeFirstResponder(nil)
        Self.key = nil
        try await super.tearDown()
    }

    func openVideo(_ path: String = "/video") async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: site.url(path)))
        try await play(tab)
        return tab
    }

    func play(_ tab: BrowserTab) async throws {
        try await letWebKitShow(tab)
        // WebKit draws no video on a hidden page, whose load then can wait for the first picture for good.
        try await waitForLoad(tab, title: "Video")
        // WebKit starts no autoplaying video in Low Power Mode; a script Loon runs counts as the user's own press.
        _ = try await js("video.play(); return null", in: tab)
        try await waitAsync("the video to play") {
            (try? await self.js("return !document.hidden && !video.paused && video.readyState > 2", in: tab)) as? Bool == true
        }
    }

    func letWebKitShow(_ tab: BrowserTab) async throws {
        // WebKit takes a page no display shows as hidden, and refuses it full screen.
        let page = try XCTUnwrap(tab.webView), selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(page.method(for: selector), to: Set.self)(page, selector, false)
        try await showToWebKit(tab)
    }

    /// WebKit looks again whether a page is hidden as its window comes in, which the stand-in keeps from happening by itself
    /// after full screen.
    func showToWebKit(_ tab: BrowserTab) async throws {
        nsWindow.orderOut(nil)
        nsWindow.orderBack(nil)
        try await waitAsync("WebKit to take the page as shown") {
            (try? await self.js("return !document.hidden && !document.fullscreenElement", in: tab)) as? Bool == true
        }
    }

    /// Clicks the page's full screen button; answers the window WebKit puts the page in.
    func goFullScreen(_ page: WKWebView, in tab: BrowserTab? = nil) async throws -> NSWindow {
        try await click(elementID: "full", in: tab)
        try await wait("full screen") { page.fullscreenState == .inFullscreen }
        let video = try XCTUnwrap(page.window)
        XCTAssertFalse(video === nsWindow, "WebKit shows the video in a window of its own")
        XCTAssertFalse(video.isVisible, "nothing shows on the display")
        return video
    }

    /// WebKit says full screen is over twice, first while the page is still in `video`, its own window.
    func waitForTheEnd(of page: WKWebView, in video: NSWindow) async throws {
        try await wait("full screen to end") { page.fullscreenState == .notInFullscreen && page.window !== video }
    }
}
