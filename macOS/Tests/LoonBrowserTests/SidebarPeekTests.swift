// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The hidden sidebar's peek, from the request that hovering at the window's left edge brings the sidebar out
/// and the approved plan: resting 0.05 s on the window's leftmost 6 pt, or a tab drag reaching it, slides the whole
/// sidebar in over the page; it stays while the pointer is over it or something it opened is open, slides back
/// 0.4 s after the pointer leaves, and ⌘S or the View menu docks it. The page is never resized or reloaded.
/// Pointer events are synthesized and handed to the views AppKit's tracking areas would call.
@MainActor
final class SidebarPeekTests: ShellTestCase {
    private var root: NSView { window.window!.contentView!.superview! }
    private var peek: SidebarPeek { window.peek }

    override func setUp() async throws {
        try await super.setUp()
        // The machine's own setting must not decide what moves: hosted runners have Reduce Motion on.
        SidebarPeek.reduceMotionOverride = false
        // The real pointer and its buttons belong to whoever is at the Mac; only the drag test presses one.
        window.peek.pressedMouseButtons = { 0 }
        window.peek.pointerLocation = { NSPoint(x: 640, y: 420) }
    }

    override func tearDown() async throws {
        SidebarPeek.reduceMotionOverride = nil
        try await super.tearDown()
    }

