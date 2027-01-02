// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The Library's sections, in the rail's order.
enum LibrarySection: String, CaseIterable {
    case media = "Media"
    case downloads = "Downloads"
    case archived = "Archived Tabs"

    /// Whether it lists files; Archived Tabs lists tabs instead.
    var isFiles: Bool { self != .archived }

    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .downloads: "arrow.down.circle"
        case .archived: "archivebox"
        }
    }

    /// What its search field asks for.
    var searchPrompt: String {
        switch self {
        case .media: "Search media"
        case .downloads: "Search downloads"
        case .archived: "Search archived tabs"
        }
    }
}

/// The Library's rail, down its leading edge under the window's buttons: one tall button for each section and Back at
/// its foot, at Arc's sizes. A click, or Space or Return once the keyboard is on a button, chooses its section; Up and
/// Down move the keyboard along the rail.
@MainActor
final class LibraryRail: NSView {
    static let width: CGFloat = 112
    static let buttonWidth: CGFloat = 97, leading: CGFloat = 8
    /// How far the first button sits from the top, clear of the window's buttons.
    static let top: CGFloat = 135
    static let buttonHeight: CGFloat = 80, gap: CGFloat = 20
    /// In a short window the gap gives way first, then the buttons.
    static let minimumGap: CGFloat = 8, minimumButtonHeight: CGFloat = 56
    static let backSide: CGFloat = 32
    /// How far Back's center sits above the bottom.
    static let backCenter: CGFloat = 24

    let buttons = LibrarySection.allCases.map { LibraryRailButton($0) }
    let backButton = LibraryBackButton()
    var onChoose: ((LibrarySection) -> Void)?
    var onDismiss: (() -> Void)?
    var chrome: SidebarChrome? {
        didSet {
            guard chrome != oldValue else { return }
            for button in buttons { button.chrome = chrome }
            backButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
        }
    }
    var accent = NSColor.controlAccentColor { didSet { for button in buttons { button.accent = accent } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("shelf.rail")
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Library section")
        for button in buttons {
            button.target = self
            button.action = #selector(chosen(_:))
            button.onMove = { [weak self, weak button] offset in if let button { self?.moveKeyboard(from: button, by: offset) } }
            button.onChoose = { [weak self, weak button] in if let button { self?.onChoose?(button.section) } }
            button.onDismiss = { [weak self] in self?.onDismiss?() }
            addSubview(button)
        }
        backButton.target = self
        backButton.action = #selector(back)
        addSubview(backButton)
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            backButton.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Self.backCenter),
        ])
        show(.media)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func button(for section: LibrarySection) -> LibraryRailButton { buttons.first { $0.section == section }! }

    var chosen: LibrarySection { buttons.first(where: \.isChosen)?.section ?? .media }

    func show(_ section: LibrarySection) {
        for button in buttons { button.isChosen = button.section == section }
    }

    @objc private func chosen(_ sender: LibraryRailButton) { onChoose?(sender.section) }

    @objc private func back() { onDismiss?() }

    private func moveKeyboard(from button: LibraryRailButton, by offset: Int) {
        guard let index = buttons.firstIndex(of: button), buttons.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(buttons[index + offset])
    }

    override var isFlipped: Bool { true }

    /// The buttons' height and the gap between them in a rail `height` tall.
    static func fit(_ count: Int, inHeight height: CGFloat) -> (button: CGFloat, gap: CGFloat) {
        let room = height - top - (backCenter + backSide / 2) - minimumGap
        let gaps = CGFloat(count - 1), count = CGFloat(count)
        let gap = min(Self.gap, max(minimumGap, (room - count * buttonHeight) / gaps))
        return (min(buttonHeight, max(minimumButtonHeight, ((room - gaps * gap) / count).rounded(.down))), gap.rounded(.down))
    }

    override func layout() {
        super.layout()
        let fit = Self.fit(buttons.count, inHeight: bounds.height)
        var y = Self.top
        for button in buttons {
            button.frame = NSRect(x: Self.leading, y: y, width: Self.buttonWidth, height: fit.button)
            y += fit.button + fit.gap
        }
    }

    /// The rail is set apart as Arc's is: a step lighter than the list beside it, with a line down its edge.
    override func draw(_ dirtyRect: NSRect) {
        Theme.adaptive(light: NSColor.white.withAlphaComponent(0.3), dark: NSColor.white.withAlphaComponent(0.035)).setFill()
        bounds.fill()
        Theme.sidebarDivider.setFill()
        NSRect(x: bounds.maxX - 0.5, y: 0, width: 0.5, height: bounds.height).fill()
    }
}

