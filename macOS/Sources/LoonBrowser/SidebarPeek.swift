// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The hidden sidebar's peek: resting the pointer on the window's left edge, or dragging a tab there, slides the
/// whole sidebar in as a floating panel over the page, and it slides away once the pointer has left it and nothing
/// holds it. The page is never resized: the panel is a window overlay, and the sidebar's own content moves into it,
/// staying there while the sidebar is hidden, and back once it docks, so the same address field, list and bottom strip
/// serve the docked sidebar and the peek.
///
/// A full screen page covers the docked sidebar, in Loon's window (`FullScreenCover`) or in one of WebKit's own. While it
/// does, the edge and the peek are over it there, whether the sidebar under it is docked or hidden.
@MainActor
final class SidebarPeek: NSObject {
    /// How much of the window's left edge wakes the peek.
    static let edgeWidth: CGFloat = 16
    /// How long the pointer rests on the edge before the peek comes out.
    static let dwell: TimeInterval = 0.05
    /// A pointer that goes this far sideways within `dwell`, 120 pt a second, is still crossing the edge on the way to
    /// something else, which shows nothing.
    static let crossingDistance: CGFloat = 6
    static let slideDuration: TimeInterval = 0.1
    /// How long after the pointer leaves the peek it slides back, so a short trip off it keeps it.
    static let leaveDelay: TimeInterval = 0.4
    /// The panel's distance from the window's top, left and bottom edges, as Arc floats its sidebar.
    static let inset: CGFloat = 5
    static let cornerRadius: CGFloat = 12
    /// Arc's hairline around the floating sidebar.
    static let borderWidth: CGFloat = 1
    static let borderColor = NSColor.white.withAlphaComponent(0.3)

    enum Phase: Equatable { case hidden, showing, shown, hiding }

    private unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    let edge = PeekEdgeView()
    let hover = PeekHoverView()
    let buttonCorner = WindowButtonCornerView()
    private(set) var phase = Phase.hidden
    /// Whether the pointer is over the peek (the panel and the margin between it and the window's edge).
    private(set) var pointerInside = false
    /// Reads where the pointer is in the edge's window: Loon's, or that of a page in full screen.
    var pointerLocation: () -> NSPoint = { .zero }
    /// Where the pointer was when the sidebar hid, until it has left the edge and gone from there.
    private var pointerWhenHidden: NSPoint?
    /// How far the pointer goes from there before the edge answers it: a hand drifts after a click.
    static let driftRadius: CGFloat = 24
    private var dwellTimer: Timer?
    private var driftTimer: Timer?
    private var leaveTimer: Timer?
    private var slideTimer: Timer?
    private var hoverWidth: NSLayoutConstraint!
    /// Menus being tracked anywhere in the app: a menu opened from the peek keeps it while it is open.
    private var trackingMenus = 0
    /// Reads which mouse buttons are down; a drag holds the peek while its button is down.
    var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
    /// Tests set this to choose Reduce Motion without the system setting.
    static var reduceMotionOverride: Bool?

