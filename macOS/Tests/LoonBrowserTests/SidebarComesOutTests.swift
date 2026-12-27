// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import QuartzCore
import XCTest
@testable import LoonBrowser

/// The person's report: "the sidebar tends to come out even before I click the button. I click the button and it comes
/// out again. ... Seems to lag a lot when coming out", with their earlier wish that opening and closing keep animations
/// "that feel clean yet useful". So a click starts one slide at once and the page is laid out once. Each journey runs in a window and in full screen.
///
/// macOS's own reveals of a hidden sidebar need a window that is on screen and a pointer that moves, so the window is
/// ordered in fully see-through and off every display, and AppKit's own tracking is told where the pointer is. Full
/// screen is a stand-in, as the real one takes over the display: AppKit is told the window is in it.
@MainActor
final class SidebarComesOutTests: ShellTestCase {
    private static var pointer = NSPoint(x: 640, y: 420)
    private static var actsFullScreen = false
    private var replaced: [(Method, IMP)] = []

    private var nsWindow: NSWindow { window.window! }
    private var root: NSView { nsWindow.contentView!.superview! }
    private var sidebar: SidebarViewController { window.sidebar }
    private var peek: SidebarPeek { window.peek }
    /// Halfway down the window's left edge.
    private let edge = NSPoint(x: 1, y: 500)

