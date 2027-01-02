// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The bottom of the sidebar: the File Library button at the leading end, one button per space between, and a
/// + at the trailing end that opens the creation panel (`CreationPanel`). Chips are drop targets: dropping a tab on one moves it into
/// that space, and holding it there opens the space so it can be placed exactly.
///
/// Every space stays in view at every sidebar width and the strip never scrolls (`SpaceStripLayout`): slots narrow,
/// then every space but the current one becomes a dot, then the dots wrap to more rows and the bar grows taller.
/// The sidebar is never widened by them.
@MainActor
final class SpaceBar: NSView {
    weak var sidebar: SidebarViewController?
    /// Holds the chips, laid out by frame from `SpaceStripLayout`; flipped, so the first row is at the top.
    let chipStrip = FlippedView()
    /// Opens the downloads panel.
    let trayButton = TrayButton()
    /// Opens and closes the creation panel.
    let createButton = CreateButton()
    /// The rounded fill behind the button under the pointer or being pressed. It is the bar's own view, behind the
    /// buttons, so over a narrow space slot it can reach past the slot as Arc's does.
    let buttonFill = BarButtonFill()
    /// The creation panel while it is open.
    private(set) var creationPanel: CreationPanel?
    private(set) var chips: [SpaceChip] = []
    private(set) var stripLayout = SpaceStripLayout.empty
    private var height: NSLayoutConstraint!
    var chrome: SidebarChrome?
    /// The button the fill is behind, and whether it is held down.
    private(set) var filled: (view: NSView, pressed: Bool)?

    /// The bar's height with one row of spaces; more rows add theirs.
    static let oneRowHeight: CGFloat = 32
    /// The edge margin before the File Library button and after +, and the gap between each and the spaces. The
    /// sidebar insets the bar 8 pt, so the two buttons' centers sit 24 pt from its edges, as Arc's do.
    static let edgeMargin: CGFloat = 0, buttonGap: CGFloat = 1
    /// How far the bar's center (and its icons') sits above the sidebar's bottom edge, as in Arc.
    static let centerAboveBottom: CGFloat = 25.5

