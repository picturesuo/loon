// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The sidebar look editor: Neutral or Tinted Glass and, under Tinted, a hue and a strength. The glass and the strength
/// are one setting for the library (`LoonStore.sidebarStrength`); the hue is one space's accent. Every window recolors
/// with each choice. It opens in a popover from a space button's Edit Sidebar Look… or the space panel, and is
/// drawn in the welcome window and, from the Boost panel's tiles, in Settings > Appearance.
@MainActor
final class SidebarLookController: NSViewController, NSPopoverDelegate {
    /// The hues offered, in degrees, in the order shown; the first is the default. `Theme.accentPresets` holds the accents
    /// they save.
    static let hues: [Double] = [232, 175, 24, 330, 268, 110, 205, 38]

    unowned let application: BrowserApplication
    weak var browserWindow: BrowserWindowController?
    /// The space whose menu or panel the editor was opened from; nil edits the space shown.
    private let chosenSpace: SpaceID?
    /// Closes the popover; nil where the editor is drawn without one.
    var dismiss: (() -> Void)?
    enum Place { case popover, welcome, settings }
    /// Outside its popover the editor is drawn without its own title, note and Done button, and with every control in
    /// the Tab loop.
    let place: Place
    /// Called when the editor shows a new look, for what draws the look beside it.
    var lookChanged: (() -> Void)?

    let neutralButton: GlassChoiceButton
    let tintedButton: GlassChoiceButton
    /// One round swatch per hue in `hues`, in the same order.
    private(set) var hueButtons: [any MarkedSwatch] = []
    let hueRow = NSStackView()
    /// Says which space the hue is for, over the hues.
    let hueLabel = NSTextField(labelWithString: "")
    /// Under the popover's title: what applies to every space.
    let note = NSTextField(labelWithString: "")
    let strengthLabel = NSTextField(labelWithString: "")
    let strengthSlider = SettingsSlider(value: SpaceSettings.defaultTintStrength * 100,
                                  minValue: SpaceSettings.tintStrengthRange.lowerBound * 100,
                                  maxValue: SpaceSettings.tintStrengthRange.upperBound * 100, target: nil, action: nil)
    let doneButton = NSButton(title: "Done", target: nil, action: nil)
    private let tintedControls = NSStackView()
    private let content = NSStackView()
    /// The width the editor asks for, kept so a check can compare it with the width it is laid out at.
    private(set) var widthConstraint: NSLayoutConstraint?

    static let hueSize: CGFloat = 24
    static let hueSpacing: CGFloat = 6
    static let margin: CGFloat = 16
    /// Wide enough for every hue swatch at full size with its spacing; a narrower editor breaks the row's
    /// constraints and AppKit squeezes or drops one.
    static let width = CGFloat(hues.count) * hueSize + CGFloat(hues.count - 1) * hueSpacing + 2 * margin

