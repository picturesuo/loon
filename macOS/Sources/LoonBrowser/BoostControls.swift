// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The Boost editor's card, floating over the page's top-right corner. Its fill and edge are drawn rather than set
/// on the layer, so the window's offscreen snapshot shows it too.
@MainActor
final class BoostPanelView: NSView {
    static let width: CGFloat = 256
    static let corner: CGFloat = 16
    var onCancel: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shadow = Theme.cardShadow(alpha: 0.22, blur: 20, y: -4)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Boost")
        identifier = NSUserInterfaceItemIdentifier("boost.panel")
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        castShadowFromOutline(cornerRadius: Self.corner)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.corner, yRadius: Self.corner)
        Theme.sheetFill.setFill()
        shape.fill()
        SiteControlsBackground.outline.setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // The page under the panel still hears the pointer move, and WebKit sets the page's cursor except where AppKit
    // found a cursor rect. Views in the panel with a cursor rect of their own keep it.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// The Boost's CSS. A text view sets the text cursor itself, without a cursor rect, so the page under the panel would
/// set its own over it; the scroll view's `documentCursor` is a cursor rect.
final class BoostCodeView: NSTextView {
    override func cursorUpdate(with event: NSEvent) { superview?.cursorUpdate(with: event) }
}

/// A rounded control of the Boost panel and Settings: a name at the leading edge, what it is set to after it, and a
/// symbol at the trailing edge. Lit (`isOn`) in the accent while it is in effect.
@MainActor
class BoostTile: NSButton {
    enum Form {
        /// A row as wide as its place.
        case tile
        /// Sized to its words, or to what it is set to: Reset, Edit, a profile. A button's symbol comes before them, a
        /// menu's arrows after.
        case pill
        /// Only what it is set to and its symbol, with no fill of its own, on a `SettingTile`.
        case plain
    }
    /// How a pill stands out from the ones beside it.
    enum Tone {
        /// Words in the accent, on its tint.
        case accent
        /// Plain words on the tiles' own fill, beside a pill that is the likelier choice.
        case quiet
        /// The one choice a page asks for: the accent itself.
        case solid
        /// Something that cannot be undone: red words on the tiles' own fill.
        case destructive
    }
    static let height: CGFloat = 36
    static let corner: CGFloat = 10
    /// The height of a pill, and of a plain control on a tile.
    static let pillHeight: CGFloat = 26
    static let fill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.05), dark: NSColor.white.withAlphaComponent(0.08))
    var label: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(label) } }
    var value = "" { didSet { if value != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    /// What VoiceOver reads for `value` when the drawn value is a short sample, such as "AA" for Uppercase.
    var spokenValue: String?
    var symbol: String? { didSet { needsDisplay = true } }
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    let form: Form
    let tone: Tone
    private var hovering = false

    static let destructiveInk = Theme.adaptive(light: NSColor(srgbRed: 0.84, green: 0, blue: 0.08, alpha: 1),
                                               dark: NSColor(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1))

    init(label: String, symbol: String?, form: Form = .tile, tone: Tone = .accent) {
        self.label = label
        self.symbol = symbol
        self.form = form
        self.tone = tone
        super.init(frame: .zero)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        heightAnchor.constraint(equalToConstant: form == .tile ? Self.height : Self.pillHeight).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityValue() -> Any? { value.isEmpty ? nil : spokenValue ?? value }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    private var labelFont: NSFont { .systemFont(ofSize: form == .pill ? 12 : 13, weight: form == .pill ? .semibold : .medium) }
    private static let valueFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    /// From a plain control's edges to what it draws, which its hover fill covers.
    private static let plainInset: CGFloat = 8

    override var intrinsicContentSize: NSSize {
        switch form {
        case .tile: return NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
        case .pill:
            let text = (pillWords as NSString).size(withAttributes: [.font: labelFont]).width
            // Matches draw(): 10 points each side of the words, and the glyph's own width plus its 4-point gap.
            return NSSize(width: ceil(text) + 22 + (glyph.map { ceil($0.size.width) + 4 } ?? 0), height: Self.pillHeight)
        case .plain:
            guard !value.isEmpty else { return NSSize(width: Self.pillHeight, height: Self.pillHeight) }
            let text = (value as NSString).size(withAttributes: [.font: Self.valueFont]).width
            return NSSize(width: ceil(text) + 1 + 2 * Self.plainInset + (glyph.map { $0.size.width + 6 } ?? 0), height: Self.pillHeight)
        }
    }

    var shape: NSBezierPath {
        let radius = form == .tile ? Self.corner : bounds.height / 2
        return NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
    }

    /// An accent pill stays in the accent while it can act.
    private var isLit: Bool { isOn || (form == .pill && isEnabled && tone == .accent) }
    private var pillWords: String { value.isEmpty ? label : value }
    /// Whether a pill's symbol follows its words.
    var symbolTrails: Bool { false }

    private var isSolid: Bool { form == .pill && isEnabled && tone == .solid }

    private var ink: NSColor {
        guard isEnabled else { return .tertiaryLabelColor }
        guard form == .pill else { return .labelColor }
        return switch tone {
        case .accent: .controlAccentColor
        case .quiet: .labelColor
        case .solid: .alternateSelectedControlTextColor
        case .destructive: Self.destructiveInk
        }
    }

    private var glyph: NSImage? {
        let pointSize: CGFloat = switch form { case .tile: 13; case .pill: 11; case .plain: value.isEmpty ? 13 : 11 }
        return symbol.flatMap { Theme.symbol($0, label, pointSize: pointSize, weight: .semibold) }?
            .inked(!isEnabled ? .tertiaryLabelColor : isLit ? .controlAccentColor : tone == .destructive ? Self.destructiveInk : .secondaryLabelColor)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        if form != .plain {
            (isLit ? accent.withAlphaComponent(0.16) : isSolid ? accent : Self.fill).setFill()
            shape.fill()
        }
        if isEnabled && (isHighlighted || hovering) {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            shape.fill()
        }
        let glyph = glyph
        func drawGlyph(at x: CGFloat) {
            guard let glyph else { return }
            glyph.draw(in: NSRect(x: x, y: (bounds.height - glyph.size.height) / 2, width: glyph.size.width, height: glyph.size.height))
        }
        if form == .plain, value.isEmpty {
            drawGlyph(at: (bounds.width - (glyph?.size.width ?? 0)) / 2)
            return
        }
        var leading: CGFloat = form == .plain ? Self.plainInset : 12
        var trailing = bounds.width - leading
        if form != .plain {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let words = NSAttributedString(string: form == .pill ? pillWords : label,
                                           attributes: [.font: labelFont, .foregroundColor: ink, .paragraphStyle: style])
            let size = words.size()
            if form == .pill {
                let gap: CGFloat = glyph.map { $0.size.width + 4 } ?? 0
                let width = min(size.width, bounds.width - 20 - gap)
                let x = (bounds.width - width - gap) / 2
                drawGlyph(at: symbolTrails ? x + width + 4 : x)
                words.draw(with: NSRect(x: symbolTrails ? x : x + gap, y: (bounds.height - size.height) / 2, width: ceil(width), height: size.height),
                           options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                return
            }
            words.draw(at: NSPoint(x: leading, y: (bounds.height - size.height) / 2))
            leading += size.width + 8
        }
        if let glyph {
            trailing -= glyph.size.width
            drawGlyph(at: trailing)
            trailing -= form == .plain ? 6 : 8
        }
        if !value.isEmpty {
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            style.lineBreakMode = .byTruncatingTail
            let shown = NSAttributedString(string: value, attributes: [
                .font: Self.valueFont, .paragraphStyle: style,
                .foregroundColor: isEnabled ? (isOn ? accent : NSColor.secondaryLabelColor) : NSColor.tertiaryLabelColor])
            let height = shown.size().height
            shown.draw(with: NSRect(x: leading, y: (bounds.height - height) / 2, width: max(trailing - leading, 0), height: height),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override func drawFocusRingMask() { shape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// A tile whose click opens its choices in a menu under it, the current one ticked: Size and Case, a profile's search
/// engine, or, plain, the dots on a Boost.
@MainActor
final class BoostMenuTile: BoostTile {
    var choices: () -> [SiteSettingRow.Choice] = { [] }
    private var shownChoices: [SiteSettingRow.Choice] = []

    override var symbolTrails: Bool { true }

    init(label: String, symbol: String = "chevron.up.chevron.down", form: Form = .tile, tone: Tone = .accent) {
        super.init(label: label, symbol: symbol, form: form, tone: tone)
        target = self
        action = #selector(showChoices)
        setAccessibilityHelp("Shows the choices")
    }

    required init?(coder: NSCoder) { nil }

    func choicesMenu() -> NSMenu {
        shownChoices = choices()
        let menu = NSMenu(title: label)
        menu.autoenablesItems = false
        for (index, choice) in shownChoices.enumerated() {
            let item = NSMenuItem(title: choice.title, action: #selector(choiceMade(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = choice.isSelected ? .on : .off
            item.isEnabled = choice.isEnabled
            if choice.startsGroup { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        return menu
    }

    var choiceTitles: [String] { choices().map(\.title) }

    /// Chooses `title`, as picking it in the tile's menu does. False when there is no such choice or it is off.
    @discardableResult
    func choose(_ title: String) -> Bool {
        let menu = choicesMenu()
        guard let item = menu.item(withTitle: title), item.isEnabled else { return false }
        choiceMade(item)
        return true
    }

    @objc private func choiceMade(_ item: NSMenuItem) {
        guard shownChoices.indices.contains(item.tag) else { return }
        shownChoices[item.tag].run()
    }

    @objc func showChoices() {
        let menu = choicesMenu()
        guard window?.isVisible == true else { return }
        menu.minimumWidth = bounds.width
        // Buttons are flipped: just under the tile's bottom edge.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }
}

/// A quiet rounded well around a grid of fonts or a row of swatches, or around the CSS filling it edge to edge.
@MainActor
final class BoostWell: NSView {
    static let corner: CGFloat = 12

    /// `sideInset` stretches `content` across the well, that far from its sides; nil centers it at its own width.
    init(content: NSView, sideInset: CGFloat? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            content.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
        if let sideInset { content.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * sideInset).isActive = true }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        BoostTile.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner).fill()
    }
}

/// A tile of Settings: a setting's name, a second line under it when it has one, and its controls at the trailing edge.
/// A click anywhere on a tile with a switch and one line flips the switch, as a click on a checkbox's words does.
@MainActor
class SettingTile: NSView {
    static let tallHeight: CGFloat = 48
    let titleLabel: NSTextField
    let detailLabel: NSTextField?
    private let toggle: NSSwitch?
    private var trailingEdge: NSLayoutConstraint?
    /// How far the last control stays from the tile's edge.
    var trailingInset: CGFloat {
        get { -(trailingEdge?.constant ?? 0) }
        set { trailingEdge?.constant = -newValue }
    }

    /// `icon` is drawn as it is, in place of `symbol`. `stretches` gives the controls the whole width beside the name,
    /// for a slider. `wraps` lets a long name take more lines, and the tile more height, rather than be cut short.
    init(_ title: String, detail: String? = nil, symbol: String? = nil, icon: NSImage? = nil, tall: Bool = false,
         controls: [NSView] = [], stretches: Bool = false, wraps: Bool = false, trailingInset: CGFloat = 12) {
        titleLabel = wraps ? NSTextField(wrappingLabelWithString: title) : NSTextField(labelWithString: title)
        detailLabel = detail.map { NSTextField(labelWithString: $0) }
        toggle = detail == nil ? controls.lazy.compactMap { $0 as? NSSwitch }.first : nil
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        detailLabel?.font = .systemFont(ofSize: 11)
        detailLabel?.textColor = .secondaryLabelColor
        let names = NSStackView(views: [titleLabel] + (detailLabel.map { [$0] } ?? []))
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        for label in [titleLabel, detailLabel].compactMap({ $0 }) {
            if !wraps { label.lineBreakMode = .byTruncatingTail }
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let trailing = NSStackView(views: controls)
        trailing.spacing = 8
        let image = icon ?? symbol.map { Theme.symbol($0, title, pointSize: 13, weight: .semibold) ?? NSImage() }
        let picture = image.map { image in
            let view = NSImageView(image: image)
            view.contentTintColor = .secondaryLabelColor
            view.setAccessibilityElement(false)
            return view
        }
        for view in [picture, names, trailing].compactMap({ $0 }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        if let picture {
            picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12).isActive = true
            names.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 8).isActive = true
        } else {
            names.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12).isActive = true
        }
        let trailingEdge = trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset)
        self.trailingEdge = trailingEdge
        let height = detail != nil || tall ? Self.tallHeight : BoostTile.height
        NSLayoutConstraint.activate([
            trailingEdge,
            stretches || wraps ? trailing.leadingAnchor.constraint(equalTo: names.trailingAnchor, constant: 8)
                : trailing.leadingAnchor.constraint(greaterThanOrEqualTo: names.trailingAnchor, constant: 8),
        ])
        if wraps {
            // The controls keep their own width and the name fills the rest, which is the width it wraps at.
            trailing.setHuggingPriority(.required, for: .horizontal)
            controls.forEach { $0.setContentHuggingPriority(.required, for: .horizontal) }
            let fitted = heightAnchor.constraint(equalToConstant: height)
            fitted.priority = .defaultLow
            NSLayoutConstraint.activate([
                titleLabel.widthAnchor.constraint(equalTo: names.widthAnchor), fitted,
                heightAnchor.constraint(greaterThanOrEqualToConstant: height),
                names.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 9),
            ])
        } else {
            heightAnchor.constraint(equalToConstant: height).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    /// False for a tile inside a card that paints the fill for both.
    var paintsCard = true

    override func draw(_ dirtyRect: NSRect) {
        guard paintsCard else { return }
        BoostTile.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: BoostTile.corner, yRadius: BoostTile.corner).fill()
    }

    override func mouseUp(with event: NSEvent) {
        guard let toggle, toggle.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return super.mouseUp(with: event)
        }
        toggle.performClick(nil)
    }
}

/// One font of the Boost's grid: "Aa" drawn in that font, lit while the page uses it.
@MainActor
final class BoostFontTile: NSButton {
    static let size = NSSize(width: 40, height: 34)
    let family: String
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    private var hovering = false

    init(family: String) {
        self.family = family
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
        toolTip = family
        setAccessibilityLabel(family)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.size.width),
                                     heightAnchor.constraint(equalToConstant: Self.size.height)])
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8) }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        if isOn {
            accent.withAlphaComponent(0.16).setFill()
            shape.fill()
            accent.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        } else if isHighlighted || hovering {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            shape.fill()
        }
        let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 16) ?? .systemFont(ofSize: 16)
        let sample = NSAttributedString(string: "Aa", attributes: [.font: font, .foregroundColor: isOn ? accent : NSColor.labelColor])
        let size = sample.size()
        sample.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func drawFocusRingMask() { shape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// A round choice of color: a tint for the page or the sidebar, or the launcher's highlight.
@MainActor
final class BoostSwatch: NSButton {
    enum Fill: Equatable {
        case color(NSColor)
        /// Takes the color off.
        case none
        /// Several colors in one: each space's own.
        case several([NSColor])
        /// Opens the way to any other color.
        case add
    }
    static let side: CGFloat = 28
    var fill: Fill { didSet { if fill != oldValue { needsDisplay = true } } }
    /// The `#rrggbb` a Boost saves for the swatch, nil for none.
    let color: String?
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }

    convenience init(color: String?, name: String) {
        self.init(fill: color.flatMap(Boost.color(hex:)).map(Fill.color) ?? .none, hex: color, name: name)
    }

    init(fill: Fill, hex: String? = nil, name: String) {
        self.fill = fill
        color = hex
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
        toolTip = name
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.side),
                                     heightAnchor.constraint(equalToConstant: Self.side)])
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func accessibilityRole() -> NSAccessibility.Role? { fill == .add ? .button : .radioButton }
    override func accessibilityValue() -> Any? { fill == .add ? nil : isOn ? 1 : 0 }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        func edge() {
            NSColor.black.withAlphaComponent(0.12).setStroke()
            dot.lineWidth = 0.5
            dot.stroke()
        }
        switch fill {
        case .color(let color):
            color.setFill()
            dot.fill()
            edge()
        case .several(let colors):
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            for (index, color) in colors.enumerated() {
                let slice = 360 / CGFloat(colors.count)
                let wedge = NSBezierPath()
                wedge.move(to: center)
                wedge.appendArc(withCenter: center, radius: dot.bounds.width / 2, startAngle: CGFloat(index) * slice - 90,
                                endAngle: CGFloat(index + 1) * slice - 90)
                wedge.close()
                color.setFill()
                wedge.fill()
            }
            edge()
        case .add:
            if let plus = Theme.symbol("plus", "", pointSize: 13, weight: .medium)?.inked(.secondaryLabelColor) {
                plus.draw(in: NSRect(x: bounds.midX - plus.size.width / 2, y: bounds.midY - plus.size.height / 2,
                                     width: plus.size.width, height: plus.size.height))
            }
        case .none:
            BoostTile.fill.setFill()
            dot.fill()
            NSColor.secondaryLabelColor.setStroke()
            let slash = NSBezierPath()
            let inset = bounds.insetBy(dx: 9, dy: 9)
            slash.move(to: NSPoint(x: inset.minX, y: inset.maxY))
            slash.line(to: NSPoint(x: inset.maxX, y: inset.minY))
            slash.lineWidth = 1.5
            slash.lineCapStyle = .round
            slash.stroke()
        }
        if isOn {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            NSColor.labelColor.setStroke()
            ring.stroke()
        }
    }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// The tint picker: hue across, from pale at the top to full color at the bottom. A click or drag picks the color
/// under the pointer; with the keyboard, the arrows move the knob.
@MainActor
final class BoostColorPad: NSView {
    static let height: CGFloat = 96
    static let corner: CGFloat = 12
    /// The lowest saturation the pad offers, at its top edge: paler still would tint the page with nothing.
    static let palest: CGFloat = 0.2
    /// The picked color as hue and saturation, nil while the page has no tint.
    var picked: (hue: CGFloat, saturation: CGFloat)? { didSet { needsDisplay = true } }
    var onPick: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.colorWell)
        setAccessibilityLabel("Tint color")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func drawFocusRingMask() { shape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func accessibilityValue() -> Any? { picked.map { Boost.hex(Self.color($0.hue, $0.saturation)) } ?? "None" }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner) }

    static func color(_ hue: CGFloat, _ saturation: CGFloat) -> NSColor {
        NSColor(hue: hue, saturation: saturation, brightness: 1, alpha: 1)
    }

    /// Where `hex` sits on the pad, nil for no tint. Shades of grey sit at the pale top.
    static func position(of hex: String?) -> (hue: CGFloat, saturation: CGFloat)? {
        guard let color = hex.flatMap(Boost.color(hex:)) else { return nil }
        return (color.hueComponent, max(palest, color.saturationComponent))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let hues = (0...6).map { Self.color(CGFloat($0) / 6, 1) }
        NSGradient(colors: hues)?.draw(in: bounds, angle: 0)
        // The view is flipped, so 90 degrees starts the white wash at the top edge.
        NSGradient(starting: NSColor.white.withAlphaComponent(1 - Self.palest), ending: NSColor.white.withAlphaComponent(0))?
            .draw(in: bounds, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.1).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: Self.corner, yRadius: Self.corner)
        edge.lineWidth = 0.5
        edge.stroke()
        guard let picked else { return }
        let center = point(for: picked)
        let knob = NSBezierPath(ovalIn: NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18))
        NSGraphicsContext.saveGraphicsState()
        Theme.cardShadow(alpha: 0.3, blur: 4, y: -1).set()
        Self.color(picked.hue, picked.saturation).setFill()
        knob.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        knob.lineWidth = 3
        knob.stroke()
    }

    func point(for picked: (hue: CGFloat, saturation: CGFloat)) -> NSPoint {
        let inset = bounds.insetBy(dx: 9, dy: 9)
        return NSPoint(x: inset.minX + picked.hue * inset.width,
                       y: inset.minY + (picked.saturation - Self.palest) / (1 - Self.palest) * inset.height)
    }

    /// The color at `point`, in the pad's coordinates.
    func pick(at point: NSPoint) {
        let inset = bounds.insetBy(dx: 9, dy: 9)
        let x = min(max((point.x - inset.minX) / max(inset.width, 1), 0), 1)
        let y = min(max((point.y - inset.minY) / max(inset.height, 1), 0), 1)
        choose(hue: x, saturation: Self.palest + y * (1 - Self.palest))
    }

    private func choose(hue: CGFloat, saturation: CGFloat) {
        // A hue of 1 is red again; keep the knob at the edge it was dragged to.
        picked = (min(max(hue, 0), 1), min(max(saturation, Self.palest), 1))
        let hex = Boost.hex(Self.color(picked!.hue, picked!.saturation))
        onPick?(hex)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pick(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) { pick(at: convert(event.locationInWindow, from: nil)) }

    override func keyDown(with event: NSEvent) {
        let current = picked ?? (0, 1)
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 0.1 : 0.02
        switch event.specialKey {
        case .leftArrow?: choose(hue: current.hue - step, saturation: current.saturation)
        case .rightArrow?: choose(hue: current.hue + step, saturation: current.saturation)
        case .upArrow?: choose(hue: current.hue, saturation: current.saturation - step)
        case .downArrow?: choose(hue: current.hue, saturation: current.saturation + step)
        default: super.keyDown(with: event)
        }
    }
}

/// A swatch that shows whether it is the chosen one, in the Boost panel's form or the sidebar popover's.
@MainActor
protocol MarkedSwatch: NSButton {
    var isOn: Bool { get set }
}

extension BoostSwatch: MarkedSwatch {}

extension SwatchButton: MarkedSwatch {
    var isOn: Bool {
        get { state == .on }
        set { state = newValue ? .on : .off }
    }
}

extension Boost {
    /// A `#rrggbb` tint as a color, nil for anything else.
    static func color(hex: String) -> NSColor? {
        guard hex.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    /// `color` as the `#rrggbb` a tint is saved as.
    static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", channels[0], channels[1], channels[2])
    }
}
