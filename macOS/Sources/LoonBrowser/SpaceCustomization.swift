// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

/// Edit Space: one space's name, icon, color and archive time, then the sidebar's look, width and row height, which are
/// one setting for every space; or, for `editsProfile`, the name of its profile. Every control writes through the store
/// at once, so changes persist and every window showing what changed redraws.
@MainActor
final class SpaceCustomizationController: NSViewController, NSTextFieldDelegate {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let spaceID: SpaceID
    let editsProfile: Bool

    let nameField = PanelField()
    let profileNameField = NSTextField()
    /// Which engine draws the profile's pages and, for Chromium, what it cannot do yet.
    let engineLabel = NSTextField(wrappingLabelWithString: "")
    let emojiField = PanelField()
    private(set) var iconButtons: [NSButton] = []
    /// One dot per color in `Theme.accentPresets`, in the same order.
    private(set) var accentButtons: [NSButton] = []
    /// Any other color, from the system color panel.
    let accentWell = CustomColorDot()
    /// Neutral or Tinted Glass, for every space.
    let glassControl = NSSegmentedControl(labels: ["Neutral Glass", "Tinted Glass"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    /// The strength every space's color is drawn at; shown only under Tinted Glass.
    let strengthRow = NSStackView()
    let strengthSlider = SettingsSlider(value: SpaceSettings.defaultTintStrength * 100,
                                        minValue: SpaceSettings.tintStrengthRange.lowerBound * 100,
                                        maxValue: SpaceSettings.tintStrengthRange.upperBound * 100, target: nil, action: nil)
    let strengthLabel = NSTextField(labelWithString: "")
    let widthSlider = SettingsSlider(value: 260, minValue: SidebarWidth.minimum, maxValue: SidebarWidth.maximum,
                                     target: nil, action: nil)
    let widthLabel = NSTextField(labelWithString: "")
    let compactCheckbox = NSButton(checkboxWithTitle: "Compact sidebar", target: nil, action: nil)
    let archivePopup = NSPopUpButton()
    /// Closes the popover; nil where the panel is drawn without one.
    var dismiss: (() -> Void)?
    static let archiveChoices: [(String, TimeInterval?)] = [
        ("After 6 hours", 6 * 3600), ("After 12 hours", 12 * 3600), ("After 1 day", 86_400),
        ("After 1 week", 7 * 86_400), ("Never", nil),
    ]
    /// What VoiceOver calls each of `Theme.accentPresets`, in the same order.
    static let accentNames = ["Blue", "Teal", "Orange", "Pink", "Purple", "Green", "Sky Blue", "Gold"]
    static let width: CGFloat = 330
    static let margin: CGFloat = 16

    init(application: BrowserApplication, spaceID: SpaceID, editsProfile: Bool = false) {
        self.application = application
        self.spaceID = spaceID
        self.editsProfile = editsProfile
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The engine is chosen when the profile is made and never changes, so this only states it.
    static func engineDescription(_ engine: BrowserEngine) -> String {
        switch engine {
        case .webkit:
            "Pages open in WebKit, the engine Safari uses."
        case .chromium:
            "Pages open in Chromium, the engine Chrome uses. Not yet in Chromium profiles: a tab’s back and forward history after it sleeps or Loon restarts, extensions, the ad and tracker blocker, and H.264, AAC or DRM video. Private windows open on WebKit."
        }
    }

    var space: Space? { application.state.spaces[spaceID] }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11, weight: .medium)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func heading(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        return field
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 560))
        root.identifier = NSUserInterfaceItemIdentifier("customize")
        nameField.identifier = NSUserInterfaceItemIdentifier("customize.name")
        nameField.placeholderString = "Space name"
        nameField.delegate = self
        profileNameField.identifier = NSUserInterfaceItemIdentifier("customize.profileName")
        profileNameField.placeholderString = "Profile name"
        profileNameField.delegate = self
        if editsProfile { return loadProfileView(root) }

        // Rows of six equal buttons across the panel's width.
        let iconGrid = NSStackView()
        iconGrid.orientation = .vertical
        iconGrid.spacing = 6
        var iconRows: [NSStackView] = []
        var row: [NSView] = []
        func addRow() {
            let line = NSStackView(views: row)
            line.orientation = .horizontal
            line.distribution = .fillEqually
            line.spacing = 6
            iconGrid.addArrangedSubview(line)
            iconRows.append(line)
            row = []
        }
        for symbol in Theme.spaceSymbols {
            let button = IconChoiceButton(image: Theme.spaceIcon(symbol, name: symbol, size: 14, color: .labelColor),
                                          target: self, action: #selector(iconChosen(_:)))
            button.identifier = NSUserInterfaceItemIdentifier("customize.icon.\(symbol)")
            button.setAccessibilityLabel(symbol)
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            iconButtons.append(button)
            row.append(button)
            if row.count == 6 { addRow() }
        }
        // Share the last row with the emoji field rather than stretching one icon across the panel.
        let custom = NSStackView(views: row + [emojiField])
        custom.spacing = 6
        emojiField.placeholderString = "or type any emoji"
        emojiField.identifier = NSUserInterfaceItemIdentifier("customize.emoji")
        emojiField.delegate = self

        let colors = NSStackView()
        colors.spacing = 8
        for (index, color) in Theme.accentPresets.enumerated() {
            let button = SwatchButton(color: NSColor(color), size: 22, label: "\(Self.accentNames[index]) accent color")
            button.tag = index
            button.target = self
            button.action = #selector(accentChosen(_:))
            button.identifier = NSUserInterfaceItemIdentifier("customize.accent.\(index)")
            accentButtons.append(button)
            colors.addArrangedSubview(button)
        }
        accentWell.target = self
        accentWell.action = #selector(accentWellChanged)
        accentWell.identifier = NSUserInterfaceItemIdentifier("customize.accentWell")
        colors.addArrangedSubview(accentWell)

        archivePopup.addItems(withTitles: Self.archiveChoices.map(\.0))
        archivePopup.target = self
        archivePopup.action = #selector(settingsChanged)
        archivePopup.identifier = NSUserInterfaceItemIdentifier("customize.archive")

        glassControl.target = self
        glassControl.action = #selector(glassChosen)
        glassControl.identifier = NSUserInterfaceItemIdentifier("customize.glass")
        glassControl.segmentDistribution = .fillEqually
        glassControl.setAccessibilityLabel("Sidebar look")
        strengthSlider.isContinuous = true
        strengthSlider.takesKeyboardFocus = false
        strengthSlider.setAccessibilityLabel("Tint strength for every space")
        strengthSlider.target = self
        strengthSlider.action = #selector(strengthChanged)
        strengthSlider.identifier = NSUserInterfaceItemIdentifier("customize.strength")
        widthSlider.takesKeyboardFocus = false
        widthSlider.setAccessibilityLabel("Sidebar width for every space")
        widthSlider.target = self
        widthSlider.action = #selector(settingsChanged)
        widthSlider.identifier = NSUserInterfaceItemIdentifier("customize.width")
        compactCheckbox.target = self
        compactCheckbox.action = #selector(settingsChanged)
        compactCheckbox.identifier = NSUserInterfaceItemIdentifier("customize.compact")
        let widthRow = NSStackView()
        for (stack, name, slider, value) in [(strengthRow, "Strength", strengthSlider, strengthLabel),
                                             (widthRow, "Width", widthSlider, widthLabel)] {
            let title = label(name)
            title.widthAnchor.constraint(equalToConstant: 56).isActive = true
            slider.controlSize = .small
            value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            value.textColor = .secondaryLabelColor
            value.alignment = .right
            value.widthAnchor.constraint(equalToConstant: 44).isActive = true
            for view in [title, slider, value] { stack.addArrangedSubview(view) }
            stack.spacing = 8
        }

        let spaceHeading = heading("This space"), sidebarHeading = heading("Sidebar for every space")
        let stack = NSStackView(views: [
            spaceHeading,
            label("Name"), nameField,
            label("Icon"), iconGrid, custom,
            label("Color"), colors,
            label("Archive open tabs"), archivePopup,
            sidebarHeading,
            glassControl, strengthRow, widthRow, compactCheckbox,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for (view, space) in [(spaceHeading, 10), (nameField, 14), (custom, 14), (colors, 14), (archivePopup, 24),
                              (sidebarHeading, 10), (glassControl, 12), (strengthRow, 10),
                              (widthRow, 10)] as [(NSView, CGFloat)] {
            stack.setCustomSpacing(space, after: view)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        let full: [NSView] = [nameField, iconGrid, custom, glassControl, strengthRow, widthRow]
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ] + full.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        for button in row { button.widthAnchor.constraint(equalTo: iconButtons[0].widthAnchor).isActive = true }
        NSLayoutConstraint.activate(iconRows.map { $0.widthAnchor.constraint(equalTo: iconGrid.widthAnchor) })
        content = stack
        view = root
        reload()
    }

    private func loadProfileView(_ root: NSView) {
        let title = label("Profile name")
        engineLabel.identifier = NSUserInterfaceItemIdentifier("customize.engine")
        engineLabel.font = .systemFont(ofSize: 11)
        engineLabel.textColor = .secondaryLabelColor
        engineLabel.preferredMaxLayoutWidth = 228
        for view in [title, profileNameField, engineLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 260),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            profileNameField.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            profileNameField.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            profileNameField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            engineLabel.topAnchor.constraint(equalTo: profileNameField.bottomAnchor, constant: 10),
            engineLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            engineLabel.trailingAnchor.constraint(equalTo: profileNameField.trailingAnchor),
            engineLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        view = root
        reload()
        root.layoutSubtreeIfNeeded()
        preferredContentSize = root.fittingSize
        reload()
    }

    /// The space's part and the sidebar's, laid out in one column; nil for a profile's panel.
    private var content: NSStackView?
    /// Whether the strength was last shown, so state changes that leave the glass alone do not size the panel again.
    private var shownTinted: Bool?

    /// Shows the stored values, and sizes the panel to them when the glass changed since last shown.
    func reload() {
        guard isViewLoaded, let space, let profile = application.state.profiles[space.profileID] else { return }
        if nameField.currentEditor() == nil { nameField.stringValue = space.name }
        if editsProfile {
            if profileNameField.currentEditor() == nil { profileNameField.stringValue = profile.name }
            engineLabel.stringValue = Self.engineDescription(profile.engine)
            return
        }
        if emojiField.currentEditor() == nil { emojiField.stringValue = Theme.isPictureIcon(space.icon) ? "" : (space.icon ?? "") }
        for (button, symbol) in zip(iconButtons, Theme.spaceSymbols) {
            let chosen = space.icon == symbol
            button.state = chosen ? .on : .off
            (button as? IconChoiceButton)?.accent = NSColor(space.settings.accent)
            button.image = Theme.spaceIcon(symbol, name: symbol, size: 14,
                                           color: chosen ? NSColor(space.settings.accent) : .labelColor)
        }
        let accent = space.settings.accent
        let marked = Theme.accentPreset(near: accent)
        for button in accentButtons { button.state = button.tag == marked ? .on : .off }
        accentWell.color = NSColor(accent)
        accentWell.isChosen = marked == nil
        let tinted = application.sidebarGlass == .tinted
        glassControl.selectedSegment = tinted ? 1 : 0
        // The strength drawn, which a library from before the slider can hold outside its range; the slider shows the
        // nearest it offers until it is moved.
        let percent = (min(application.tintedLook(of: spaceID).alpha, SpaceSettings.tintStrengthRange.upperBound) * 100).rounded()
        strengthSlider.doubleValue = percent
        strengthLabel.stringValue = "\(Int(percent))%"
        // The width the sidebar is shown at: a library from an older build may hold a narrower or a wider one,
        // and a narrow window shows less than the widest.
        let windowWidth = window?.contentWidth ?? .greatestFiniteMagnitude
        widthSlider.maxValue = SidebarWidth.maximum(inWindowOfWidth: windowWidth)
        let width = SidebarViewController.shownWidth(application.state.sidebar.width, inWindowOfWidth: windowWidth)
        widthSlider.doubleValue = width
        widthLabel.stringValue = "\(Int(width)) pt"
        compactCheckbox.state = application.state.sidebar.isCompact ? .on : .off
        let archiveIndex = Self.archiveChoices.firstIndex { $0.1 == space.settings.archiveTemporaryTabsAfter }
        if let archiveIndex { archivePopup.selectItem(at: archiveIndex) }
        guard shownTinted != tinted, let content else { return }
        shownTinted = tinted
        strengthRow.isHidden = !tinted
        // A popover holds the view at the size it last asked for, so the view's own fitting size would never shrink;
        // the content's height is measured instead. Only the popover sizes the view: one sized here first sees no
        // change in the size asked for, stays as it was and clips the view's top.
        content.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: Self.width, height: content.fittingSize.height + 2 * Self.margin)
        if dismiss == nil { view.setFrameSize(preferredContentSize) }
    }

    private var window: BrowserWindowController? {
        application.windows.first { $0.spaceID == spaceID } ?? application.frontWindow
    }

    private func update(_ change: (inout SpaceSettings) -> Void) {
        guard var settings = space?.settings else { return }
        change(&settings)
        guard settings != space?.settings else { return }
        application.perform([.updateSpaceSettings(spaceID, settings)], in: window)
        reload()
    }

    @objc func iconChosen(_ sender: NSButton) {
        guard let index = iconButtons.firstIndex(of: sender) else { return }
        application.perform([.setSpaceIcon(spaceID, icon: Theme.spaceSymbols[index])], in: window)
        reload()
    }

    @objc func accentChosen(_ sender: NSButton) {
        applyAccent(Theme.accentPresets[sender.tag])
    }

    @objc func accentWellChanged() {
        applyAccent(RGBAColor(accentWell.color))
    }

    /// The space's one color, which Settings' and the welcome window's sidebar look editors set too.
    func applyAccent(_ accent: RGBAColor) {
        application.setAccent(accent, of: spaceID, in: window)
        reload()
    }

    @objc func glassChosen() {
        application.setSidebarGlass(glassControl.selectedSegment == 1 ? .tinted : .neutral, showing: spaceID, in: window)
        reload()
    }

    /// Whole percents only, so the stored strength is the one the label shows. A strength that could not be saved
    /// puts the slider back to the saved one.
    @objc func strengthChanged() {
        application.setSidebarStrength(strengthSlider.doubleValue.rounded() / 100, in: window)
        reload()
    }

    @objc func settingsChanged(_ sender: Any?) {
        var commands: [Command] = []
        // Only the width slider changes the width, so another setting never rewrites a stored width the slider
        // could not show (an older build's 160 pt shows as 180 and stays 160 until the width is moved).
        if (sender as AnyObject?) === widthSlider { commands.append(.setSidebarWidth(widthSlider.doubleValue.rounded())) }
        let compact = compactCheckbox.state == .on
        if compact != application.state.sidebar.isCompact { commands.append(.setCompactSidebar(compact)) }
        if !commands.isEmpty { application.perform(commands, in: window) }
        update { settings in
            settings.archiveTemporaryTabsAfter = Self.archiveChoices[max(0, archivePopup.indexOfSelectedItem)].1
        }
        reload()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let space else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case nameField where text != space.name:
            application.perform([.renameSpace(spaceID, name: text)], in: window)
        case profileNameField where text != application.state.profiles[space.profileID]?.name:
            application.perform([.renameProfile(space.profileID, name: text)], in: window)
        case emojiField:
            if let icon = Self.emojiIcon(from: text), icon != space.icon {
                application.perform([.setSpaceIcon(spaceID, icon: icon)], in: window)
            }
        default:
            break
        }
        reload()
    }

    /// The icon the emoji field holds: its last character, so an emoji typed or picked from Emoji & Symbols after
    /// the one shown replaces it rather than joining it. A character is a whole emoji, flags, skin tones and
    /// families included.
    static func emojiIcon(from text: String) -> String? {
        text.last { !$0.isWhitespace }.map(String.init)
    }

    /// An emoji takes effect as it is typed or picked, without Return, and the field then shows only it.
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === emojiField, let space,
              let icon = Self.emojiIcon(from: field.stringValue) else { return }
        if field.stringValue != icon { field.stringValue = icon }
        guard icon != space.icon else { return }
        application.perform([.setSpaceIcon(spaceID, icon: icon)], in: window)
        reload()
    }
}

