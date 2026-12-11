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

    enum Phase: Equatable { case hidden, showing, shown, hiding }

    private unowned let browser: BrowserWindowController
    let edge = PeekEdgeView()
    let hover = PeekHoverView()
    private(set) var phase = Phase.hidden
    /// Whether the pointer is over the peek (the panel and the margin between it and the window's edge).
    private(set) var pointerInside = false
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

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        edge.peek = self
        hover.peek = self
        NotificationCenter.default.addObserver(self, selector: #selector(menuBeganTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEndedTracking), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    // MARK: Installing

    /// Puts the edge and the (hidden) peek in the window, over the page area. Called once the window has content.
    func install() {
        guard let host = browser.window?.contentView, edge.superview == nil else { return }
        edge.translatesAutoresizingMaskIntoConstraints = false
        hover.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(hover, positioned: .above, relativeTo: nil)
        host.addSubview(edge, positioned: .above, relativeTo: nil)
        hoverWidth = hover.widthAnchor.constraint(equalToConstant: Self.inset + panelWidth)
        NSLayoutConstraint.activate([
            edge.topAnchor.constraint(equalTo: host.topAnchor),
            edge.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            edge.widthAnchor.constraint(equalToConstant: Self.edgeWidth),
            hover.topAnchor.constraint(equalTo: host.topAnchor),
            hover.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            hover.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            hoverWidth,
        ])
        hover.isHidden = true
        sidebarVisibilityChanged()
    }

    @objc private func windowButtonMoved(_ notification: Notification) {
        guard let button = notification.object as? NSButton else { return }
        // AppKit announces the move partway through laying the row out and can set the place again before it
        // finishes (a title change does), so the button moves back once that layout is done.
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button, self.isShown, self.browser.sidebarItem.isCollapsed,
                  self.browser.window?.styleMask.contains(.fullScreen) == false else { return }
            self.shift(button, intoPeek: true)
        }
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
        edge.isHidden = !browser.sidebarItem.isCollapsed || isShown
        if !browser.sidebarItem.isCollapsed { dock() }
        updateWindowButtons()
    }

    /// Whether a point in `window` falls on the peek while it is out.
    func contains(windowPoint point: NSPoint, of window: NSWindow?) -> Bool {
        guard isShown, window === browser.window else { return false }
        let panel = hover.panel
        return panel.bounds.contains(panel.convert(point, from: nil))
    }

    /// The window buttons live in the sidebar: while it is hidden they show only on the peek. Full screen keeps
    /// them in its own title bar, away from the page.
    func updateWindowButtons() {
        guard let window = browser.window else { return }
        let hidden = browser.sidebarItem.isCollapsed && !isShown && !window.styleMask.contains(.fullScreen)
        let inPeek = browser.sidebarItem.isCollapsed && isShown && !window.styleMask.contains(.fullScreen)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        // Showing a button lays its row out again, which puts the others back at their usual places, so every
        // button changes visibility before any moves.
        for button in buttons where button.isHidden != hidden { button.isHidden = hidden }
        for button in buttons { shift(button, intoPeek: inPeek) }
        follow(inPeek ? buttons : [])
        browser.sidebar.windowButtonsMoved()
    }

    /// The buttons whose moves the peek is following.
    private var followedButtons: [NSButton] = []

    /// AppKit lays the title bar's buttons out again on its own (a resize, a title change, a button showing), which
    /// puts them back at the window's corner across the peek's; while the peek is out they follow it again. The
    /// buttons are looked up each time the peek comes out, since AppKit can replace them (a style change).
    private func follow(_ buttons: [NSButton]) {
        guard buttons != followedButtons else { return }
        for button in followedButtons {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: button)
        }
        followedButtons = buttons
        for button in buttons {
            button.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(windowButtonMoved), name: NSView.frameDidChangeNotification, object: button)
        }
    }

    /// The buttons' places before the peek moved them, by button.
    private var buttonOrigins: [ObjectIdentifier: NSPoint] = [:]

    /// The peek floats `inset` in from the window's corner, so at their usual place the buttons would straddle its
    /// rounded corner. They move in by the same inset while the peek is out and go back when it leaves.
    private func shift(_ button: NSButton, intoPeek: Bool) {
        let key = ObjectIdentifier(button)
        if intoPeek {
            let down = button.superview?.isFlipped == true ? Self.inset : -Self.inset
            func moved(_ origin: NSPoint) -> NSPoint { NSPoint(x: origin.x + Self.inset, y: origin.y + down) }
            if let origin = buttonOrigins[key], button.frame.origin == moved(origin) { return }
            // Anywhere else is where AppKit last put it, so that becomes its usual place.
            buttonOrigins[key] = button.frame.origin
            button.setFrameOrigin(moved(button.frame.origin))
        } else if let origin = buttonOrigins.removeValue(forKey: key) {
            button.setFrameOrigin(origin)
        }
    }

    // MARK: The pointer

    func pointerEnteredEdge() {
        guard canPeek, !isShown else { return }
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwell, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dwellEnded() }
        }
    }

    func pointerExitedEdge() {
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

    private var canPeek: Bool {
        browser.sidebarItem.isCollapsed && browser.window != nil && browser.commandBar?.isOpen != true && browser.shelf?.isOpen != true
    }

    // MARK: What keeps the peek out

    /// Why the peek stays out with the pointer away from it, if anything does: a menu, a rename, the address field
    /// being edited, a drag, the launcher, the File Library, a popover or a sheet.
    var holds: [String] {
        var reasons: [String] = []
        let sidebar = browser.sidebar
        if trackingMenus > 0 { reasons.append("menu") }
        if sidebar.renamingNodeID != nil || sidebar.spaceHeading.isRenaming { reasons.append("rename") }
        if sidebar.addressField.isEditing { reasons.append("address") }
        if pressedMouseButtons() != 0 { reasons.append("drag") }
        if browser.commandBar?.isOpen == true { reasons.append("launcher") }
        if browser.shelf?.isOpen == true { reasons.append("library") }
        if let window = browser.window {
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

    private var reduceMotion: Bool {
        Self.reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Slides the peek in (fades it with Reduce Motion), or turns back one sliding away.
    func show() {
        guard browser.sidebarItem.isCollapsed, browser.window != nil else { return }
        dwellTimer?.invalidate()
        dwellTimer = nil
        if edge.superview == nil { install() }
        switch phase {
        case .showing, .shown: return
        case .hiding: slideTimer?.invalidate()
        case .hidden:
            updateWidth()
            browser.sidebar.lendContent(to: hover.panel.contentHost)
            browser.sidebar.setPeeking(true)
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

    /// Puts the peek away at once: the sidebar is being docked (⌘S, the peek's sidebar button, ⌘L) or the window
    /// is going.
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
        let keyboardInSidebar = keyboardIsInSidebar
        hover.panel.stopAnimating()
        // The recent files list sits on the sidebar's content, which goes back to the hidden column.
        if browser.sidebarItem.isCollapsed { browser.recentFiles?.hide() }
        hover.isHidden = true
        browser.sidebar.setPeeking(false)
        browser.sidebar.takeContentBack()
        edge.isHidden = !browser.sidebarItem.isCollapsed
        updateWindowButtons()
        // A row clicked in the peek left the keyboard on the list, which is now out of sight in the hidden column:
        // the page it chose takes the keyboard instead. ⌘S and the peek's sidebar button dock before the column opens,
        // so the page takes it then too; ⌘L opens the column first and puts the keyboard in the address field.
        if keyboardInSidebar, browser.sidebarItem.isCollapsed { browser.focusShownPage() }
    }

    /// Whether the keyboard is on one of the sidebar's controls, a text field being edited included.
    private var keyboardIsInSidebar: Bool {
        guard let responder = browser.window?.firstResponder, browser.sidebar.isViewLoaded else { return false }
        // A field being edited hands the keyboard to the window's shared field editor, whose delegate is the field.
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        return (owner as? NSView)?.isDescendant(of: browser.sidebar.contentView!) == true
    }
}

/// The window's leftmost points while the sidebar is hidden. Resting the pointer there, or dragging a tab onto it,
/// brings the peek out. It takes no clicks of its own.
@MainActor
final class PeekEdgeView: NSView {
    weak var peek: SidebarPeek?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar.peek.edge")
        setAccessibilityElement(false)
        registerForDraggedTypes([.loonNode])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredEdge() }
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .assumeInside],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { peek?.pointerEnteredPeek() }
    override func mouseExited(with event: NSEvent) { peek?.pointerExitedPeek() }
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
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: SidebarPeek.cornerRadius,
                                   cornerHeight: SidebarPeek.cornerRadius, transform: nil)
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
