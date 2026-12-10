// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The bottom of the sidebar: the File Library button at the leading end, one button per space between, and a
/// + at the trailing end that opens the creation menu. Chips are drop targets: dropping a tab on one moves it into
/// that space, and holding it there opens the space so it can be placed exactly.
///
/// Every space stays in view at every sidebar width and the strip never scrolls (`SpaceStripLayout`): slots narrow,
/// then every space but the current one becomes a dot, then the dots wrap to more rows and the bar grows taller.
/// The sidebar is never widened by them.
@MainActor
final class SpaceBar: NSView {
    weak var sidebar: SidebarViewController?
    /// Holds the chips, laid out by frame from `SpaceStripLayout`.
    let chipStrip = ChipStripView()
    /// Opens the downloads panel.
    let trayButton = TrayButton()
    /// Opens the creation menu (`creationMenu()`).
    let createButton = CreateButton()
    /// The rounded fill behind the button under the pointer or being pressed. It is the bar's own view, behind the
    /// buttons, so over a narrow space slot it can reach past the slot as Arc's does.
    let buttonFill = BarButtonFill()
    /// Shows the creation menu at the + button. Tests replace it: a real pop-up menu runs its own event loop.
    var presentCreationMenu: (NSMenu, NSView) -> Void = { menu, button in
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4), in: button)
    }
    private(set) var chips: [SpaceChip] = []
    private(set) var stripLayout = SpaceStripLayout.empty
    private var height: NSLayoutConstraint!
    var chrome: SidebarChrome?
    /// The button the fill is behind, and whether it is held down.
    private(set) var filled: (view: NSView, pressed: Bool)?

    /// The bar's height with one row of spaces; more rows add theirs.
    static let oneRowHeight: CGFloat = 32
    /// The edge margin before the File Library button and after +, and the gap between each and the spaces.
    static let edgeMargin: CGFloat = 2, buttonGap: CGFloat = 3

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("spaces.bar")
        chipStrip.identifier = NSUserInterfaceItemIdentifier("spaces.chips")
        buttonFill.isHidden = true
        trayButton.target = self
        trayButton.action = #selector(showDownloads)
        trayButton.pressed = { [weak self, unowned trayButton] down in self?.press(trayButton, down) }
        trayButton.onHover = { [weak self] entered in
            guard let browser = self?.browser else { return }
            if entered { browser.recentFilesList.pointerEnteredButton() } else { browser.recentFiles?.pointerExitedButton() }
        }
        createButton.target = self
        createButton.action = #selector(showCreationMenu)
        createButton.pressed = { [weak self, unowned createButton] down in self?.press(createButton, down) }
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
            chip.configure(space, selected: space.id == browser.spaceID, compact: browser.space.settings.compactMode,
                           quiet: chrome?.secondary ?? .secondaryLabelColor)
        }
        needsLayout = true
    }

    /// The width the spaces may take: the bar's, less both buttons and their margins and gaps.
    var stripWidth: CGFloat {
        max(0, bounds.width - 2 * (Self.edgeMargin + BarButtonFill.size + Self.buttonGap))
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

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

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

    /// Puts the 28 pt fill behind `view`, centred on it, or takes it away.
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
        buttonFill.frame = NSRect(x: (frame.midX - size / 2).rounded(), y: (frame.midY - size / 2).rounded(), width: size, height: size)
        buttonFill.isPressed = pressed
        buttonFill.isHidden = false
    }

    func chipClicked(_ chip: SpaceChip) { browser?.show(space: chip.spaceID) }

    @objc func showCreationMenu() {
        guard let menu = creationMenu() else { return }
        presentCreationMenu(menu, createButton)
    }

    /// The + button's menu, in groups: a tab or split, a folder or easel, a space. Each entry acts on this bar's
    /// window whichever window is key, and shows the shortcut the menu bar gives the same command.
    func creationMenu() -> NSMenu? {
        guard let browser else { return nil }
        let menu = NSMenu(title: "New")
        func add(_ title: String, _ action: Selector, _ shortcut: Shortcut, id: String) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: shortcut.key)
            item.keyEquivalentModifierMask = shortcut.modifiers
            item.target = browser
            item.identifier = NSUserInterfaceItemIdentifier(id)
        }
        add("New Tab", #selector(BrowserWindowController.newTab(_:)), .newTab, id: "create.tab")
        add("New Split", #selector(BrowserWindowController.openInSplitView(_:)), .openInSplitView, id: "create.split")
        menu.addItem(.separator())
        add("New Folder", #selector(BrowserWindowController.newFolder(_:)), .newFolder, id: "create.folder")
        add("New Easel", #selector(BrowserWindowController.newEasel(_:)), .newEasel, id: "create.easel")
        menu.addItem(.separator())
        add("New Space", #selector(BrowserWindowController.newSpace(_:)), .newSpace, id: "create.space")
        return menu
    }

    /// Whether an item is a + menu entry. Like the menu bar's items it carries no represented object, so menu
    /// validation needs this to leave its title alone where it retitles the menu bar's items.
    static func isCreationEntry(_ item: NSMenuItem) -> Bool {
        item.identifier?.rawValue.hasPrefix("create.") == true
    }

    /// A click opens the File Library (or returns to the tabs), never the recent files, which only the pointer's
    /// rest shows.
    @objc func showDownloads() {
        browser?.recentFiles?.hide()
        browser?.showDownloads(nil)
        // The button shows whether the panel is open, not its own toggling.
        trayButton.state = browser?.shelf?.isOpen == true ? .on : .off
    }
}

/// The + at the trailing end of the space bar. Like the space buttons, Tab stops here whether or not Keyboard
/// Navigation is on, so the creation menu has a keyboard path; Space opens it.
@MainActor
final class CreateButton: NSButton {
    init() {
        super.init(frame: .zero)
        image = Theme.symbol("plus", "New", pointSize: 14, weight: .medium)
        bezelStyle = .accessoryBarAction
        isBordered = false
        imagePosition = .imageOnly
        identifier = NSUserInterfaceItemIdentifier("spaces.create")
        toolTip = "New"
        setAccessibilityLabel("New")
        setAccessibilityHelp("Choose something to create, such as a tab, a split, a folder or a space")
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: BarButtonFill.size).isActive = true
        heightAnchor.constraint(equalToConstant: BarButtonFill.size).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Told when the button is held down and let go, so the bar can darken its fill.
    var pressed: ((Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        pressed?(true)
        // A button's mouseDown tracks the press itself and returns once it is let go.
        super.mouseDown(with: event)
        pressed?(false)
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
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            ring.lineWidth = SelectionStyle.focusedEdgeWidth
            ring.stroke()
        }
        super.draw(dirtyRect)
    }
}

/// One space's button in the space bar: its icon, tinted with its accent when selected, or a dot when the strip is
/// short of room (`SpaceStripLayout`). A dot keeps everything else: the name as tooltip and VoiceOver label, the
/// space menu, drops and the arrow keys.
@MainActor
final class SpaceChip: NSButton {
    let spaceID: SpaceID
    private weak var bar: SpaceBar?
    private var springTimer: Timer?
    private var dropHighlight = false { didSet { needsDisplay = true } }
    private(set) var isSelectedSpace = false
    private var accent = NSColor.controlAccentColor
    /// Whether this chip is the window's first responder, drawn as an edge.
    private(set) var hasKeyboardFocus = false { didSet { if hasKeyboardFocus != oldValue { needsDisplay = true } } }

    init(spaceID: SpaceID, bar: SpaceBar) {
        self.spaceID = spaceID
        self.bar = bar
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        // AppKit's ring shows only in the key window; the chip draws its own edge, as the favorites' tiles do.
        focusRingType = .none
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
            image = isDot ? nil : icon
            needsDisplay = true
        }
    }
    /// The space's icon, shown when the chip is not a dot.
    private var icon: NSImage?
    /// The color of an unselected space's icon, and of its dot.
    private var quiet = NSColor.secondaryLabelColor
    /// A dot's diameter.
    static let dotDiameter: CGFloat = 6

    /// A button with neither image nor title (a dot) is otherwise an unknown element to VoiceOver.
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ space: Space, selected: Bool, compact: Bool, quiet: NSColor) {
        isSelectedSpace = selected
        accent = NSColor(space.settings.accent)
        self.quiet = quiet
        icon = Theme.spaceIcon(space.icon, name: space.name, size: 15, color: selected ? selectedIconColor : quiet)
        image = isDot ? nil : icon
        setAccessibilitySelected(selected)
        toolTip = space.name
        setAccessibilityLabel(selected ? "\(space.name), current space" : space.name)
        menu = bar?.browser?.spaceMenu(for: space.id)
        needsDisplay = true
    }

    /// The selected chip is filled like a selected row. A chip under a drag is filled and ringed in the
    /// sidebar's accent, as the favorites' drop bar is, whichever space the chip stands for.
    var selectionStyle: SelectionStyle {
        let tint = dropHighlight ? (bar?.sidebar?.accent ?? accent) : accent
        return SelectionStyle.make(accent: tint, background: bar?.chrome?.background, appearance: effectiveAppearance)
    }

    /// The selected chip's icon: its accent, darkened or lightened until it reads at 3:1 on the chip's fill.
    var selectedIconColor: NSColor {
        let fill = SelectionStyle.make(accent: accent, background: bar?.chrome?.background, appearance: effectiveAppearance).fill
        var surface = NSColor.gray, ink = NSColor.black
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let background = bar?.chrome?.background ?? NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
            surface = SidebarChrome.composite(fill, over: background)
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
        }
        return SelectionStyle.focusEdge(accent: accent, background: surface, ink: ink)
    }

    /// AppKit tells the sidebar of an appearance change before its chips, so the icon the sidebar's reload gave
    /// the selected chip was worked out with the old appearance; it is worked out again here.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard isSelectedSpace, let space = bar?.browser?.state.spaces[spaceID] else { return }
        icon = Theme.spaceIcon(space.icon, name: space.name, size: 15, color: selectedIconColor)
        image = isDot ? nil : icon
    }

    override func draw(_ dirtyRect: NSRect) {
        // A slot narrower than 20 pt is filled to its edges, so the fill still holds a 15 pt icon.
        let shapeRect = bounds.insetBy(dx: bounds.width < 20 ? 0 : 1, dy: 1)
        if isSelectedSpace || dropHighlight {
            let style = selectionStyle
            let shape = NSBezierPath(roundedRect: shapeRect, xRadius: BarButtonFill.cornerRadius, yRadius: BarButtonFill.cornerRadius)
            style.fill.setFill()
            shape.fill()
            if isSelectedSpace {
                selectedIconColor.setFill()
                let y = isFlipped ? bounds.maxY - 5 : bounds.minY + 3
                NSBezierPath(roundedRect: NSRect(x: bounds.midX - 4, y: y, width: 8, height: 2), xRadius: 1, yRadius: 1).fill()
            }
            if dropHighlight {
                (bar?.sidebar?.accent ?? accent).setStroke()
                shape.lineWidth = 2
                shape.stroke()
            }
        }
        if hasKeyboardFocus {
            let edge = isSelectedSpace ? selectedIconColor : SelectionStyle.focusEdge(
                accent: accent, background: bar?.chrome?.background ?? .windowBackgroundColor,
                ink: (bar?.chrome?.secondary ?? .secondaryLabelColor).withAlphaComponent(1))
            edge.setStroke()
            let ring = NSBezierPath(roundedRect: shapeRect, xRadius: BarButtonFill.cornerRadius, yRadius: BarButtonFill.cornerRadius)
            ring.lineWidth = SelectionStyle.focusedEdgeWidth
            ring.stroke()
        }
        if isDot {
            quiet.setFill()
            let d = Self.dotDiameter
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)).fill()
        }
        super.draw(dirtyRect)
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

    /// Where a drop on this chip lands: temporary tabs at the top of the space's tabs,
    /// anything else at the end of its kept items.
    func dropLocation(for ids: [NodeID]) -> Location? {
        guard let state = bar?.browser?.state, !ids.isEmpty else { return nil }
        let allTemporary = ids.allSatisfy { id in
            if case .temporary = state.nodes[id]?.container { return true }
            return false
        }
        return allTemporary ? Location(.temporary(spaceID), index: 0) : Location(.kept(spaceID))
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
        switch browser.validateMove(ids, to: location) {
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
        guard let browser = bar?.browser, let location = dropLocation(for: ids) else { return false }
        return browser.moveNodes(ids, to: location, takeSelection: false)
    }
}

