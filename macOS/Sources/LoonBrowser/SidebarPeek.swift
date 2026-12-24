// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The hidden sidebar's peek: resting the pointer on the window's left edge, or dragging a tab there, slides the
/// whole sidebar in as a floating panel over the page, and it slides away once the pointer has left it and nothing
/// holds it. The page is never resized: the panel is a window overlay, and the sidebar's own content moves into it
/// and back, so the same address field, list and bottom strip serve the docked sidebar and the peek.
///
/// A full screen page on WebKit fills a window of WebKit's own, where neither sidebar is. While it does, the edge and the
/// peek are in that window, whether the sidebar in Loon's is docked or hidden.
@MainActor
final class SidebarPeek: NSObject {
    /// How much of the window's left edge wakes the peek.
    static let edgeWidth: CGFloat = 6
    /// How long the pointer rests on the edge before the peek comes out, so crossing the edge on the way to
    /// something else shows nothing.
    static let dwell: TimeInterval = 0.15
    static let slideDuration: TimeInterval = 0.2
    /// How long after the pointer leaves the peek it slides back, so a short trip off it keeps it.
    static let leaveDelay: TimeInterval = 0.4
    /// The panel's distance from the window's top, left and bottom edges, as Arc floats its sidebar.
    static let inset: CGFloat = 5
    static let cornerRadius: CGFloat = 12
    /// Arc's hairline around the floating sidebar.
    static let borderWidth: CGFloat = 1
    static let borderColor = NSColor.white.withAlphaComponent(0.3)
    /// The window's top-left corner that shows the window buttons and the sidebar button beside them while the pointer
    /// is in it: their row, on the docked sidebar and on the peek, where it sits `inset` further in.
    static let buttonCornerSize = NSSize(width: SidebarViewController.sidebarButtonFrame.maxX + inset + 2,
                                         height: SidebarViewController.sidebarButtonFrame.maxY + inset)
    static let buttonFadeDuration: TimeInterval = 0.15

    enum Phase: Equatable { case hidden, showing, shown, hiding }

