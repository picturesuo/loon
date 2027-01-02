// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The owner's ask: a playing video follows the person across spaces in a small window. WebKit plays a real film in
/// Loon's real small window, which `SmallWindowStandIn` keeps off the screen. Every order of events is
/// `SmallVideoTests`' in LoonRuntime; these check that the shell and WebKit follow it.
@MainActor
final class SmallVideoWindowTests: ShellTestCase {
    private typealias Out = SmallWindowStandIn
    private var replaced: [(Method, IMP)] = []

    override func setUp() async throws {
        try await super.setUp()
        try skipWhileTheSpeakerIsOff()
        browser.mediaWatch.interval = 0.3
    }

    override func tearDown() async throws {
        for (method, old) in replaced.reversed() { method_setImplementation(method, old) }
        replaced = []
        let panel = browser.smallVideo.panel
        try await super.tearDown()
        XCTAssertFalse(panel.isVisible, "the small window goes with its page")
    }

    // MARK: Helpers

    private var small: SmallVideoController { browser.smallVideo }
    private var isUp: Bool { small.panel.isVisible }

    /// Opens a film page in a new tab and presses its Play button.
    private func playFilm(_ name: String = "one", in target: BrowserWindowController? = nil) async throws -> BrowserTab {
        let tab = try XCTUnwrap((target ?? window).newTab(url: server.url("/film/\(name)")))
        try await start(tab)
        return tab
    }

    private func start(_ tab: BrowserTab) async throws {
        try await waitForLoad(tab)
        try await waitAsync("the film to arrive") { (try? await self.film("readyState >= 3", in: tab)) == true }
        try await click(elementID: "play", in: tab)
        try await waitAsync("the film to play") { (try? await self.isPlaying(tab)) == true }
        try await wait("Loon to hear of it") { tab.mediaElementsPlaying }
    }

    private func film(_ property: String, in tab: BrowserTab) async throws -> Bool? {
        try await js("return document.getElementById('film').\(property)", in: tab) as? Bool
    }

    private func isPlaying(_ tab: BrowserTab) async throws -> Bool { try await film("paused", in: tab) == false }

    private func isInPage(_ tab: BrowserTab) async throws -> Bool {
        try await js("return !document.querySelector('[data-small-video], [popover]') && document.adoptedStyleSheets.length === 0", in: tab) as? Bool == true
    }

    private func leave(_ target: BrowserWindowController? = nil) async throws {
        let other = try XCTUnwrap((target ?? window).newTab(url: server.url("/page/reading")))
        try await waitForLoad(other)
    }

    /// Loon reads what is in view at the end of a turn, so a page left within the one it was chosen in never counts as shown.
    private func show(_ tab: BrowserTab, in target: BrowserWindowController? = nil) async throws {
        clickRow(of: tab, in: target)
        try await wait("the page in view") { self.small.state.inView.contains(tab.nodeID) }
    }