    init() {
        super.init(frame: .zero)
        trackPointer([.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp])
        identifier = NSUserInterfaceItemIdentifier("spaces.bar")
        chipStrip.identifier = NSUserInterfaceItemIdentifier("spaces.chips")
        buttonFill.isHidden = true
        trayButton.target = self
        trayButton.action = #selector(toggleLibrary)
        trayButton.pressed = { [weak self, weak trayButton] down in
            if let trayButton { self?.press(trayButton, down) }
        }
        trayButton.onHover = { [weak self] entered in
            guard let browser = self?.browser else { return }
            if entered { browser.recentFilesList.pointerEnteredButton() } else { browser.recentFiles?.pointerExitedButton() }
        }
        createButton.target = self
        createButton.action = #selector(showCreationMenu)
        createButton.pressed = { [weak self, weak createButton] down in
            if let createButton { self?.press(createButton, down) }
        }
        // The fill goes first so it is drawn behind everything else.
        for view in [buttonFill, chipStrip, trayButton, createButton] { addSubview(view) }
        height = heightAnchor.constraint(equalToConstant: Self.oneRowHeight)
        NSLayoutConstraint.activate([
            height,
            trayButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.edgeMargin),
            trayButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            createButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.edgeMargin),
            createButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var browser: BrowserWindowController? { sidebar?.browser }

    func reload() {
        guard let browser else { return }
        let state = browser.state
        let profile = state.profiles[browser.profileID]!
        // A private window has one space and makes none: only its File Library button shows.
        chipStrip.isHidden = browser.application.isPrivate
        createButton.isHidden = browser.application.isPrivate
        trayButton.tint = chrome?.secondary ?? .secondaryLabelColor
        createButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
        let spaces = state.spaces(in: profile.id)
        if chips.map(\.spaceID) != spaces.map(\.id) {
            if let filled, filled.view is SpaceChip { showFill(behind: nil) }
            chips.forEach { $0.removeFromSuperview() }
            chips = spaces.map { SpaceChip(spaceID: $0.id, bar: self) }
            chips.forEach(chipStrip.addSubview)
            // The sidebar's list leads here (the bar itself takes no keyboard), then the buttons in the order shown.
            let loop: [NSView] = [self, trayButton] + chips + [createButton]
            for (view, next) in zip(loop, loop.dropFirst()) { view.nextKeyView = next }
        }
        for (chip, space) in zip(chips, spaces) {
            chip.configure(space, selected: space.id == browser.spaceID, compact: state.sidebar.isCompact,
                           quiet: chrome?.secondary ?? .secondaryLabelColor)
        }
        needsLayout = true
    }

    /// The width the spaces may take: the bar's, less both buttons and their margins and gaps.
    var stripWidth: CGFloat {
        max(0, bounds.width - 2 * (Self.edgeMargin + BarButtonFill.buttonSide + Self.buttonGap))
    }

    override func layout() {
        let layout = SpaceStripLayout.make(count: chips.count, current: chips.firstIndex(where: \.isSelectedSpace),
                                           width: stripWidth)
        // The height follows the rows; the width it depends on never depends on the height, so this settles in one pass.
        let barHeight = max(Self.oneRowHeight, layout.size.height + 2 * Self.edgeMargin)
        if height.constant != barHeight { height.constant = barHeight }
        super.layout()
        stripLayout = layout
        // Centred in the bar, and so between the two buttons, which take the same room on either side.
        chipStrip.frame = NSRect(x: ((bounds.width - layout.size.width) / 2).rounded(.down),
                                 y: ((bounds.height - layout.size.height) / 2).rounded(.down),
                                 width: layout.size.width, height: layout.size.height)
        for (chip, slot) in zip(chips, layout.slots) {
            chip.frame = slot.frame
            chip.isDot = slot.isDot
        }
        if let filled { showFill(behind: filled.view, pressed: filled.pressed) }
    }

    // MARK: Hover and press

    override func mouseEntered(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { if filled?.pressed != true { showFill(behind: nil) } }

    /// The button at a point in the bar, if any: the File Library button, + or a space.
    func button(at point: NSPoint) -> NSView? {
        let buttons: [NSView] = [trayButton, createButton] + chips
        return buttons.first { !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: self).contains(point) }
    }

    /// The pointer is over `point`: the button there gets the hover fill.
    func hover(at point: NSPoint) {
        guard filled?.pressed != true else { return }
        showFill(behind: button(at: point))
    }

    /// A button of the bar is held down (`down`) or let go; while it is held its fill darkens.
    func press(_ button: NSView, _ down: Bool) {
        if down {
            showFill(behind: button, pressed: true)
        } else if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            filled = nil
            showFill(behind: self.button(at: point))
        } else {
            showFill(behind: nil)
        }
    }

    /// Puts the 34 by 32 pt fill behind `view`, centred on it, or takes it away.
    func showFill(behind view: NSView?, pressed: Bool = false) {
        guard let view, view.superview != nil else {
            filled = nil
            buttonFill.isPressed = false
            buttonFill.isHidden = true
            return
        }
        filled = (view, pressed)
        let frame = view.convert(view.bounds, to: self)
        let size = BarButtonFill.size
        buttonFill.frame = NSRect(x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded(),
                                  width: size.width, height: size.height)
        buttonFill.isPressed = pressed
        buttonFill.isHidden = false
    }

    func chipClicked(_ chip: SpaceChip) { browser?.show(space: chip.spaceID) }