/// One section on the rail: its symbol over its name. The chosen one sits on the sidebar's selection plate with its
/// symbol in the space's accent.
@MainActor
final class LibraryRailButton: PillButton {
    static let corner: CGFloat = 12
    let section: LibrarySection
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            needsDisplay = true
            setAccessibilityValue(isChosen ? 1 : 0)
        }
    }
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }
    var onMove: ((Int) -> Void)?
    var onChoose: (() -> Void)?
    var onDismiss: (() -> Void)?

    init(_ section: LibrarySection) {
        self.section = section
        super.init(height: nil)
        // The rail lays its buttons out by frame.
        translatesAutoresizingMaskIntoConstraints = true
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .default
        identifier = NSUserInterfaceItemIdentifier("shelf.rail.\(section)")
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(section.rawValue)
        setAccessibilityValue(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Tab stops on the rail once, at the chosen section, and leaves it for the search from whichever button the
    // arrows reached.
    override var canBecomeKeyView: Bool { isChosen && super.canBecomeKeyView }

    override var nextValidKeyView: NSView? {
        var view = nextKeyView
        while let button = view as? LibraryRailButton { view = button.nextKeyView }
        return view.flatMap { $0.canBecomeKeyView ? $0 : $0.nextValidKeyView }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMove?(1)
        case 126: onMove?(-1)
        case 36, 49, 76: onChoose?()
        case 53: onDismiss?()
        default: super.keyDown(with: event)
        }
    }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner) }

    override func draw(_ dirtyRect: NSRect) {
        func plate(emphasized: Bool) -> SelectionStyle {
            SelectionStyle.plate(accent: accent, background: chrome?.background, appearance: effectiveAppearance,
                                 increaseContrast: chrome?.increaseContrast ?? false, emphasized: emphasized)
        }
        if isChosen {
            plate(emphasized: false).draw(in: shape)
        } else if hovering || isHighlighted {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            shape.fill()
        }
        let secondary = chrome?.secondary ?? .secondaryLabelColor
        let name = NSAttributedString(string: section.rawValue, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: isChosen ? NSColor.labelColor : secondary,
        ])
        let nameSize = name.size()
        guard let symbol = Theme.symbol(section.symbol, "", pointSize: 20, weight: .medium) else { return }
        // Symbols differ in height; each centers in the same box, so the names share a line.
        let box: CGFloat = 26, spacing: CGFloat = 5
        let top = ((bounds.height - box - spacing - nameSize.height) / 2).rounded()
        let frame = NSRect(x: ((bounds.width - symbol.size.width) / 2).rounded(), y: top + ((box - symbol.size.height) / 2).rounded(),
                           width: symbol.size.width, height: symbol.size.height)
        // The focused plate's edge is the accent as far as it reads on the plate, which the plain accent may not in Dark.
        ShelfDateFilterButton.tinted(symbol, isChosen ? plate(emphasized: true).edge : secondary)
            .draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        name.draw(at: NSPoint(x: ((bounds.width - nameSize.width) / 2).rounded(), y: top + box + spacing))
    }

    override func drawFocusRingMask() { shape.fill() }

    // The chosen plate's shadow falls below the button.
    override var clipsToBounds: Bool { get { false } set {} }
}

/// Back, at the rail's foot: returns to the tabs, as Escape does.
@MainActor
final class LibraryBackButton: BarButton {
    init() {
        super.init(side: LibraryRail.backSide, plateCorner: Theme.sidebarCorner)
        image = Theme.symbol("arrow.left", "Back to Tabs", pointSize: 15, weight: .medium)
        imagePosition = .imageOnly
        setAccessibilityLabel("Back to Tabs")
        toolTip = "Back to Tabs  Esc"
        identifier = NSUserInterfaceItemIdentifier("shelf.back")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
}