    private unowned let browser: BrowserWindowController
    let edge = PeekEdgeView()
    let hover = PeekHoverView()
    let buttonCorner = WindowButtonCornerView()
    /// Stands where the docked sidebar's button does while the sidebar is hidden, so showing it takes one click and
    /// nothing has to come out first.
    let showButton = ShowSidebarButton()
    private var showButtonLeading: NSLayoutConstraint!
    private var edgeTop: NSLayoutConstraint!
    /// Whether the pointer is in `buttonCorner`, which shows the window buttons.
    private(set) var pointerInButtonCorner = false
    /// Whether the window buttons were last left shown, so only a change fades them.
    private var buttonsRevealed: Bool?
    /// What the sidebar buttons last faded to; their own alphaValue lags behind while they fade.
    private var sidebarButtonAlpha: CGFloat = 0
    private(set) var phase = Phase.hidden
    /// Whether the pointer is over the peek (the panel and the margin between it and the window's edge).
    private(set) var pointerInside = false
    /// Reads where the pointer is in the window.
    var pointerLocation: () -> NSPoint = { .zero }
    /// Where the pointer was when the sidebar hid, until it leaves the edge.
    private var pointerWhenHidden: NSPoint?
    /// How far the pointer goes from there before the edge answers it: a hand drifts after a click.
    static let driftRadius: CGFloat = 24
    private var dwellTimer: Timer?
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
        buttonCorner.peek = self
        pointerLocation = { [weak browser] in browser?.window?.mouseLocationOutsideOfEventStream ?? .zero }
        showButton.target = browser.splitController
        showButton.action = #selector(NSSplitViewController.toggleSidebar(_:))
        buttonPlacement.placeBeforeDrawing = { [weak self] in self?.buttonCorner.needsLayout = true }
        NotificationCenter.default.addObserver(self, selector: #selector(menuBeganTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEndedTracking), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    // MARK: Installing

    /// Puts the edge and the (hidden) peek in the window, over the page area. Called once the window has content.
    func install() {
        guard let host = browser.window?.contentView, edge.superview == nil else { return }
        for view in [edge, hover, buttonCorner] { view.translatesAutoresizingMaskIntoConstraints = false }
        host.addSubview(buttonCorner, positioned: .above, relativeTo: nil)
        // Among the split view's own views, under the launcher and the File Library, which cover the whole window there.
        let split = browser.splitController.splitView
        split.addSubview(showButton, positioned: .above, relativeTo: nil)
        showButtonLeading = showButton.leadingAnchor.constraint(equalTo: split.leadingAnchor, constant: browser.sidebar.sidebarButtonMinX)
        hoverWidth = hover.widthAnchor.constraint(equalToConstant: Self.inset + panelWidth)
        NSLayoutConstraint.activate([
            hoverWidth,
            edge.widthAnchor.constraint(equalToConstant: Self.edgeWidth),
            showButtonLeading,
            showButton.topAnchor.constraint(equalTo: split.topAnchor, constant: SidebarViewController.sidebarButtonFrame.minY),
            buttonCorner.topAnchor.constraint(equalTo: host.topAnchor),
            buttonCorner.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            buttonCorner.widthAnchor.constraint(equalToConstant: Self.buttonCornerSize.width),
            buttonCorner.heightAnchor.constraint(equalToConstant: Self.buttonCornerSize.height),
        ])
        hover.isHidden = true
        place(in: host)
        sidebarVisibilityChanged()
    }

    /// Puts the edge and the peek over everything in `host` but the button corner.
    private func place(in host: NSView) {
        for view in [hover, edge] {
            view.removeFromSuperview()
            if buttonCorner.superview === host {
                host.addSubview(view, positioned: .below, relativeTo: buttonCorner)
            } else {
                host.addSubview(view)
            }
        }
        // The last window's went with the views.
        edgeTop = edge.topAnchor.constraint(equalTo: host.topAnchor)
        NSLayoutConstraint.activate([
            edgeTop,
            edge.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            hover.topAnchor.constraint(equalTo: host.topAnchor),
            hover.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            hover.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        ])
    }

    /// Moves the edge and the peek to the window of a page now in full screen, and back to Loon's as it leaves.
    func followFullScreenPage() {
        let page = browser.fullScreenPage as? PageWebView
        let video = page?.fullscreenState == .inFullscreen ? page?.window : nil
        guard let host = (video ?? browser.window)?.contentView, edge.superview != nil, edge.superview !== host else { return }
        dock()
        isOverFullScreenPage = video != nil
        place(in: host)
        pointerWhenHidden = nil
        edge.isHidden = !isSidebarAway
        updateWindowButtons()
    }

    /// The panel's width: the space's sidebar width as this window shows it.
    var panelWidth: CGFloat {
        CGFloat(browser.shownSidebarWidth(browser.space.settings.sidebarWidth))
    }

    /// Follows the space's sidebar width (a space switch, a narrower window) while the peek is out.
    func updateWidth() {
        guard let hoverWidth else { return }
        let width = Self.inset + panelWidth
        if hoverWidth.constant != width { hoverWidth.constant = width }
    }

    /// The edge listens only while the sidebar is hidden and the peek is in.
    func sidebarVisibilityChanged() {
        let hidden = isSidebarAway
        pointerWhenHidden = hidden ? pointerLocation() : nil
        edge.isHidden = !hidden || isShown
        if !hidden { dock() }
        updateWindowButtons()
    }

    /// Whether a point in `window` falls on the peek while it is out.
    func contains(windowPoint point: NSPoint, of window: NSWindow?) -> Bool {
        guard isShown, window === hover.window else { return false }
        let panel = hover.panel
        return panel.bounds.contains(panel.convert(point, from: nil))
    }

    /// Set from the moment the window starts into full screen until it is there, before its style says so: from
    /// then on the title bar is macOS's to lay out.
    var isEnteringFullScreen = false { didSet { if isEnteringFullScreen != oldValue { updateWindowButtons() } } }

    private let buttonPlacement = WindowButtonPlacement()

    /// Puts the window buttons back on their line after AppKit moved them.
    func placeWindowButtons() { buttonPlacement.place() }

    /// The window buttons live in the sidebar, on its top row's line: while it is hidden they show only on the peek,
    /// which floats `inset` in from the window's corner, so they move in by the same inset and keep clear of its
    /// rounded corner. Full screen keeps them in its own title bar, away from the page. Out of full screen they stay
    /// out of sight until the pointer reaches their corner, and fade in and out as it comes and goes (a cut with
    /// Reduce Motion).
    func updateWindowButtons() {
        guard let window = browser.window else { return }
        let isPeekHere = isShown && !isOverFullScreenPage
        let hidden = browser.sidebarItem.isCollapsed && !isPeekHere && !window.styleMask.contains(.fullScreen)
        let inPeek = browser.sidebarItem.isCollapsed && isPeekHere && !window.styleMask.contains(.fullScreen)
        let fullScreen = window.styleMask.contains(.fullScreen) || isEnteringFullScreen || browser.pageArea?.isFullScreen == true
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        // Showing a button lays its row out again, which puts the others back at their usual places, so every
        // button changes visibility before any moves.
        for button in buttons where button.isHidden != hidden { button.isHidden = hidden }
        let inset: CGFloat? = fullScreen ? nil : inPeek ? Self.inset : 0
        let changesOwner = (buttonPlacement.inset == nil) != (inset == nil)
        buttonPlacement.place(in: window, inset: inset)
        // Full screen shows them whole in its own title bar, which macOS reveals at the screen's top.
        let revealed = pointerInButtonCorner || browser.pageArea?.isFullScreen == true
        let opacity: Float = revealed ? 1 : 0
        // Back from full screen the buttons have just moved from macOS's place to the sidebar's line: a fade would
        // show them there on their way out.
        let fades = buttonsRevealed != nil && buttonsRevealed != revealed && !reduceMotion && !changesOwner
        buttonsRevealed = revealed
        // Out of sight through each button's layer, never its alphaValue: AppKit takes a close or zoom button at
        // alphaValue 0 for none, and then ⌘W and Zoom do nothing. AppKit can replace the buttons (a style change),
        // so each is set every time, not only on a change.
        for button in buttons {
            button.wantsLayer = true
            guard let layer = button.layer, layer.opacity != opacity else { continue }
            if fades {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
                fade.toValue = opacity
                fade.duration = Self.buttonFadeDuration
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(fade, forKey: "window.buttons.fade")
            } else {
                layer.removeAnimation(forKey: "window.buttons.fade")
            }
            layer.opacity = opacity
        }
        // The sidebar button goes with them, except that full screen's title bar has no part in it. While neither the
        // docked sidebar nor the peek is there to hold it, `showButton` takes its place, except over a split, whose
        // first card has its own buttons in that corner.
        let split = browser.pageArea?.isSplit == true
        showButton.isHidden = !browser.sidebarItem.isCollapsed || phase != .hidden || split
        // A pointer on its way to the button must not bring the peek out first, so the edge listens below its corner.
        edgeTop?.constant = split ? 0 : Self.buttonCornerSize.height
        if let showButtonLeading, showButtonLeading.constant != browser.sidebar.sidebarButtonMinX {
            showButtonLeading.constant = browser.sidebar.sidebarButtonMinX
        }
        let sidebarButtons = [browser.sidebar.sidebarButton, showButton], alpha: CGFloat = pointerInButtonCorner ? 1 : 0
        if sidebarButtonAlpha != alpha {
            sidebarButtonAlpha = alpha
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : Self.buttonFadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for button in sidebarButtons { button.animator().alphaValue = alpha }
            }
        }
    }

