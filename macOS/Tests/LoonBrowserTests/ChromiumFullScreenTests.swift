// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The plan for "There's a problem when running video and you going into full screen where the sidebar never comes out
/// and it goes to a different space": in a Chromium profile the video fills the whole screen, in Loon's own window. The
/// sidebar still comes out at the left edge, Escape puts everything back, and Loon goes to a new desktop only from a window.
@MainActor
final class ChromiumFullScreenTests: FullScreenTestCase {
    private static let windowed = NSRect(x: -30000, y: -30000, width: 1180, height: 760)
    private static let screen = NSRect(x: -30000, y: -30000, width: 1440, height: 900)
    /// The windows the stand-in for macOS has in full screen.
    private static var inFullScreen: Set<ObjectIdentifier> = []
    private static var changes = 0
    /// Whether macOS calls the windows covered.
    private static var isCovered = false
    /// Whether macOS is on its way in or out.
    private static var isChanging = false
    /// Keeps macOS on its way until the test calls `arrive`.
    private static var holdsChange = false
    private static var arrive: (() -> Void)?
    private var isLoonFullScreen: Bool { nsWindow.styleMask.contains(.fullScreen) }

    override func setUp() async throws {
        try await super.setUp()
        Self.inFullScreen = []
        Self.changes = 0
        Self.isCovered = false
        Self.isChanging = false
        Self.holdsChange = false
        Self.arrive = nil
        let styleMask = try original("styleMask", as: (@convention(c) (NSWindow, Selector) -> UInt).self)
        replace("styleMask", { window in
            let mask = styleMask(window, NSSelectorFromString("styleMask"))
            return MainActor.assumeIsolated { Self.inFullScreen.contains(ObjectIdentifier(window)) } ? mask | NSWindow.StyleMask.fullScreen.rawValue : mask
        } as @convention(block) (NSWindow) -> UInt)
        // AppKit keeps a window that says it is full screen at the size of the display's space, which this one is not in.
        typealias Frame = @convention(c) (NSWindow, Selector) -> NSRect
        let spaceFrame = try original("_visibleTileFrameForFullScreen", as: Frame.self)
        replace("_visibleTileFrameForFullScreen", { window in
            let isFullScreen = MainActor.assumeIsolated { Self.inFullScreen.contains(ObjectIdentifier(window)) }
            return isFullScreen ? Self.screen : spaceFrame(window, NSSelectorFromString("_visibleTileFrameForFullScreen"))
        } as @convention(block) (NSWindow) -> NSRect)
        // Chromium stops drawing a page whose window macOS calls covered, as it does one that is off every display.
        replace("occlusionState", { _ in MainActor.assumeIsolated { Self.isCovered } ? 0 : NSWindow.OcclusionState.visible.rawValue } as @convention(block) (NSWindow) -> UInt)
        // As macOS does it: it says the change begins at once and ends later, and ignores a request made meanwhile.
        replace("toggleFullScreen:", { [unowned self] window, _ in
            MainActor.assumeIsolated {
                guard !Self.isChanging else { return }
                Self.isChanging = true
                Self.changes += 1
                let id = ObjectIdentifier(window), entering = !Self.inFullScreen.contains(id), center = NotificationCenter.default
                center.post(name: entering ? NSWindow.willEnterFullScreenNotification : NSWindow.willExitFullScreenNotification, object: window)
                let arrive: @MainActor () -> Void = {
                    if entering { Self.inFullScreen.insert(id) } else { Self.inFullScreen.remove(id) }
                    if !entering { self.removeTitleBarWindow(from: window) }
                    window.setFrame(entering ? Self.screen : Self.windowed, display: false)
                    if entering { self.addTitleBarWindow(to: window) }
                    Self.isChanging = false
                    center.post(name: entering ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification, object: window)
                }
                if Self.holdsChange { Self.arrive = arrive } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { arrive() } }
            }
        } as @convention(block) (NSWindow, AnyObject?) -> Void)
        nsWindow.setFrame(Self.windowed, display: false)
        ChromiumShutdown.registerOnce()
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        profileIDs.insert(try XCTUnwrap(window.createProfile(engine: .chromium)).rawValue)
    }

    // MARK: The journeys

    func testAVideoFillsTheScreenFromAWindowAndEscapePutsEverythingBack() async throws {
        try await journey(hidingSidebar: false, loonFullScreen: false)
    }

    func testAVideoFillsTheScreenOnLoonsOwnDesktopWhenLoonIsFullScreen() async throws {
        try await journey(hidingSidebar: true, loonFullScreen: true)
    }

    private func journey(hidingSidebar: Bool, loonFullScreen: Bool) async throws {
        if hidingSidebar { window.splitController.toggleSidebar(nil) }
        if loonFullScreen { try await toggleLoon() }
        Self.changes = 0
        let tab = try await openVideo(), page = try XCTUnwrap(tab.pageView)
        try await savePicture("1-before", of: page, loonFullScreen)
        try await press("full", in: tab)
        try await wait("the page to say it is full screen") { page.isShowingFullScreen }
        do { try await wait("Loon to be in full screen") { self.isLoonFullScreen } } catch {
            try await savePicture("2-video", of: page, loonFullScreen)
            throw error
        }
        XCTAssertEqual(page.convert(page.bounds, to: nil), NSRect(origin: .zero, size: Self.screen.size), "the video fills the screen")
        XCTAssertTrue(page.window === nsWindow, "in Loon's own window")
        XCTAssertEqual(Self.changes, loonFullScreen ? 0 : 1, "a new desktop only when Loon was in a window")
        try await waitAsync("the page to be as large as the screen") {
            (try? await page.runScript("return [innerWidth, innerHeight]", arguments: [:])) as? [Int] == [1440, 900]
        }
        try await savePicture("2-video", of: page, loonFullScreen)
        XCTAssertTrue(isFront(page, at: NSPoint(x: 120, y: 450)), "nothing shows over it")

        await rest(at: 1, in: nsWindow) { self.peek.phase == .shown }
        XCTAssertEqual(peek.phase, .shown, "resting at the left edge brings the sidebar out")
        XCTAssertFalse(window.sidebar.outlineView.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(isFront(peek.hover, at: NSPoint(x: 120, y: 450)), "over the video")
        try await savePicture("3-sidebar", of: page, loonFullScreen)
        await rest(at: 900, in: nsWindow) { self.peek.phase == .hidden }
        XCTAssertEqual(peek.phase, .hidden, "and it goes once the pointer leaves")
        browser.archiveIdleTabs()
        XCTAssertEqual(page.frame.size, Self.screen.size, "a redraw leaves the video where it is")

        try pressEscape()
        try await expectEverythingBack(tab, loonFullScreen: loonFullScreen)
        XCTAssertEqual(window.sidebarItem.isCollapsed, hidingSidebar, "with the sidebar as it was")
        XCTAssertEqual(Self.changes, loonFullScreen ? 0 : 2)
        XCTAssertTrue((nsWindow.firstResponder as? NSView)?.isDescendant(of: page) == true, "the page keeps the keyboard")
        try await savePicture("4-after", of: page, loonFullScreen)
        try await expectMenuKeys()
    }

    /// ⌃⌘F and the green button leave the video and take Loon out, whichever of the two put Loon there.
    func testLeavingMacOSFullScreenEndsTheVideoToo() async throws {
        for loonFullScreen in [false, true] {
            if loonFullScreen { try await toggleLoon() }
            let tab = try await playFullScreen()
            nsWindow.toggleFullScreen(nil)
            try await expectEverythingBack(tab, loonFullScreen: false)
        }
    }

    /// What shows in Loon's window leaves the video first.
    func testCommandsThatShowSomethingInLoonLeaveTheVideoFirst() async throws {
        let commands: [(String, () -> Void, () -> Bool)] = [
            ("⌘L", { self.window.openLocation(nil) }, { self.window.sidebar.addressField.isEditing }),
            ("⌘S", { self.window.splitController.toggleSidebar(nil) }, { !self.window.sidebarItem.isCollapsed }),
            ("⌘F", { self.window.findInPage(nil) }, { !self.window.content.findBar.isHidden }),
            ("⌘T", { self.window.newTab(nil) }, { self.window.commandBar?.isOpen == true }),
        ]
        for (name, command, isDone) in commands {
            let tab = try await playFullScreen()
            command()
            try await expectEverythingBack(tab, loonFullScreen: false)
            try await wait("\(name) to do its part") { isDone() }
        }
    }

    func testChoosingAnotherTabAndClosingTheVideosTabEndFullScreen() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        for closing in [false, true] {
            let tab = try await playFullScreen()
            if closing { window.close(tab) }
            window.select(other)
            try await wait("only the other page to be shown") { self.area.subviews.map(ObjectIdentifier.init) == other.pageView.map { [ObjectIdentifier($0)] } }
            try await wait("Loon to be back in its window") { !self.isLoonFullScreen }
            XCTAssertTrue(isFront(try XCTUnwrap(other.pageView), at: NSPoint(x: 700, y: 400)))
            if !closing { try await wait("the video's page to leave full screen") { tab.pageView?.isShowingFullScreen == false } }
        }
    }

    /// The video ends while macOS is still taking Loon into full screen, which ignores a request to go back until then.
    func testAVideoThatEndsOnTheWayInStillPutsTheWindowBack() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.pageView)
        Self.holdsChange = true
        try await press("full", in: tab)
        try await wait("macOS to begin") { Self.changes == 1 }
        try pressEscape()
        try await wait("the video to end") { !page.isShowingFullScreen && page.superview === self.area }
        XCTAssertFalse(isLoonFullScreen, "macOS is still on its way")
        XCTAssertEqual(Self.changes, 1)
        Self.holdsChange = false
        try XCTUnwrap(Self.arrive)()
        try await wait("macOS to take Loon in and out again") { Self.changes == 2 && !self.isLoonFullScreen }
        XCTAssertTrue(page.superview === area)
    }

    func testAVideoInASplitCoversTheOtherPageAndComesBackBesideIt() async throws {
        let other = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(other, title: "Other")
        let tab = try await openVideo(), page = try XCTUnwrap(tab.pageView)
        window.openSplitView(with: other.nodeID)
        try await wait("the split") { self.window.pageArea.isSplit && other.pageView?.window === self.nsWindow }
        let home = try XCTUnwrap(page.superview)
        // Pressing the mouse in a pane chooses it, and Chromium takes only the page with the keyboard into full screen.
        XCTAssertNotNil(window.passMouseDown(try mouseDown(at: page.convert(NSPoint(x: 40, y: 100), to: nil))))
        XCTAssertTrue(window.selectedTab === tab)
        try await waitAsync("the page to have the keyboard") { (try? await page.runScript("return document.hasFocus()", arguments: [:])) as? Bool == true }
        try await press("full", in: tab)
        try await wait("Loon to be in full screen") { self.isLoonFullScreen }
        XCTAssertEqual(page.convert(page.bounds, to: nil).size, Self.screen.size)
        // A click where the other page is under the video is the video's.
        let center = try XCTUnwrap(other.pageView).convert(NSPoint(x: 100, y: 100), to: nil)
        XCTAssertTrue(isFront(page, at: center))
        XCTAssertNotNil(window.passMouseDown(try mouseDown(at: center)))
        XCTAssertTrue(window.selectedTab === tab)
        try pressEscape()
        try await wait("Loon to be back in its window") { !self.isLoonFullScreen }
        XCTAssertTrue(page.superview === home)
        XCTAssertTrue(window.pageArea.isSplit)
        XCTAssertTrue(other.pageView?.window === nsWindow)
    }

    /// Most sites' players sit in a frame.
    func testAVideoInAFrameFillsTheScreen() async throws {
        let tab = try XCTUnwrap(window.newTab(url: site.url("/frame")))
        try await waitForLoad(tab, title: "Frame")
        let page = try XCTUnwrap(tab.pageView)
        _ = try await page.runScript("frame.contentWindow.video.play()", arguments: [:])
        try await waitAsync("the video to play") {
            (try? await page.runScript("return frame.contentWindow.video.currentTime > 0", arguments: [:])) as? Bool == true
        }
        try await press("full", in: tab, document: "frame.contentDocument")
        try await wait("Loon to be in full screen") { self.isLoonFullScreen }
        XCTAssertEqual(page.convert(page.bounds, to: nil), NSRect(origin: .zero, size: Self.screen.size))
        try await waitAsync("the video to be as large as the screen") {
            (try? await page.runScript("return [frame.contentWindow.innerWidth, frame.contentWindow.innerHeight]", arguments: [:])) as? [Int] == [1440, 900]
        }
        try pressEscape()
        try await expectEverythingBack(tab, loonFullScreen: false)
    }

    /// Escape leaves the video first; only the next one closes the Peek.
    func testAVideoInAPeekComesBackToThePeek() async throws {
        let source = try XCTUnwrap(window.newTab(url: site.url("/other")))
        try await waitForLoad(source, title: "Other")
        window.openPeek(site.url("/video"), from: source)
        let tab = try XCTUnwrap(window.linkPeek?.tab)
        try await waitForLoad(tab, title: "Video")
        let page = try XCTUnwrap(tab.pageView), home = try XCTUnwrap(page.superview)
        try await press("full", in: tab)
        try await wait("Loon to be in full screen") { self.isLoonFullScreen }
        XCTAssertEqual(page.convert(page.bounds, to: nil).size, Self.screen.size)
        try pressEscape()
        try await wait("Loon to be back in its window") { !self.isLoonFullScreen }
        XCTAssertTrue(page.superview === home)
        XCTAssertEqual(window.linkPeek?.isOpen, true)
    }

    func testAPageThatCrashesInFullScreenGivesTheWindowBack() async throws {
        let tab = try await playFullScreen()
        try XCTUnwrap(tab.chromiumView?.browser).loadURL("chrome://crash")
        try await wait("the crash") { tab.isCrashed }
        try await wait("Loon to be back in its window") { !self.isLoonFullScreen }
        XCTAssertTrue(tab.pageView?.superview === area)
        XCTAssertFalse(window.content.problemView.isHiddenOrHasHiddenAncestor, "the page's place says what happened")
    }

    /// A little window has no sidebar; its video fills the screen the same way.
    func testAVideoInALittleWindowFillsTheScreen() async throws {
        let little = try XCTUnwrap(browser.openLittleWindow(url: site.url("/video"))), littleWindow = try XCTUnwrap(little.window)
        littleWindow.setFrame(Self.windowed, display: false)
        littleWindow.alphaValue = 0
        littleWindow.orderBack(nil)
        defer { littleWindow.orderOut(nil) }
        let tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Video")
        let page = try XCTUnwrap(tab.pageView), home = try XCTUnwrap(page.superview)
        try await press("full", in: tab)
        try await wait("the little window to be in full screen") { littleWindow.styleMask.contains(.fullScreen) }
        XCTAssertEqual(page.convert(page.bounds, to: nil), NSRect(origin: .zero, size: Self.screen.size))
        try pressEscape(in: littleWindow)
        try await wait("the little window to be back") { !littleWindow.styleMask.contains(.fullScreen) }
        XCTAssertTrue(page.superview === home)
    }

    // MARK: Helpers

    private func openVideo() async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: site.url("/video")))
        XCTAssertEqual(tab.engine, .chromium)
        try await waitForLoad(tab, title: "Video")
        let page = try XCTUnwrap(tab.pageView)
        _ = try await page.runScript("video.play()", arguments: [:])
        try await waitAsync("the video to play") { (try? await page.runScript("return video.currentTime > 0", arguments: [:])) as? Bool == true }
        return tab
    }

    private func playFullScreen() async throws -> BrowserTab {
        let tab = try await openVideo()
        try await press("full", in: tab)
        try await wait("the video to fill the screen") { self.isLoonFullScreen && tab.pageView?.frame.size == Self.screen.size }
        return tab
    }

    private func toggleLoon() async throws {
        let was = isLoonFullScreen
        nsWindow.toggleFullScreen(nil)
        try await wait("macOS") { self.isLoonFullScreen != was }
    }

    private func mouseDown(at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: nsWindow.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// A real click on the page's own button.
    private func press(_ id: String, in tab: BrowserTab, document: String = "document") async throws {
        try await waitForPaint(tab)
        let script = "const r = \(document).getElementById('\(id)').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]"
        let center = try await XCTUnwrap(tab.pageView).runScript(script, arguments: [:]) as? [Double]
        let point = try XCTUnwrap(center)
        try XCTUnwrap(tab.chromiumView?.browser).click(at: CGPoint(x: point[0], y: point[1]))
    }

    private func pressEscape(in target: NSWindow? = nil) throws {
        let target = target ?? nsWindow
        target.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: target.windowNumber, context: nil, characters: "\u{1b}",
                                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: PageWebView.escapeKeyCode)))
    }

    @MainActor private final class MenuTarget: NSObject {
        var presses = 0
        @objc func press(_ sender: Any?) { presses += 1 }
    }

    /// Presses ⌘P, which the page leaves to the menu bar. A person's key goes from the application to its key window and
    /// the page there, and a hidden window is never the application's key window, so each half is pressed on its own.
    private func expectMenuKeys() async throws {
        let target = MenuTarget(), previous = NSApp.mainMenu, menu = NSMenu(), file = NSMenu(title: "File")
        defer { NSApp.mainMenu = previous }
        file.addItem(withTitle: "Print…", action: #selector(MenuTarget.press(_:)), keyEquivalent: "p").target = target
        menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
        NSApp.mainMenu = menu
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: nsWindow.windowNumber, context: nil, characters: "p",
                                                 charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
        XCTAssertTrue(nsWindow.performKeyEquivalent(with: key), "the page gets the key first")
        try await wait("a key the page leaves to reach the menu") { target.presses == 1 }
        // AppKit gives the menu no keys while it counts a full screen change as under way.
        NSApp.sendEvent(key)
        try await wait("a key from the application to reach the menu") { target.presses == 2 }
    }

    private func expectEverythingBack(_ tab: BrowserTab, loonFullScreen: Bool, line: UInt = #line) async throws {
        let page = try XCTUnwrap(tab.pageView, line: line)
        try await wait("the page to leave full screen", line: line) { !page.isShowingFullScreen }
        try await wait("Loon to be as it was", line: line) { self.isLoonFullScreen == loonFullScreen }
        XCTAssertTrue(page.superview === area, "the page is back in its place", line: line)
        nsWindow.layoutIfNeeded()
        XCTAssertEqual(page.frame.size, area.bounds.size, line: line)
        try await waitAsync("the page to know", line: line) {
            (try? await page.runScript("return document.fullscreenElement === null && innerWidth", arguments: [:])) as? Int == Int(self.area.bounds.width)
        }
        XCTAssertTrue(window.sidebar.outlineView.window === nsWindow, line: line)
    }

    /// Whether a click at `point` in Loon's window reaches `view`.
    private func isFront(_ view: NSView, at point: NSPoint) -> Bool {
        nsWindow.contentView?.hitTest(point)?.isDescendant(of: view) == true
    }

    private func savePicture(_ name: String, of page: any PageView, _ loonFullScreen: Bool) async throws {
        // Chromium draws a page only when the display asks for frames, which a sleeping display does not.
        guard artifactsDirectory() != nil, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let name = "chromium-full-screen-\(loonFullScreen ? "own-desktop" : "window")-\(name)"
        guard let picture = try await surfacePicture(of: page) else { return print("Chromium drew no picture for \(name)") }
        guard page.superview === area else { return try await saveVideoPicture(name, of: page, picture: picture) }
        let data = try await WindowSnapshot.png(of: window), shell = try XCTUnwrap(NSImage(data: data))
        let card = page.convert(page.bounds, to: nil), radius = window.pageArea.grid.layer?.cornerRadius ?? 0
        try save(NSImage(size: shell.size, flipped: false) { bounds in
            shell.draw(in: bounds)
            NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).addClip()
            picture.draw(in: card)
            return true
        }, as: name)
    }

    /// What Chromium last drew of the page. `pagePicture` reads the window instead, which gives nothing off the displays.
    /// A page that counts as visible is pictured at its next frame, which a window off every display may never get, so the
    /// window says it is covered meanwhile. Nil when no picture has come in 10 seconds: no test is about the pictures.
    private func surfacePicture(of page: any PageView) async throws -> NSImage? {
        let browser = try XCTUnwrap((page as? ChromiumPageView)?.browser)
        await setCovered(true, page)
        var waiting: CheckedContinuation<String?, Never>?
        let answer = await withCheckedContinuation { continuation in
            waiting = continuation
            // Chromium's answer may come after the 10 seconds.
            func end(_ json: String?) {
                waiting?.resume(returning: json)
                waiting = nil
            }
            browser.executeDevToolsMethod("Page.captureScreenshot", paramsJSON: #"{"format":"png","fromSurface":true}"#) { json, _ in end(json) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { end(nil) }
        }
        await setCovered(false, page)
        guard let answer else { return nil }
        let result = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any]
        return try XCTUnwrap((result?["data"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:)))
    }

    private func setCovered(_ isCovered: Bool, _ page: any PageView) async {
        Self.isCovered = isCovered
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: page.window)
        let state = isCovered ? "hidden" : "visible", clock = SuspendingClock(), end = clock.now.advanced(by: .seconds(3))
        while (try? await page.runScript("return document.visibilityState", arguments: [:])) as? String != state, clock.now < end {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