    private func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: NSPoint(x: 2, y: 300), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.window!.windowNumber, context: nil, eventNumber: 0,
                                             trackingNumber: 0, userData: nil))
    }

    private func enterEdge() throws {
        peek.pointerLocation = { NSPoint(x: 2, y: 300) }
        peek.edge.mouseEntered(with: try pointer(.mouseEntered))
    }
    private func exitEdge() throws { peek.edge.mouseExited(with: try pointer(.mouseExited)) }
    private func enterPeek() throws {
        peek.pointerLocation = { NSPoint(x: 2, y: 300) }
        peek.hover.mouseEntered(with: try pointer(.mouseEntered))
    }
    private func exitPeek() throws {
        peek.pointerLocation = { NSPoint(x: 640, y: 420) }
        peek.hover.mouseExited(with: try pointer(.mouseExited))
    }
    private func showPeek() {
        peek.pointerLocation = { NSPoint(x: 2, y: 300) }
        peek.show()
    }

    private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }

    private func hideSidebar() async throws {
        window.sidebarItem.isCollapsed = true
        try await wait("sidebar hidden") { self.window.sidebarItem.isCollapsed }
        root.layoutSubtreeIfNeeded()
        // Hiding reports the divider's last place as a width to save after a pause; saved now, it cannot land
        // over a width a test sets next.
        window.sidebar.fireWidthTimer()
    }

    /// Fails if the peek leaves within `seconds`: a hold must keep it out well past the leave delay.
    private func assertStaysOut(for seconds: TimeInterval, _ reason: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let clock = SuspendingClock(), end = clock.now.advanced(by: .seconds(seconds))
        while clock.now < end {
            guard peek.isShown else { return XCTFail("the peek left while \(reason) held it", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func showPeekAndLeave() async throws {
        showPeek()
        try await wait("peek out") { self.peek.phase == .shown }
        try exitPeek()
    }

    // MARK: Coming out

    func testRestingOnTheLeftEdgeSlidesTheWholeSidebarInOverThePage() async throws {
        // A favorite, so the favorites' tiles have something to show in the peek.
        browser.perform([.openTab(id: NodeID(), url: server.url("/page/two"), title: "Page two",
                                  at: Location(.favorites(window.profileID)))], in: window)
        let tab = try await openTab("/page/one", title: "Page one")
        _ = try await js("window.peekMarker = 'kept'", in: tab)
        XCTAssertTrue(window.selectedTab === tab)
        let dockedLights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
            window.window?.standardWindowButton($0).map(frame)
        }
        try await hideSidebar()
        let webView = try XCTUnwrap(tab.webView)
        let pageFrame = frame(window.content.webContainer), webFrame = frame(webView)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(window.window?.standardWindowButton($0)) }
        XCTAssertTrue(lights.allSatisfy(\.isHidden))

        // Crossing the edge on the way somewhere else shows nothing, also when a busy app has not yet heard that the
        // pointer left.
        let clock = SuspendingClock()
        for hears in [true, false] {
            try enterEdge()
            peek.pointerLocation = { NSPoint(x: 300, y: 300) }
            if hears { try exitEdge() }
            let crossed = clock.now
            while clock.now < crossed.advanced(by: .seconds(SidebarPeek.dwell * 3)) {
                XCTAssertFalse(peek.isShown, "a pass across the edge shows nothing")
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        // Resting there brings the peek out after the dwell: "There's too much of a lag for trying to open the sidebar."
        XCTAssertEqual(SidebarPeek.dwell, 0.05)
        let rested = clock.now
        try enterEdge()
        try await wait("peek out") { self.peek.isShown }
        XCTAssertGreaterThanOrEqual(rested.duration(to: clock.now), .milliseconds(45), "not before the pointer rested 0.05 s")
        root.layoutSubtreeIfNeeded()

        // Arc floats its sidebar 5 pt in from the window's top, left and bottom, with a 1 pt white 30 % hairline.
        let panel = frame(peek.hover.panel), inset: CGFloat = 5
        XCTAssertEqual(panel.minX, inset, accuracy: 0.5, "5 pt from the window's left")
        XCTAssertEqual(panel.minY, inset, accuracy: 0.5, "5 pt from the bottom")
        XCTAssertEqual(root.bounds.maxY - panel.maxY, inset, accuracy: 0.5, "5 pt from the top")
        let border = try XCTUnwrap(peek.hover.panel.border.layer)
        XCTAssertEqual(frame(peek.hover.panel.border), panel, "the hairline goes around the whole panel")
        XCTAssertEqual(border.borderWidth, 1)
        XCTAssertEqual(border.cornerRadius, 12)
        let hairline = try XCTUnwrap(border.borderColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
        XCTAssertEqual([hairline.redComponent, hairline.greenComponent, hairline.blueComponent], [1, 1, 1])
        XCTAssertEqual(hairline.alphaComponent, 0.3, accuracy: 0.001)
        XCTAssertNil(peek.hover.panel.border.hitTest(NSPoint(x: 1, y: 1)), "clicks on the hairline reach the sidebar")
        XCTAssertEqual(panel.width, CGFloat(window.shownSidebarWidth(browser.state.sidebar.width)), accuracy: 0.5,
                       "the saved sidebar width")
        XCTAssertEqual(peek.hover.panel.layer?.cornerRadius, 12)
        let shadow = try XCTUnwrap(peek.hover.panel.shadow)
        XCTAssertEqual(shadow.shadowBlurRadius, 24)
        XCTAssertEqual(shadow.shadowColor?.alphaComponent ?? 0, 0.25, accuracy: 0.001)
        let sidebar = window.sidebar
        for part in [sidebar.backButton, sidebar.addressField, sidebar.favoritesGrid, sidebar.outlineView, sidebar.spaceBar] as [NSView] {
            XCTAssertTrue(part.isDescendant(of: peek.hover.panel), "\(part) comes out with the peek")
            XCTAssertFalse(part.isHiddenOrHasHiddenAncestor)
        }
        XCTAssertTrue(lights.allSatisfy { !$0.isHidden }, "the window buttons show on the peek")
        // The peek floats 5 pt in from the window's corner, so the buttons move in with it and keep clear of its
        // rounded corner, as far from the peek's corner as they sit from the window's.
        XCTAssertEqual(lights.map { frame($0) }, dockedLights.map { $0.offsetBy(dx: inset, dy: -inset) },
                       "the window buttons sit inside the peek's top, clear of its corner")

        // The page stays exactly as it was: same frame, same web view, never reloaded.
        XCTAssertEqual(frame(window.content.webContainer), pageFrame)
        XCTAssertEqual(frame(webView), webFrame)
        XCTAssertTrue(tab.webView === webView)
        let marker = try await js("return window.peekMarker", in: tab) as? String
        XCTAssertEqual(marker, "kept", "the page was not reloaded")
        XCTAssertEqual(tab.url?.path, "/page/one")
    }

    func testATabDragReachingTheEdgeBringsThePeekOutAtOnce() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        try await hideSidebar()
        let drag = try dragPasteboard(for: [tab.nodeID])
        XCTAssertEqual(peek.edge.draggingEntered(drag), [])
        XCTAssertTrue(peek.isShown, "no wait for a drag")
        XCTAssertTrue(window.sidebar.outlineView.isDescendant(of: peek.hover.panel), "the list is there to drop on")
    }

    func testTheDockedSidebarNeverPeeks() async throws {
        XCTAssertFalse(window.sidebarItem.isCollapsed)
        XCTAssertTrue(peek.edge.isHidden)
        peek.pointerEnteredEdge(at: NSPoint(x: 2, y: 300))
        peek.dragReachedEdge()
        peek.show()
        XCTAssertFalse(peek.isShown)
        XCTAssertTrue(window.sidebar.contentView.superview === window.sidebar.view)
    }

    func testThePeekSlidesInEasingOutAndFadesUnderReduceMotion() async throws {
        try await hideSidebar()
        showPeek()
        var animation = try XCTUnwrap(peek.hover.panel.layer?.animation(forKey: "sidebar.peek.slide") as? CABasicAnimation)
        XCTAssertEqual(animation.keyPath, "transform.translation.x")
        XCTAssertEqual(animation.duration, 0.1, "\"the sidebar needs to pop out faster\"")
        XCTAssertEqual(animation.timingFunction, CAMediaTimingFunction(name: .easeOut))
        XCTAssertEqual(animation.toValue as? CGFloat, 0)
        peek.dock()
        try await hideSidebar()

        SidebarPeek.reduceMotionOverride = true
        showPeek()
        animation = try XCTUnwrap(peek.hover.panel.layer?.animation(forKey: "sidebar.peek.slide") as? CABasicAnimation)
        XCTAssertEqual(animation.keyPath, "opacity", "Reduce Motion fades the peek in place")
    }

    // MARK: Staying and leaving

    func testThePeekSlidesBackAfterThePointerLeaves() async throws {
        try await hideSidebar()
        showPeek()
        try await wait("peek out") { self.peek.phase == .shown }

        // A short trip off the peek keeps it.
        try exitPeek()
        try enterPeek()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2, "the pointer's return")

        let clock = SuspendingClock(), left = clock.now
        try exitPeek()
        try await wait("peek gone") { self.peek.phase == .hidden }
        XCTAssertGreaterThanOrEqual(left.duration(to: clock.now), .milliseconds(390), "not before 0.4 s off it")
        XCTAssertTrue(peek.hover.isHidden)
        XCTAssertFalse(peek.edge.isHidden, "the edge listens again")
        XCTAssertTrue(window.window?.standardWindowButton(.closeButton)?.isHidden == true, "the window buttons go with it")
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar stays hidden")
    }

    /// The ask: the hidden sidebar never stays out once the pointer has left it. Whatever order the
    /// pointer comes and goes in, heard or missed, and a menu opens and closes in, up to three steps, the peek is out two
    /// leave delays later only while the pointer is on it or the menu is open.
    func testThePeekGoesOnceThePointerIsOffItAndNothingHoldsIt() async throws {
        enum Step: CaseIterable { case comes, comesUnheard, leaves, leavesUnheard, menuOpens, menuCloses }
        try await hideSidebar()
        let menu = NSMenu(), menus = NotificationCenter.default
        var orders: [[Step]] = [[]]
        for _ in 0..<3 { orders += orders.filter { $0.count == orders.last?.count }.flatMap { order in Step.allCases.map { order + [$0] } } }
        XCTAssertEqual(orders.count, 1 + 6 + 36 + 216)
        for order in orders {
            showPeek()
            var isOn = true, isMenuOpen = false
            for step in order {
                switch step {
                case .comes: try enterPeek(); isOn = true
                case .comesUnheard: peek.pointerLocation = { NSPoint(x: 2, y: 300) }; isOn = true
                case .leaves: try exitPeek(); isOn = false
                case .leavesUnheard: peek.pointerLocation = { NSPoint(x: 640, y: 420) }; isOn = false
                case .menuOpens where !isMenuOpen: menus.post(name: NSMenu.didBeginTrackingNotification, object: menu); isMenuOpen = true
                case .menuCloses where isMenuOpen: menus.post(name: NSMenu.didEndTrackingNotification, object: menu); isMenuOpen = false
                case .menuOpens, .menuCloses: break
                }
            }
            for _ in 0..<2 { peek.leaveTimerFired() }
            XCTAssertEqual(peek.isShown, isOn || isMenuOpen, "after \(order)")
            if isMenuOpen { menus.post(name: NSMenu.didEndTrackingNotification, object: menu) }
            peek.dock()
        }
    }

    func testAMenuKeepsThePeekOutUntilItCloses() async throws {
        try await hideSidebar()
        let menu = try XCTUnwrap(window.sidebar.outlineView.menu)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "a menu")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        try await wait("peek gone after the menu", timeout: 3) { self.peek.phase == .hidden }
    }

    func testARenameKeepsThePeekOutUntilItEnds() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        try await hideSidebar()
        showPeek()
        root.layoutSubtreeIfNeeded()
        window.sidebar.beginRename(tab.nodeID)
        XCTAssertEqual(window.sidebar.renamingNodeID, tab.nodeID)
        try await wait("peek out") { self.peek.phase == .shown }
        try exitPeek()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "a rename")
        (window.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await wait("rename ended") { self.window.sidebar.renamingNodeID == nil }
        try await wait("peek gone after the rename", timeout: 3) { self.peek.phase == .hidden }
    }

    func testADragKeepsThePeekOutWhileItsButtonIsDown() async throws {
        try await hideSidebar()
        var buttons = 1
        peek.pressedMouseButtons = { buttons }
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "a drag")
        buttons = 0
        try await wait("peek gone after the drop", timeout: 3) { self.peek.phase == .hidden }
    }

    func testTheLauncherAndTheLibraryKeepThePeekOut() async throws {
        try await hideSidebar()
        window.showCommandBar(nil)
        XCTAssertEqual(window.commandBar?.isOpen, true)
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "the launcher")
        window.commandBar?.close(restoringFocus: false)
        try await wait("peek gone after the launcher", timeout: 3) { self.peek.phase == .hidden }

        // Opened with the sidebar hidden, the Library brings the peek out with it and keeps it out.
        window.toggleLibrary(nil)
        XCTAssertTrue(peek.isShown)
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "the Library")
        window.library.close(restoringFocus: true)
        try await wait("peek gone after the Library", timeout: 3) { self.peek.phase == .hidden }

        // Opened from the peek's own button, it takes the tabs' place there, and the peek gets as wide as it.
        showPeek()
        root.layoutSubtreeIfNeeded()
        let edge = frame(peek.hover.panel).minX
        window.sidebar.spaceBar.trayButton.performClick(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(window.library.view).minX, edge, accuracy: 0.5, "from the peek's leading edge")
        try await wait("the peek is as wide as the Library") { abs(self.frame(self.peek.hover.panel).width - 417) < 0.5 }

        // Docking the sidebar brings back the tabs, at the width they had.
        window.splitController.toggleSidebar(nil)
        try await wait("docked") { !self.window.sidebarItem.isCollapsed }
        XCTAssertFalse(window.library.isOpen)
        XCTAssertFalse(window.sidebar.contentView.isHidden)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebarWidth, CGFloat(window.shownSidebarWidth(browser.state.sidebar.width)), accuracy: 0.5)
    }

    /// The approved design: resting on the File Library button shows the recent files down to the bottom strip.
    /// The peek holds the sidebar's controls, so the list shows there too and goes with the peek.
    func testTheRecentFilesShowInThePeekAndGoWithIt() async throws {
        try await hideSidebar()
        showPeek()
        try await wait("peek out") { self.peek.phase == .shown }
        let recent = showRecentFiles()
        XCTAssertTrue(recent.isOpen, "the list shows in the peek")
        XCTAssertTrue(recent.view.isDescendant(of: peek.hover.panel), "on the peek, not the hidden column")
        XCTAssertTrue(frame(peek.hover.panel).contains(frame(recent.view)), "inside the peek")
        let tray = window.sidebar.spaceBar.trayButton
        XCTAssertEqual(frame(recent.view.surface).minY, frame(tray).midY + RecentFilesView.listAboveStripCenter, accuracy: 0.5,
                       "down to the top of the strip's buttons, as in the sidebar")

        try exitPeek()
        try await wait("peek gone") { self.peek.phase == .hidden }
        XCTAssertFalse(recent.isOpen, "the list goes with the peek")
    }

    /// A popover is a child window of the browser window; a hidden run cannot show a real popover, so a plain child
    /// window stands in for one.
    func testAPopoverKeepsThePeekOutUntilItCloses() async throws {
        try await hideSidebar()
        let child = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        child.isReleasedWhenClosed = false
        window.window?.addChildWindow(child, ordered: .above)
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "a popover")
        window.window?.removeChildWindow(child)
        try await wait("peek gone after the popover", timeout: 3) { self.peek.phase == .hidden }
    }

    /// Edit Space… opens for a command with the pointer away from the window's edge: the peek it brings out slides away
    /// once its popover is gone (it used to wait for the pointer to cross it). A hidden run shows no popover, so
    /// nothing holds the peek here.
    func testAPeekBroughtOutFromTheMenuBarSlidesAwayWithoutThePointer() async throws {
        try await hideSidebar()
        window.presentCustomization(for: window.spaceID)
        XCTAssertTrue(peek.isShown, "Edit Space brings the peek out")
        XCTAssertFalse(peek.pointerInside, "the pointer is not on the peek")
        try await wait("peek gone after Edit Space", timeout: 3) { self.peek.phase == .hidden }
        XCTAssertTrue(window.sidebarItem.isCollapsed)
    }

    // MARK: Using it

    func testClickingARowSwitchesThePageAndKeepsThePeek() async throws {
        let one = try await openTab("/page/one", title: "Page one")
        _ = try await openTab("/page/two", title: "Page two")
        let nsWindow = try XCTUnwrap(window.window)
        let lights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { nsWindow.standardWindowButton($0) }
        // From the window's top-left corner, so a resize leaves the expected place unchanged.
        func corner(_ view: NSView) -> NSPoint {
            let rect = frame(view)
            return NSPoint(x: rect.minX, y: root.bounds.maxY - rect.maxY)
        }
        let docked = lights.map(corner)
        try await hideSidebar()
        let pageFrame = frame(window.content.webContainer)
        try enterEdge()
        try await wait("peek out") { self.peek.isShown }
        // A real click on a row puts the keyboard on the list first.
        nsWindow.makeFirstResponder(window.sidebar.outlineView)
        clickRow(of: one)
        try await wait("page one shown") { self.window.selectedTab === one }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(peek.isShown, "the peek stays after the click")
        XCTAssertEqual(frame(window.content.webContainer), pageFrame, "the page keeps its frame")
        XCTAssertTrue(one.webView?.isDescendant(of: window.content.webContainer) == true)
        let inPeek = docked.map { NSPoint(x: $0.x + 5, y: $0.y + 5) }
        // The window title changes with the page, and AppKit lays the buttons out again; they go back on the peek.
        try await wait("the buttons back on the peek after the title change") { lights.map(corner) == inPeek }
        // So does a resize.
        nsWindow.setContentSize(NSSize(width: nsWindow.contentLayoutRect.width - 40, height: nsWindow.contentLayoutRect.height - 30))
        root.layoutSubtreeIfNeeded()
        try await wait("the buttons back on the peek after a resize") { lights.map(corner) == inPeek }
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2, "the pointer still over it")

        // Once it slides away the keyboard is on the page the row chose, not the list gone with the peek.
        try exitPeek()
        try await wait("peek gone") { self.peek.phase == .hidden }
        let responder = nsWindow.firstResponder as? NSView, page = try XCTUnwrap(one.webView)
        XCTAssertTrue(responder === page || responder?.isDescendant(of: page) == true,
                      "the chosen page has the keyboard, not \(String(describing: nsWindow.firstResponder))")
        XCTAssertEqual(lights.map(corner), docked, "the buttons go back to the window's corner")
    }

    func testCommandSDocksIt() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let close = try XCTUnwrap(window.window?.standardWindowButton(.closeButton))
        let dockedClose = frame(close)
        try await hideSidebar()
        let webView = try XCTUnwrap(tab.webView)

        // ⌘S, as the View menu sends it.
        showPeek()
        let toggle = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Toggle Sidebar"))
        finishRunLoopTurn()
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(toggle.action), to: window.splitController, from: toggle))
        try await wait("docked from the keyboard") { !self.window.sidebarItem.isCollapsed }
        XCTAssertFalse(peek.isShown)
        XCTAssertTrue(peek.hover.isHidden)
        XCTAssertTrue(peek.edge.isHidden)
        XCTAssertTrue(window.sidebar.contentView.superview === window.sidebar.view, "the content is back in the docked sidebar")
        XCTAssertFalse(close.isHidden)
        XCTAssertEqual(frame(close), dockedClose, "the window buttons go back to the window's corner")
        XCTAssertTrue(tab.webView === webView)
    }

    /// The approved Arc comparison: a button by the window buttons hides the docked sidebar and pins a floating one.
    func testTheSidebarButtonHidesTheSidebarAndPinsThePeek() async throws {
        let button = window.sidebar.sidebarButton
        XCTAssertEqual(button.accessibilityLabel(), "Hide Sidebar")
        XCTAssertEqual(button.toolTip, "Hide Sidebar  ⌘S")
        button.performClick(nil)
        try await wait("hidden by the button") { self.window.sidebarItem.isCollapsed }

        showPeek()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.accessibilityLabel(), "Pin Sidebar")
        XCTAssertEqual(button.toolTip, "Pin Sidebar  ⌘S")
        let middle = root.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        XCTAssertTrue(root.hitTest(root.convert(middle, to: root.superview)) === button, "nothing over the button takes its clicks")
        button.performClick(nil)
        try await wait("pinned by the button") { !self.window.sidebarItem.isCollapsed }
        XCTAssertFalse(peek.isShown)
        XCTAssertTrue(window.sidebar.contentView.superview === window.sidebar.view, "the content is back in the docked sidebar")
        XCTAssertEqual(button.accessibilityLabel(), "Hide Sidebar")
    }

    /// The person's words: "There's too much of a lag for trying to open the sidebar." So the content moves to the panel
    /// as the pointer reaches the edge, with or without a peek after it; however the sidebar docks next, its column shows it.
    func testEveryWayOfDockingShowsTheWholeSidebarAfterThePointerWasAtTheEdge() async throws {
        let tab = try await openTab("/page/one", title: "Page one"), sidebar = window.sidebar, nsWindow = try XCTUnwrap(window.window)
        let visits: [(String, () throws -> Void)] = [
            ("only touching the edge", { try self.enterEdge(); try self.exitEdge() }),
            ("a peek still out", { self.showPeek() }),
            ("a peek on its way out", { self.showPeek(); self.peek.hide() }),
        ]
        let ways: [(String, () -> Void)] = [
            ("⌘S", { self.window.splitController.toggleSidebar(nil) }),
            ("the sidebar button", { sidebar.sidebarButton.performClick(nil) }),
            ("the launcher", { self.window.showSidebar() }),
            ("the column alone", { self.window.sidebarItem.isCollapsed = false }),
        ]
        for fullScreen in [false, true] {
            if fullScreen { window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow)) }
            for (visit, comeAndGo) in visits {
                for (way, dock) in ways {
                    let context = "\(way) after \(visit), full screen \(fullScreen)"
                    // Hidden from away from the edge, which else waits for the pointer to leave it first.
                    peek.pointerLocation = { NSPoint(x: 640, y: 420) }
                    try await hideSidebar()
                    try comeAndGo()
                    XCTAssertTrue(sidebar.contentView.superview === peek.hover.panel.contentHost, context)
                    dock()
                    try await wait("docked, \(context)") { !self.window.sidebarItem.isCollapsed && self.peek.phase == .hidden }
                    root.layoutSubtreeIfNeeded()
                    XCTAssertTrue(sidebar.contentView.superview === sidebar.view, context)
                    XCTAssertEqual(frame(sidebar.contentView), frame(sidebar.view), context)
                    let row = sidebar.outlineView.rect(ofRow: sidebar.row(of: tab.nodeID))
                    let point = sidebar.outlineView.convert(NSPoint(x: row.midX, y: row.midY), to: root.superview)
                    XCTAssertTrue(root.hitTest(point)?.isDescendant(of: sidebar.outlineView) == true, "the tab's row takes a click, \(context)")
                }
            }
        }
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
    }

    /// Full screen lagged two frames each time the hidden sidebar peeked out or went back, as its whole content moved
    /// between the hidden column and the peek and AppKit rebuilt its layout each way. It moves into the peek once, and
    /// back only when the sidebar docks, in a window and in full screen.
    func testPeekingAgainLeavesTheContentInThePeek() async throws {
        let nsWindow = try XCTUnwrap(window.window), content = try XCTUnwrap(window.sidebar.contentView)
        for fullScreen in [false, true] {
            if fullScreen { window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow)) }
            try await hideSidebar()
            for turn in 1...2 {
                let context = "peek \(turn), full screen \(fullScreen)"
                showPeek()
                try await wait("peek out, \(context)") { self.peek.phase == .shown }
                try exitPeek()
                try await wait("peek gone, \(context)") { self.peek.phase == .hidden }
                XCTAssertTrue(content.superview === peek.hover.panel.contentHost, "the content stays in the peek, \(context)")
            }
            window.splitController.toggleSidebar(nil)
            try await wait("docked, full screen \(fullScreen)") { !self.window.sidebarItem.isCollapsed }
            XCTAssertTrue(content.superview === window.sidebar.view, "docking takes the content back, full screen \(fullScreen)")
        }
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
    }

    func testFullScreenPeeksTheSameWay() async throws {
        try await hideSidebar()
        let nsWindow = try XCTUnwrap(window.window)
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        defer { window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow)) }
        try enterEdge()
        try await wait("peek out in full screen") { self.peek.isShown }
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(peek.hover.panel).minX, 5, accuracy: 0.5)
        try exitPeek()
        try await wait("peek gone in full screen") { self.peek.phase == .hidden }
    }

    /// "There needs to be something filling up the top left corner as well, so you don't have to hover over the sidebar for
    /// it to appear": the window buttons and the sidebar button show with the docked sidebar and with the peek, wherever
    /// the pointer is, and full screen keeps the window buttons in its own title bar. With the sidebar hidden they go with it.
    func testTheWindowButtonsAlwaysShowWithTheSidebar() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
        let button = window.sidebar.sidebarButton
        func assertButtonsShow(_ context: String, line: UInt = #line) {
            for view in lights + [button] {
                XCTAssertFalse(view.isHiddenOrHasHiddenAncestor, "\(view) \(context)", line: line)
                XCTAssertEqual(view.alphaValue, 1, "\(view) \(context)", line: line)
                XCTAssertEqual(view.layer?.opacity ?? 1, 1, "\(view) \(context)", line: line)
            }
        }
        root.layoutSubtreeIfNeeded()
        assertButtonsShow("on the docked sidebar")
        try await saveScreenshot("top-bar-at-rest")

        try await hideSidebar()
        XCTAssertTrue(lights.allSatisfy(\.isHidden))

        // The peek carries them, in and out: standing still they would sit over the page while it slides.
        let slide = "sidebar.peek.slide"
        func assertButtonsSlide(to end: CGFloat, line: UInt = #line) throws {
            for light in lights {
                let animation = try XCTUnwrap(light.layer?.animation(forKey: slide) as? CABasicAnimation, line: line)
                XCTAssertEqual(animation.keyPath, "transform.translation.x", line: line)
                XCTAssertEqual(animation.toValue as? CGFloat, end, line: line)
            }
        }
        showPeek()
        try assertButtonsSlide(to: 0)
        try await wait("peek out") { self.peek.phase == .shown }
        root.layoutSubtreeIfNeeded()
        assertButtonsShow("on the peek")
        for light in lights { XCTAssertLessThan(frame(button).maxY, frame(light).minY, "the button sits under \(light)") }
        XCTAssertEqual(frame(button).minX, frame(window.sidebar.addressField).minX, "at the sidebar's left edge")
        try await saveScreenshot("top-bar-on-the-peek")
        peek.hide()
        // The peek's width and the 5 pt it floats from the window's edge.
        try assertButtonsSlide(to: -(frame(peek.hover.panel).width + 5))
        try await wait("peek gone") { self.peek.phase == .hidden }
        XCTAssertTrue(lights.allSatisfy(\.isHidden))

        window.splitController.toggleSidebar(nil)
        try await wait("docked") { !self.window.sidebarItem.isCollapsed && self.window.sidebarSlide.isDocked }
        assertButtonsShow("docked again")
        XCTAssertTrue(lights.allSatisfy { $0.layer?.animation(forKey: slide) == nil }, "nothing holds them off screen")

        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        assertButtonsShow("in full screen")
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
        assertButtonsShow("back in a window")
    }

    /// Arc draws its window buttons centered 24 pt below the window's top and 20, 43 and 66 pt from its left (measured from
    /// a picture of Arc at 2x). They take clicks there. AppKit's own layouts of the title bar put them back at its
    /// usual place: after a resize they are on the line again by the time the window is drawn, and after a title
    /// change at once, since a page sets the title at any moment and a read between that and the next layout found
    /// the zoom button at AppKit's place.
    func testTheWindowButtonsSitWhereArcsDo() throws {
        let nsWindow = try XCTUnwrap(window.window)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
        root.layoutSubtreeIfNeeded()
        // From the window's top-left corner, so a resize leaves the expected place unchanged.
        func center(_ view: NSView) -> NSPoint {
            let rect = frame(view)
            return NSPoint(x: rect.midX, y: root.bounds.maxY - rect.midY)
        }
        let arcs = [NSPoint(x: 20, y: 24), NSPoint(x: 43, y: 24), NSPoint(x: 66, y: 24)]
        XCTAssertEqual(lights.map(center), arcs)
        // Each is drawn as a 12 pt circle; a click at its top, middle or bottom reaches it.
        for (light, place) in zip(lights, arcs) {
            for offset in [-5.5, 0, 5.5] {
                let hit = root.hitTest(NSPoint(x: place.x, y: root.bounds.maxY - place.y - offset))
                XCTAssertTrue(hit === light, "a click \(offset) pt from \(place) reaches \(String(describing: hit))")
            }
        }

        nsWindow.setContentSize(NSSize(width: nsWindow.contentLayoutRect.width - 40, height: nsWindow.contentLayoutRect.height - 30))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(lights.map(center), arcs, "after a resize")
        nsWindow.title = "Another page"
        XCTAssertEqual(lights.map(center), arcs, "right after a title change, before the window is laid out again")
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(lights.map(center), arcs, "and once it is")
    }

    /// The person asked for the sidebar button "farther left underneath" the window buttons whenever the sidebar is out, and
    /// earlier for it left aligned in full screen, where macOS keeps the window buttons in its own title bar. So it starts
    /// where the address field does in both, and the toolbar takes the window buttons' row while they are away.
    func testTheSidebarButtonSitsAtTheLeftEdgeUnderTheWindowButtons() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let sidebar = window.sidebar, button = sidebar.sidebarButton
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
        // From the window's top, as the root counts from its bottom.
        func top(_ view: NSView) -> CGFloat { root.bounds.maxY - frame(view).maxY }
        root.layoutSubtreeIfNeeded()
        let inWindow = frame(button)
        XCTAssertEqual(inWindow.minX, frame(sidebar.addressField).minX, "it starts where the address field does")
        for light in lights { XCTAssertLessThan(inWindow.maxY, frame(light).minY, "in a window it sits under \(light)") }
        XCTAssertEqual(top(button), 42)
        XCTAssertEqual(top(sidebar.backButton), 42, "Back shares its line")

        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(button).minX, inWindow.minX, "still at the left edge")
        XCTAssertEqual(top(button), 8, "the toolbar takes the window buttons' row")
        XCTAssertEqual(top(sidebar.backButton), 8)

        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(button), inWindow, "back under the window buttons in a window")
    }

    /// The person's full screen picture showed the bar macOS slides down in two colors, one over the sidebar and one over the
    /// page: "just make that all one color". It is the sidebar's, from edge to edge under the window buttons, follows the
    /// space's color, and leaves with full screen, where the title bar lies over the page.
    func testFullScreensBarIsTheSidebarsColorFromEdgeToEdge() throws {
        let nsWindow = try XCTUnwrap(window.window)
        let close = try XCTUnwrap(nsWindow.standardWindowButton(.closeButton)), bar = try XCTUnwrap(close.superview)
        let fill = window.fullScreenBar
        XCTAssertNil(fill.superview)
        browser.setSidebarGlass(.tinted, in: window)
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        XCTAssertTrue(fill.superview === bar)
        nsWindow.setContentSize(NSSize(width: nsWindow.contentLayoutRect.width + 60, height: nsWindow.contentLayoutRect.height))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(fill.frame, bar.bounds, "it covers the whole bar, a resize later too")
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap({ nsWindow.standardWindowButton($0) }) {
            XCTAssertLessThan(try XCTUnwrap(bar.subviews.firstIndex(of: fill)), try XCTUnwrap(bar.subviews.firstIndex(of: button)), "under the buttons")
        }
        for hue in [130.0, 20] {
            browser.setAccent(RGBAColor(sidebarHue: hue), of: window.spaceID, in: window)
            // The sidebar's tint over the surface under it, worked out here.
            var surface = NSColor.clear
            window.sidebar.contentView.effectiveAppearance.performAsCurrentDrawingAppearance {
                surface = Theme.chromeSurface.usingColorSpace(.sRGB) ?? surface
            }
            let tint = NSColor(browser.tintedLook(of: window.spaceID)), strength = tint.alphaComponent
            for part in [\NSColor.redComponent, \.greenComponent, \.blueComponent] {
                XCTAssertEqual(fill.tint[keyPath: part], tint[keyPath: part] * strength + surface[keyPath: part] * (1 - strength), accuracy: 0.005, "hue \(hue)")
            }
        }
        window.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: nsWindow))
        XCTAssertNil(fill.superview, "nothing of it over the page")
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
    }

    /// The person's full screen picture showed that bar over the address field's top 12 pt. The bar is 28 pt high under a
    /// 30 pt menu bar there, so it covers the screen's top 58 pt; the sidebar's rows go down with it and back up.
    func testTheAddressFieldStaysClearOfFullScreensBar() throws {
        let nsWindow = try XCTUnwrap(window.window), sidebar = window.sidebar
        func tops() -> [CGFloat] {
            root.layoutSubtreeIfNeeded()
            let views: [NSView] = [sidebar.sidebarButton, sidebar.backButton, sidebar.addressField]
            return views.map { root.bounds.maxY - frame($0).maxY }
        }
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        XCTAssertEqual(tops(), [8, 8, 46])
        let bar = FullScreenBarStandIn(over: nsWindow)
        bar.isSeen = true
        bar.contentView?.addSubview(window.fullScreenBar)
        for (covered, expected) in [(20.0, [28.0, 28, 66]), (58, [66, 66, 104]), (0, [8, 8, 46])] {
            bar.cover(covered, of: nsWindow)
            XCTAssertEqual(tops(), expected.map { CGFloat($0) }, "with \(covered) pt covered")
        }
        bar.cover(58, of: nsWindow)
        window.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: nsWindow))
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
        XCTAssertEqual(tops(), [42, 42, 80], "a window's own places")
    }

    /// The ask: coming back to Loon never moves the sidebar down or leaves an empty strip above it.
    /// The fault showed its rows 44 pt low in full screen with no bar in sight: that bar's height, which macOS had rested
    /// over the window's top unseen. Whatever order it moves, shows and hides the bar in, up to three steps, the rows sit
    /// below what is seen of it and nothing else.
    func testTheSidebarGoesDownOnlyForABarInSight() throws {
        enum Step { case cover(CGFloat), sight(Bool) }
        let steps: [Step] = [.cover(0), .cover(20), .cover(44), .cover(74), .sight(true), .sight(false)]
        let nsWindow = try XCTUnwrap(window.window), button = window.sidebar.sidebarButton
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        let bar = FullScreenBarStandIn(over: nsWindow)
        bar.contentView?.addSubview(window.fullScreenBar)
        for first in steps { for second in steps { for third in steps {
            var covered: CGFloat = 0, isSeen = false
            for step in [.cover(0), .sight(false), first, second, third] as [Step] {
                switch step {
                case .cover(let points): covered = points; bar.cover(points, of: nsWindow)
                case .sight(let seen): isSeen = seen; bar.isSeen = seen
                }
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(root.bounds.maxY - frame(button).maxY, isSeen ? 8 + covered : 8, "after \([first, second, third])")
            }
        } } }
    }

    /// The Library takes the sidebar's place, so its search, 10 pt from the top as Arc's, goes down with that bar as the
    /// sidebar's rows do, whether the bar came out before or after the Library.
    func testTheLibrarysSearchStaysClearOfFullScreensBar() {
        func searchTop() -> CGFloat {
            root.layoutSubtreeIfNeeded()
            return root.bounds.maxY - frame(window.library.view.search).maxY
        }
        window.sidebar.setFullScreen(true, covered: 58)
        window.library.show(.media)
        XCTAssertEqual(searchTop(), 68, "below the bar already out")
        window.sidebar.setFullScreen(true, covered: 0)
        XCTAssertEqual(searchTop(), 10, "up again with the bar gone")
        window.sidebar.setFullScreen(true, covered: 58)
        XCTAssertEqual(searchTop(), 68, "down with a bar that comes out")
        window.sidebar.setFullScreen(false)
        XCTAssertEqual(searchTop(), 10, "a window's own place")
    }

    func testThePeekFollowsTheSavedSidebarWidth() async throws {
        try await hideSidebar()
        for width in [180.0, 260, 320] {
            browser.perform([.setSidebarWidth(width)], in: window)
            showPeek()
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(frame(peek.hover.panel).width, CGFloat(width), accuracy: 0.5, "\(width) pt")
            peek.dock()
        }
    }

    // MARK: Pictures

    /// The gallery's pictures of the peek over a page at the narrowest, the usual and the widest sidebar, in Light
    /// and Dark. They are written only when LOON_TEST_ARTIFACTS names a folder.
    func testPeekGallery() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        _ = try await openTab("/page/two", title: "Page two")
        try await hideSidebar()
        for width in [180.0, 260, 320] {
            browser.perform([.setSidebarWidth(width)], in: window)
            showPeek()
            try await wait("peek out") { self.peek.phase == .shown }
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.window?.appearance = NSAppearance(named: appearance)
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(frame(peek.hover.panel).width, CGFloat(width), accuracy: 0.5)
                try await saveScreenshot("peek-\(Int(width))-\(name)", appearance: appearance)
                XCTAssertEqual(frame(peek.hover.panel).width, CGFloat(width), accuracy: 0.5, "the picture shows this width")
            }
            peek.dock()
        }
        window.window?.appearance = nil
    }
}

/// Stands in for the window macOS keeps full screen's title bar in, as read from Loon on a real screen: as wide as the
/// browser window and 44 pt high, resting out of sight above it.
@MainActor
final class FullScreenBarStandIn: NSWindow {
    var isSeen = false {
        didSet { if isSeen != oldValue { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) } }
    }
    override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }

    convenience init(over window: NSWindow) {
        self.init(contentRect: NSRect(x: window.frame.minX, y: window.frame.maxY, width: window.frame.width, height: 44),
                  styleMask: .borderless, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        alphaValue = 0
        ignoresMouseEvents = true
    }

    /// Puts its lower edge `points` below the top of `window`.
    func cover(_ points: CGFloat, of window: NSWindow) {
        setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.maxY - points))
    }
}
