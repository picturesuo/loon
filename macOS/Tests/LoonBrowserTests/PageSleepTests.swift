// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Background pages sleep to free memory: under macOS memory pressure the page seen longest ago first and favorites
/// last, and after 30 minutes unseen except favorites. Protected pages never sleep. The tests post pressure and move
/// the clock through `PageSleep`'s seams.
@MainActor
final class PageSleepTests: ShellTestCase {
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

    override func setUp() async throws {
        try await super.setUp()
        browser.pageSleep.now = { [unowned self] in self.clock }
        browser.pageSleep.pressurePace = 3_600
    }

    override func tearDown() async throws {
        browser?.pageSleep.pressureChanged(underPressure: false)
        try await super.tearDown()
    }

    private func advance(minutes: Double) { clock += minutes * 60 }

    /// Opens `path` in a new tab, shows it until it has loaded and has history to save, and returns it.
    @discardableResult
    private func show(_ path: String, at location: Location? = nil) async throws -> BrowserTab {
        let tab: BrowserTab
        if let location {
            let id = NodeID()
            try browser.tryPerform([.openTab(id: id, url: server.url(path), title: "", at: location)])
            window.select(node: id)
            tab = try XCTUnwrap(window.selectedTab)
        } else {
            tab = try XCTUnwrap(window.newTab(url: server.url(path)))
        }
        try await waitForLoad(tab)
        try await wait("saveable history") { tab.sessionStateData != nil }
        return tab
    }

    private func isAwake(_ tab: BrowserTab) -> Bool { browser.liveTabs[tab.nodeID] === tab && tab.webView != nil }

    private func waitAsleep(_ tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("\(tab.title) to sleep", file: file, line: line) { self.browser.liveTabs[tab.nodeID] == nil }
    }

    /// Lets a pending check finish choosing (it awaits WebKit's media answer) without sleeping anything new.
    private func settleChecks() async throws { try await Task.sleep(for: .milliseconds(400)) }

    func testPressureSleepsTheBackgroundPageSeenLongestAgoFirstAndFavoritesLast() async throws {
        let favorite = try await show("/page/favorite", at: Location(.favorites(window.profileID)))
        advance(minutes: 0.5)
        let a = try await show("/page/a")
        advance(minutes: 0.5)
        let b = try await show("/page/b")
        advance(minutes: 0.5)
        let shown = try await show("/page/shown")

        browser.pageSleep.pressureChanged(underPressure: true)
        try await settleChecks()
        XCTAssertTrue([favorite, a, b, shown].allSatisfy(isAwake), "nothing seen in the last 2 minutes sleeps")

        advance(minutes: 3)
        browser.pageSleep.sleepOnePageUnderPressure()
        try await waitAsleep(a)
        XCTAssertTrue([favorite, b, shown].allSatisfy(isAwake), "one page per step, the oldest ordinary tab first")
        browser.pageSleep.sleepOnePageUnderPressure()
        try await waitAsleep(b)
        XCTAssertTrue(isAwake(favorite), "the favorite waits for every other tab")
        browser.pageSleep.sleepOnePageUnderPressure()
        try await waitAsleep(favorite)
        browser.pageSleep.sleepOnePageUnderPressure()
        try await settleChecks()
        XCTAssertTrue(isAwake(shown), "the page on screen never sleeps")
        XCTAssertNotNil(browser.state.nodes[a.nodeID], "a slept tab keeps its row")

        browser.pageSleep.pressureChanged(underPressure: false)
        let later = try await show("/page/later")
        window.select(node: shown.nodeID)
        advance(minutes: 10)
        browser.pageSleep.sleepOnePageUnderPressure()
        try await settleChecks()
        XCTAssertTrue(isAwake(later), "nothing sleeps once pressure ends")
    }

    func testPressureKeepsSleepingOnePagePerPaceWhileItLasts() async throws {
        let pages = [try await show("/page/p1"), try await show("/page/p2"), try await show("/page/p3")]
        try await show("/page/front")
        advance(minutes: 3)
        browser.pageSleep.pressurePace = 0.2
        browser.pageSleep.pressureChanged(underPressure: true)
        for page in pages { try await waitAsleep(page) }
    }

    func testPagesUnseenForThirtyMinutesSleepButFavoritesDoNot() async throws {
        let favorite = try await show("/page/favorite", at: Location(.favorites(window.profileID)))
        let a = try await show("/page/a")
        let b = try await show("/page/b")
        let shown = try await show("/page/shown")

        advance(minutes: 29)
        browser.pageSleep.sleepUnseenPages()
        try await settleChecks()
        XCTAssertTrue([favorite, a, b, shown].allSatisfy(isAwake), "29 minutes unseen is not yet 30")

        advance(minutes: 2)
        browser.pageSleep.sleepUnseenPages()
        try await waitAsleep(a)
        try await waitAsleep(b)
        try await settleChecks()
        XCTAssertTrue(isAwake(favorite), "a favorite never sleeps on the timer")
        XCTAssertTrue(isAwake(shown), "the page on screen never sleeps")
    }

