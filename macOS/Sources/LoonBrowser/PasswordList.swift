// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Loon's list of saved accounts under a sign-in field: a view of Loon's own over the page, never page markup, so a
/// page can neither draw over it nor hide it under something else. It never takes the keyboard: the field keeps it, and
/// the page's password script hands Loon only ↓, ↑, Return and Escape while the list is open (`PagePasswords`).
@MainActor
final class PasswordList: NSView {
    struct Row: Equatable {
        let user: String
        /// The address it was saved on, under the name, only when it is not the field's own: the page already says that.
        let site: String?
        /// When it was saved, at the trailing edge.
        let date: String
    }

    let rows: [Row]
    /// The place ↓ and ↑ moved to, which Return presses: a row, or `rows.count` for Passwords…. The pointer only shows
    /// where it is, since the page hears of no hover and Return there sends the form.
    private(set) var chosen: Int?
    /// A row was clicked, or Return pressed on the chosen one.
    var onPick: (Int) -> Void = { _ in }
    /// Passwords… was pressed: clicked, chosen with Return or pressed by VoiceOver.
    var onSettings: () -> Void = {}

    private let stack = NSStackView()
    private var rowViews: [RowView] = []
    private let foot: RowView

    static let minimumWidth: CGFloat = 240

    init(rows: [Row]) {
        self.rows = rows
        foot = RowView(title: "Passwords…", site: nil, date: nil, icon: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        let shade = NSShadow()
        shade.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shade.shadowBlurRadius = 11
        shade.shadowOffset = NSSize(width: 0, height: -4)
        shadow = shade
        identifier = NSUserInterfaceItemIdentifier("passwords.list")
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Saved passwords")

        let icon = Theme.symbol("key.horizontal", "Saved password", pointSize: 12, weight: .medium)
        rowViews = rows.enumerated().map { index, row in
            let view = RowView(title: row.user, site: row.site, date: row.date, icon: icon)
            view.identifier = NSUserInterfaceItemIdentifier("passwords.list.row.\(index)")
            return view
        }
        foot.identifier = NSUserInterfaceItemIdentifier("passwords.list.settings")
        for (index, view) in rowViews.enumerated() { view.onPress = { [weak self] in self?.onPick(index) } }
        foot.onPress = { [weak self] in self?.onSettings() }
        let line = NSBox()
        line.boxType = .separator
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 4, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in rowViews as [NSView] + [line, foot] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(5, after: rowViews.last ?? line)
        stack.setCustomSpacing(3, after: line)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ] + (rowViews as [NSView] + [foot]).map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -10) }
          + [line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -26)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.sheetFill.cgColor
        layer?.borderColor = Theme.hairline.cgColor
    }

    /// Its height for `width`, all rows shown.
    func height(for width: CGFloat) -> CGFloat {
        frame.size.width = width
        layoutSubtreeIfNeeded()
        return stack.fittingSize.height
    }

    private var places: [RowView] { rowViews + [foot] }

    /// Moves the choice down (`by` 1) or up (-1) through the rows and Passwords…, stopping at the ends; the first ↓
    /// chooses the first row. VoiceOver says what is chosen.
    func move(by step: Int) {
        let last = places.count - 1
        let index = chosen.map { min(max($0 + step, 0), last) } ?? (step > 0 ? 0 : last)
        chosen = index
        for (place, view) in places.enumerated() { view.isChosen = place == index }
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        NSAccessibility.post(element: places[index], notification: .announcementRequested,
                             userInfo: [.announcement: places[index].accessibilityLabel() ?? "", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Return on the chosen place: fills its account, or opens Passwords….
    func pressChosen() {
        if let chosen { places[chosen].onPress() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for view in places { view.isHovered = view.frame(in: self).contains(point) }
    }

    override func mouseExited(with event: NSEvent) { for view in places { view.isHovered = false } }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        places.first { $0.frame(in: self).contains(point) }?.onPress()
    }

    /// A row: a key, a name with the address under it where that is another, and the date it was saved at the trailing
    /// edge; or the foot, Passwords….
    final class RowView: NSView {
        let titleLabel: NSTextField
        let siteLabel: NSTextField?
        let dateLabel: NSTextField?
        private let isFoot: Bool
        var isChosen = false { didSet { if isChosen != oldValue { setAccessibilitySelected(isChosen); update() } } }
        var isHovered = false { didSet { if isHovered != oldValue { update() } } }
        var onPress: () -> Void = {}

        init(title: String, site: String?, date: String?, icon: NSImage?) {
            titleLabel = NSTextField(labelWithString: title)
            siteLabel = site.map { NSTextField(labelWithString: $0) }
            dateLabel = date.map { NSTextField(labelWithString: $0) }
            isFoot = date == nil
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 7
            titleLabel.font = .systemFont(ofSize: isFoot ? 12 : 13)
            titleLabel.lineBreakMode = .byTruncatingMiddle
            siteLabel?.font = .systemFont(ofSize: 11)
            siteLabel?.lineBreakMode = .byTruncatingMiddle
            dateLabel?.font = .systemFont(ofSize: 12)
            dateLabel?.alignment = .right
            dateLabel?.setContentHuggingPriority(.required, for: .horizontal)
            dateLabel?.setContentCompressionResistancePriority(.required, for: .horizontal)
            let text = NSStackView(views: [titleLabel] + (siteLabel.map { [$0] } ?? []))
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            let image = icon.map { image in
                let view = NSImageView(image: image)
                view.contentTintColor = .secondaryLabelColor
                view.setContentHuggingPriority(.required, for: .horizontal)
                return view
            }
            let row = NSStackView(views: (image.map { [$0] } ?? []) + [text])
            row.spacing = 10
            if let dateLabel { row.addView(dateLabel, in: .trailing) }
            row.edgeInsets = NSEdgeInsets(top: isFoot ? 7 : 8, left: 10, bottom: isFoot ? 7 : 8, right: 10)
            row.translatesAutoresizingMaskIntoConstraints = false
            for label in [titleLabel] + (siteLabel.map { [$0] } ?? []) {
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
                row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(([title] + (site.map { [$0] } ?? []) + (date.map { ["saved \($0)"] } ?? [])).joined(separator: ", "))
            update()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { update() }
        override func viewDidChangeEffectiveAppearance() { update() }

        private func update() {
            // The chosen row takes a soft wash of the accent and keeps its words' own colors, as the hovered one does a
            // softer gray.
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = isChosen ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                    : isHovered ? Theme.hoverFill.cgColor : nil
            }
            titleLabel.textColor = isFoot ? .secondaryLabelColor : .labelColor
            siteLabel?.textColor = .secondaryLabelColor
            dateLabel?.textColor = .secondaryLabelColor
        }

        func frame(in view: NSView) -> NSRect { convert(bounds, to: view) }
    }
}