    /// The + opens the creation panel, or closes it while it is open.
    @objc func showCreationMenu() {
        if let creationPanel {
            creationPanel.close()
            return
        }
        guard let browser, let root = sidebar?.contentView, !createButton.isHiddenOrHasHiddenAncestor else { return }
        let panel = CreationPanel(entries: creationEntries(), browser: browser, accent: NSColor(browser.space.settings.accent))
        panel.onClose = { [weak self, weak panel] in
            guard let self, self.creationPanel === panel else { return }
            self.creationPanel = nil
            self.createButton.setTurned(false, animated: !Motion.reduced)
        }
        creationPanel = panel
        panel.show(in: root, above: createButton)
        createButton.setTurned(true, animated: !Motion.reduced)
    }

    /// The + panel's entries, in groups from the top: a space or folder, a split or tab. Each acts on
    /// this bar's window whichever window is key, and shows the shortcut the menu bar gives the same command.
    func creationEntries() -> [[CreationPanel.Entry]] {
        typealias Entry = CreationPanel.Entry
        return [
            [Entry(id: "create.space", title: "New Space", symbol: "plus.square.on.square",
                   action: #selector(BrowserWindowController.newSpace(_:)), shortcut: .newSpace),
             Entry(id: "create.folder", title: "New Folder", symbol: "folder",
                   action: #selector(BrowserWindowController.newFolder(_:)), shortcut: .newFolder)],
            [Entry(id: "create.split", title: "New Split", symbol: "rectangle.split.2x1",
                   action: #selector(BrowserWindowController.openInSplitView(_:)), shortcut: .openInSplitView),
             Entry(id: "create.tab", title: "New Tab", symbol: "plus.square",
                   action: #selector(BrowserWindowController.newTab(_:)), shortcut: .newTab)],
        ]
    }

    /// Whether an item is a + panel entry. The panel validates and sends each entry through a menu item that, like
    /// the menu bar's, carries no represented object, so menu validation needs this to leave its title alone.
    static func isCreationEntry(_ item: NSMenuItem) -> Bool {
        item.identifier?.rawValue.hasPrefix("create.") == true
    }

    /// A click opens the File Library (or returns to the tabs), never the recent files, which only the pointer's
    /// rest shows.
    @objc func toggleLibrary() {
        browser?.recentFiles?.hide()
        browser?.toggleLibrary(nil)
        // The button shows whether the Library is open, not its own toggling.
        trayButton.state = browser?.shelf?.isOpen == true ? .on : .off
    }
}

/// The + at the trailing end of the space bar. Like the space buttons, Tab stops here whether or not Keyboard
/// Navigation is on, so the creation panel has a keyboard path; Space opens it. While the panel is open the +
/// is turned 45 degrees into an x, as in Arc.
@MainActor
final class CreateButton: BarButton {
    /// The + itself: two strokes on a layer of their own, so the turn is Core Animation's and AppKit's redraws of
    /// the button never reset it.
    let glyph = CAShapeLayer()
    /// Each stroke's length and width, which make Arc's thin 14 pt +.
    static let glyphSide: CGFloat = 14, glyphLineWidth: CGFloat = 1.5
    static let turnDuration: CFTimeInterval = 0.2
    private(set) var isTurned = false

    init() {
        super.init(side: BarButtonFill.buttonSide)
        imagePosition = .noImage
        title = ""
        identifier = NSUserInterfaceItemIdentifier("spaces.create")
        toolTip = "New"
        setAccessibilityLabel("New")
        setAccessibilityHelp("Choose something to create, such as a tab, a split, a folder or a space")
        wantsLayer = true
        let path = CGMutablePath(), half = Self.glyphSide / 2
        path.move(to: CGPoint(x: 0, y: half)); path.addLine(to: CGPoint(x: Self.glyphSide, y: half))
        path.move(to: CGPoint(x: half, y: 0)); path.addLine(to: CGPoint(x: half, y: Self.glyphSide))
        glyph.path = path
        glyph.lineWidth = Self.glyphLineWidth
        glyph.lineCap = .round
        glyph.fillColor = nil
        glyph.bounds = CGRect(x: 0, y: 0, width: Self.glyphSide, height: Self.glyphSide)
        layer?.addSublayer(glyph)
        applyTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var contentTintColor: NSColor? { didSet { applyTint() } }

    private func applyTint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            glyph.strokeColor = (contentTintColor ?? .secondaryLabelColor).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
        glyph.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    /// Turns the + into an x (`turned`) or back, over 0.2 s or, with Reduce Motion, at once.
    func setTurned(_ turned: Bool, animated: Bool) {
        isTurned = turned
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(Self.turnDuration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        // A turn still under way would otherwise play on over the cut.
        if !animated { glyph.removeAnimation(forKey: "transform") }
        // Negative is clockwise in the layer's upward y.
        glyph.transform = turned ? CATransform3DMakeRotation(-.pi / 4, 0, 0, 1) : CATransform3DIdentity
        CATransaction.commit()
        setAccessibilityExpanded(turned)
    }

    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    private var hasKeyboardFocus = false { didSet { if hasKeyboardFocus != oldValue { needsDisplay = true } } }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasKeyboardFocus = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboardFocus = false
        return true
    }

    /// AppKit's ring shows only in the key window, so the button draws its own edge, as the space buttons do.
    override func draw(_ dirtyRect: NSRect) {
        if hasKeyboardFocus {
            (contentTintColor ?? .secondaryLabelColor).withAlphaComponent(1).setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: BarButtonFill.cornerRadius,
                                    yRadius: BarButtonFill.cornerRadius)
            ring.lineWidth = SelectionStyle.focusedEdgeWidth
            ring.stroke()
        }
        super.draw(dirtyRect)
    }
}

/// One space's button in the space bar, as in Arc: its icon (an emoji or symbol about 13 pt across, a letter 10 pt tall),
/// in its own colors at full strength for the current space and in gray at 55 % for the others, with no plate behind
/// either; or a dot when the strip is short of room (`SpaceStripLayout`). A dot keeps everything else: the name as tooltip and VoiceOver label,
/// the space menu, drops and the arrow keys.
@MainActor
final class SpaceChip: NSButton {
    let spaceID: SpaceID
    private weak var bar: SpaceBar?
    private var springTimer: Timer?
    private var dropHighlight = false { didSet { updateStrength(); needsDisplay = true } }
    private(set) var isSelectedSpace = false
    private var accent = NSColor.controlAccentColor
    /// Whether this chip is the window's first responder, drawn as an edge.
    private(set) var hasKeyboardFocus = false { didSet { if hasKeyboardFocus != oldValue { updateStrength(); needsDisplay = true } } }

    init(spaceID: SpaceID, bar: SpaceBar) {
        self.spaceID = spaceID
        self.bar = bar
        super.init(frame: .zero)
        isBordered = false
        // The chip draws its icon itself, at the strength its space calls for.
        imagePosition = .noImage
        // AppKit's ring shows only in the key window; the chip draws its own edge, as the favorites' tiles do.
        focusRingType = .none
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("space.chip")
        target = self
        action = #selector(clicked)
        registerForDraggedTypes([.loonNode])
    }

    /// The chip's whole frame is its slot. A button's alignment rect is otherwise smaller than its frame.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    /// Drawn as a dot instead of its icon. The bar sets it with the chip's frame; the current space is never a dot.
    var isDot = false {
        didSet {
            guard isDot != oldValue else { return }
            updateStrength()
            image = isDot ? nil : icon
            needsDisplay = true
        }
    }
    /// The space's icon, shown when the chip is not a dot.
    private var icon: NSImage?
    /// The icon in gray, which the chip shows while its space is not the window's.
    private var quietIcon: NSImage?
    /// The color of a dot.
    private var quiet = NSColor.secondaryLabelColor
    /// Whether the chip has shown its space once, so a space shown as current from the start does not hop.
    private var hasShownSpace = false
    /// When the icon began to hop because its space was opened, on `CACurrentMediaTime`'s clock, while it hops.
    private(set) var hopStart: CFTimeInterval?
    private lazy var hopClock = MotionClock { [weak self] in self?.showHopFrame() }
    /// A dot's diameter in a slot of 8 pt or more; a narrower slot draws it smaller, keeping 2 pt between dots.
    static let dotDiameter: CGFloat = 6
    /// How strongly a space other than the current one is drawn. Arc's other spaces, measured in its bar, are a mid
    /// gray about as dark as this over the sidebar.
    static let otherSpaceStrength: CGFloat = 0.55

    /// The size `Theme.spaceIcon` is asked for, by kind of icon, so an emoji or symbol comes out about 13 pt across
    /// as Arc's do and a letter 10 pt tall: an emoji is drawn larger than its font size, a symbol smaller than its
    /// point size and a letter smaller still.
    static func iconSize(for icon: String?) -> CGFloat {
        guard let icon else { return 16 }
        return Theme.isPictureIcon(icon) ? 14 : 12
    }

    /// The icon this chip shows for `space`: an emoji in its own colors, a symbol or letter in `ink`.
    static func icon(for space: Space, ink: NSColor) -> NSImage {
        Theme.spaceIcon(space.icon, name: space.name, size: iconSize(for: space.icon), color: ink)
    }

    /// `image` in gray: its own lightness and transparency without its colors, as Arc shows the spaces other than the
    /// current one, so a colorful emoji stays as quiet as a symbol.
    nonisolated static func monochrome(_ image: NSImage) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            // The icon's lightness over a gray's hue and saturation, then the icon's own transparency. A saturation
            // blend of gray over the icon instead leaves a Display P3 window's wide-gamut emoji colors (the books'
            // lavender pages) partly tinted.
            NSColor.gray.setFill()
            rect.fill()
            image.draw(in: rect, from: .zero, operation: .luminosity, fraction: 1)
            image.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
    }

    private func setIcon(_ space: Space) {
        let icon = Self.icon(for: space, ink: ink)
        self.icon = icon
        quietIcon = Self.monochrome(icon)
        image = isDot ? nil : icon
    }

    /// A button with neither image nor title (a dot) is otherwise an unknown element to VoiceOver.
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ space: Space, selected: Bool, compact: Bool, quiet: NSColor) {
        if selected, !isSelectedSpace, hasShownSpace, !Motion.reduced {
            hop()
        } else if !selected {
            endHop()
        }
        if hasShownSpace, selected != isSelectedSpace { Motion.crossfade(self) }
        hasShownSpace = true
        isSelectedSpace = selected
        updateStrength()
        accent = NSColor(space.settings.accent)
        self.quiet = quiet
        setIcon(space)
        setAccessibilitySelected(selected)
        toolTip = space.name
        setAccessibilityLabel(selected ? "\(space.name), current space" : space.name)
        needsDisplay = true
    }

    /// The icon hops up `IconMotion.hopHeight` and settles: its space was just opened.
    private func hop() {
        let start = CACurrentMediaTime()
        hopStart = start
        hopClock.run(until: start + IconMotion.hopDuration)
    }

    private func showHopFrame() {
        if let hopStart, CACurrentMediaTime() - hopStart >= IconMotion.hopDuration { endHop() }
        needsDisplay = true
    }

    private func endHop() {
        guard hopStart != nil else { return }
        hopStart = nil
        hopClock.stop()
        needsDisplay = true
    }

    /// How far above its place the icon is drawn now, in points.
    var hopOffset: CGFloat {
        hopStart.map { IconMotion.hop(CACurrentMediaTime() - $0) * IconMotion.hopHeight } ?? 0
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A bar taken out of its window does not redraw unseen.
        if window == nil { endHop() }
    }

    /// The space menu, made when something asks for it (a right-click, VoiceOver's Show Menu) rather than at every
    /// reload of the bar, which every command causes.
    override var menu: NSMenu? {
        get { super.menu ?? bar?.browser?.spaceMenu(for: spaceID) }
        set { super.menu = newValue }
    }

    // Keep rings and dots at full strength; otherwise the layer can fade the icon without redrawing it.
    private func updateStrength() {
        alphaValue = strength(selected: isSelectedSpace)
    }

    /// How strongly the chip shows when its space is, or is not, the window's.
    func strength(selected: Bool) -> CGFloat {
        selected || isDot || dropHighlight || hasKeyboardFocus ? 1 : Self.otherSpaceStrength
    }

    /// The color of a symbol or letter: the sidebar's own ink at the label color's strength. A symbol drawn in the
    /// label color itself came out in the sidebar as pale as the other spaces' icons, half as dark as a letter.
    /// Read from the bar's chrome when there is one, which the sidebar brings up to date before the chips hear of
    /// an appearance change.
    private var ink: NSColor { (bar?.chrome?.secondary ?? quiet).withAlphaComponent(Self.inkStrength) }
    static let inkStrength: CGFloat = 0.85

    /// A chip under a drag is filled and ringed in the sidebar's accent, as the favorites' drop bar is, whichever
    /// space the chip stands for.
    var dropStyle: SelectionStyle {
        SelectionStyle.make(accent: bar?.sidebar?.accent ?? accent, background: bar?.chrome?.background, appearance: effectiveAppearance)
    }

    /// The icon is drawn again for a new appearance: an initial is drawn once into its image, in the appearance then.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let space = bar?.browser?.state.spaces[spaceID] else { return }
        setIcon(space)
    }

    override func draw(_ dirtyRect: NSRect) {
        // A slot narrower than 20 pt is filled to its edges, so the fill still holds the icon.
        let shapeRect = bounds.insetBy(dx: bounds.width < 20 ? 0 : 1, dy: 1)
        let shape = NSBezierPath(roundedRect: shapeRect, xRadius: BarButtonFill.cornerRadius, yRadius: BarButtonFill.cornerRadius)
        if dropHighlight {
            dropStyle.fill.setFill()
            shape.fill()
            (bar?.sidebar?.accent ?? accent).setStroke()
            shape.lineWidth = 2
            shape.stroke()
        }
        if hasKeyboardFocus {
            (bar?.chrome?.secondary ?? .secondaryLabelColor).withAlphaComponent(1).setStroke()
            shape.lineWidth = SelectionStyle.focusedEdgeWidth
            shape.stroke()
        }
        if isDot {
            quiet.setFill()
            let d = min(Self.dotDiameter, bounds.width - 2)
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)).fill()
        } else if let icon = isSelectedSpace ? icon : quietIcon ?? icon {
            let size = icon.size
            var rect = NSRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height)
            // Up the screen whichever way the chip's y runs; a button's runs down.
            rect.origin.y += isFlipped ? -hopOffset : hopOffset
            icon.draw(in: rect, from: .zero, operation: .sourceOver,
                      fraction: !isSelectedSpace && (dropHighlight || hasKeyboardFocus) ? Self.otherSpaceStrength : 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        bar?.press(self, true)
        // A button's mouseDown tracks the press itself and returns once it is let go.
        super.mouseDown(with: event)
        bar?.press(self, false)
    }

    // MARK: Keyboard

    /// Tab stops only at the current space's chip, and whether or not Keyboard Navigation is on, as it does at the
    /// favorites and the list; the arrow keys move between the chips from there.
    override var canBecomeKeyView: Bool { isSelectedSpace && !isHiddenOrHasHiddenAncestor }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasKeyboardFocus = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboardFocus = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let bar, let index = bar.chips.firstIndex(of: self),
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              event.keyCode == 123 || event.keyCode == 124 else { return super.keyDown(with: event) }
        let next = index + (event.keyCode == 123 ? -1 : 1)
        guard bar.chips.indices.contains(next) else { return }
        let chip = bar.chips[next]
        bar.chipClicked(chip)
        window?.makeFirstResponder(chip)
    }

    @objc private func clicked() { bar?.chipClicked(self) }

    // MARK: Drop target

    /// Where a drop on this chip lands: temporary tabs at the top of the space's tabs, anything else at the end of its
    /// profile's kept items.
    func dropLocation(for ids: [NodeID]) -> Location? {
        guard let state = bar?.browser?.state, let space = state.spaces[spaceID], !ids.isEmpty else { return nil }
        let allTemporary = ids.allSatisfy { id in
            if case .temporary = state.nodes[id]?.container { return true }
            return false
        }
        return allTemporary ? Location(.temporary(spaceID), index: 0) : Location(.kept(space.profileID))
    }

    /// Why a kept item or favorite dropped on this space has nowhere to go, nil when none of `ids` shows here yet.
    private func hereAlready(_ ids: [NodeID], at location: Location) -> String? {
        guard case .kept = location.container, let state = bar?.browser?.state, let space = state.spaces[spaceID] else { return nil }
        let here = ids.compactMap { state.nodes[$0] }.filter { $0.isKept && state.isVisible($0, in: space) }
        guard !here.isEmpty else { return nil }
        return here.contains { state.onlySpace(of: $0) != nil } ? "Already in this space." : "Already in every space."
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = validate(sender)
        if operation != [] {
            dropHighlight = true
            springTimer?.invalidate()
            springTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let browser = self.bar?.browser, browser.spaceID != self.spaceID else { return }
                    browser.show(space: self.spaceID)
                }
            }
        }
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { validate(sender) }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropHighlight = false
        springTimer?.invalidate()
        bar?.sidebar?.showDropHint(nil)
    }

    func validate(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let ids = SidebarViewController.draggedNodeIDs(sender.draggingPasteboard)
        guard let browser = bar?.browser, let location = dropLocation(for: ids) else { return [] }
        if let reason = hereAlready(ids, at: location) {
            bar?.sidebar?.showDropHint(reason, style: .refusal)
            return []
        }
        switch browser.validateMove(ids, to: location, sent: spaceID) {
        case .success: return .move
        case .failure(let error):
            bar?.sidebar?.showDropHint(BrowserApplication.describe(error), style: .refusal)
            return []
        }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHighlight = false
        springTimer?.invalidate()
        let ids = SidebarViewController.draggedNodeIDs(sender.draggingPasteboard)
        guard let browser = bar?.browser, let location = dropLocation(for: ids), hereAlready(ids, at: location) == nil else { return false }
        return browser.moveNodes(ids, to: location, takeSelection: false, sent: spaceID)
    }
}