/// A text field drawn as the sidebar draws its address field: a rounded fill with no border, the text inset from its
/// edges and centered in its height.
@MainActor
final class PanelField: NSTextField {
    static let height: CGFloat = 28

    override class var cellClass: AnyClass? {
        get { PanelFieldCell.self }
        set {}
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        lineBreakMode = .byTruncatingTail
        cell?.isScrollable = true
        font = .systemFont(ofSize: 13)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class PanelFieldCell: NSTextFieldCell {
    static let inset: CGFloat = 8
    static let radius: CGFloat = 8

    /// Where the text goes, which the field editor takes too: NSTextFieldCell would otherwise put it at the top
    /// left of the whole frame.
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font ?? .systemFont(ofSize: 13))
        let inner = rect.insetBy(dx: Self.inset, dy: 0)
        return NSRect(x: inner.minX, y: rect.minY + ((rect.height - lineHeight) / 2).rounded(), width: inner.width,
                      height: lineHeight)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.sidebarFill.setFill()
        NSBezierPath(roundedRect: cellFrame, xRadius: Self.radius, yRadius: Self.radius).fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                       event: NSEvent?) {
        super.edit(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }

    // The focus ring follows the rounded fill, not the field's square frame.
    override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect { cellFrame }
    override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSBezierPath(roundedRect: cellFrame, xRadius: Self.radius, yRadius: Self.radius).fill()
    }
}