    // MARK: The pointer

    func pointerEnteredEdge(at point: NSPoint) {
        guard canPeek, !isShown else { return }
        if let was = pointerWhenHidden, hypot(point.x - was.x, point.y - was.y) <= Self.driftRadius { return }
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwell, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dwellEnded() }
        }
    }

    func pointerExitedEdge() {
        pointerWhenHidden = nil
        dwellTimer?.invalidate()
        dwellTimer = nil
    }

    private func dwellEnded() {
        dwellTimer = nil
        show()
    }

    /// A tab dragged to the edge brings the peek out at once, so it can be dropped into the list.
    func dragReachedEdge() {
        guard canPeek else { return }
        show()
    }

    func pointerEnteredPeek() {
        pointerInside = true
        leaveTimer?.invalidate()
        leaveTimer = nil
        if phase == .hiding { show() }
    }

    func pointerExitedPeek() {
        pointerInside = false
        scheduleLeave()
    }

    func pointerEnteredButtonCorner() {
        pointerInButtonCorner = true
        updateWindowButtons()
    }

    func pointerExitedButtonCorner() {
        pointerInButtonCorner = false
        updateWindowButtons()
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
            if !(window.childWindows ?? []).isEmpty { reasons.append("popover") }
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

    /// The pointer has been away for the leave delay. Something still holding the peek is asked again after the
    /// same delay, so the peek slides away at most that long after the hold ends.
    private func leaveTimerFired() {
        leaveTimer = nil
        guard isShown, !pointerInside else { return }
        if holds.isEmpty { hide() } else { scheduleLeave() }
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
        case .hiding: slideTimer?.invalidate()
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
        hover.panel.animate(in: true, distance: Self.inset + panelWidth, duration: Self.slideDuration, fade: reduceMotion)
        slideTimer?.invalidate()
        slideTimer = Timer.scheduledTimer(withTimeInterval: Self.slideDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .showing else { return }
                self.phase = .shown
            }
        }
    }

    /// Slides the peek back out of sight; the sidebar's content returns to its column once it is gone.
    func hide() {
        guard isShown else { return }
        leaveTimer?.invalidate()
        leaveTimer = nil
        phase = .hiding
        hover.panel.animate(in: false, distance: Self.inset + panelWidth, duration: Self.slideDuration, fade: reduceMotion)
        slideTimer?.invalidate()
        slideTimer = Timer.scheduledTimer(withTimeInterval: Self.slideDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .hiding else { return }
                self.finish()
            }
        }
    }

    /// Puts the peek away at once: the sidebar's column opened under it (⌘S, the sidebar button, View > Show Sidebar, ⌘L)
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
        hover.panel.stopAnimating()
        // The recent files list sits on the sidebar's content, which goes back to the hidden column.
        if isSidebarAway { browser.recentFiles?.hide() }
        hover.isHidden = true
        browser.sidebar.takeContentBack()
        edge.isHidden = !isSidebarAway
        updateWindowButtons()
        // A row clicked in the peek left the keyboard on the list, which is now out of sight in the hidden column:
        // the page it chose takes the keyboard instead. When the column opened, whoever opened it says where the
        // keyboard goes: the page for ⌘S, the address field for ⌘L.
        if keyboardInSidebar, isSidebarAway { browser.focusShownPage() }
    }

    /// Whether the keyboard is on one of the sidebar's controls, a text field being edited included.
    var hasKeyboard: Bool {
        guard browser.sidebar.isViewLoaded, let responder = browser.sidebar.contentView.window?.firstResponder else { return false }
        // A field being edited hands the keyboard to the window's shared field editor, whose delegate is the field.
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        return (owner as? NSView)?.isDescendant(of: browser.sidebar.contentView!) == true
    }
}

