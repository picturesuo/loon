// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The person's report: "And I can't exit full screen. A different tab. It's too glitchy."
@MainActor
final class LeavingFullScreenTests: WebKitVideoTestCase {
    private static let escape: CGKeyCode = 53, f: CGKeyCode = 3, tab: CGKeyCode = 48, down: CGKeyCode = 125
    private var other: BrowserTab!
    private var tab: BrowserTab!
    private var page: WKWebView!
    private var previousMenu: NSMenu?

    override func setUp() async throws {
        try await super.setUp()
        previousMenu = NSApp.mainMenu
        NSApp.mainMenu = MainMenu.make()
        // macOS marks an ordinary app's resizable window so by itself, but not a hidden test process's.
        nsWindow.collectionBehavior.insert(.fullScreenPrimary)
    }

    override func tearDown() async throws {
        NSApp.mainMenu = previousMenu
        other = nil
        tab = nil
        page = nil
        try await super.tearDown()
    }

    private func open(_ path: String = "/video") async throws {
        other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        tab = try await openVideo(path)
        page = try XCTUnwrap(tab.webView)
        window.focusShownPage()
    }

    /// A key press in AppKit's order: the window with the keyboard, the menu bar, then what has the keyboard.
    private func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) throws {
        let press = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
        press.flags = flags
        let event = try XCTUnwrap(NSEvent(cgEvent: press)), target = try XCTUnwrap(keyWindow)
        if !flags.isDisjoint(with: [.maskCommand, .maskControl]),
           target.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
        target.sendEvent(event)
    }

    /// `shown` is the tab in front, with nothing of full screen left over it.
    private func expectOut(of video: NSWindow, showing shown: BrowserTab, timeout: TimeInterval = 5, line: UInt = #line) async throws {
        try await wait("the video's window to go", timeout: timeout, line: line) {
            !video.styleMask.contains(.fullScreen) && !self.isUp(video) && self.page.window !== video
        }
        XCTAssertTrue(keyWindow === nsWindow, "Loon's window has the keyboard", line: line)
        XCTAssertTrue(window.selectedTab === shown, "\(window.selectedTab?.title ?? "nothing") is chosen", line: line)
        XCTAssertTrue(window.sidebar.outlineView.window === nsWindow, "the sidebar is back", line: line)
    }

    // MARK: Going to another tab

    func testAnotherTabChosenAsFullScreenIsPressedKeepsTheVideoFromStaying() async throws {
        try await open()
        var video: NSWindow?
        let entry = page.observe(\.fullscreenState) { page, _ in
            MainActor.assumeIsolated { if page.fullscreenState == .enteringFullscreen { video = page.window } }
        }
        // The page says so in its title just before it asks, so WebKit has not taken the page yet.
        let choose: @MainActor (WKWebView) -> Void = { [unowned self] page in
            guard page.title == "Pressed", window.selectedTab !== other else { return }
            XCTAssertEqual(page.fullscreenState, .notInFullscreen)
            window.select(other)
        }
        let choice = page.observe(\.title) { page, _ in MainActor.assumeIsolated { choose(page) } }
        try await click(elementID: "told", in: tab)
        try await wait("WebKit to take the page into full screen all the same") { video != nil }
        try await expectOut(of: XCTUnwrap(video), showing: other)
        XCTAssertEqual(area.subviews, [other.webView])
        entry.invalidate()
        choice.invalidate()
    }

    /// However the person's next two actions follow the press for full screen, at once or in the middle of a slide, the video
    /// ends up in full screen only while its own tab is the one chosen.
    func testNoOrderOfActionsLeavesTheVideoOverAnotherTab() async throws {
        enum Action: CaseIterable { case otherTab, videosTab, escape }
        let steps: [(action: Action, delay: TimeInterval)] = Action.allCases.flatMap { action in
            [0, Self.slide / 2].map { (action: action, delay: $0) }
        }
        try await open()
        for first in steps {
            for second in steps {
                try await click(elementID: "full", in: tab)
                for step in [first, second] {
                    if step.delay > 0 { try await Task.sleep(for: .seconds(step.delay)) }
                    switch step.action {
                    case .otherTab: window.select(other)
                    case .videosTab: window.select(tab)
                    case .escape: try press(Self.escape)
                    }
                }
                let order = "the press" + [first, second].map { ", \($0.action) after \($0.delay) s" }.joined()
                // Longer than a slide in, one out and the page's own part between them, so nothing is still to begin. WebKit
                // then waits for the page's next picture, which a busy Mac can hold back.
                try await Task.sleep(for: .seconds(3 * Self.slide))
                var isFull = false
                try await wait("the tab chosen to show, and nothing over it, after \(order)") {
                    isFull = self.page.window?.styleMask.contains(.fullScreen) == true
                    guard !self.isSliding else { return false }
                    guard self.window.selectedTab === self.other else { return isFull || self.page.window === self.nsWindow }
                    return !isFull && self.area.subviews == [self.other.webView] && self.keyWindow === self.nsWindow
                }
                window.select(tab)
                if isFull, let video = page.window {
                    video.toggleFullScreen(nil)
                    try await wait("the video to leave after \(order)") { !self.isSliding && self.page.window === self.nsWindow }
                }
                try await showToWebKit(tab)
                window.focusShownPage()
            }
        }
    }

    func testChoosingTheOtherSideOfASplitLeavesFullScreen() async throws {
        try await split { _ in window.select(other) }
    }

    func testClickingTheOtherSideOfASplitInTheSidebarLeavesFullScreen() async throws {
        try await split { video in
            await self.rest(at: 1, in: video) { self.peek.phase == .shown }
            video.makeFirstResponder(window.sidebar.outlineView)
            clickRow(of: other)
        }
    }

    private func split(_ choose: (NSWindow) async throws -> Void) async throws {
        try await open()
        window.openSplitView(with: other.nodeID)
        window.select(tab)
        try await wait("both sides") { self.window.pageArea.panes.count == 2 && self.page.window != nil }
        try await showToWebKit(tab)
        window.focusShownPage()
        let video = try await goFullScreen(page, in: tab)
        try await choose(video)
        try await expectOut(of: video, showing: other)
        try await wait("WebKit to be done") { self.page.superview?.subviews == [self.page] }
        XCTAssertEqual(window.pageArea.panes.compactMap { $0.shownTab?.nodeID }.count, 2, "both sides are still shown")
        XCTAssertTrue(window.selectedTab === other, "and the side chosen stays chosen")
        XCTAssertFalse((nsWindow.firstResponder as? NSView)?.isDescendant(of: page) == true, "the keyboard is not on the side left")
    }

    func testControlTabInAFullScreenVideoGoesToTheTabBefore() async throws { try await tabKey(Self.tab, .maskControl) }
    func testOptionCommandDownInAFullScreenVideoGoesToTheNextTab() async throws {
        try await tabKey(Self.down, [.maskCommand, .maskAlternate, .maskNumericPad, .maskSecondaryFn])
    }

    private func tabKey(_ key: CGKeyCode, _ flags: CGEventFlags) async throws {
        try await open()
        // The blank tab a window starts with is a neighbor too.
        for blank in browser.liveTabs.values where blank.isBlank { window.close(blank) }
        let video = try await goFullScreen(page, in: tab)
        try press(key, flags)
        try await expectOut(of: video, showing: other)
        XCTAssertEqual(area.subviews, [other.webView])
    }

    // MARK: A busy page

    func testAnotherTabLeavesABusyPagesFullScreen() async throws { try await busy(showing: \.other) { window.select(other) } }
    func testEscapeLeavesABusyPagesFullScreen() async throws { try await busy(showing: \.tab) { try press(Self.escape) } }
    func testControlCommandFLeavesABusyPagesFullScreen() async throws {
        try await busy(showing: \.tab) { try press(Self.f, [.maskControl, .maskCommand]) }
    }

    private func busy(showing shown: KeyPath<LeavingFullScreenTests, BrowserTab?>, _ leave: () throws -> Void) async throws {
        try await open()
        let video = try await goFullScreen(page, in: tab), shown = try XCTUnwrap(self[keyPath: shown])
        // Awaiting this would await the loop.
        page.evaluateJavaScript("setTimeout(() => { const end = Date.now() + 6000; while (Date.now() < end); }, 0); null", completionHandler: nil)
        try await Task.sleep(for: .milliseconds(200))
        var answers = false
        page.evaluateJavaScript("null") { _, _ in MainActor.assumeIsolated { answers = true } }
        try leave()
        try await expectOut(of: video, showing: shown, timeout: 3)
        XCTAssertFalse(answers, "the page is still busy")
        XCTAssertTrue(area.subviews.contains { $0 === shown.webView })
        try await wait("the page to answer") { answers }
        try await wait("only the page chosen to be shown") { self.area.subviews == [shown.webView] }
        XCTAssertTrue(window.selectedTab === shown)
    }

    // MARK: The keys

    func testTheFirstEscapeLeavesAfterAClickInTheSidebarOverTheVideo() async throws {
        try await open()
        let video = try await goFullScreen(page, in: tab)
        await rest(at: 1, in: video) { self.peek.phase == .shown }
        video.makeFirstResponder(window.sidebar.outlineView)
        clickRow(of: tab)
        XCTAssertTrue(page.window === video, "the click leaves the video where it is")
        try press(Self.escape)
        try await expectOut(of: video, showing: tab)
        try await wait("WebKit to be done") { self.area.subviews == [self.page] }
    }

    func testAPageThatTakesEveryKeyCannotKeepControlCommandF() async throws {
        try await open("/video?greedy")
        let video = try await goFullScreen(page, in: tab)
        try press(Self.f, [.maskControl, .maskCommand])
        try await expectOut(of: video, showing: tab)
        nsWindow.toggleFullScreen(nil)
        try await Task.sleep(for: .seconds(2 * Self.slide))
        XCTAssertTrue(nsWindow.styleMask.contains(.fullScreen))
        window.focusShownPage()
        try press(Self.f, [.maskControl, .maskCommand])
        try await wait("Loon's own window to leave full screen", timeout: 3) { !self.nsWindow.styleMask.contains(.fullScreen) }
    }
}