/// Any color beside the eight: a dot the size of theirs that opens the system color panel. While the space's color is
/// none of the eight it shows that color, ringed as chosen; otherwise an empty circle with a plus.
@MainActor
final class CustomColorDot: NSColorWell {
    var isChosen = false { didSet { needsDisplay = true } }

    init(size: CGFloat = 22) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setAccessibilityLabel("Custom accent color")
        toolTip = "Custom accent color"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // A color well's alignment rect is otherwise inset from its frame, which made the dot larger than the eight beside it.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
        guard isChosen else {
            NSColor.secondaryLabelColor.setStroke()
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 3.5, dy: 3.5))
            circle.lineWidth = 1
            circle.stroke()
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: bounds.midX - 3.5, y: bounds.midY))
            plus.line(to: NSPoint(x: bounds.midX + 3.5, y: bounds.midY))
            plus.move(to: NSPoint(x: bounds.midX, y: bounds.midY - 3.5))
            plus.line(to: NSPoint(x: bounds.midX, y: bounds.midY + 3.5))
            plus.lineWidth = 1.25
            plus.stroke()
            return
        }
        color.setFill()
        dot.fill()
        NSColor.labelColor.setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 1.5
        ring.stroke()
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }
}

/// A space icon choice: a rounded well, filled like a selected favorite in the space's accent while chosen.
@MainActor
final class IconChoiceButton: NSButton {
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    convenience init(image: NSImage, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.image = image
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        setButtonType(.pushOnPushOff)
        translatesAutoresizingMaskIntoConstraints = false
    }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    /// The well is the whole frame. A button's alignment rect is otherwise inset from its frame by an amount that
    /// depends on its image, which made the wells differ in height.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if state == .on {
            let style = SelectionStyle.make(accent: accent, background: nil, appearance: effectiveAppearance)
            style.fill.setFill()
            shape.fill()
            style.edge.setStroke()
            shape.lineWidth = style.edgeWidth
            shape.stroke()
        } else {
            Theme.controlFill.setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }
}