/// The rounded fill behind a bar button under the pointer, darker while it is pressed, as in Arc.
@MainActor
final class BarButtonFill: NSView {
    /// The fill's size, as Arc's: a little wider than the 32 pt buttons, and a row of spaces' height.
    nonisolated static let size = NSSize(width: 34, height: 32)
    /// The File Library and + buttons' side.
    nonisolated static let buttonSide: CGFloat = 32
    nonisolated static let cornerRadius: CGFloat = 8

    var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        (isPressed ? Theme.pressFill : Theme.hoverFill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Where each space's slot goes in the strip at one width. Every space keeps a slot and the strip never scrolls:
/// 1. All slots are icons as wide as fits, from 34 pt (Arc's spacing) down to 16 pt.
/// 2. Past that, every space but the current one is a dot in a slot as wide as fits, from 16 pt down to 6 pt; the
///    current space keeps its icon in a 16 pt slot. Fourteen spaces fit one row at a 180 pt sidebar, as Arc keeps
///    its dots in one row.
/// 3. Past that, the slots wrap to as few rows as hold them at 6 pt, as evenly as they can, in order.
struct SpaceStripLayout: Equatable {
    struct Slot: Equatable {
        var frame: NSRect
        var isDot: Bool
    }

    /// In a flipped strip, in the spaces' order.
    var slots: [Slot]
    var rows: Int
    var size: NSSize

    static let empty = SpaceStripLayout(slots: [], rows: 0, size: .zero)
    static let widestSlot: CGFloat = 34, narrowestIconSlot: CGFloat = 16, narrowestDotSlot: CGFloat = 6
    static let rowHeight = BarButtonFill.size.height, rowGap: CGFloat = 2

    static func make(count: Int, current: Int?, width: CGFloat) -> SpaceStripLayout {
        guard count > 0 else { return .empty }
        // Whole points keep icons and dots on the pixel grid.
        let iconSlot = min(widestSlot, (width / CGFloat(count)).rounded(.down))
        if iconSlot >= narrowestIconSlot {
            return arrange(rows: [Array(0..<count)], current: nil, slot: iconSlot)
        }
        // The current space's slot is 16 pt; it needs this much more than a dot's narrowest.
        let extra = narrowestIconSlot - narrowestDotSlot
        func need(_ row: [Int]) -> CGFloat {
            CGFloat(row.count) * narrowestDotSlot + (current.map(row.contains) == true ? extra : 0)
        }
        var rows: [[Int]] = [Array(0..<count)]
        for rowCount in 1...count {
            rows = split(count, into: rowCount)
            if rows.allSatisfy({ need($0) <= width }) { break }
        }
        // One dot width for every row, so the dots line up in columns.
        let dot = rows.map { row -> CGFloat in
            let room = width - (current.map(row.contains) == true ? narrowestIconSlot : 0)
            let dots = row.count - (current.map(row.contains) == true ? 1 : 0)
            return dots == 0 ? narrowestIconSlot : room / CGFloat(dots)
        }.min() ?? narrowestDotSlot
        return arrange(rows: rows, current: current, slot: max(narrowestDotSlot, min(narrowestIconSlot, dot.rounded(.down))))
    }

    /// `count` spaces in order across `rowCount` rows, the earlier rows taking one more when they do not divide evenly.
    private static func split(_ count: Int, into rowCount: Int) -> [[Int]] {
        var rows: [[Int]] = [], next = 0
        for row in 0..<rowCount {
            let size = count / rowCount + (row < count % rowCount ? 1 : 0)
            rows.append(Array(next..<(next + size)))
            next += size
        }
        return rows
    }

    /// Lays the rows out, each centred in the widest; `current`, when given, is an icon among dots.
    private static func arrange(rows: [[Int]], current: Int?, slot: CGFloat) -> SpaceStripLayout {
        func width(of index: Int) -> CGFloat { current == nil ? slot : (index == current ? narrowestIconSlot : slot) }
        let rowWidths = rows.map { $0.reduce(0) { $0 + width(of: $1) } }
        let stripWidth = rowWidths.max() ?? 0
        var slots = [Slot](repeating: Slot(frame: .zero, isDot: false), count: rows.reduce(0) { $0 + $1.count })
        for (rowIndex, row) in rows.enumerated() {
            var x = ((stripWidth - rowWidths[rowIndex]) / 2).rounded(.down)
            let y = CGFloat(rowIndex) * (rowHeight + rowGap)
            for index in row {
                slots[index] = Slot(frame: NSRect(x: x, y: y, width: width(of: index), height: rowHeight),
                                    isDot: current != nil && index != current)
                x += width(of: index)
            }
        }
        let height = CGFloat(rows.count) * rowHeight + CGFloat(rows.count - 1) * rowGap
        return SpaceStripLayout(slots: slots, rows: rows.count, size: NSSize(width: stripWidth, height: height))
    }
}