    init(application: BrowserApplication, window: BrowserWindowController?, space: SpaceID? = nil, place: Place = .popover) {
        self.application = application
        chosenSpace = space
        self.browserWindow = window
        self.place = place
        neutralButton = GlassChoiceButton(title: "Neutral Glass", asTile: place == .settings)
        tintedButton = GlassChoiceButton(title: "Tinted Glass", asTile: place == .settings)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The space whose color the hues set.
    var spaceID: SpaceID {
        [chosenSpace, browserWindow?.spaceID].compactMap { $0 }.first { application.state.spaces[$0] != nil }
            ?? application.state.selectedSpaceID
    }

    override func loadView() {
        for (button, id) in [(neutralButton, "neutral"), (tintedButton, "tinted")] {
            button.target = self
            button.action = #selector(chooseGlass(_:))
            button.identifier = NSUserInterfaceItemIdentifier("sidebarLook.\(id)")
            button.takesKeyboardFocus = place != .popover
        }
        hueButtons = Self.hues.map { hue in
            let color = NSColor(RGBAColor(sidebarHue: hue)), name = "Hue \(Int(hue))°"
            let button: any MarkedSwatch
            if place == .settings {
                button = BoostSwatch(fill: .color(color), name: name)
            } else {
                let swatch = SwatchButton(color: color, size: Self.hueSize, label: name)
                swatch.takesKeyboardFocus = place == .welcome
                button = swatch
            }
            button.target = self
            button.action = #selector(chooseHue(_:))
            button.identifier = NSUserInterfaceItemIdentifier("sidebarLook.hue.\(Int(hue))")
            return button
        }
        hueLabel.lineBreakMode = .byTruncatingTail
        hueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hueLabel.textColor = .secondaryLabelColor
        hueLabel.font = .systemFont(ofSize: 11)
        strengthSlider.isContinuous = true
        strengthSlider.setAccessibilityLabel("Tint strength for every space")
        strengthSlider.target = self
        strengthSlider.action = #selector(strengthChanged)
        strengthSlider.identifier = NSUserInterfaceItemIdentifier("sidebarLook.strength")
        strengthSlider.takesKeyboardFocus = place != .popover
        view = place == .settings ? makeTiles() : makeEditor()
        view.identifier = NSUserInterfaceItemIdentifier("sidebarLook")
        reload()
    }

    /// The editor of Settings, as wide as its page: the two looks, then the hues and the strength while the glass is
    /// tinted.
    private func makeTiles() -> NSView {
        let looks = NSStackView(views: [neutralButton, tintedButton])
        looks.distribution = .fillEqually
        looks.spacing = 8
        let row = NSStackView(views: hueButtons)
        row.distribution = .equalSpacing
        let hues = NSStackView(views: [hueLabel, row])
        hues.orientation = .vertical
        hues.alignment = .leading
        hues.spacing = 6
        row.widthAnchor.constraint(equalTo: hues.widthAnchor).isActive = true
        strengthLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        strengthLabel.textColor = .secondaryLabelColor
        strengthLabel.alignment = .right
        strengthLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        strengthSlider.controlSize = .small
        let tint: [NSView] = [BoostWell(content: hues, sideInset: 10),
                              SettingTile("Strength", controls: [strengthSlider, strengthLabel], stretches: true)]
        for stack in [tintedControls, content] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = SettingsForm.tileSpacing
        }
        for tile in tint { tintedControls.addArrangedSubview(tile) }
        for part in [looks, tintedControls] { content.addArrangedSubview(part) }
        NSLayoutConstraint.activate(tint.map { $0.widthAnchor.constraint(equalTo: tintedControls.widthAnchor) }
            + [looks, tintedControls].map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        content.translatesAutoresizingMaskIntoConstraints = false
        return content
    }

    private func makeEditor() -> NSView {
        let isPopover = place == .popover
        let margin = isPopover ? Self.margin : 0
        let editorWidth = Self.width - 2 * (Self.margin - margin)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: editorWidth, height: 200))

        let title = NSTextField(labelWithString: "Sidebar look")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let swatches = NSStackView(views: [neutralButton, tintedButton])
        swatches.distribution = .fillEqually
        swatches.spacing = 8

        hueRow.spacing = Self.hueSpacing
        hueRow.distribution = .equalSpacing
        for button in hueButtons { hueRow.addArrangedSubview(button) }
        strengthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        strengthLabel.textColor = .secondaryLabelColor
        tintedControls.orientation = .vertical
        tintedControls.alignment = .leading
        tintedControls.spacing = 6
        for view in [hueLabel, hueRow, strengthLabel, strengthSlider] { tintedControls.addArrangedSubview(view) }
        tintedControls.setCustomSpacing(12, after: hueRow)

        doneButton.bezelStyle = .push
        doneButton.keyEquivalent = "\r"
        doneButton.target = self
        doneButton.action = #selector(done)
        doneButton.identifier = NSUserInterfaceItemIdentifier("sidebarLook.done")
        for view in [title, note, doneButton] { view.isHidden = !isPopover }

