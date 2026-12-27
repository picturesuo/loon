// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The plan for full screen video says Escape puts everything back and Loon goes to a new desktop only from a window. In
/// any order of events, once macOS is done: a page in full screen fills a window that is in macOS full screen, and
/// without one the page is in its place and the window is where the person put it.
@MainActor
final class FullScreenCoverTests: XCTestCase {
    private enum Event: String, CaseIterable {
        case pageEnters, pageLeaves
        /// ⌃⌘F or the green button.
        case personToggles
        case macOSFinishes, macOSRefuses
        /// Loon asks macOS for the next change the turn after the last one ended.
        case nextTurn
    }

    func testEveryOrderOfUpToSixEventsEndsWhereThePersonPutTheWindow() {
        var orders = 0
        func extend(_ order: [Event]) {
            for event in Event.allCases {
                let next = order + [event]
                guard autoreleasepool(invoking: { check(next) }) else { continue }
                orders += 1
                if next.count < 6 { extend(next) }
            }
        }
        extend([])
        XCTAssertGreaterThan(orders, 500)
        print("full screen: \(orders) orders of events")
    }

    /// False when the last event cannot happen after the ones before it.
    private func check(_ order: [Event]) -> Bool {
        let window = Window(contentRect: NSRect(x: -30000, y: -30000, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // AppKit gives the menu no keys until every change it was told of has ended, and a refused one never does here.
        defer { window.endNotices() }
        let home = NSView(frame: NSRect(x: 200, y: 0, width: 600, height: 600)), page = Page(frame: home.bounds)
        window.contentView?.addSubview(home)
        home.addSubview(page)
        let cover = FullScreenCover(window: window)
        var isPageFull = false, personsChoice = false, hasNextTurn = false

        func perform(_ event: Event) -> Bool {
            switch event {
            case .pageEnters, .pageLeaves:
                guard isPageFull != (event == .pageEnters) else { return false }
                isPageFull.toggle()
                cover.follow(page, isFullScreen: isPageFull)
            case .personToggles:
                guard !window.isChanging else { return false }
                personsChoice = !window.isInFullScreen
                if !personsChoice { isPageFull = false }
                window.toggleFullScreen(nil)
            case .macOSFinishes:
                guard window.isChanging else { return false }
                window.finish()
                hasNextTurn = true
            case .macOSRefuses:
                guard window.isChanging else { return false }
                window.isChanging = false
                isPageFull = false
                // A window macOS kept in full screen waits for the person.
                personsChoice = window.isInFullScreen
                cover.changeFailed()
            case .nextTurn:
                guard hasNextTurn else { return false }
                hasNextTurn = false
                var isOver = false
                DispatchQueue.main.async { isOver = true }
                while !isOver { RunLoop.main.run(mode: .default, before: .distantFuture) }
            }
            return true
        }

        let name = order.map(\.rawValue).joined(separator: ", ")
        for event in order { guard perform(event) else { return false } }
        // At most out and in again, or in and out again.
        for _ in 0..<3 {
            _ = perform(.macOSFinishes)
            _ = perform(.nextTurn)
        }
        XCTAssertFalse(window.isChanging, "\(name): it comes to rest")
        XCTAssertEqual(window.isInFullScreen, isPageFull || personsChoice, "\(name): the window")
        XCTAssertTrue(page.superview === (isPageFull ? cover : home), "\(name): the page")
        return true
    }

    /// macOS's part: it says a change begins at once, ends it later, and ignores a request made meanwhile.
    private final class Window: NSWindow {
        var isInFullScreen = false, isChanging = false
        private var openNotices = 0
        override var isVisible: Bool { true }
        override var styleMask: NSWindow.StyleMask {
            get { isInFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }

        override func toggleFullScreen(_ sender: Any?) {
            guard !isChanging else { return }
            isChanging = true
            openNotices += 1
            NotificationCenter.default.post(name: isInFullScreen ? NSWindow.willExitFullScreenNotification : NSWindow.willEnterFullScreenNotification, object: self)
        }

        func endNotices() {
            while openNotices > 0 {
                openNotices -= 1
                NotificationCenter.default.post(name: isInFullScreen ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification, object: self)
            }
        }

        func finish() {
            isInFullScreen.toggle()
            isChanging = false
            openNotices -= 1
            NotificationCenter.default.post(name: isInFullScreen ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification, object: self)
        }
    }

    private final class Page: NSView, PageView {
        var dialogKeyHandler: ((NSEvent) -> Bool)?
        var onFocusRequest: (() -> Void)?
        var escapeHandler: (() -> Bool)?
        var onWidthChange: (() -> Void)?
        var keyView: NSView { self }
        var isShowingFullScreen: Bool { false }
        var isCapturingMedia: Bool { false }
        func exitFullScreen() {}
        func findString(_ query: String, backwards: Bool, fromMatchStart: Bool, completion: @escaping @MainActor (Bool?) -> Void) {}
        func endFind() {}
        func pagePicture(afterScreenUpdates: Bool) async throws -> NSImage { throw PageViewError() }
        func runScript(_ body: String, arguments: [String: Any]) async throws -> Any? { nil }
        func runWaitingScript(_ body: String, arguments: [String: Any], completion: @escaping @MainActor (Any?) -> Void) {}
        func isPlayingMedia(timeout: Duration) async -> Bool? { nil }
    }
}