    private func waitUntilOut(_ tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the small window", file: file, line: line) {
            self.isUp && self.small.state.out == tab.nodeID && tab.webView?.window === self.small.panel
        }
    }

    private func waitUntilBack(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the video to be back", file: file, line: line) { !self.isUp && self.small.state.out == nil }
    }

    /// A second passes with no small window, and the film was playing all along.
    private func assertNothingOpens(_ tab: BrowserTab, _ why: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let opened = Out.opened
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(Out.opened - opened, 0, why, file: file, line: line)
        XCTAssertFalse(isUp, why, file: file, line: line)
        XCTAssertNil(small.state.out, why, file: file, line: line)
        let plays = try await isPlaying(tab)
        XCTAssertTrue(plays, "the film still plays", file: file, line: line)
    }

    private func replace(_ name: String, of owner: AnyClass? = NSWindow.self, _ block: Any) throws {
        let method = try XCTUnwrap(class_getInstanceMethod(owner, NSSelectorFromString(name)))
        replaced.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
    }

    // MARK: Following

    func testTheVideoFollowsAcrossTabsAndSpacesAndGoesBackWhenItsTabIsChosen() async throws {
        let tab = try await playFilm(), home = window.spaceID
        XCTAssertFalse(isUp, "a page in view keeps its video")
        try await leave()
        try await waitUntilOut(tab)

        let space = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Elsewhere"))
        window.show(space: space)
        XCTAssertEqual(window.spaceID, space)
        try await leave()
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertTrue(isUp, "the same window stays in the other space")
        var plays = try await isPlaying(tab)
        XCTAssertTrue(plays)

        window.show(space: home)
        clickRow(of: tab)
        try await waitUntilBack()
        plays = try await isPlaying(tab)
        XCTAssertTrue(plays, "back in the page, still playing")
        let inPage = try await isInPage(tab)
        XCTAssertTrue(inPage)
    }

    /// The owner's report: the video vanished for a third of a second at each change, and stayed away when he had only just
    /// come back to its tab.
    func testEveryChangeShowsTheVideoWithinTwoTurnsHoweverFast() async throws {
        try await leave()
        let other = window.selectedNodeID!, tab = try await playFilm()
        for change in 1...20 {
            window.select(node: other)
            await turns(2)
            XCTAssertTrue(isUp, "change \(change)")
            XCTAssertTrue(tab.webView?.window === small.panel, "change \(change)")
            window.select(node: tab.nodeID)
            await turns(2)
            XCTAssertFalse(isUp, "change \(change)")
            XCTAssertTrue(tab.webView?.window === window.window, "change \(change)")
        }
        let plays = try await isPlaying(tab)
        XCTAssertTrue(plays)
    }

    private func turns(_ count: Int) async {
        for _ in 0..<count { await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } } }
    }

    /// A video still loading as its page is left goes out as it starts.
    func testAVideoThatStartsJustAfterItsPageIsLeftStillGoesOut() async throws {
        let tab = try await playFilm()
        _ = try await js("film.pause()", in: tab)
        try await wait("Loon to hear of the pause") { tab.smallVideo == nil }
        try await leave()
        XCTAssertFalse(isUp)
        _ = try await js("film.play()", in: tab)
        try await waitUntilOut(tab)
    }

    func testAPlayerInAFrameAndOneInAShadowRootFollow() async throws {
        for name in ["framed", "shadow"] {
            let tab = try XCTUnwrap(window.newTab(url: server.url("/film/\(name)")))
            try await waitForLoad(tab)
            // Until the film has come, a click plays nothing.
            try await waitAsync("the \(name) film to play") {
                try? await self.click(elementID: "box", in: tab)
                return tab.mediaElementsPlaying
            }
            try await wait("Loon to hear of the \(name) film") { tab.smallVideo != nil }
            let place = try XCTUnwrap(tab.smallVideo).place, page = try XCTUnwrap(tab.webView).bounds.size
            XCTAssertEqual(place.width * page.width, 480, accuracy: 1, name)
            XCTAssertEqual(place.height * page.height, 270, accuracy: 1, name)
            let top = try await js("return document.getElementById('box').getBoundingClientRect().top", in: tab) as? Double
            XCTAssertEqual(place.minY * page.height, try XCTUnwrap(top), accuracy: 1, name)
            try await leave()
            try await waitUntilOut(tab)
            if name == "framed" {
                try await waitAsync("the frame over the rest of its page") {
                    (try? await self.js("return document.getElementById('box').matches(':popover-open')", in: tab)) as? Bool == true
                }
            }
            clickRow(of: tab)
            try await waitUntilBack()
            try performContextMenu("Close Tab", for: tab.nodeID)
        }
    }

    /// Seen on a video site: its search box took the cursor, and the page came back 2 to 3 points off.
    func testThePageComesBackWithItsCursorAndPlaceUntouched() async throws {
        let tab = try await playFilm(), page = try XCTUnwrap(tab.webView), size = page.bounds.size
        _ = try await js("document.body.prepend(document.createElement('input')); return null", in: tab)
        try await leave()
        try await waitUntilOut(tab)
        XCTAssertEqual(page.convert(page.bounds, to: nil).size, size, "views drawn at another scale are rounded to its pixels")
        clickRow(of: tab)
        try await waitUntilBack()
        let focused = try await js("return document.activeElement.tagName", in: tab) as? String
        XCTAssertNotEqual(focused, "INPUT")
    }

    /// The owner's report that the video sometimes fails while changing tabs fast. Loon photographs each page it leaves,
    /// and two such pictures at once left WebKit's video process waiting for good, and the first page with it.
    func testTwoFilmsLeftWithinASecondBothGoOn() async throws {
        let first = try await playFilm("one")
        try await leave()
        try await waitUntilOut(first)
        let second = try await playFilm("two")
        for _ in 0..<3 {
            for tab in [first, second] { try await show(tab) }
        }
        for tab in [first, second] {
            var time: Double?
            tab.webView?.callAsyncJavaScript("return document.getElementById('film').currentTime", in: nil, in: .page) {
                time = (try? $0.get()) as? Double
            }
            try await wait("the page to answer") { time != nil }
        }
    }

    // MARK: The line, and the window's size and place

    func testTheLineAlongTheBottomShowsHowFarTheVideoIs() async throws {
        let tab = try await playFilm(), controls = small.panel.controls
        try await leave()
        try await waitUntilOut(tab)
        // The film is 4 seconds long.
        _ = try await js("film.pause(); film.currentTime = 3; return null", in: tab)
        try await wait("the line at three quarters") { controls.progress.fraction == 0.75 && !controls.progress.playing }
        controls.layoutSubtreeIfNeeded()
        XCTAssertEqual(controls.line.frame.width, controls.bounds.width * 0.75, accuracy: 0.5)
        XCTAssertEqual(controls.line.frame.maxY, controls.bounds.maxY)
        XCTAssertFalse(controls.line.isHidden)
        controls.play.performClick(nil)
        try await wait("the film to play again") { controls.progress.playing }
    }

    /// The owner's report: "little screen is cut out too", with a picture whose right side was missing. The page had got
    /// another width since it last said where its video was.
    func testTheWholeVideoShowsInItsShapeWhenItsPageJustChangedSize() async throws {
        let other = try XCTUnwrap(window.newTab(url: server.url("/page/reading")))
        try await waitForLoad(other)
        let nsWindow = try XCTUnwrap(window.window), old = nsWindow.frame
        defer { nsWindow.setFrame(old, display: false) }
        let tab = try await playFilm()
        _ = try await js("film.style = 'position: fixed; inset: 0; width: 100%; height: 100%'; return null", in: tab)
        try await wait("Loon to hear of the new place") { tab.smallVideo.map { $0.place.width > 0.99 || $0.place.height > 0.99 } == true }
        nsWindow.setFrame(NSRect(x: old.minX, y: old.minY, width: old.width - 260, height: old.height), display: true)
        window.select(node: other.nodeID)
        try await waitUntilOut(tab)
        try await waitForTheWholeFilm(shape: 16.0 / 9, in: tab)
    }

    /// The same report, for a page that puts another film in its player, as a video site does after an advert.
    func testTheWindowTakesTheShapeOfTheNextFilmInItsPlayer() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        try await waitForTheWholeFilm(shape: 16.0 / 9, in: tab)
        for (name, shape) in [("film-upright", 9.0 / 16), ("film", 16.0 / 9)] {
            _ = try await js("film.src = URL.createObjectURL(await (await fetch('/\(name).mp4')).blob()); film.play(); return null", in: tab)
            try await waitForTheWholeFilm(shape: shape, in: tab)
        }
        XCTAssertEqual(small.panel.frame.width, 400, accuracy: 1, "as large as before")
    }

    /// Seen on a video site: it moved its player in the page for a narrower layout, and other parts of the page could cover it.
    func testAPageThatMovesItsPlayerKeepsItOverTheRest() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        _ = try await js("""
            const cover = document.createElement('div');
            cover.style = 'position: fixed; inset: 0; background: red; z-index: 2147483647';
            document.body.append(cover);
            document.body.prepend(film);
            film.play();
            return null
            """, in: tab)
        try await waitAsync("the film over the page") {
            (try? await self.js("""
                const box = film.getBoundingClientRect();
                return document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2) === film;
                """, in: tab)) as? Bool == true
        }
        try await waitForTheWholeFilm(shape: 16.0 / 9, in: tab)
    }

    /// What the window shows of the page is the box of the video `id`, and both have its shape.
    private func waitForTheWholeFilm(shape: Double, in tab: BrowserTab, id: String = "film", line: UInt = #line) async throws {
        let page = try XCTUnwrap(tab.webView), stage = small.panel.stage
        var seen = ""
        for _ in 0..<40 {
            let box = try await js("""
                const film = document.getElementById('\(id)'), box = film.getBoundingClientRect(), scale = \(page.bounds.width) / innerWidth;
                return [box.left, box.top, box.width, box.height].map(value => value * scale).concat(film.videoWidth / film.videoHeight);
                """, in: tab) as? [Double] ?? []
            stage.layoutSubtreeIfNeeded()
            let shown = try XCTUnwrap(page.layer).convert(stage.bounds, from: stage.layer)
            seen = "film \(box), shown \(shown), window \(small.panel.frame.size)"
            if box.count == 5, abs(box[4] / shape - 1) < 0.01, abs(box[2] / box[3] / shape - 1) < 0.01,
               abs(small.panel.frame.width / small.panel.frame.height / shape - 1) < 0.01,
               zip(box, [shown.minX, shown.minY, shown.width, shown.height]).allSatisfy({ abs($0 - $1) < 2 }) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the whole film never showed: \(seen)", line: line)
    }

    /// The owner's ask: "allow the ability to back and forward just like ten seconds". And no advert is cut short: the
    /// buttons do nothing while the video's player marks one, as YouTube's does with `ad-showing`.
    func testTheSkipButtonsGoTenSecondsBackAndForwardButNotInAnAdvert() async throws {
        let tab = try await playFilm(), controls = small.panel.controls
        try await leave()
        try await waitUntilOut(tab)
        _ = try await js("""
            // A looping film that reaches its end starts again.
            film.loop = false;
            film.src = URL.createObjectURL(await (await fetch('/film-long.mp4')).blob());
            await film.play();
            film.pause();
            film.currentTime = 15;
            return null
            """, in: tab)
        func waitForTime(_ time: Double, line: UInt = #line) async throws {
            try await wait("the film at \(time) seconds", line: line) {
                controls.progress.duration == 30 && abs(controls.progress.time - time) < 0.05
            }
        }
        try await waitForTime(15)
        controls.showButtons(true)
        XCTAssertFalse(controls.skipBack.isHidden)
        XCTAssertFalse(controls.skipForward.isHidden)
        controls.skipForward.performClick(nil)
        try await waitForTime(25)
        controls.skipForward.performClick(nil)
        try await waitForTime(30)
        for time in [20.0, 10, 0, 0] {
            controls.skipBack.performClick(nil)
            try await waitForTime(time)
        }

        _ = try await js("film.currentTime = 15; film.parentElement.classList.add('html5-video-player', 'ad-showing'); return null", in: tab)
        try await wait("Loon to hear of the advert") { controls.progress.advert && abs(controls.progress.time - 15) < 0.05 }
        XCTAssertFalse(controls.skipBack.isEnabled)
        XCTAssertFalse(controls.skipForward.isEnabled)
        for seconds in [10, -10] {
            tab.skipSmallVideo(seconds)
            try await Task.sleep(for: .milliseconds(500))
            let time = try await js("return film.currentTime", in: tab) as? Double
            XCTAssertEqual(time, 15, "the page itself refuses to skip \(seconds) seconds in an advert")
        }

        // The film goes on from where the advert came, as a player does after it.
        _ = try await js("film.parentElement.classList.remove('ad-showing'); film.currentTime = 5; return null", in: tab)
        try await wait("the advert's end") { !controls.progress.advert && controls.skipForward.isEnabled }
        controls.skipForward.performClick(nil)
        try await waitForTime(15)
    }

    /// The owner's ask: "when it goes through ads, it either stops the video, or it allows, like when videos are switched,
    /// the switching video". An ad player pauses the film and plays its advert in a video of its own over it, then the
    /// reverse. The window shows whichever plays, never the paused one, and does not skip in the advert.
    func testAnAdvertInAPlayerOfItsOwnShowsAndThenTheFilmAgain() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        _ = try await js("""
            const ad = document.createElement('video');
            ad.id = 'ad'; ad.playsInline = true; ad.style = 'position: absolute; left: 8px; top: 8px; width: 480px; height: 270px';
            document.body.append(ad);
            ad.src = URL.createObjectURL(await (await fetch('/film-upright.mp4')).blob());
            film.pause();
            await ad.play();
            return null
            """, in: tab)
        try await waitForTheWholeFilm(shape: 9.0 / 16, in: tab, id: "ad")
        try await waitAsync("the advert in the window") { (try? await self.drawn(in: tab)) == "ad" }
        let controls = small.panel.controls
        try await wait("the line and button of the advert, and no skipping in it") {
            controls.progress.playing && controls.progress.advert && !controls.skipForward.isEnabled
        }

        _ = try await js("ad.pause(); await film.play(); return null", in: tab)
        try await waitForTheWholeFilm(shape: 16.0 / 9, in: tab)
        try await waitAsync("the film in the window again") { (try? await self.drawn(in: tab)) == "film" }
        XCTAssertTrue(isUp)
        try await wait("skipping in the film again") { !controls.progress.advert && controls.skipForward.isEnabled }
        let advertInPage = try await js("return !document.getElementById('ad').matches('[data-small-video], :popover-open')", in: tab) as? Bool
        XCTAssertEqual(advertInPage, true, "the advert went back to its page")
    }

    /// A film the person paused in the small window stays there, though another video on its page plays.
    func testAFilmPausedInTheWindowStaysThoughAnotherVideoPlays() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        small.panel.controls.play.performClick(nil)
        try await wait("the film to pause") { !self.small.panel.controls.progress.playing }
        _ = try await js("""
            const other = document.createElement('video');
            other.id = 'other'; other.playsInline = true; other.loop = true; other.width = 480; other.height = 270;
            document.body.append(other);
            other.src = URL.createObjectURL(await (await fetch('/film-upright.mp4')).blob());
            await other.play();
            return null
            """, in: tab)
        try await Task.sleep(for: .seconds(1))
        let shown = try await drawn(in: tab)
        XCTAssertEqual(shown, "film")
    }

    /// The id of the video the page draws in the small window.
    private func drawn(in tab: BrowserTab) async throws -> String? {
        try await js("return document.querySelector('[data-small-video]')?.id ?? null", in: tab) as? String
    }

    func testItKeepsTheSizeAndPlaceItWasLeftIn() async throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        defer { NSWindow.removeFrame(usingName: SmallVideoPanel.savedFrame) }
        let tab = try await playFilm(), panel = small.panel
        try await leave()
        try await waitUntilOut(tab)
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        let chosen = NSRect(x: screen.minX + 40, y: screen.minY + 60, width: 320, height: 180)
        panel.setFrame(chosen, display: false)
        XCTAssertEqual(panel.stage.bounds.size, chosen.size)
        window.select(node: tab.nodeID)
        try await waitUntilBack()
        try await leave()
        try await waitUntilOut(tab)
        XCTAssertEqual(Out.frame, chosen)
    }

    /// The owner's ask: move it around. Seen with a real pointer: a drag moved nothing, and the buttons hid under the
    /// pointer, as macOS says it left with every move inside the window.
    func testADragMovesItAndTheButtonsStayUnderThePointer() async throws {
        let tab = try await playFilm(), panel = small.panel, controls = panel.controls
        try await leave()
        try await waitUntilOut(tab)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 100, y: 60), modifierFlags: [], timestamp: 0,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        nonisolated(unsafe) var dragged: [NSWindow] = []
        try replace("performWindowDragWithEvent:", { window, _ in dragged.append(window) } as @convention(block) (NSWindow, NSEvent) -> Void)
        let pressed = try XCTUnwrap(panel.contentView?.superview?.hitTest(NSPoint(x: 100, y: 60)))
        pressed.mouseDown(with: try event(.leftMouseDown))
        XCTAssertEqual(dragged, [panel])

        // The pointer from here: where the person's is, or a hosted Mac's, must not decide.
        nonisolated(unsafe) var pointer = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        try replace("mouseLocation", of: object_getClass(NSEvent.self), { _ in pointer } as @convention(block) (AnyObject) -> NSPoint)
        let moved = try event(.mouseMoved)
        controls.mouseEntered(with: moved)
        controls.mouseExited(with: moved)
        XCTAssertFalse(controls.play.isHidden)
        pointer.x = panel.frame.maxX + 10
        controls.mouseExited(with: moved)
        XCTAssertTrue(controls.play.isHidden)
    }

    /// Seen in the owner's picture: the button at the top right was cut off at the right edge of a window about 777 by
    /// 438 points. It sits whole inside the window, so the window itself ran past what was shown: a drag may leave it
    /// partly past the screen's edge, and it then slides back whole.
    func testADragPastTheScreensEdgeLeavesItWholeOnTheScreen() async throws {
        let screen = try XCTUnwrap(NSScreen.main)
        defer { NSWindow.removeFrame(usingName: SmallVideoPanel.savedFrame) }
        let tab = try await playFilm(), panel = small.panel
        try await leave()
        try await waitUntilOut(tab)
        let area = screen.visibleFrame
        let past = NSRect(x: area.maxX - 760, y: area.minY + 40, width: 777, height: 438)
        try replace("performWindowDragWithEvent:", { window, _ in window.setFrame(past, display: false) }
                    as @convention(block) (NSWindow, NSEvent) -> Void)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 100, y: 60), modifierFlags: [],
                                                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        panel.controls.mouseDown(with: down)
        XCTAssertEqual(panel.frame, NSRect(x: area.maxX - 777, y: area.minY + 40, width: 777, height: 438))
        panel.orderOut(nil)
    }

    func testEveryButtonSitsWholeInsideTheWindow() {
        let controls = SmallVideoControls()
        controls.showButtons(true)
        // The owner's window, the first size, and the narrowest of each shape.
        for size in [NSSize(width: 777, height: 438), NSSize(width: 400, height: 225), NSSize(width: 200, height: 113),
                     NSSize(width: 113, height: 200)] {
            controls.frame = NSRect(origin: .zero, size: size)
            controls.layoutSubtreeIfNeeded()
            let shown = controls.subviews.filter { $0 is NSButton && !$0.isHidden }
            XCTAssertTrue(shown.contains(controls.back), "\(size)")
            for button in shown {
                XCTAssertTrue(controls.bounds.contains(button.frame), "\(button.toolTip ?? "") at \(button.frame) in \(size)")
                for other in shown where other !== button {
                    XCTAssertFalse(button.frame.intersects(other.frame), "\(button.toolTip ?? "") and \(other.toolTip ?? "") in \(size)")
                }
            }
        }
    }

    func testAVideoOfAnotherShapeStaysOnTheScreenAtTheSameSize() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let first = SmallVideoPanel.frame(shaped: 16.0 / 9, from: nil, in: screen)
        XCTAssertEqual(first, NSRect(x: 1020, y: 20, width: 400, height: 225))
        // 90,000 square points, upright: 225 by 400, from the same corner.
        XCTAssertEqual(SmallVideoPanel.frame(shaped: 9.0 / 16, from: first, in: screen), NSRect(x: 1195, y: 20, width: 225, height: 400))
        // Left on a display that is gone.
        XCTAssertEqual(SmallVideoPanel.frame(shaped: 16.0 / 9, from: first.offsetBy(dx: 3000, dy: 0), in: screen).maxX, 1440)
    }

    /// No test may change the person's desktop, so macOS's answers about the window and its notice come from here.
    func testAnotherDesktopOpensItAndTheWindowsOwnDesktopTakesItBack() async throws {
        let tab = try await playFilm(), nsWindow = try XCTUnwrap(window.window)
        nonisolated(unsafe) var isHere = true
        try replace("isOnActiveSpace", { $0 !== nsWindow || isHere } as @convention(block) (NSWindow) -> Bool)
        let visible = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isVisible)))
        func changeDesktop(toWindows here: Bool) {
            isHere = here
            // Only while macOS's notice is heard: teardown checks that no window was really visible.
            let real = method_setImplementation(visible, imp_implementationWithBlock({ $0 === nsWindow } as @convention(block) (NSWindow) -> Bool))
            defer { method_setImplementation(visible, real) }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        }
        changeDesktop(toWindows: false)
        try await waitUntilOut(tab)
        changeDesktop(toWindows: true)
        try await waitUntilBack()
        var plays = try await isPlaying(tab)
        XCTAssertTrue(plays, "back on its desktop, still playing")

        // The window on the other desktop still shows the tab, and any redraw of it must leave the page out.
        changeDesktop(toWindows: false)
        try await waitUntilOut(tab)
        window.content.show(tab)
        XCTAssertTrue(tab.webView?.window === small.panel)
    }

    // MARK: The small window's buttons

    func testCloseLeavesTheVideoPausedInItsPage() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        let shown = window.selectedNodeID
        small.panel.controls.close.performClick(nil)
        try await waitUntilBack()
        try await waitAsync("the film to pause") { (try? await self.isPlaying(tab)) == false }
        XCTAssertEqual(window.selectedNodeID, shown, "Close shows no other page")
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertFalse(isUp, "and it stays closed")
    }

    // MARK: The tab

    /// Closing the film's tab ends the window and the sound at once, and undo brings it back paused.
    func testClosingTheTabEndsTheWindowAndUndoBringsItBackPaused() async throws {
        let tab = try await playFilm("starts")
        try await leave()
        try await waitUntilOut(tab)
        let id = tab.nodeID
        let clock = SuspendingClock(), closed = clock.now
        try performContextMenu("Close Tab", for: id)
        XCTAssertNil(small.state.out)
        try await wait("the window to go", timeout: 2) { !self.isUp }
        print("SmallVideoWindowTests: the small window went \(clock.now - closed) after its tab closed")

        try performMenu("File", "Reopen Closed Tab")
        let back = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(back.nodeID, id)
        try await waitForLoad(back)
        try await waitAsync("the film to arrive") { (try? await self.film("readyState >= 3", in: back)) == true }
        try await leave()
        try await Task.sleep(for: .seconds(1))
        let plays = try await isPlaying(back)
        XCTAssertFalse(plays, "it waits for the person, even on a page that plays by itself")
        XCTAssertFalse(isUp)
    }

    func testATabWhoseVideoIsOutIsNeitherClearedArchivedNorPutToSleepEvenPaused() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        _ = try await js("document.getElementById('film').pause()", in: tab)
        try await wait("Loon to hear of the pause") { !tab.isUsingMedia }
        XCTAssertTrue(isUp, "a paused video keeps its window")

        browser.pageSleep.now = { Date().addingTimeInterval(3_600) }
        defer { browser.pageSleep.now = Date.init }
        let protection = await browser.pageSleep.protection(of: tab.nodeID, trigger: .pressure)
        XCTAssertEqual(protection, .smallVideo)

        XCTAssertFalse(window.clearableTabs.map(\.id).contains(tab.nodeID))
        window.clearTabs()
        var settings = window.space.settings
        settings.archiveTemporaryTabsAfter = 1
        try browser.tryPerform([.updateSpaceSettings(window.spaceID, settings)])
        try await Task.sleep(for: .milliseconds(1500))
        browser.archiveIdleTabs()
        XCTAssertTrue(temporaryNodes.map(\.id).contains(tab.nodeID))
        XCTAssertTrue(isUp)
    }

    func testClosingTheBrowserWindowEndsIt() async throws {
        let second = browser.openWindow()
        let tab = try await playFilm(in: second)
        try await leave(second)
        try await waitUntilOut(tab)
        second.close()
        XCTAssertNil(small.state.out)
        try await wait("the window to go", timeout: 2) { !self.isUp }
    }

    func testACrashEndsItAndAnotherPageCanFollow() async throws {
        let tab = try await playFilm()
        try await leave()
        try await waitUntilOut(tab)
        let process = try XCTUnwrap(tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        XCTAssertGreaterThan(process, 0)
        XCTAssertEqual(kill(process, SIGKILL), 0)
        try await wait("the crash") { tab.isCrashed }
        try await waitUntilBack()
        let next = try await playFilm("two")
        try await leave()
        try await waitUntilOut(next)
    }

    // MARK: Pages that keep their video

    func testAMutedTabAPageOnACallAndAVideoThatForbidsItKeepTheirs() async throws {
        let muted = try await playFilm()
        try performContextMenu("Mute Tab", for: muted.nodeID)
        try await leave()
        try await assertNothingOpens(muted, "a muted tab")

        let call = try await playFilm("two")
        // WebKit holds camera requests until a page is in a visible window, so the call's camera comes through the seam.
        call.captureStateOverride = (camera: .none, microphone: .active)
        try await leave()
        try await assertNothingOpens(call, "a page using the microphone")
        call.captureStateOverride = (camera: .active, microphone: .none)
        try await show(call)
        try await leave()
        try await assertNothingOpens(call, "a page using the camera")

        let forbidding = try await playFilm("forbids")
        try await leave()
        try await assertNothingOpens(forbidding, "a video whose page forbids it")
    }

    func testAPageStillShownInASplitALittleWindowOrAWebAppWindowKeepsIts() async throws {
        try await leave()
        let pane = try XCTUnwrap(window.selectedNodeID), split = try await playFilm()
        window.openSplitView(with: pane)
        window.select(node: pane)
        XCTAssertEqual(window.selectedNodeID, pane)
        try await assertNothingOpens(split, "the other pane of a split")
        _ = try await js("document.getElementById('film').pause()", in: split)

        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/film/little"))?.tab)
        try await start(little)
        try await leave()
        try await assertNothingOpens(little, "a little window")
        _ = try await js("document.getElementById('film').pause()", in: little)

        let id = NodeID()
        try browser.tryPerform([.addWebApp(id: id, url: server.url("/film/app"), title: "Films", displayMode: .window,
                                           at: Location(.kept(window.profileID), index: 0))])
        let app = try XCTUnwrap(browser.openAppWindow(id)?.tab)
        try await start(app)
        try await leave()
        try await assertNothingOpens(app, "a web app window")
    }

    func testWithTheSwitchOffNothingOpensByItself() async throws {
        browser.setKeepsPlayingVideosInView(false)
        let tab = try await playFilm()
        try await leave()
        try await assertNothingOpens(tab, "Settings > General > Keep playing videos in view is off")
    }

    // MARK: One at a time

    func testASecondVideoWaitsWhileOneIsOutAndGoesOutAsTheFirstIsChosen() async throws {
        let first = try await playFilm()
        try await leave()
        try await waitUntilOut(first)
        let second = try await playFilm("two")
        try await leave()
        XCTAssertEqual(small.state.out, first.nodeID, "the first video keeps the window")
        clickRow(of: second)
        try await wait("the second in view") { self.small.state.inView.contains(second.nodeID) }
        clickRow(of: first)
        try await waitUntilOut(second)
        XCTAssertTrue(first.webView?.window === window.window)
    }

    func testAPrivateWindowSharesTheOneWindow() async throws {
        let first = try await playFilm()
        try await leave()
        try await waitUntilOut(first)
        let hidden = try openPrivateWindow()
        let second = try await playFilm("two", in: hidden)
        try await leave(hidden)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(isUp)
        clickRow(of: first)
        try await waitUntilBack()
        try await show(second, in: hidden)
        try await leave(hidden)
        try await waitUntilOut(second)
    }

    private func openPrivateWindow() throws -> BrowserWindowController {
        try performMenu("File", "New Private Window")
        return try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
    }
}