        let stack = content
        for view in [title, note, swatches, tintedControls, doneButton] { stack.addArrangedSubview(view) }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(12, after: note)
        stack.setCustomSpacing(14, after: swatches)
        stack.setCustomSpacing(14, after: tintedControls)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        let width = root.widthAnchor.constraint(equalToConstant: editorWidth)
        widthConstraint = width
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin),
            width,
            swatches.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tintedControls.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hueRow.widthAnchor.constraint(equalTo: tintedControls.widthAnchor),
            hueLabel.widthAnchor.constraint(lessThanOrEqualTo: tintedControls.widthAnchor),
            strengthSlider.widthAnchor.constraint(equalTo: tintedControls.widthAnchor),
        ])
        doneButton.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        return root
    }

    /// Whether the hue and strength were last shown, so a window's state changes that leave the mode alone do not
    /// lay the editor out again.
    private var shownTinted: Bool?

    /// Shows the stored look, and sizes the editor to it when the mode changed since last shown. The marks are set
    /// from the stored look every time: a click on the chosen swatch toggles its mark before anything is saved.
    func reload() {
        guard isViewLoaded else { return }
        let space = spaceID, tinted = application.sidebarGlass == .tinted
        let accent = application.state.spaces[space]?.settings.accent, tint = application.tintedLook(of: space)
        neutralButton.state = tinted ? .off : .on
        tintedButton.state = tinted ? .on : .off
        tintedButton.tint = tint
        tintedButton.swatch = NSColor(RGBAColor(red: tint.red, green: tint.green, blue: tint.blue, alpha: 1))
        hueLabel.stringValue = "This space’s color: \(application.state.spaces[space]?.name ?? "")"
        note.stringValue = tinted ? "Glass and strength apply to every space" : "Applies to every space"
        let marked = accent.flatMap(Theme.accentPreset(near:))
        for (index, button) in hueButtons.enumerated() { button.isOn = index == marked }
        // The strength drawn, which a library from before the editor can hold outside the slider's range; the
        // slider shows the nearest it offers until it is moved.
        let percent = (min(tint.alpha, SpaceSettings.tintStrengthRange.upperBound) * 100).rounded()
        strengthSlider.doubleValue = percent
        showStrength(percent)
        defer { lookChanged?() }
        guard shownTinted != tinted else { return }
        shownTinted = tinted
        tintedControls.isHidden = !tinted
        guard place == .popover else { return }
        // A popover holds the view at the size it last asked for, so the view's own fitting size would never
        // shrink; the content's height is measured instead. Only the popover sizes the view: one sized here first
        // sees no change in the size asked for, stays as it was and clips the view's top.
        content.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: Self.width, height: content.fittingSize.height + 2 * Self.margin)
    }

    @objc func chooseGlass(_ sender: NSButton) {
        application.setSidebarGlass(sender === tintedButton ? .tinted : .neutral, showing: spaceID, in: browserWindow)
        reload()
    }

    @objc func chooseHue(_ sender: NSButton) {
        guard let index = hueButtons.firstIndex(where: { $0 === sender }) else { return }
        application.setAccent(Theme.accentPresets[index], of: spaceID, in: browserWindow)
        reload()
    }

    /// Whole percents only, so the stored strength is the one the label shows. A strength that could not be saved
    /// puts the slider back to the saved one.
    @objc func strengthChanged() {
        let percent = strengthSlider.doubleValue.rounded()
        guard application.setSidebarStrength(percent / 100, in: browserWindow) else {
            reload()
            return
        }
        showStrength(percent)
        lookChanged?()
    }

    /// The tile in Settings names the strength beside the slider, so only the percentage stands after it.
    private func showStrength(_ percent: Double) {
        strengthLabel.stringValue = place == .settings ? "\(Int(percent))%" : "Strength \(Int(percent)) %"
    }

    @objc func done() {
        dismiss?()
    }

    /// A closed editor is let go, so the window's state changes no longer reload it.
    func popoverDidClose(_ notification: Notification) {
        if browserWindow?.sidebarLook === self { browserWindow?.sidebarLook = nil }
    }
}