    var isShown: Bool { phase == .showing || phase == .shown }
    private var isOverFullScreenPage = false
    /// Whether the window the peek comes out in shows no docked sidebar.
    var isSidebarAway: Bool { browser.sidebarItem.isCollapsed || isOverFullScreenPage }

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        edge.peek = self
        hover.peek = self
        hover.resizeEdge.peek = self
        buttonCorner.peek = self
        pointerLocation = { [edge] in edge.window?.mouseLocationOutsideOfEventStream ?? .zero }
        buttonPlacement.placeBeforeDrawing = { [weak self] in self?.buttonCorner.needsLayout = true }
        NotificationCenter.default.addObserver(self, selector: #selector(menuBeganTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEndedTracking), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    // MARK: Installing

    /// Puts the edge and the (hidden) peek in the window, over the page area. Called once the window has content.
    func install() {
        guard let host = browser.window?.contentView, edge.superview == nil else { return }
        for view in [edge, hover] { view.translatesAutoresizingMaskIntoConstraints = false }
        host.addSubview(buttonCorner)
        hoverWidth = hover.widthAnchor.constraint(equalToConstant: hoverAreaWidth)
        NSLayoutConstraint.activate([
            hoverWidth,
            edge.widthAnchor.constraint(equalToConstant: Self.edgeWidth),
        ])
        hover.isHidden = true
        place(in: host)
        sidebarVisibilityChanged()
    }

    /// Puts the edge and the peek over everything in `host`.
    private func place(in host: NSView) {
        for view in [hover, edge] {
            view.removeFromSuperview()
            host.addSubview(view)
        }
        NSLayoutConstraint.activate([
            edge.topAnchor.constraint(equalTo: host.topAnchor),
            edge.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            hover.topAnchor.constraint(equalTo: host.topAnchor),
            hover.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            hover.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        ])
    }

    /// Moves the edge and the peek over a page now in full screen, and back to Loon's own window as it leaves.
    func followFullScreenPage() {
        var page = browser.fullScreenPage
        // WebKit's window is not up until the page is all the way in.
        if let webView = page as? PageWebView, webView.fullscreenState != .inFullscreen { page = nil }
        guard let host = (page?.window ?? browser.window)?.contentView, edge.superview != nil,
              edge.superview !== host || isOverFullScreenPage != (page != nil) else { return }
        // Behind the page, an open Library would keep the edge from answering.
        if page != nil { browser.closeLibrary() }
        dock()
        isOverFullScreenPage = page != nil
        if edge.superview !== host {
            // The content goes to the other window on its next peek, not with the page's own switch.
            browser.sidebar.takeContentBack()
            place(in: host)
        }
        pointerWhenHidden = nil
        edge.isHidden = !isSidebarAway
        updateWindowButtons()
    }

    /// The panel's width: the sidebar's width as this window shows it, a dragged one before it is saved, or the Library's.
    var panelWidth: CGFloat {
        guard !showsLibrary, let dragged = browser.sidebar.editing.pendingWidth else { return browser.shownColumnWidth }
        return CGFloat(browser.shownSidebarWidth(dragged))
    }

    /// The Library has a width of its own, which nothing drags.
    private var showsLibrary: Bool { browser.shelf?.isDrawn == true }

    /// Follows the sidebar's width (a new width, a narrower window) while the peek is out.
    func updateWidth() {
        hover.resizeEdge.isHidden = showsLibrary
        guard let hoverWidth else { return }
        let width = hoverAreaWidth
        if hoverWidth.constant != width { hoverWidth.constant = width }
    }

    /// Gets the peek that is out as wide as the Library that has just taken the tabs' place in it.
    func widen() {
        hover.resizeEdge.isHidden = showsLibrary
        guard browser.window?.isVisible == true, !reduceMotion, let hoverWidth else { return updateWidth() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hoverWidth.animator().constant = hoverAreaWidth
        }
    }

    /// The margin left of the panel, the panel and the part of its resize edge beyond it.
    private var hoverAreaWidth: CGFloat { Self.inset + panelWidth + SidebarResizeArea.beyond }

    /// The person drags the panel's right edge: the panel follows within the docked sidebar's limits, and the width is
    /// saved as a move of the docked sidebar's divider is.
    func edgeDragged(toWidth width: CGFloat) {
        guard isShown, !showsLibrary else { return }
        browser.sidebar.widthDragged(browser.shownSidebarWidth(Double(width.rounded())))
        updateWidth()
    }

    /// Saved at once: a sidebar docked before the pause ends opens at the saved width.
    func edgeDragEnded() { browser.sidebar.fireWidthTimer() }

    /// The edge listens only while the sidebar is hidden and the peek is in.
    func sidebarVisibilityChanged() {
        let hidden = isSidebarAway
        pointerWhenHidden = hidden ? pointerLocation() : nil
        edge.isHidden = !hidden || isShown
        if !hidden { dock() }
        // The pointer may have touched the edge with no peek after it to bring the content back.
        if phase == .hidden, !browser.sidebarItem.isCollapsed { browser.sidebar.takeContentBack() }
        updateWindowButtons()
    }

    /// Whether a point in `window` falls on the peek or its resize edge while it is out.
    func contains(windowPoint point: NSPoint, of window: NSWindow?) -> Bool {
        guard isShown, window === hover.window else { return false }
        return ([hover.panel, hover.resizeEdge] as [NSView]).contains { !$0.isHidden && $0.bounds.contains($0.convert(point, from: nil)) }
    }

    /// Set from the moment the window starts into full screen until it is there, before its style says so: from
    /// then on the title bar is macOS's to lay out.
    var isEnteringFullScreen = false { didSet { if isEnteringFullScreen != oldValue { updateWindowButtons() } } }

    private let buttonPlacement = WindowButtonPlacement()

    private var windowButtons: [NSButton] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { browser.window?.standardWindowButton($0) }
    }

