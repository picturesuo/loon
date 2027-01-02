// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The small window a playing video follows the person in: over every window, on every desktop. It holds the page itself,
/// drawn smaller and cut to its video, so nothing is handed over and no frame is lost.
@MainActor
final class SmallVideoPanel: NSPanel, NSWindowDelegate {
    static let savedFrame = "LoonSmallVideo"
    static let firstWidth: CGFloat = 400, shortestLongSide: CGFloat = 200, margin: CGFloat = 20

    let stage = SmallVideoStage()
    let controls = SmallVideoControls()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 225), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: true)
        title = "Small Video"
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        delegate = self
        contentView = stage
        controls.frame = stage.bounds
        controls.autoresizingMask = [.width, .height]
        stage.addSubview(controls)
    }

    // The keyboard stays where the person types.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// macOS offers a window's first view the keyboard as the window opens, and a page then moves its cursor to its first
    /// field, such as a site's search box, and leaves it there.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool { false }

    /// Shows `page` cut to its video: `place`, in fractions of the page from its top left corner.
    func take(_ page: NSView, place: CGRect, on screen: NSScreen?) {
        guard page.bounds.width * place.width >= 1, page.bounds.height * place.height >= 1 else { return }
        stage.hold(page, place: place)
        let isPlaced = setFrameUsingName(Self.savedFrame, force: true)
        fit(from: isPlaced ? frame : nil, on: (isPlaced ? self.screen : nil) ?? screen ?? NSScreen.main)
        controls.start()
        stage.layoutSubtreeIfNeeded()
        orderFrontRegardless()
    }

    /// The page draws its video at `place` now, which can have another shape.
    func follow(_ place: CGRect) {
        guard place != stage.place else { return }
        let old = stage.aspect
        stage.place = place
        if abs(stage.aspect / old - 1) > 0.005 { fit(from: frame, on: screen) }
    }

    /// Gives the page up, unless a window has already taken it back.
    func release() {
        orderOut(nil)
        stage.release()
    }

    // MARK: Size and place

    /// As large as last time and where it was, in the shape of this video. A new shape grows from the screen's nearer edges.
    private func fit(from old: NSRect?, on screen: NSScreen?) {
        let aspect = stage.aspect
        contentAspectRatio = NSSize(width: aspect, height: 1)
        // On no screen, as while displays change, nothing limits its size.
        let area = screen?.visibleFrame ?? frame.insetBy(dx: -5_000, dy: -5_000)
        setFrame(Self.frame(shaped: aspect, from: old, in: area), display: false)
        let narrowest = Self.shortestLongSide * min(aspect, 1)
        minSize = NSSize(width: narrowest, height: narrowest / aspect)
    }

    static func frame(shaped aspect: CGFloat, from old: NSRect?, in area: NSRect) -> NSRect {
        let surface = old.map { $0.width * $0.height } ?? firstWidth * firstWidth * 9 / 16
        let width = min((surface * aspect).squareRoot(), area.width, area.height * aspect).rounded()
        let size = NSSize(width: width, height: (width / aspect).rounded())
        guard let old else {
            return NSRect(origin: NSPoint(x: area.maxX - margin - size.width, y: area.minY + margin), size: size)
        }
        let x = old.midX < area.midX ? old.minX : old.maxX - size.width
        let y = old.midY < area.midY ? old.minY : old.maxY - size.height
        return NSRect(x: min(max(x, area.minX), area.maxX - size.width), y: min(max(y, area.minY), area.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// macOS lets a drag or a resize leave part of the window past the screen's edge, its buttons with it.
    func keepWhole() {
        guard let area = screen?.visibleFrame else { return }
        let x = min(max(frame.minX, area.minX), area.maxX - frame.width), y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        if x != frame.minX || y != frame.minY { setFrameOrigin(NSPoint(x: x, y: y)) }
    }

    func windowDidMove(_ notification: Notification) { if isVisible { saveFrame(usingName: Self.savedFrame) } }
    func windowDidResize(_ notification: Notification) { if isVisible { saveFrame(usingName: Self.savedFrame) } }
    func windowDidEndLiveResize(_ notification: Notification) { keepWhole() }
}

/// Draws a page at the size it has in its own window, scaled, with all but its video cut off.
@MainActor
final class SmallVideoStage: NSView {
    private let carrier = FlippedView()
    private weak var page: NSView?
    /// Where the page draws its video, as shares of the page from its top left corner.
    var place = CGRect(x: 0, y: 0, width: 1, height: 1) { didSet { needsLayout = true } }
    private var pageSize = NSSize(width: 16, height: 9)
    var aspect: CGFloat { place.width * pageSize.width / (place.height * pageSize.height) }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 225))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        carrier.wantsLayer = true
        addSubview(carrier)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    func hold(_ page: NSView, place: CGRect) {
        self.page = page
        self.place = place
        pageSize = page.bounds.size
        page.translatesAutoresizingMaskIntoConstraints = true
        page.autoresizingMask = []
        page.frame = NSRect(origin: .zero, size: pageSize)
        carrier.addSubview(page)
    }

    func release() {
        if let page, page.superview === carrier { page.removeFromSuperview() }
        page = nil
    }

    override func layout() {
        super.layout()
        guard page != nil, pageSize.width > 0 else { return }
        let scale = bounds.width / (place.width * pageSize.width)
        carrier.frame = bounds
        // Only the layers are scaled. Were the views, macOS would round the page's place to whole pixels of the small window,
        // and the page would come back a few points off.
        let transform = CATransform3DMakeScale(scale, scale, 1)
        carrier.layer?.sublayerTransform = CATransform3DTranslate(transform, -place.minX * pageSize.width, -place.minY * pageSize.height, 0)
    }
}

