// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The hidden sidebar's peek, from the request that hovering at the window's left edge brings the sidebar out
/// and the approved plan: resting 0.15 s on the window's leftmost 6 pt, or a tab drag reaching it, slides the whole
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

    private func enterEdge() throws { peek.edge.mouseEntered(with: try pointer(.mouseEntered)) }
    private func exitEdge() throws { peek.edge.mouseExited(with: try pointer(.mouseExited)) }
    private func enterPeek() throws { peek.hover.mouseEntered(with: try pointer(.mouseEntered)) }
    private func exitPeek() throws { peek.hover.mouseExited(with: try pointer(.mouseExited)) }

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
        peek.show()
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

        // Crossing the edge on the way somewhere else shows nothing.
        try enterEdge()
        try exitEdge()
        let clock = SuspendingClock(), crossed = clock.now
        while clock.now < crossed.advanced(by: .seconds(SidebarPeek.dwell * 3)) {
            XCTAssertFalse(peek.isShown, "a pass across the edge shows nothing")
            try await Task.sleep(for: .milliseconds(20))
        }

        // Resting there brings the peek out after the dwell.
        let rested = clock.now
        try enterEdge()
        try await wait("peek out") { self.peek.isShown }
        XCTAssertGreaterThanOrEqual(rested.duration(to: clock.now), .milliseconds(140), "not before the pointer rested 0.15 s")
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
        XCTAssertEqual(panel.width, CGFloat(window.shownSidebarWidth(window.space.settings.sidebarWidth)), accuracy: 0.5,
                       "the space's sidebar width")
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
        peek.show()
        var animation = try XCTUnwrap(peek.hover.panel.layer?.animation(forKey: "sidebar.peek.slide") as? CABasicAnimation)
        XCTAssertEqual(animation.keyPath, "transform.translation.x")
        XCTAssertEqual(animation.duration, 0.2)
        XCTAssertEqual(animation.timingFunction, CAMediaTimingFunction(name: .easeOut))
        XCTAssertEqual(animation.toValue as? CGFloat, 0)
        peek.dock()
        try await hideSidebar()

        SidebarPeek.reduceMotionOverride = true
        peek.show()
        animation = try XCTUnwrap(peek.hover.panel.layer?.animation(forKey: "sidebar.peek.slide") as? CABasicAnimation)
        XCTAssertEqual(animation.keyPath, "opacity", "Reduce Motion fades the peek in place")
    }

    // MARK: Staying and leaving

    func testThePeekSlidesBackAfterThePointerLeaves() async throws {
        try await hideSidebar()
        peek.show()
        try await wait("peek out") { self.peek.phase == .shown }

        // A short trip off the peek keeps it.
        try exitPeek()
        try enterPeek()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2, "the pointer's return")

        let clock = SuspendingClock(), left = clock.now
        try exitPeek()
        try await wait("peek gone") { self.peek.phase == .hidden }
        XCTAssertGreaterThanOrEqual(left.duration(to: clock.now), .milliseconds(390), "not before 0.4 s off it")
        XCTAssertTrue(window.sidebar.contentView.superview === window.sidebar.view, "the content is back in the sidebar")
        XCTAssertTrue(peek.hover.isHidden)
        XCTAssertFalse(peek.edge.isHidden, "the edge listens again")
        XCTAssertTrue(window.window?.standardWindowButton(.closeButton)?.isHidden == true, "the window buttons go with it")
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar stays hidden")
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
        peek.show()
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

    func testTheLauncherAndTheFileLibraryKeepThePeekOut() async throws {
        try await hideSidebar()
        window.showCommandBar(nil)
        XCTAssertEqual(window.commandBar?.isOpen, true)
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "the launcher")
        window.commandBar?.close(restoringFocus: false)
        try await wait("peek gone after the launcher", timeout: 3) { self.peek.phase == .hidden }

        window.showDownloads(nil)
        XCTAssertEqual(window.shelf?.isOpen, true)
        try await showPeekAndLeave()
        try await assertStaysOut(for: SidebarPeek.leaveDelay * 2.5, "the File Library")
        window.shelf?.close(restoringFocus: false)
        try await wait("peek gone after the File Library", timeout: 3) { self.peek.phase == .hidden }

        // Opened from the peek's own tray button, the File Library covers the peek from its leading edge, as it
        // covers the docked sidebar, instead of starting at the window's edge beside it.
        peek.show()
        root.layoutSubtreeIfNeeded()
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let panel = try XCTUnwrap(window.shelf?.overlay.panel)
        XCTAssertEqual(window.shelf?.isOpen, true)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(panel).minX, frame(peek.hover.panel).minX, accuracy: 0.5, "from the peek's leading edge")
        window.shelf?.close(restoringFocus: false)
    }

    /// The approved design: resting on the File Library button shows the recent files down to the bottom strip.
    /// The peek holds the sidebar's controls, so the list shows there too and goes with the peek.
    func testTheRecentFilesShowInThePeekAndGoWithIt() async throws {
        try await hideSidebar()
        peek.show()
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
        peek.show()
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

    /// The approved Arc comparison: a button beside the window buttons hides the docked sidebar and pins a floating one.
    func testTheSidebarButtonHidesTheSidebarAndPinsThePeek() async throws {
        let button = window.sidebar.sidebarButton
        XCTAssertEqual(button.accessibilityLabel(), "Hide Sidebar")
        XCTAssertEqual(button.toolTip, "Hide Sidebar  ⌘S")
        button.performClick(nil)
        try await wait("hidden by the button") { self.window.sidebarItem.isCollapsed }

        peek.show()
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

    /// The person disliked seeing the top bar's "half half one" (the sidebar button) and "the plus delete minimize
    /// thing" (the window buttons), and later approved Arc's sidebar button beside the window buttons. So both stay out
    /// of sight until the pointer rests in the window's top-left corner, on the docked sidebar and on the peek.
    /// Full screen keeps them whole in its own title bar.
    func testTheWindowButtonsShowOnlyWithThePointerInTheirCorner() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
        let corner = peek.buttonCorner
        func cornerEvent(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: NSPoint(x: 30, y: root.bounds.maxY - 15), modifierFlags: [],
                                                 timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil,
                                                 eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        func assertLights(_ alpha: CGFloat, _ context: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            try await wait("window buttons at \(alpha): \(context)", file: file, line: line) {
                lights.allSatisfy { !$0.isHiddenOrHasHiddenAncestor && $0.layer?.opacity == Float(alpha) }
            }
        }
        let button = window.sidebar.sidebarButton
        func assertButton(_ alpha: CGFloat, _ context: String, line: UInt = #line) async throws {
            try await wait("sidebar button at \(alpha): \(context)", line: line) { button.alphaValue == alpha }
        }
        root.layoutSubtreeIfNeeded()

        // At rest the buttons keep their place but show nothing; the corner they sit in shows them.
        try await assertLights(0, "at rest")
        try await assertButton(0, "at rest")
        try await saveScreenshot("top-bar-at-rest")
        let cornerFrame = frame(corner)
        XCTAssertEqual(cornerFrame.minX, 0)
        XCTAssertEqual(cornerFrame.maxY, root.bounds.maxY, "the window's top-left corner")
        for light in lights { XCTAssertTrue(cornerFrame.contains(frame(light)), "the corner covers \(light)") }
        XCTAssertNil(corner.hitTest(NSPoint(x: 30, y: 20)), "clicks go on to the buttons")
        corner.mouseEntered(with: try cornerEvent(.mouseEntered))
        XCTAssertTrue(lights.allSatisfy { $0.layer?.animationKeys()?.isEmpty == false }, "they fade in")
        try await assertLights(1, "the pointer in the corner")
        try await assertButton(1, "the pointer in the corner")
        try await saveScreenshot("top-bar-pointer-in-corner")
        corner.mouseExited(with: try cornerEvent(.mouseExited))
        try await assertLights(0, "the pointer gone")
        try await assertButton(0, "the pointer gone")

        // With Reduce Motion they show at once.
        SidebarPeek.reduceMotionOverride = true
        corner.mouseEntered(with: try cornerEvent(.mouseEntered))
        XCTAssertTrue(lights.allSatisfy { $0.layer?.opacity == 1 && $0.layer?.animationKeys() == nil }, "a cut with Reduce Motion")
        corner.mouseExited(with: try cornerEvent(.mouseExited))
        XCTAssertTrue(lights.allSatisfy { $0.layer?.opacity == 0 && $0.layer?.animationKeys() == nil })
        SidebarPeek.reduceMotionOverride = false

        // The peek carries them, still out of sight until the pointer reaches their corner.
        try await hideSidebar()
        peek.show()
        try await wait("peek out") { self.peek.phase == .shown }
        root.layoutSubtreeIfNeeded()
        try await assertLights(0, "on the peek")
        for light in lights { XCTAssertTrue(frame(corner).contains(frame(light)), "the corner covers \(light) on the peek") }
        XCTAssertTrue(frame(corner).contains(frame(button)), "the corner covers the sidebar button on the peek")
        for light in lights { XCTAssertLessThanOrEqual(frame(light).maxX, frame(button).minX, "the button sits right of \(light)") }
        corner.mouseEntered(with: try cornerEvent(.mouseEntered))
        try await assertLights(1, "the pointer in the peek's corner")
        try await assertButton(1, "the pointer in the peek's corner")
        corner.mouseExited(with: try cornerEvent(.mouseExited))
        try await assertLights(0, "the pointer gone from the peek's corner")
        finishRunLoopTurn()
        window.splitController.toggleSidebar(nil)
        try await wait("docked") { !self.window.sidebarItem.isCollapsed }

        // Full screen shows them in its own title bar without the pointer.
        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        try await assertLights(1, "full screen")
        try await assertButton(0, "full screen")
        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
        try await assertLights(0, "back in a window")
    }

    /// The window buttons sat 10 pt above the toolbar's icons, which the person saw as a broken top row. Arc draws its
    /// own on the toolbar's line: centered 24 pt below the window's top and 20, 43 and 66 pt from its left (measured
    /// from a picture of Arc at 2x). They take clicks there. AppKit's own layouts of the title bar put them back at its
    /// usual place: after a resize they are on the line again by the time the window is drawn, and after a title
    /// change at once, since a page sets the title at any moment and a read between that and the next layout found
    /// the zoom button at AppKit's place.
    func testTheWindowButtonsSitOnTheToolbarsLineWhereArcsDo() throws {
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
        let sidebar = window.sidebar
        for button in [sidebar.sidebarButton, sidebar.backButton, sidebar.forwardButton, sidebar.reloadButton] {
            XCTAssertEqual(center(button).y, center(lights[0]).y, "\(button.identifier?.rawValue ?? "") shares their line")
        }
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

    /// The person's full screen pictures showed the sidebar button floating after an empty gap, where the window
    /// buttons sit in a window, and they asked for it left aligned. Full screen keeps the window buttons in macOS's
    /// own title bar, so there the sidebar button takes the sidebar's left edge, in line with the address field under
    /// it and still on the toolbar's line; it stays out of sight until the pointer reaches its corner (their earlier
    /// choice), and goes back beside the window buttons when the window leaves full screen.
    func testFullScreenPutsTheSidebarButtonAtTheSidebarsLeftEdge() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let sidebar = window.sidebar, button = sidebar.sidebarButton
        root.layoutSubtreeIfNeeded()
        let inWindow = frame(button), back = frame(sidebar.backButton)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map { try XCTUnwrap(nsWindow.standardWindowButton($0)) }
        for light in lights { XCTAssertLessThanOrEqual(frame(light).maxX, inWindow.minX, "in a window it sits right of \(light)") }

        window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        let inFullScreen = frame(button)
        XCTAssertEqual(inFullScreen.minX, frame(sidebar.addressField).minX, "it starts where the address field does")
        XCTAssertEqual(inFullScreen.midY, inWindow.midY, "on the same line")
        XCTAssertEqual(inFullScreen.size, inWindow.size)
        XCTAssertEqual(frame(sidebar.backButton), back, "Back stays where it was")
        XCTAssertEqual(button.alphaValue, 0, "out of sight at rest")
        let corner = peek.buttonCorner
        XCTAssertTrue(frame(corner).contains(inFullScreen), "the corner that shows it covers it")
        corner.mouseEntered(with: try pointer(.mouseEntered))
        try await wait("the sidebar button shows with the pointer in its corner") { button.alphaValue == 1 }
        corner.mouseExited(with: try pointer(.mouseExited))
        try await wait("and goes with it") { button.alphaValue == 0 }

        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(button), inWindow, "back beside the window buttons in a window")
    }

    func testThePeekFollowsTheSpacesSidebarWidth() async throws {
        try await hideSidebar()
        for width in [180.0, 260, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            peek.show()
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
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            peek.show()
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