    /// Slides the panel, and the window buttons with it while they are on it: they belong to the title bar, over the panel.
    private func slide(in entering: Bool) {
        var views: [NSView] = [hover.panel]
        if buttonPlacement.inset == Self.inset { views.append(contentsOf: windowButtons as [NSView]) }
        for view in views {
            PeekPanelView.animate(view, in: entering, distance: Self.inset + panelWidth, duration: Self.slideDuration, fade: reduceMotion)
        }
    }

    /// Puts the window buttons back on their line after AppKit moved them.
    func placeWindowButtons() { buttonPlacement.place() }

    /// The window buttons live in the sidebar, on its top row's line: while it is hidden they show only on the peek,
    /// which floats `inset` in from the window's corner, so they move in by the same inset and keep clear of its
    /// rounded corner. Full screen keeps them in its own title bar, away from the page.
    func updateWindowButtons() {
        guard let window = browser.window else { return }
        let isPeekHere = isShown && (!isOverFullScreenPage || hover.window === window)
        let hidden = browser.sidebarItem.isCollapsed && !isPeekHere && !window.styleMask.contains(.fullScreen)
        let inPeek = browser.sidebarItem.isCollapsed && isPeekHere && !window.styleMask.contains(.fullScreen)
        let fullScreen = window.styleMask.contains(.fullScreen) || isEnteringFullScreen || browser.pageArea?.isFullScreen == true
        let buttons = windowButtons
        // Showing a button lays its row out again, which puts the others back at their usual places, so every
        // button changes visibility before any moves.
        for button in buttons where button.isHidden != hidden { button.isHidden = hidden }
        // Both slides, the peek's and the docked sidebar's, move the buttons by their layers.
        for button in buttons { button.wantsLayer = true }
        let inset: CGFloat? = fullScreen ? nil : inPeek ? Self.inset : 0
        buttonPlacement.place(in: window, inset: inset)
    }

    // MARK: The pointer

    func pointerEnteredEdge(at point: NSPoint) {
        guard canPeek, !isShown else { return }
        if let was = pointerWhenHidden, hypot(point.x - was.x, point.y - was.y) <= Self.driftRadius { return }
        waitForRest()
        // Moving the content takes longer than a frame, so it happens while the pointer rests, not between the rest and
        // the slide. A docked sidebar in Loon's window, under a page in full screen, keeps its content until the peek.
        if browser.sidebarItem.isCollapsed { browser.sidebar.lendContent(to: hover.panel.contentHost) }
    }

    func pointerExitedEdge() {
        forgetPointerWhenHidden()
        dwellTimer?.invalidate()
        dwellTimer = nil
    }