/// Lies over the page, which gets no click: a drag moves the window. The line shows how far the video is; the buttons
/// show while the pointer is over the window.
@MainActor
final class SmallVideoControls: NSView {
    /// Seconds each skip button moves the video.
    static let skip = 10
    let close = SmallVideoButton(symbol: "xmark", label: "Close", size: 28)
    let back = SmallVideoButton(symbol: "pip.exit", label: "Back to Tab", size: 28, mirrored: true)
    let play = SmallVideoButton(symbol: "pause.fill", label: "Pause", size: 44)
    let skipBack = SmallVideoButton(symbol: "gobackward.\(skip)", label: "Back \(skip) Seconds", size: 36)
    let skipForward = SmallVideoButton(symbol: "goforward.\(skip)", label: "Forward \(skip) Seconds", size: 36)
    private var buttonsShown = false
    let line = NSView()
    private let track = NSView()
    private let shade = NSView()
    private(set) var progress = PageMedia.Progress()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 225))
        wantsLayer = true
        for view in [shade, track, line] {
            view.wantsLayer = true
            addSubview(view)
        }
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        track.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        line.layer?.backgroundColor = NSColor.white.cgColor
        for button in [close, back, play, skipBack, skipForward] { addSubview(button) }
        line.setAccessibilityElement(true)
        line.setAccessibilityRole(.progressIndicator)
        line.setAccessibilityLabel("Video progress")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        showButtons(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        // Returns once the drag has ended.
        window?.performDrag(with: event)
        (window as? SmallVideoPanel)?.keepWhole()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A new video: nothing is known of it yet.
    func start() {
        show(PageMedia.Progress(playing: true), animated: false)
        pointerMoved()
    }

    func show(_ progress: PageMedia.Progress, animated: Bool = true) {
        self.progress = progress
        play.show(symbol: progress.playing ? "pause.fill" : "play.fill", label: progress.playing ? "Pause" : "Play")
        for button in [skipBack, skipForward] { button.isEnabled = !progress.advert }
        track.isHidden = progress.fraction == nil
        line.isHidden = track.isHidden
        line.setAccessibilityValue(progress.fraction.map { "\(Int($0 * 100)) percent" })
        // The page reports about four times a second.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && !Motion.reduced ? 0.25 : 0
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            line.animator().frame = lineFrame
        }
    }

    private var lineFrame: NSRect {
        NSRect(x: 0, y: bounds.height - 3, width: bounds.width * (progress.fraction ?? 0), height: 3)
    }

    override func layout() {
        super.layout()
        shade.frame = bounds
        track.frame = NSRect(x: 0, y: bounds.height - 3, width: bounds.width, height: 3)
        line.frame = lineFrame
        close.setFrameOrigin(NSPoint(x: 8, y: 8))
        back.setFrameOrigin(NSPoint(x: bounds.width - 8 - back.frame.width, y: 8))
        play.setFrameOrigin(NSPoint(x: ((bounds.width - play.frame.width) / 2).rounded(),
                                    y: ((bounds.height - play.frame.height) / 2).rounded()))
        let gap: CGFloat = 16
        skipBack.setFrameOrigin(NSPoint(x: play.frame.minX - gap - skipBack.frame.width, y: play.frame.midY - skipBack.frame.height / 2))
        skipForward.setFrameOrigin(NSPoint(x: play.frame.maxX + gap, y: play.frame.midY - skipForward.frame.height / 2))
        showButtons(buttonsShown)
    }

    /// An upright window as narrow as it goes has room for Play alone between its sides.
    private var skipsFit: Bool { skipBack.frame.minX >= 8 && skipForward.frame.maxX <= bounds.width - 8 }

    override func mouseEntered(with event: NSEvent) { pointerMoved() }
    override func mouseExited(with event: NSEvent) { pointerMoved() }

    /// macOS says that the pointer left, and came again, with every move inside the window, so its place decides.
    private func pointerMoved() {
        showButtons(window.map { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? false)
    }

    func showButtons(_ shown: Bool) {
        buttonsShown = shown
        for view in [shade, close, back, play] { Motion.set(view, hidden: !shown) }
        for view in [skipBack, skipForward] { Motion.set(view, hidden: !shown || !skipsFit) }
    }
}

@MainActor
final class SmallVideoButton: NSButton {
    private let mirrored: Bool

    /// `mirrored` turns the symbol to face the window's other corner.
    init(symbol: String, label: String, size: CGFloat, mirrored: Bool = false) {
        self.mirrored = mirrored
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .white
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = size / 2
        show(symbol: symbol, label: label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(symbol: String, label: String) {
        guard toolTip != label else { return }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: frame.width * 0.42, weight: .semibold))
        if mirrored, let symbol = image {
            image = Self.mirrored(symbol)
            image?.isTemplate = true
            image?.accessibilityDescription = label
        }
        toolTip = label
        setAccessibilityLabel(label)
    }

    private nonisolated static func mirrored(_ symbol: NSImage) -> NSImage {
        NSImage(size: symbol.size, flipped: false) { rect in
            let mirror = NSAffineTransform()
            mirror.translateX(by: rect.width, yBy: 0)
            mirror.scaleX(by: -1, yBy: 1)
            mirror.concat()
            symbol.draw(in: rect)
            return true
        }
    }
}
