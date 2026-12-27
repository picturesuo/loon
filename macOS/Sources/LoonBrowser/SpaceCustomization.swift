// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

/// Customization for one space (and the name of its profile), with the sidebar's look, width and row height,
/// which are one setting for every space. Every control writes through the store at once, so changes persist and every window
/// showing what changed redraws.
@MainActor
final class SpaceCustomizationController: NSViewController, NSTextFieldDelegate {
    unowned let application: BrowserApplication
    let spaceID: SpaceID
    let editsProfile: Bool

    let nameField = NSTextField()
    let profileNameField = NSTextField()
    /// Which engine draws the profile's pages and, for Chromium, what it cannot do yet.
    let engineLabel = NSTextField(wrappingLabelWithString: "")
    let emojiField = NSTextField()
    private(set) var iconButtons: [NSButton] = []
    private(set) var accentButtons: [NSButton] = []
    let accentWell: NSColorWell = {
        let well = NSColorWell(style: .minimal)
        well.setAccessibilityLabel("Custom accent color")
        well.toolTip = "Custom accent color"
        return well
    }()
    let sidebarLookButton = NSButton(title: "Sidebar Look…", target: nil, action: nil)
    /// Closes the popover; nil where the panel is drawn without one.
    var dismiss: (() -> Void)?
    /// The window the panel was opened in, which Sidebar Look… opens the editor in.
    weak var presenter: BrowserWindowController?
    let widthSlider = NSSlider(value: 260, minValue: SidebarWidth.minimum, maxValue: SidebarWidth.maximum, target: nil, action: nil)
    let widthLabel = NSTextField(labelWithString: "")
    let compactCheckbox = NSButton(checkboxWithTitle: "Compact sidebar", target: nil, action: nil)
    let archivePopup = NSPopUpButton()
    static let archiveChoices: [(String, TimeInterval?)] = [
        ("After 6 hours", 6 * 3600), ("After 12 hours", 12 * 3600), ("After 1 day", 86_400),
        ("After 1 week", 7 * 86_400), ("Never", nil),
    ]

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

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 560))
        root.identifier = NSUserInterfaceItemIdentifier("customize")

        func label(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 11, weight: .semibold)
            field.textColor = .secondaryLabelColor
            return field
        }

        nameField.identifier = NSUserInterfaceItemIdentifier("customize.name")
        nameField.placeholderString = "Space name"
        nameField.delegate = self
        profileNameField.identifier = NSUserInterfaceItemIdentifier("customize.profileName")
        profileNameField.placeholderString = "Profile name"
        profileNameField.delegate = self

        if editsProfile {
            let title = label("PROFILE NAME")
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
            return
        }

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

        let swatches = NSStackView()
        swatches.spacing = 6
        for (index, color) in Theme.accentPresets.enumerated() {
            let button = SwatchButton(color: NSColor(color))
            button.tag = index
            button.target = self
            button.action = #selector(accentChosen(_:))
            button.identifier = NSUserInterfaceItemIdentifier("customize.accent.\(index)")
            accentButtons.append(button)
            swatches.addArrangedSubview(button)
        }
        accentWell.target = self
        accentWell.action = #selector(accentWellChanged)
        accentWell.identifier = NSUserInterfaceItemIdentifier("customize.accentWell")
        swatches.addArrangedSubview(accentWell)

        sidebarLookButton.target = self
        sidebarLookButton.action = #selector(openSidebarLook)
        sidebarLookButton.identifier = NSUserInterfaceItemIdentifier("customize.sidebarLook")
        widthSlider.target = self
        widthSlider.action = #selector(settingsChanged)
        widthSlider.identifier = NSUserInterfaceItemIdentifier("customize.width")
        widthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        widthLabel.textColor = .secondaryLabelColor
        compactCheckbox.target = self
        compactCheckbox.action = #selector(settingsChanged)
        compactCheckbox.identifier = NSUserInterfaceItemIdentifier("customize.compact")
        archivePopup.addItems(withTitles: Self.archiveChoices.map(\.0))
        archivePopup.target = self
        archivePopup.action = #selector(settingsChanged)
        archivePopup.identifier = NSUserInterfaceItemIdentifier("customize.archive")

        let widthRow = NSStackView(views: [widthSlider, widthLabel])
        let stack = NSStackView(views: [
            label("SPACE"), nameField,
            label("ICON"), iconGrid, custom,
            label("ACCENT"), swatches,
            label("SIDEBAR LOOK"), sidebarLookButton,
            label("SIDEBAR WIDTH · ALL SPACES"), widthRow, compactCheckbox,
            label("ARCHIVE OPEN TABS"), archivePopup,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: nameField)
        stack.setCustomSpacing(14, after: custom)
        stack.setCustomSpacing(14, after: swatches)
        stack.setCustomSpacing(14, after: sidebarLookButton)
        stack.setCustomSpacing(14, after: compactCheckbox)
        stack.setCustomSpacing(14, after: archivePopup)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            root.widthAnchor.constraint(equalToConstant: 330),
            iconGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            custom.widthAnchor.constraint(equalTo: stack.widthAnchor),
            widthSlider.widthAnchor.constraint(equalToConstant: 220),
        ])
        for button in row { button.widthAnchor.constraint(equalTo: iconButtons[0].widthAnchor).isActive = true }
        NSLayoutConstraint.activate(iconRows.map { $0.widthAnchor.constraint(equalTo: iconGrid.widthAnchor) })
        view = root
        reload()
        // As tall as its contents.
        root.setFrameSize(root.fittingSize)
        preferredContentSize = root.fittingSize
    }

    /// Shows the stored values.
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

    /// The space's one color, which the sidebar look editor's hues set too.
    func applyAccent(_ accent: RGBAColor) {
        application.setAccent(accent, of: spaceID, in: window)
        reload()
    }

    /// Hands over to the sidebar look editor, in the window this panel belongs to.
    @objc func openSidebarLook() {
        guard let window = presenter ?? window else { return }
        dismiss?()
        window.presentSidebarLook(for: spaceID)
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
    /// controller kept for drawing and driving in hidden runs.
    func presentCustomization(for id: SpaceID, editsProfile: Bool = false) {
        let controller = SpaceCustomizationController(application: application, spaceID: id, editsProfile: editsProfile)
        controller.presenter = self
        customization = controller
        let bar = sidebar.spaceBar
        // A hidden sidebar peeks out first, so the panel opens from the strip; the popover keeps the peek out.
        closeLibrary()
        peek.reveal()
        let anchor: NSView =
            bar.chips.first(where: { $0.isSelectedSpace && !$0.isHiddenOrHasHiddenAncestor }) ?? bar
        guard !application.isHidden, anchor.window != nil else {
            _ = controller.view
            return
        }
        showCustomization(controller, from: anchor)
    }

    /// Shows the panel in a popover from a space button or, while the space buttons are hidden, from the bottom
    /// strip itself. A hidden run passes its own popover, since AppKit shows one only from a window on screen.
    @discardableResult
    func showCustomization(_ controller: SpaceCustomizationController, from anchor: NSView,
                           in popover: NSPopover = NSPopover()) -> NSPopover {
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.dismiss = { [weak popover] in popover?.performClose(nil) }
        // The panel opens above the bottom strip, away from the window's nearer edge; AppKit flips it only when the
        // screen has no room there. Buttons are flipped, so their top edge is minY; the strip's is maxY.
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
        return popover
    }
}