    /// The edge reaches under the place of the sidebar button, so a hand's drift after a click there can leave the edge
    /// and come back. Nothing reports the pointer beside the edge: it is looked up until it has gone further.
    private func forgetPointerWhenHidden() {
        driftTimer?.invalidate()
        driftTimer = nil
        guard let was = pointerWhenHidden else { return }
        let point = pointerLocation()
        guard hypot(point.x - was.x, point.y - was.y) <= Self.driftRadius else { return pointerWhenHidden = nil }
        driftTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.forgetPointerWhenHidden() }
        }
    }

    private func waitForRest() {
        let start = pointerLocation().x
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwell, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dwellEnded(from: start) }
        }
    }

    private func dwellEnded(from start: CGFloat) {
        dwellTimer = nil
        let point = pointerLocation()
        // A busy app can get here before it hears that the pointer has left.
        guard edge.isMousePoint(edge.convert(point, from: nil), in: edge.bounds) else { return }
        guard abs(point.x - start) < Self.crossingDistance else { return waitForRest() }
        show()
    }

    /// A tab dragged to the edge brings the peek out at once, so it can be dropped into the list.
    func dragReachedEdge() {
        guard canPeek else { return }
        show()
    }

    func pointerEnteredPeek() {
        pointerInside = true
        if phase == .hiding { show() }
        scheduleLeave()
    }

    func pointerExitedPeek() {
        pointerInside = false
        scheduleLeave()
    }

    private var canPeek: Bool {
        isSidebarAway && browser.window != nil && browser.commandBar?.isOpen != true && browser.shelf?.isOpen != true
    }

    // MARK: What keeps the peek out

    /// Why the peek stays out with the pointer away from it, if anything does: the keyboard ring, a menu, a rename, the address field
    /// being edited, a drag, the launcher, the File Library, a popover or a sheet.
    var holds: [String] {
        var reasons: [String] = []
        let sidebar = browser.sidebar
        if sidebar.ring != nil { reasons.append("keyboard") }
        if trackingMenus > 0 { reasons.append("menu") }
        if sidebar.renamingNodeID != nil || sidebar.spaceHeading.isRenaming { reasons.append("rename") }
        if sidebar.addressField.isEditing { reasons.append("address") }
        if pressedMouseButtons() != 0 { reasons.append("drag") }
        if browser.sidebarSlide.isOpening { reasons.append("docking") }
        if browser.commandBar?.isOpen == true { reasons.append("launcher") }
        if browser.shelf?.isOpen == true { reasons.append("library") }
        if let window = hover.window {
            // In full screen macOS keeps the title bar in a child window too, as wide as the window and mostly unseen.
            if window.childWindows?.contains(where: { $0.frame.width < window.frame.width }) == true { reasons.append("popover") }
            if window.attachedSheet != nil { reasons.append("sheet") }
        }
        return reasons
    }

    private func scheduleLeave() {
        guard isShown else { return }
        leaveTimer?.invalidate()
        leaveTimer = Timer.scheduledTimer(withTimeInterval: Self.leaveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.leaveTimerFired() }
        }
    }

    /// Asks again after every leave delay while the peek is out, so it slides away at most that long after a hold ends.
    /// AppKit reports no exit for a pointer that crosses the peek's side between two of its readings, or that leaves with
    /// the window out of sight, and no return for one that left while the peek's edge was dragged, so the pointer is looked up.
    func leaveTimerFired() {
        guard isShown else { return }
        let isOn = hover.isMousePoint(hover.convert(pointerLocation(), from: nil), in: hover.bounds)
        if !isOn, !pointerInside, holds.isEmpty { return hide() }
        pointerInside = isOn
        scheduleLeave()
    }

    @objc private func menuBeganTracking(_ notification: Notification) { trackingMenus += 1 }
    @objc private func menuEndedTracking(_ notification: Notification) { trackingMenus = max(0, trackingMenus - 1) }

    // MARK: Showing and hiding

    var reduceMotion: Bool {
        Self.reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Slides the peek in (fades it with Reduce Motion), or turns back one sliding away.
    func show() {
        guard isSidebarAway, browser.window != nil else { return }
        dwellTimer?.invalidate()
        dwellTimer = nil
        if edge.superview == nil { install() }
        switch phase {
        case .showing, .shown: return
        case .hiding:
            slideTimer?.invalidate()
            // A closed Library was leaving with the peek; the tabs come back in it.
            browser.shelf?.finishLeaving()
            updateWidth()
        case .hidden:
            updateWidth()
            browser.sidebar.lendContent(to: hover.panel.contentHost)
            hover.isHidden = false
            // A newly shown peek appears under the pointer resting at the edge, so it starts as inside; AppKit
            // sends an exit as soon as the pointer moves anywhere else.
            pointerInside = true
        }
        phase = .showing
        edge.isHidden = true
        updateWindowButtons()
        hover.superview?.layoutSubtreeIfNeeded()
        slide(in: true)
        slideTimer?.invalidate()
        slideTimer = Timer.scheduledTimer(withTimeInterval: Self.slideDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .showing else { return }
                self.phase = .shown
            }
        }
        scheduleLeave()
    }

    /// Brings the peek out for a command rather than the pointer (⌘L, Focus Sidebar, a menu item that opens
    /// something on the sidebar): the pointer is somewhere else, and AppKit reports no exit from a view the pointer
    /// never entered, so it counts as outside from the start and the peek slides away once nothing holds it.
    func reveal() {
        // A slide still on its way out has not collapsed the column yet, and one docking a peek would take the
        // keyboard from what this command opens when it ends.
        if !browser.sidebarSlide.isDocked || browser.sidebarItem.isCollapsed { browser.sidebarSlide.finish() }
        guard isSidebarAway, !isShown else { return }
        show()
        pointerExitedPeek()
    }

    /// Slides the peek back out of sight.
    func hide() {
        guard isShown else { return }
        leaveTimer?.invalidate()
        leaveTimer = nil
        phase = .hiding
        slide(in: false)
        slideTimer?.invalidate()
        slideTimer = Timer.scheduledTimer(withTimeInterval: Self.slideDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .hiding else { return }
                self.finish()
            }
        }
    }

    /// Puts the peek away at once: the sidebar's column opened under it (⌘S, the sidebar button, View > Show Sidebar)
    /// and takes its content in place, or the window is going.
    func dock() {
        guard phase != .hidden else { return }
        finish()
    }

    private func finish() {
        for timer in [dwellTimer, leaveTimer, slideTimer] { timer?.invalidate() }
        dwellTimer = nil; leaveTimer = nil; slideTimer = nil
        phase = .hidden
        pointerInside = false
        // Read before the panel hides, which would take the keyboard from a view inside it.
        let keyboardInSidebar = hasKeyboard
        PeekPanelView.stopAnimating(hover.panel)
        for button in windowButtons { PeekPanelView.stopAnimating(button) }
        // The Library was the peek's: the column, hidden or just opened, shows the tabs.
        browser.closeLibrary()
        browser.shelf?.finishLeaving()
        // The recent files list sits on the sidebar's content, which goes out of sight.
        if isSidebarAway { browser.recentFiles?.hide() }
        hover.isHidden = true
        // A hidden sidebar's content stays in the peek for the next one: moving it rebuilds the layout of every view in
        // it, two frames each way.
        if !browser.sidebarItem.isCollapsed { browser.sidebar.takeContentBack() }
        edge.isHidden = !isSidebarAway
        updateWindowButtons()
        // A row clicked in the peek left the keyboard on the list, which is now out of sight in the hidden column:
        // the page it chose takes the keyboard instead. When the column opened, whoever opened it says where the
        // keyboard goes.
        if keyboardInSidebar, isSidebarAway { browser.focusShownPage() }
    }

    /// Whether the keyboard is on one of the sidebar's controls, a text field being edited included.
    var hasKeyboard: Bool {
        guard browser.sidebar.isViewLoaded, let responder = browser.sidebar.contentView.window?.firstResponder else { return false }
        // A field being edited hands the keyboard to the window's shared field editor, whose delegate is the field.
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        guard let view = owner as? NSView else { return false }
        return view.isDescendant(of: browser.sidebar.contentView) || browser.sidebar.library.map(view.isDescendant(of:)) == true
    }
}