/// Neutral or Tinted Glass: a rounded swatch of how the sidebar looks, its name on it, ringed while chosen. In Settings
/// it is as wide as half the page and filled with the look itself, as the sidebar beside it shows it.
@MainActor
final class GlassChoiceButton: NSButton {
    /// The swatch's color; nil draws the neutral material's gray.
    var swatch: NSColor? { didSet { needsDisplay = true } }
    /// Whether Tab reaches the button with Keyboard Navigation off, as in Settings.
    var takesKeyboardFocus = false
    /// The look a tile is filled with: the edited space's color at the library's strength, or no tint for the neutral one.
    var tint = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0) { didSet { needsDisplay = true } }
    private let asTile: Bool

    init(title: String, asTile: Bool) {
        self.asTile = asTile
        super.init(frame: NSRect(x: 0, y: 0, width: 110, height: asTile ? 52 : 44))
        self.title = title
        isBordered = false
        setButtonType(.pushOnPushOff)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: asTile ? 52 : 44).isActive = true
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var state: NSControl.StateValue {
        didSet {
            needsDisplay = true
            setAccessibilityValue(state == .on ? "selected" : nil)
        }
    }

    private func drawTile() {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        SidebarChrome.make(tint: tint, appearance: effectiveAppearance).background.setFill()
        shape.fill()
        let width: CGFloat = state == .on ? 2 : 1
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), xRadius: 12 - width / 2, yRadius: 12 - width / 2)
        edge.lineWidth = width
        (state == .on ? NSColor.controlAccentColor : .separatorColor).setStroke()
        edge.stroke()
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !asTile else { return drawTile() }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
        // The tinted swatch is the hue darkened as Tinted Glass shows it in Dark; the neutral one a warm gray.
        let fill = swatch.map { $0.blended(withFraction: 0.45, of: .black) ?? $0 }
            ?? NSColor(srgbRed: 0.24, green: 0.22, blue: 0.2, alpha: 0.9)
        fill.setFill()
        shape.fill()
        if state == .on {
            NSColor.controlAccentColor.setStroke()
            shape.lineWidth = 2
            shape.stroke()
        }
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    override var acceptsFirstResponder: Bool { takesKeyboardFocus ? isEnabled : super.acceptsFirstResponder }
    override var canBecomeKeyView: Bool {
        takesKeyboardFocus ? isEnabled && !isHiddenOrHasHiddenAncestor : super.canBecomeKeyView
    }
    // The focus ring follows the drawn swatch, not the borderless button's title.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let inset: CGFloat = asTile ? 0 : 2, corner: CGFloat = asTile ? 12 : 8
        NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: corner, yRadius: corner).fill()
    }
}

extension BrowserWindowController {
    /// Opens the sidebar look editor: a popover in a visible window, or a controller kept for drawing and driving
    /// in hidden runs. Its hues set the color of `space`, or of the space shown when nil.
    func presentSidebarLook(for space: SpaceID? = nil, from anchorView: NSView? = nil) {
        dismissSidebarLook()
        let controller = SidebarLookController(application: application, window: self, space: space)
        sidebarLook = controller
        // A hidden sidebar peeks out first, so the editor opens from the strip as it does from the docked sidebar;
        // the popover then keeps the peek out until it closes.
        if anchorView == nil {
            closeLibrary()
            peek.reveal()
        }
        let anchor: NSView = anchorView ??
            sidebar.spaceBar.chips.first(where: { $0.spaceID == controller.spaceID && !$0.isHiddenOrHasHiddenAncestor }) ?? sidebar.spaceBar
        guard !application.isHidden, anchor.window != nil else {
            _ = controller.view
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.delegate = controller
        controller.dismiss = { [weak popover] in popover?.performClose(nil) }
        // Buttons are flipped, so their top edge is minY; the editor opens above the bottom strip, where it has room
        // to grow, and AppKit moves it below only when the screen has no room above.
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
    }

    func dismissSidebarLook() {
        sidebarLook?.dismiss?()
        sidebarLook = nil
    }

    @objc func showSidebarLook(_ sender: Any?) {
        presentSidebarLook(for: (sender as? NSMenuItem)?.representedObject as? SpaceID)
    }
}