    // Goal: the screen is told only of real selection changes. A page counts as seen until it leaves the screen,
    // and selecting the page already shown changes nothing.
    func testAPageCountsAsSeenUntilItLeavesTheScreen() async throws {
        let left = try await show("/page/left")
        advance(minutes: 20)
        let shown = try await show("/page/shown")
        advance(minutes: 5)
        window.select(node: shown.nodeID)
        advance(minutes: 6)
        browser.pageSleep.sleepUnseenPages()
        try await settleChecks()
        XCTAssertTrue(isAwake(left), "31 minutes after it opened, it left the screen only 11 minutes ago")

        advance(minutes: 20)
        browser.pageSleep.sleepUnseenPages()
        try await waitAsleep(left)
        XCTAssertTrue(isAwake(shown), "the page on screen never sleeps")
    }

    func testProtectedPagesStayLoadedUnderBothTriggers() async throws {
        // Typed into with a real key press while it was on screen.
        let typed = try await show("/long/typed")
        try await js("document.getElementById('field').focus()", in: typed)
        let webView = try XCTUnwrap(typed.webView)
        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(nsWindow.makeFirstResponder(webView))
        try press("x", keyCode: 7, in: nsWindow)
        try await wait("the typed letter to be heard") { typed.hasTextInputSinceCommit }
        // Text pasted in without a key press.
        let pasted = try await show("/long/pasted")
        try await js("""
            const field = document.getElementById('field');
            field.focus();
            document.execCommand('insertText', false, 'pasted');
            """, in: pasted)
        try await wait("the pasted text to be heard") { pasted.hasTextInputSinceCommit }
        // A paste the page puts in itself, as Lexical and Draft.js do, so no input event follows. The event is made by
        // script because a real one would read the person's clipboard.
        let handled = try await show("/long/handled")
        try await js("""
            const field = document.getElementById('field');
            field.addEventListener('paste', event => {
              event.preventDefault();
              field.value = event.clipboardData.getData('text/plain');
            });
            const clipboardData = new DataTransfer();
            clipboardData.setData('text/plain', 'pasted');
            field.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }));
            """, in: handled)
        try await wait("the handled paste to be heard") { handled.hasTextInputSinceCommit }
        // Text given without a key press to a frame from another site.
        let framed = try await show("/framed-input?\(server.port)")
        try await wait("the frame's text to be heard") { framed.hasTextInputSinceCommit }
        // Showing a script dialog.
        let prompting = try await show("/page/prompting")
        Task { _ = try? await prompting.webView?.callAsyncJavaScript("alert('wait')", contentWorld: .page) }
        try await wait("the dialog") { !prompting.prompts.isEmpty }
        // Running a download it started.
        let downloading = try await show("/page/downloading")
        try await js("location.href = '/file?name=held.bin&mode=slow'", in: downloading)
        try await wait("the download to start") { downloading.hasDownloadInProgress && self.server.isHolding("held.bin") }
        // Still loading its next page.
        let loading = try await show("/page/loading")
        loading.load(server.url("/slow-page?held"))
        try await wait("the slow page to start") { loading.isLoading && self.server.isHolding("slow-held") }
        // History WebKit's saved state would carry a password in, so none is saved.
        let secret = try XCTUnwrap(window.newTab(url: URL(string: "http://user:secret@127.0.0.1:\(server.port)/page/secret")))
        try await waitForLoad(secret)
        // Every pane of a split on screen.
        let panes = [try await show("/page/pane1"), try await show("/page/pane2"), try await show("/page/pane3"),
                     try await show("/page/pane4")]
        window.select(node: panes[0].nodeID)
        for other in panes.dropFirst() {
            window.select(node: panes[0].nodeID)
            window.openSplitView(with: other.nodeID)
        }
        window.select(node: panes[0].nodeID)
        try await wait("four panes") { self.window.pageArea.panes.count == 4 }
        try await checkStayLoadedUnderBothTriggers([typed, pasted, handled, framed, prompting, downloading, loading, secret] + panes,
                                                   showing: panes[0])
        let field = try await js("return document.getElementById('field').value", in: typed) as? String
        XCTAssertEqual(field, "x", "the typed text is still there")

        server.release("held.bin")
        server.release("slow-held")
        for prompt in prompting.prompts { prompting.answer(prompt, with: .ok) }
    }