/// The window's leftmost points while the sidebar is hidden. Resting the pointer there, or dragging a tab onto it, brings
/// the peek out. The page beneath keeps its clicks.
@MainActor
final class PeekEdgeView: NSView {
    weak var peek: SidebarPeek?

    override init(frame: NSRect) {
        super.init(frame: frame)
        trackPointer([.mouseEnteredAndExited, .activeInKeyWindow])
        identifier = NSUserInterfaceItemIdentifier("sidebar.peek.edge")
        setAccessibilityElement(false)
        registerForDraggedTypes([.loonNode])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // AppKit finds tracking areas and drop places without it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredEdge(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedEdge() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        peek?.dragReachedEdge()
        return []
    }
}

/// The peek's area: the floating panel, its resize edge and the margin between it and the window's left edge. It tracks
/// the pointer over all of it; clicks in the margin go on to the page area beneath.
@MainActor
final class PeekHoverView: NSView {
    weak var peek: SidebarPeek?
    let panel = PeekPanelView()
    let resizeEdge = PeekResizeEdgeView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar.peek")
        for view in [panel, resizeEdge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset = SidebarPeek.inset
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarResizeArea.beyond),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            resizeEdge.topAnchor.constraint(equalTo: panel.topAnchor),
            resizeEdge.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeEdge.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            resizeEdge.widthAnchor.constraint(equalToConstant: SidebarResizeArea.width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === resizeEdge { return SidebarResizeArea.scroller(of: panel, at: point, in: superview) ?? hit }
        return hit === self ? nil : hit
    }

    // Added again each time the peek is shown, unlike `trackPointer`'s area: `.assumeInside` holds only for a new
    // area, and the peek appears under the pointer, so its first move out must count as leaving.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .assumeInside],
                                       owner: self, userInfo: nil))
    }

    // The peek tracks the pointer from the moment it shows. AppKit alone would start only with the window's next drawing.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredPeek() }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedPeek() }
}

/// Where a press drags the sidebar's width, docked and floating: over its right edge, from the rows' plates to as far
/// beyond as the page card beside a docked sidebar starts, so rows and page keep their clicks.
@MainActor
enum SidebarResizeArea {
    static let inside = Theme.sidebarInset
    static let beyond = PageAreaController.sidebarGap
    static let width = inside + beyond

    /// The scroll bar of `sidebar` at a point given in `space`'s coordinates. It lies in this area and keeps its presses
    /// while it shows; AppKit answers none for one that has faded out.
    static func scroller(of sidebar: NSView, at point: NSPoint, in space: NSView?) -> NSScroller? {
        guard let parent = sidebar.superview else { return nil }
        return sidebar.hitTest(parent.convert(point, from: space)) as? NSScroller
    }
}