/// A round accent swatch that shows a ring when chosen.
@MainActor
final class SwatchButton: NSButton {
    var color: NSColor { didSet { needsDisplay = true } }
    /// Whether Tab reaches the swatch with Keyboard Navigation off, as in Settings.
    var takesKeyboardFocus = false

    init(color: NSColor, size: CGFloat = 20, label: String = "Accent color") {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        title = ""
        setButtonType(.pushOnPushOff)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3)).fill()
        if state == .on {
            NSColor.labelColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    override var acceptsFirstResponder: Bool { takesKeyboardFocus ? isEnabled : super.acceptsFirstResponder }
    override var canBecomeKeyView: Bool {
        takesKeyboardFocus ? isEnabled && !isHiddenOrHasHiddenAncestor : super.canBecomeKeyView
    }
    // The focus ring follows the drawn circle, not the borderless button's square.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }
}

extension BrowserWindowController {
    /// Opens the customization panel for a space: a popover in a visible window, or a
    /// controller kept for drawing and driving in hidden runs. It opens above the space's button, or toward the page
    /// from `anchorView`, the space heading's Edit Space button, and returns the popover it shows.
    @discardableResult
    func presentCustomization(for id: SpaceID, editsProfile: Bool = false, from anchorView: NSView? = nil) -> NSPopover? {
        let controller = SpaceCustomizationController(application: application, spaceID: id, editsProfile: editsProfile)
        customization = controller
        let bar = sidebar.spaceBar
        // A hidden sidebar peeks out first, so the panel opens from the strip; the popover keeps the peek out.
        closeLibrary()
        peek.reveal()
        let anchor: NSView = anchorView ??
            bar.chips.first(where: { $0.isSelectedSpace && !$0.isHiddenOrHasHiddenAncestor }) ?? bar
        guard !application.isHidden, anchor.window != nil else {
            _ = controller.view
            return nil
        }
        return showCustomization(controller, from: anchor, opening: anchorView == nil ? .above : .right)
    }

    /// Shows the panel in a popover from a space button or, while the space buttons are hidden, from the bottom
    /// strip itself, opening above it, away from the window's nearer edge; or from the heading's Edit Space button,
    /// opening toward the page so it covers no part of the sidebar. A hidden run passes its own popover, since AppKit
    /// shows one only from a window on screen.
    @discardableResult
    func showCustomization(_ controller: SpaceCustomizationController, from anchor: NSView,
                           opening side: PopoverSide = .above, in popover: NSPopover = NSPopover()) -> NSPopover {
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.dismiss = { [weak popover] in popover?.performClose(nil) }
        popover.show(from: anchor, opening: side)
        return popover
    }
}