/// The window's leftmost points under its button corner while the sidebar is hidden. Resting the pointer there, or
/// dragging a tab onto it, brings the peek out. It takes no clicks of its own.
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

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredEdge(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedEdge() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        peek?.dragReachedEdge()
        return []
    }
}

/// The peek's area: the floating panel and the margin between it and the window's left edge. It tracks the pointer
/// over all of it; clicks outside the panel go on to the page area beneath.
@MainActor
final class PeekHoverView: NSView {
    weak var peek: SidebarPeek?
    let panel = PeekPanelView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar.peek")
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        let inset = SidebarPeek.inset
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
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

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredPeek() }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedPeek() }
}

/// The window's top-left corner, where the window buttons sit: the pointer resting in it shows them. Clicks go on
/// to the buttons and the sidebar beneath.
@MainActor
final class WindowButtonCornerView: NSView {
    weak var peek: SidebarPeek?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Always, as the buttons answer in a window that is not in front too.
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        identifier = NSUserInterfaceItemIdentifier("window.buttons.corner")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Runs before the window is drawn whenever AppKit moved the window buttons (`WindowButtonPlacement`).
    override func layout() {
        super.layout()
        peek?.placeWindowButtons()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredButtonCorner() }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedButtonCorner() }
}

/// The hidden sidebar's button, on a plate of its own that keeps it readable over any page.
@MainActor
final class ShowSidebarButton: BarButton {
    init() {
        super.init(side: SidebarViewController.toolbarButtonSize, plateCorner: Theme.sidebarCorner)
        image = Theme.symbol("sidebar.left", "Show Sidebar", pointSize: 15, weight: .medium)
        imagePosition = .imageOnly
        contentTintColor = .labelColor
        setAccessibilityLabel("Show Sidebar")
        toolTip = "Show Sidebar  ⌘S"
        identifier = NSUserInterfaceItemIdentifier("page.showSidebar")
        alphaValue = 0
        wantsLayer = true
        shadow = Theme.cardShadow()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        castShadowFromOutline(cornerRadius: Theme.sidebarCorner)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.sheetFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner).fill()
        super.draw(dirtyRect)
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

    /// Slides the panel in from beyond the window's left edge, or back out, by `distance`, easing out; with
    /// `fade` it fades in place instead. The frame never moves, so the end state holds without the animation.
    func animate(in entering: Bool, distance: CGFloat, duration: TimeInterval, fade: Bool) {
        guard let layer else { return }
        let animation: CABasicAnimation
        if fade {
            animation = CABasicAnimation(keyPath: "opacity")
            let current = layer.presentation()?.opacity ?? (entering ? 0 : 1)
            animation.fromValue = layer.animation(forKey: Self.animationKey) == nil ? (entering ? 0 : 1) : current
            animation.toValue = entering ? 1 : 0
        } else {
            animation = CABasicAnimation(keyPath: "transform.translation.x")
            let current = (layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0
            animation.fromValue = layer.animation(forKey: Self.animationKey) == nil ? (entering ? -distance : 0) : current
            animation.toValue = entering ? 0 : -distance
        }
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // Leaving holds its end until the peek is taken down, so it does not flash back in for a frame.
        animation.fillMode = .both
        animation.isRemovedOnCompletion = entering
        layer.add(animation, forKey: Self.animationKey)
    }

    func stopAnimating() {
        layer?.removeAnimation(forKey: Self.animationKey)
    }
}