/// The strip over the panel's right edge that drags the sidebar's width.
@MainActor
final class PeekResizeEdgeView: NSView {
    weak var peek: SidebarPeek?
    /// Where the button went down and how wide the panel was then, so taking hold beside the edge moves nothing.
    private var start = (x: CGFloat(0), width: CGFloat(0))

    // Its top lies in the title bar, where AppKit would move the window.
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        start = (event.locationInWindow.x, peek?.panelWidth ?? 0)
    }

    override func mouseDragged(with event: NSEvent) {
        peek?.edgeDragged(toWidth: start.width + event.locationInWindow.x - start.x)
    }

    override func mouseUp(with event: NSEvent) { peek?.edgeDragEnded() }
}

/// An empty view whose layout puts the window buttons back on their line before the window is drawn, whenever AppKit
/// moved them (`WindowButtonPlacement`).
@MainActor
final class WindowButtonCornerView: NSView {
    weak var peek: SidebarPeek?

    override func layout() {
        super.layout()
        peek?.placeWindowButtons()
    }
}

/// The peek's hairline border; clicks go through it.
@MainActor
final class PeekBorderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The floating panel: 12 pt corners, a 1 pt white 30 % hairline, the sidebar's material (system glass on macOS 26 and later, the sidebar
/// material before), and a soft shadow on the page. The sidebar's own background, inside the content, paints the
/// chosen glass tint, or its solid color under Reduce Transparency or Increase Contrast.
@MainActor
final class PeekPanelView: NSView {
    /// Where the sidebar's content goes.
    let contentHost = NSView()
    private let material: NSView
    /// Above the material and the sidebar's content, which would cover a border drawn on the panel itself.
    let border = PeekBorderView()

    override init(frame: NSRect) {
        let radius = SidebarPeek.cornerRadius
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            glass.contentView = contentHost
            material = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .sidebar
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.masksToBounds = true
            contentHost.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(contentHost)
            NSLayoutConstraint.activate([
                contentHost.topAnchor.constraint(equalTo: effect.topAnchor),
                contentHost.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                contentHost.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                contentHost.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            material = effect
        }
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar.peek.panel")
        wantsLayer = true
        layer?.cornerRadius = radius
        contentHost.wantsLayer = true
        border.wantsLayer = true
        border.layer?.cornerRadius = radius
        border.layer?.borderWidth = SidebarPeek.borderWidth
        border.layer?.borderColor = SidebarPeek.borderColor.cgColor
        contentHost.layer?.cornerRadius = radius
        contentHost.layer?.masksToBounds = true
        shadow = Theme.cardShadow(alpha: 0.25, blur: 24, y: 0)
        material.translatesAutoresizingMaskIntoConstraints = false
        addSubview(material)
        border.translatesAutoresizingMaskIntoConstraints = false
        addSubview(border)
        for view in [material, border] {
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        // The shadow follows the panel's rounded outline rather than the translucent material's alpha, which
        // would leave it faint behind clear glass.
        castShadowFromOutline(cornerRadius: SidebarPeek.cornerRadius)
    }

    private static let animationKey = "sidebar.peek.slide"

    /// Slides `view` in from beyond the window's left edge, or back out, by `distance`, easing out; with
    /// `fade` it fades in place instead. The frame never moves, so the end state holds without the animation.
    static func animate(_ view: NSView, in entering: Bool, distance: CGFloat, duration: TimeInterval, fade: Bool) {
        guard let layer = view.layer else { return }
        let animation: CABasicAnimation
        if fade {
            animation = CABasicAnimation(keyPath: "opacity")
            let current = layer.presentation()?.opacity ?? (entering ? 0 : 1)
            animation.fromValue = layer.animation(forKey: animationKey) == nil ? (entering ? 0 : 1) : current
            animation.toValue = entering ? 1 : 0
        } else {
            animation = CABasicAnimation(keyPath: "transform.translation.x")
            let current = (layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0
            animation.fromValue = layer.animation(forKey: animationKey) == nil ? (entering ? -distance : 0) : current
            animation.toValue = entering ? 0 : -distance
        }
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // Leaving holds its end until the peek is taken down, so it does not flash back in for a frame.
        animation.fillMode = .both
        animation.isRemovedOnCompletion = entering
        layer.add(animation, forKey: animationKey)
    }

    static func stopAnimating(_ view: NSView) {
        view.layer?.removeAnimation(forKey: animationKey)
    }
}