/// Holds the space chips. Flipped, so the first row is at the top.
@MainActor
final class ChipStripView: NSView {
    override var isFlipped: Bool { true }
}

/// The rounded fill behind a bar button under the pointer, darker while it is pressed, as in Arc.
@MainActor
final class BarButtonFill: NSView {
    /// The fill's side, which is also the File Library and + buttons' size, and a row of spaces' height.
    nonisolated static let size: CGFloat = 28
    nonisolated static let cornerRadius: CGFloat = 7

    var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        (isPressed ? Theme.pressFill : Theme.hoverFill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Where each space's slot goes in the strip at one width. Every space keeps a slot and the strip never scrolls:
/// 1. All slots are icons as wide as fits, from 26 pt down to 16 pt.
/// 2. Past that, every space but the current one is a dot in a slot as wide as fits, from 16 pt down to 9 pt; the
///    current space keeps its icon in a 16 pt slot. About ten spaces fit at a 180 pt sidebar.
/// 3. Past that, the slots wrap to as few rows as hold them at 9 pt, as evenly as they can, in order.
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
    static let widestSlot: CGFloat = 26, narrowestIconSlot: CGFloat = 16, narrowestDotSlot: CGFloat = 9
    static let rowHeight = BarButtonFill.size, rowGap: CGFloat = 2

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