    /// The ask: a page the person only scrolled with Space or an arrow, or pressed Command-C on, sleeps under both
    /// triggers. Its keys gave it no text to lose.
    func testAPageOnlyScrolledOrCopiedFromWithKeysSleeps() async throws {
        let first = try await showAndRead("/long/first")
        try await show("/page/front")
        advance(minutes: 3)
        browser.pageSleep.pressureChanged(underPressure: true)
        try await waitAsleep(first)
        browser.pageSleep.pressureChanged(underPressure: false)

        let second = try await showAndRead("/long/second")
        try await show("/page/front2")
        advance(minutes: 31)
        browser.pageSleep.sleepUnseenPages()
        try await waitAsleep(second)
    }

    /// Shows `path` and presses Space, the down arrow and Command-C on it.
    private func showAndRead(_ path: String) async throws -> BrowserTab {
        let tab = try await show(path)
        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(tab.webView)))
        // The page keeps Command-C from the Edit menu, whose Copy would replace the person's clipboard.
        try await js("""
            window.keys = [];
            document.addEventListener('keydown', event => {
              window.keys.push(event.key);
              if (event.metaKey) event.preventDefault();
            });
            """, in: tab)
        try press(" ", keyCode: 49, in: nsWindow)
        try press("\u{F701}", keyCode: 125, modifiers: [.function, .numericPad], in: nsWindow)
        try press("c", keyCode: 8, modifiers: .command, in: nsWindow)
        try await waitAsync("the page to hear the keys and scroll") {
            let heard = try? await self.js("return window.scrollY > 0 ? window.keys : []", in: tab) as? [String]
            return heard == [" ", "ArrowDown", "c"]
        }
        return tab
    }

    /// On its own, so the other protected pages are still checked while the speaker is off.
    func testAPagePlayingSoundStaysLoadedUnderBothTriggers() async throws {
        try skipWhileTheSpeakerIsOff()
        let sound = try await show("/media-loop/sound")
        try await click(elementID: "play", in: sound)
        let webView = try XCTUnwrap(sound.webView)
        try await waitAsync("the clip to play", timeout: 10) { await webView.requestMediaPlaybackState() == .playing }
        try await checkStayLoadedUnderBothTriggers([sound], showing: try await show("/page/front"))
    }

    /// Runs each trigger with `shown` on screen and fails for any of `pages` it put to sleep. An unprotected page
    /// opened after them shows that the trigger ran and had considered them all, the oldest first.
    private func checkStayLoadedUnderBothTriggers(_ pages: [BrowserTab], showing shown: BrowserTab,
                                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        let control = try await show("/page/control")
        window.select(node: shown.nodeID)
        advance(minutes: 31)
        browser.pageSleep.pressurePace = 0.1
        browser.pageSleep.pressureChanged(underPressure: true)
        try await waitAsleep(control, file: file, line: line)
        try await Task.sleep(for: .seconds(1.5))
        browser.pageSleep.pressureChanged(underPressure: false)
        XCTAssertEqual(pages.filter { !isAwake($0) }.map(\.title), [], "no protected page slept under pressure",
                       file: file, line: line)

        let second = try await show("/page/control2")
        window.select(node: shown.nodeID)
        advance(minutes: 31)
        browser.pageSleep.sleepUnseenPages()
        try await waitAsleep(second, file: file, line: line)
        try await settleChecks()
        XCTAssertEqual(pages.filter { !isAwake($0) }.map(\.title), [], "no protected page slept on the timer",
                       file: file, line: line)
    }

    /// Shown windows keep WebKit's default, which suspends pages out of view. Suspended pages still sleep, and one
    /// given text before it was suspended stays.
    func testSuspendedBackgroundPagesSleepAndOnesGivenTextStay() async throws {
        browser.keepsHiddenPagesRunning = false
        let profile = try XCTUnwrap(window.createProfile())
        profileIDs.insert(profile.rawValue)
        let pasted = try await show("/ticking/pasted")
        XCTAssertEqual(pasted.webView?.configuration.preferences.inactiveSchedulingPolicy, .suspend)
        try await js("""
            const field = document.getElementById('field');
            field.focus();
            document.execCommand('insertText', false, 'pasted');
            """, in: pasted)
        try await wait("the pasted text to be heard") { pasted.hasTextInputSinceCommit }
        let quiet = [try await show("/ticking/q1"), try await show("/ticking/q2")]
        let front = try await show("/page/front")
        for name in ["pasted", "q1", "q2"] { try await waitSuspended(name) }

        weak var firstView = quiet[0].webView, secondView = quiet[1].webView
        advance(minutes: 3)
        browser.pageSleep.pressurePace = 0.2
        browser.pageSleep.pressureChanged(underPressure: true)
        for page in quiet { try await waitAsleep(page) }
        try await wait("the slept pages' web views to be freed", timeout: 10) { firstView == nil && secondView == nil }
        try await Task.sleep(for: .seconds(1.5))
        browser.pageSleep.pressureChanged(underPressure: false)
        XCTAssertTrue(isAwake(pasted), "the page given text stays under pressure")
        XCTAssertTrue(isAwake(front), "the page on screen stays")

        let later = try await show("/ticking/later")
        window.select(node: front.nodeID)
        try await waitSuspended("later")
        weak var laterView = later.webView
        advance(minutes: 31)
        browser.pageSleep.sleepUnseenPages()
        try await waitAsleep(later)
        try await wait("the slept page's web view to be freed", timeout: 10) { laterView == nil }
        try await settleChecks()
        XCTAssertTrue(isAwake(pasted), "the page given text stays on the timer")
    }

    /// A page restored from the back-forward cache with the text it was given still counts as given text.
    func testAPageBackFromTheCacheKeepsItsTextMark() async throws {
        let page = try await show("/long/cached")
        try await js("""
            window.restoredFromCache = 'same document';
            const field = document.getElementById('field');
            field.focus();
            document.execCommand('insertText', false, 'pasted');
            """, in: page)
        try await wait("the pasted text to be heard") { page.hasTextInputSinceCommit }
        let first = page.committedNavigationCount
        try await js("document.getElementById('next').click()", in: page)
        try await wait("the next page") { page.committedNavigationCount > first && !page.isLoading }
        XCTAssertFalse(page.hasTextInputSinceCommit, "the next page was given nothing")
        let second = page.committedNavigationCount
        try await js("history.back()", in: page)
        try await wait("the page back") { page.committedNavigationCount > second && !page.isLoading }
        let restored = try await js("return window.restoredFromCache", in: page) as? String
        XCTAssertEqual(restored, "same document", "the page came back from the back-forward cache")
        let field = try await js("return document.getElementById('field').value", in: page) as? String
        XCTAssertEqual(field, "pasted")
        try await wait("the restored text to be heard") { page.hasTextInputSinceCommit }
        try await show("/page/front")
        advance(minutes: 31)
        browser.pageSleep.sleepUnseenPages()
        try await settleChecks()
        XCTAssertTrue(isAwake(page), "the page with its text stays")
    }

    /// Waits until the `/ticking/NAME` page's timer has stopped asking the server for a second and a half.
    private func waitSuspended(_ name: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        var count = server.count("/tick/\(name)")
        var still = 0
        try await waitAsync("\(name) to be suspended", timeout: 60, file: file, line: line) {
            try? await Task.sleep(for: .milliseconds(500))
            let now = self.server.count("/tick/\(name)")
            still = now == count ? still + 1 : 0
            count = now
            return still >= 3
        }
    }

    func testASleptPageComesBackWithItsAddressHistoryAndScroll() async throws {
        let page = try await show("/long/history")
        let first = page.committedNavigationCount
        try await js("document.getElementById('next').click()", in: page)
        try await wait("the second page") { page.committedNavigationCount > first && !page.isLoading }
        try await wait("saveable history") { page.sessionStateData != nil }
        try await js("window.scrollTo(0, 2000)", in: page)
        let onScreen = page.sessionStateData
        let scrolled = try await js("return Math.round(window.scrollY)", in: page) as? Int
        XCTAssertEqual(scrolled, 2000)
        try await show("/page/front")
        // WebKit records the scroll position in the page's history entry once the page has left the window, and a
        // page sleeps at least 2 minutes after that.
        try await wait("the scroll position to reach the saved history") { page.sessionStateData != onScreen }
        advance(minutes: 3)
        browser.pageSleep.pressureChanged(underPressure: true)
        try await waitAsleep(page)
        browser.pageSleep.pressureChanged(underPressure: false)

        window.select(node: page.nodeID)
        let back = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(back === page, "the page loads anew")
        try await waitForLoad(back)
        XCTAssertEqual(back.url, server.url("/long/history-next"))
        XCTAssertTrue(back.canGoBack, "its back history came back")
        let historyLength = try await js("return history.length", in: back) as? Int
        XCTAssertEqual(historyLength, 2)
        try await waitAsync("the scroll position to return", timeout: 5) {
            (try? await self.js("return Math.round(window.scrollY)", in: back) as? Int) == 2000
        }
    }

    /// A key press for `target`'s first responder, offered as a key equivalent first when Command is held.
    private func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                       in target: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: target.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        if modifiers.contains(.command), target.performKeyEquivalent(with: event) { return }
        target.sendEvent(event)
    }
}