    override func setUp() async throws {
        try await super.setUp()
        replace("constrainFrameRect:toScreen:", { _, frame, _ in frame } as @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect)
        replace("isKeyWindow", { _ in true } as @convention(block) (NSWindow) -> Bool)
        // AppKit looks the pointer up again when views come and go: it finds the test's, not the person's.
        replace("mouseLocationOutsideOfEventStream", { _ in MainActor.assumeIsolated { Self.pointer } } as @convention(block) (NSWindow) -> NSPoint)
        for name in ["_inFullScreen", "_isInSomeVisibleSpace"] {
            let old = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)).map(method_getImplementation))
            typealias Getter = @convention(c) (NSWindow, Selector) -> Bool
            // AppKit gives a window made in this stand-in for full screen no size, so the title bar's stays out of it.
            replace(name, { window in
                MainActor.assumeIsolated { Self.actsFullScreen && !(window is FullScreenBarStandIn) } || unsafeBitCast(old, to: Getter.self)(window, NSSelectorFromString(name))
            } as @convention(block) (NSWindow) -> Bool)
        }
        SidebarPeek.reduceMotionOverride = false
        peek.pressedMouseButtons = { 0 }
        nsWindow.setFrame(NSRect(x: -30000, y: -30000, width: 1440, height: 900), display: false)
        nsWindow.alphaValue = 0
        nsWindow.ignoresMouseEvents = true
        nsWindow.orderBack(nil)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(nsWindow.frame) }, "the window stays off every display")
        pump(0.3)
    }

    override func tearDown() async throws {
        if Self.actsFullScreen {
            NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: nsWindow)
            Self.actsFullScreen = false
        }
        nsWindow.orderOut(nil)
        for (method, old) in replaced.reversed() { method_setImplementation(method, old) }
        replaced = []
        SidebarPeek.reduceMotionOverride = nil
        try await super.tearDown()
    }

    private func replace(_ name: String, _ block: Any) {
        guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { return XCTFail("no \(name)") }
        replaced.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
    }

    // MARK: The journeys

    func testNothingHoversOverThePageBeforeTheSidebarComesOut() throws { try showWhileHidden() }
    func testNothingHoversOverThePageBeforeTheSidebarComesOutInFullScreen() throws { enterFullScreen(); try showWhileHidden() }

    /// "That button should not be hovering", over the hidden sidebar's corner of the page: the pointer resting where the
    /// window buttons and the sidebar button were finds the page alone. ⌘S then slides the sidebar out once.
    private func showWhileHidden() throws {
        let places = [NSPoint(x: 93, y: root.bounds.maxY - 24), center(sidebar.sidebarButton)]
        hideSidebar()
        for place in places {
            let looks = watch { travel(to: place, in: 0.3); rest(0.5) }
            XCTAssertEqual(looks.map(\.width).max(), 0, "the sidebar stays in")
            let hit = root.hitTest(root.superview.map { root.convert(place, to: $0) } ?? place)
            XCTAssertTrue(hit?.isDescendant(of: window.pageArea.view) == true, "only the page is at \(place), not \(String(describing: hit))")
        }
        let after = watch { clicked = CACurrentMediaTime(); window.splitController.toggleSidebar(nil); rest(1) }
        XCTAssertFalse(window.sidebarItem.isCollapsed, "one press shows the sidebar")
        assertOneSlide(after.map(\.width), after, from: 0, to: 250)
        assertOneSlide(after.map(\.page), after, from: 0, to: 250)
    }

    func testTheClickPinsTheSidebarThatIsOutInItsPlace() throws { try clickWhileOut() }
    func testTheClickPinsTheSidebarThatIsOutInItsPlaceInFullScreen() throws { enterFullScreen(); try clickWhileOut() }

    private func clickWhileOut() throws {
        hideSidebar()
        travel(to: edge, in: 0.3)
        pump(2) { self.peek.phase == .shown }
        XCTAssertEqual(peek.phase, .shown, "resting at the edge still brings it out")
        travel(to: center(sidebar.sidebarButton), in: 0.2)
        rest(0.1)
        let looks = watch { XCTAssertTrue(click() === sidebar.sidebarButton); rest(1) }
        XCTAssertFalse(window.sidebarItem.isCollapsed)
        XCTAssertEqual(looks.map(\.width).min() ?? 0, 250, accuracy: 0.5, "the narrowest it is drawn after the click")
        assertOneSlide(looks.map(\.page), looks, from: 0, to: 250)
    }

    func testHidingSlidesOnceFromTheClick() throws {
        travel(to: center(sidebar.sidebarButton), in: 0.2); rest(0.2)
        let looks = watch { XCTAssertTrue(click() === sidebar.sidebarButton); rest(1) }
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        assertOneSlide(looks.map(\.width), looks, from: 250, to: 0)
        assertOneSlide(looks.map(\.page), looks, from: 250, to: 0)
        assertItKeepsBesideThePage(looks.map { look in look.windowButton.map { $0 - look.page } }, "the window's close button")
    }

    func testASecondPressTurnsTheSlideAround() throws {
        window.splitController.toggleSidebar(nil)
        rest(0.08)
        let pressed = look().width
        let looks = watch { window.splitController.toggleSidebar(nil); rest(1) }
        XCTAssertFalse(window.sidebarItem.isCollapsed)
        XCTAssertLessThan(pressed, 250, "the press lands while it slides out")
        XCTAssertGreaterThan(looks.map(\.width).min() ?? 0, pressed - 25, "it turns back from where it was")
        XCTAssertEqual(looks.last?.width ?? 0, 250, accuracy: 0.5)
        XCTAssertEqual(window.pageArea.overhang, 0)
    }

    func testReduceMotionShowsAndHidesWithoutASlide() throws {
        SidebarPeek.reduceMotionOverride = true
        for ends in [[250.0, 0], [0, 250]] {
            let looks = watch { window.splitController.toggleSidebar(nil); rest(0.5) }
            XCTAssertEqual(changes(looks.map(\.width)), ends)
        }
    }

    /// `values`, one per look, go from one place to the other in a single motion that starts with the click, takes the
    /// slide's 0.1 s, never skips ahead, and lays the page out once. A slow Mac draws few places between, so they are
    /// not counted: each step is held to the time it took.
    private func assertOneSlide(_ values: [Double], _ looks: [Look], from start: Double, to end: Double, line: UInt = #line) {
        let steps = changes(values), signs = zip(steps, steps.dropFirst()).map { $1 > $0 }
        XCTAssertEqual(steps.first ?? -1, start, accuracy: 1.5, line: line)
        XCTAssertEqual(steps.last ?? -1, end, accuracy: 1.5, line: line)
        // Within half a point of its end the slide is 0.097 s old.
        let there = zip(values, looks).first { abs($0.0 - end) <= 0.5 }?.1.at ?? 0
        XCTAssertGreaterThan(there - clicked, 0.08, "seconds the slide takes", line: line)
        // Easing out starts 1.72 times as fast as an even slide; a look can be one frame older than what it reads.
        let fastest = 1.72 * abs(end - start) / 0.1
        for (from, to) in zip(zip(values, looks), zip(values, looks).dropFirst()) {
            XCTAssertLessThanOrEqual(abs(to.0 - from.0), fastest * (to.1.at - from.1.at + 1 / 60), "it slides rather than jumps: \(steps)", line: line)
        }
        XCTAssertEqual(signs, Array(repeating: end > start, count: signs.count), "one way only: \(steps)", line: line)
        let first = zip(values, looks).first { abs($0.0 - values[0]) > 0.5 }?.1.at
        XCTAssertLessThan(first.map { $0 - clicked } ?? .infinity, 0.15, "seconds from the click to the first movement", line: line)
        XCTAssertEqual(pageSizes.count, 1, "the page is laid out once: \(pageSizes)", line: line)
    }

    private func assertItKeepsBesideThePage(_ distances: [Double?], _ what: String, line: UInt = #line) {
        let seen = distances.compactMap(\.self)
        XCTAssertLessThan((seen.max() ?? .infinity) - (seen.min() ?? 0), 1.5, "points \(what) strays from the page", line: line)
    }

    func testRestingAtTheEdgeOpensNoColumnAndKeepsTheWidth() throws { try restAtTheEdge() }
    func testRestingAtTheEdgeOpensNoColumnAndKeepsTheWidthInFullScreen() throws { enterFullScreen(); try restAtTheEdge() }

    /// macOS nudges a hidden sidebar in from 3 to 15 pt off the window's edge and, in full screen, opens it at the edge.
    /// The person found the strip that brings it out "too small and hard to figure out": it is 16 pt.
    private func restAtTheEdge() throws {
        for (x, comesOut) in [(1.0, true), (15, true), (17, false)] {
            hideSidebar()
            let looks = watch { travel(to: NSPoint(x: x, y: edge.y), in: 0.3); rest(2.5) }
            XCTAssertTrue(looks.allSatisfy(\.hidden), "nothing opens the sidebar's column without a click, at x \(x)")
            XCTAssertEqual(peek.phase, comesOut ? .shown : .hidden, "only Loon's edge brings it out, at x \(x)")
            XCTAssertEqual(Set(looks.map(\.panel)), [250], "the floating sidebar's widths, at x \(x)")
            sidebar.fireWidthTimer()
            XCTAssertEqual(browser.state.sidebar.width, 250, "the saved width, at x \(x)")
        }
    }

    /// "sidebar comes out so much": a pointer only on its way across the edge, out of the window or back in, brings nothing out.
    func testCrossingTheEdgeBringsNothingOut() {
        hideSidebar()
        for seconds in [0.012, 0.03, 0.06, 0.11] {
            for (start, end) in [(17.0, -1.0), (-1, 17)] {
                // Where the pointer is follows the clock, so a stalled test is no rest on the edge.
                let from = CACurrentMediaTime() + 0.05
                func place() -> NSPoint { NSPoint(x: start + (end - start) * min(max((CACurrentMediaTime() - from) / seconds, 0), 1), y: edge.y) }
                let lookUp = peek.pointerLocation
                peek.pointerLocation = place
                let cameOut = pump(0.05 + seconds + 0.3) { Self.pointer = place(); track(); return self.peek.isShown }
                peek.pointerLocation = lookUp
                XCTAssertFalse(cameOut, "16 pt in \(seconds * 16 / 18) s from \(start) to \(end)")
            }
        }
        bringOut()
    }

    /// The resize area lies over the list's scroll bar, which keeps its presses while it shows.
    func testTheScrollBarKeepsItsPressesWhileItShows() throws {
        browser.perform((0..<60).map { index in
            .openTab(id: NodeID(), url: URL(string: "https://example.com/\(index)")!, title: "Page \(index)", at: Location(.temporary(window.spaceID)))
        }, in: window)
        let list = try XCTUnwrap(sidebar.outlineView.enclosingScrollView)
        for floats in [false, true] {
            if floats { hideSidebar(); bringOut() }
            rest(3)
            let bar = try XCTUnwrap(list.verticalScroller)
            let knob = bar.convert(bar.rect(for: .knob), to: nil), place = NSPoint(x: knob.midX, y: knob.midY)
            XCTAssertFalse(root.hitTest(place) is NSScroller, "faded out, it leaves the press to the sidebar's edge (floating \(floats))")
            list.flashScrollers()
            XCTAssertTrue(pump(2) { self.root.hitTest(place) === bar }, "a press on it scrolls (floating \(floats))")
        }
    }

    func testHidingStaysHiddenThroughAHandsDrift() throws { try drift() }
    func testHidingStaysHiddenThroughAHandsDriftInFullScreen() throws { enterFullScreen(); try drift() }

    private func drift() throws {
        // The last one goes over the side of the strip that brings the sidebar out, and back.
        for path in [[(-20.0, 0.0)], [(-20, -12)], [(0, 0)], [(-14, 0), (-4, 0), (-14, 0)]] {
            let from = center(sidebar.sidebarButton)
            travel(to: from, in: 0.3); rest(0.2)
            let looks = watch {
                let hit = click()
                XCTAssertTrue(hit === sidebar.sidebarButton, "the click reached \(String(describing: hit))"); rest(0.15)
                for (dx, dy) in path { travel(to: NSPoint(x: from.x + dx, y: from.y + dy), in: 0.12) }
                rest(1.5)
            }
            assertOneSlide(looks.map(\.width), looks, from: 250, to: 0)
            XCTAssertEqual(peek.phase, .hidden, "it stays away after a drift of \(path)")
            travel(to: NSPoint(x: 900, y: 420), in: 0.2)
            window.splitController.toggleSidebar(nil)
            rest(0.5)
        }
    }

    /// ⌘S with the pointer already resting where the edge listens.
    func testHidingUnderAPointerAtTheEdgeStaysHiddenUntilItComesBack() throws {
        travel(to: edge, in: 0.3); rest(0.2)
        let looks = watch { window.splitController.toggleSidebar(nil); rest(1) }
        let steps = changes(looks.map(\.width))
        XCTAssertEqual(steps, steps.sorted(by: >), "it goes once")
        XCTAssertEqual(steps.last ?? -1, 0, accuracy: 1.5)
        travel(to: NSPoint(x: 700, y: 420), in: 0.2)
        travel(to: edge, in: 0.2)
        pump(1) { self.peek.isShown }
        XCTAssertTrue(peek.isShown, "coming back to the edge brings it out")
    }

    /// No button waits in the window's corner, so the whole edge listens.
    func testTheEdgeListensUpToTheWindowsTop() throws {
        hideSidebar()
        travel(to: NSPoint(x: 1, y: 890), in: 0.3)
        pump(1) { self.peek.isShown }
        XCTAssertTrue(peek.isShown)
    }

    /// The ask: the hidden sidebar, brought out at the left edge, slides away again once the pointer leaves it. In full
    /// screen macOS keeps the title bar in a child window, above Loon's or, unseen, over its top, and a popover on the sidebar is a child window too.
    func testTheSidebarGoesWhenThePointerLeavesItInFullScreen() {
        enterFullScreen()
        hideSidebar()
        let bar = FullScreenBarStandIn(over: nsWindow)
        nsWindow.addChildWindow(bar, ordered: .above)
        XCTAssertEqual(bar.frame.width, nsWindow.frame.width)
        defer { nsWindow.removeChildWindow(bar); bar.orderOut(nil) }
        for covered in [0.0, 44] {
            bar.cover(covered, of: nsWindow)
            bringOut()
            travel(to: away, in: 0.2)
            XCTAssertTrue(pump(1) { self.peek.phase == .hidden }, "it is out with the bar \(covered) pt over the window")
        }
    }

    /// AppKit says nothing of a pointer that is off the sidebar at its next reading, as after a flick or on another desktop.
    func testTheSidebarGoesWhenAppKitMissesThePointerLeaving() {
        hideSidebar()
        bringOut()
        XCTAssertFalse(pump(1) { !self.peek.isShown }, "it stays under a pointer that is still on it")
        Self.pointer = away
        track()
        XCTAssertTrue(pump(1.5) { self.peek.phase == .hidden })
    }

    private let away = NSPoint(x: 900, y: 420)

    private func bringOut() {
        travel(to: edge, in: 0.2)
        XCTAssertTrue(pump(2) { self.peek.phase == .shown }, "resting at the edge brings it out")
    }

    /// ⌘L keeps a hidden sidebar hidden and edits the address in the peek, also when it comes while the sidebar is still
    /// on its way out.
    func testEditingTheAddressWhileTheSidebarSlidesAwayPeeksIt() {
        travel(to: NSPoint(x: 900, y: 420), in: 0.1)
        window.splitController.toggleSidebar(nil)
        XCTAssertFalse(window.sidebarItem.isCollapsed, "the sidebar is still sliding away")
        window.openLocation(nil)
        rest(1)
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar stays hidden")
        XCTAssertEqual(peek.phase, .shown)
        XCTAssertTrue(sidebar.addressField.isEditing, "the address is ready to type in")
    }

    /// The person's words: "make it so it doesnt need to be fully out for me to move the size of it".
    func testDraggingTheFloatingSidebarsEdgeMovesItsSize() throws { try dragTheEdge() }
    func testDraggingTheFloatingSidebarsEdgeMovesItsSizeInFullScreen() throws { enterFullScreen(); try dragTheEdge() }

    private func dragTheEdge() throws {
        hideSidebar()
        bringOut()
        // A timer says that it is out, on a slow Mac some milliseconds before the slide ends. A place read until then is
        // left of the edge, and the drag keeps that distance.
        let out = SidebarPeek.inset + 250
        XCTAssertTrue(pump(2) { abs((self.drawn(self.sidebar.contentView)?.maxX ?? 0) - out) < 0.01 }, "it slides all the way out")
        let page = drawn(window.content.webContainer)
        // 180 and 320 pt are the docked sidebar's narrowest and widest.
        for (distance, width) in [(40.0, 290.0), (-60, 230), (200, 320), (-300, 180), (45, 225)] {
            travel(to: NSPoint(x: try XCTUnwrap(drawnNext(sidebar.contentView)).maxX, y: 420), in: 0.2)
            // Longer than the leave delay: the drag before may have left the pointer off the panel.
            rest(0.5)
            var strays: [Double] = []
            peek.pressedMouseButtons = { 1 }
            let looks = try watch {
                try drag(from: Self.pointer, by: distance, in: nsWindow) { place in
                    Self.pointer = place
                    let edge = min(max(place.x, SidebarPeek.inset + 180), SidebarPeek.inset + 320)
                    strays.append((drawnNext(sidebar.contentView)?.maxX ?? 0) - edge)
                }
            }
            peek.pressedMouseButtons = { 0 }
            XCTAssertLessThan(strays.map(abs).max() ?? .infinity, 1, "the edge stays under the pointer: \(strays)")
            XCTAssertEqual(browser.state.sidebar.width, width, "saved as the button is let go")
            XCTAssertTrue(peek.isShown, "it stays out")
            XCTAssertTrue(looks.allSatisfy(\.hidden), "without the docked sidebar")
            XCTAssertEqual(pageSizes, [], "the page is not laid out again")
            XCTAssertEqual(drawn(window.content.webContainer), page, "nor moved")
        }
        window.splitController.toggleSidebar(nil)
        rest(0.5)
        XCTAssertEqual(window.sidebarWidth, 225, accuracy: 0.5, "the docked sidebar has the same width")
    }

    func testLettingGoPastTheWidestLetsTheSidebarSlideBack() throws {
        hideSidebar()
        bringOut()
        travel(to: NSPoint(x: SidebarPeek.inset + 250, y: 420), in: 0.2)
        peek.pressedMouseButtons = { 1 }
        try drag(from: Self.pointer, by: 300, in: nsWindow) { place in
            Self.pointer = place
            // Together well past the leave delay, most of it with the pointer off the panel.
            pump(0.1)
            XCTAssertTrue(peek.isShown, "it stays out while the button is down")
        }
        peek.pressedMouseButtons = { 0 }
        XCTAssertTrue(pump(5) { track(); return self.peek.phase == .hidden }, "it goes once the pointer is let go away from it")
    }

    // MARK: Watching

    /// What is drawn at one turn of the run loop: how much of the sidebar shows, and where the page starts.
    private struct Look { var at: Double, width: Double, page: Double, panel: Double, hidden: Bool, windowButton: Double? }

    /// The page view's sizes while `watch` ran, one for each time it was given a new one.
    private var pageSizes: [NSSize] = []
    private var clicked = 0.0

    private func watch(_ body: () throws -> Void) rethrows -> [Look] {
        var looks = [look()]
        pageSizes = []
        let page = window.content.webContainer
        page.postsFrameChangedNotifications = true
        var size = page.frame.size
        let record: @MainActor () -> Void = { [weak self, weak page] in
            guard let page, page.frame.size != size else { return }
            size = page.frame.size
            self?.pageSizes.append(size)
        }
        let resized = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: page, queue: nil) { _ in
            MainActor.assumeIsolated { record() }
        }
        defer { NotificationCenter.default.removeObserver(resized) }
        // After Core Animation's own observer, which commits the frame.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            MainActor.assumeIsolated { looks.append(self.look()) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        try body()
        looks.append(look())
        return looks
    }

    private func look() -> Look {
        let page = drawn(window.splitController.splitView.arrangedSubviews[1])?.minX ?? 0
        return Look(at: CACurrentMediaTime(), width: visibleSidebarWidth(), page: page, panel: peek.panelWidth,
                    hidden: window.sidebarItem.isCollapsed,
                    windowButton: nsWindow.standardWindowButton(.closeButton).flatMap { drawn($0) }.map { Double($0.minX) })
    }

    /// The part of the sidebar a person sees, cut by the window's left edge and by every view that clips it.
    private func visibleSidebarWidth() -> Double {
        guard var rect = drawn(sidebar.contentView) else { return 0 }
        var view = sidebar.contentView.superview
        while let clip = view, clip !== root {
            if clip.layer?.masksToBounds == true, let bounds = drawn(clip) { rect = rect.intersection(bounds) }
            view = clip.superview
        }
        return rect.isNull ? 0 : max(0, rect.maxX - max(0, rect.minX))
    }

    /// Where Core Animation draws a view now, mid-animation included; nil while it is hidden there. A view just unhidden
    /// stays hidden on screen until its change is committed, so hiding is read from what is drawn too.
    private func drawn(_ view: NSView) -> NSRect? {
        guard view.window != nil, var layer = view.layer, let top = root.layer else { return nil }
        var rect = view.bounds
        while layer !== top, let parent = layer.superlayer {
            let shown = layer.presentation() ?? layer
            if shown.isHidden { return nil }
            rect = shown.convert(rect, to: parent.presentation() ?? parent)
            layer = parent
        }
        return rect
    }

    /// Where the next frame shows a view. It is laid out and committed here: macOS may do that some milliseconds after a
    /// change, and a wait that ends first reads the place from before it.
    private func drawnNext(_ view: NSView) -> NSRect? {
        nsWindow.layoutIfNeeded()
        CATransaction.flush()
        return drawn(view)
    }

    /// The values in order, each run of the same one (to half a point) once.
    private func changes(_ values: [Double]) -> [Double] {
        values.reduce(into: []) { seen, value in if seen.last.map({ abs($0 - value) > 0.5 }) ?? true { seen.append(value) } }
    }

    // MARK: The pointer

    @discardableResult
    private func pump(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done() {
            if Date() >= end { return false }
            autoreleasepool {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.004), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
        return true
    }

    private func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: Self.pointer, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1,
                           pressure: type == .leftMouseDown ? 1 : 0)!
    }

    /// AppKit's own tracking: it hit-tests the window at the pointer and tells every tracking area there, Loon's and
    /// macOS's alike, as it does when the real pointer moves.
    private func track() {
        guard let manager = nsWindow.value(forKey: "_trackingAreaManager") as? NSObject else { return XCTFail("no tracking manager") }
        let selector = NSSelectorFromString("_updateActiveTrackingAreasForWindowLocation:modifierFlags:")
        typealias Update = @convention(c) (AnyObject, Selector, NSPoint, UInt) -> Void
        unsafeBitCast(manager.method(for: selector), to: Update.self)(manager, selector, Self.pointer, 0)
    }

    private func travel(to target: NSPoint, in seconds: Double) {
        let from = Self.pointer, start = Date()
        var t = 0.0
        while t < 1 {
            t = min(1, Date().timeIntervalSince(start) / seconds)
            // Slow at both ends, as a hand moves.
            let s = t * t * (3 - 2 * t)
            Self.pointer = NSPoint(x: from.x + (target.x - from.x) * s, y: from.y + (target.y - from.y) * s)
            NSApp.postEvent(mouse(.mouseMoved), atStart: false)
            track()
            pump(0.012)
        }
    }

    private func rest(_ seconds: Double) { pump(seconds) { track(); return false } }

    /// Presses and lets go where the pointer is; answers the view that took it.
    private func click() -> NSView? {
        let hit = root.hitTest(root.superview.map { root.convert(Self.pointer, to: $0) } ?? Self.pointer)
        clicked = CACurrentMediaTime()
        guard hit is NSButton else { return hit }
        // The button's own loop runs until the release.
        NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
        hit?.mouseDown(with: mouse(.leftMouseDown))
        return hit
    }

    private func center(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

    private func hideSidebar() {
        travel(to: NSPoint(x: 900, y: 420), in: 0.1)
        if !window.sidebarItem.isCollapsed { window.splitController.toggleSidebar(nil) }
        XCTAssertTrue(pump(4) { self.window.sidebarItem.isCollapsed && self.peek.phase == .hidden }, "the sidebar hides")
        rest(0.3)
    }

    private func enterFullScreen() {
        Self.actsFullScreen = true
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: nsWindow)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: nsWindow)
        // macOS moves the window buttons to a title bar of their own, off the page; left here they cover Loon's button.
        nsWindow.standardWindowButton(.closeButton)?.superview?.isHidden = true
        rest(0.3)
        XCTAssertTrue(window.pageArea.isFullScreen, "Loon takes the window as in full screen")
    }
}
