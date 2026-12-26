// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// Searches the shown page with its engine's own find (`PageView.findString`), which selects and scrolls to
/// the match inside the page. WebKit reports only whether a match was found, so there is no count.
/// Each search carries a token: an answer that arrives after the query, the page or the window's
/// shown tab changed is dropped, so it can never mark another page's state.
@MainActor
final class PageFinder {
    enum Outcome: Equatable {
        case found
        case notFound
    }

    private var token = 0

    /// Forgets every search still waiting for WebKit.
    func invalidate() { token += 1 }

    /// Searches `page` for `query` from its current selection, wrapping around the page.
    /// `isCurrent` is asked again when the engine answers; the outcome is delivered only if it still holds.
    func find(_ query: String, backwards: Bool, fromMatchStart: Bool = false, in page: any PageView,
              isCurrent: @escaping @MainActor () -> Bool, completion: @escaping @MainActor (Outcome) -> Void) {
        token += 1
        let expected = token
        page.findString(query, backwards: backwards, fromMatchStart: fromMatchStart) { [weak self] found in
            guard let self, self.token == expected, let found, isCurrent() else { return }
            completion(found ? .found : .notFound)
        }
    }
}

/// The compact find bar that floats at the top right of the page area: a query field, what the
/// last search found, previous and next, and a close button. It only draws; the page area decides.
@MainActor
final class FindBar: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    let statusLabel = NSTextField(labelWithString: "")
    let previousButton = BarButton(symbol: "chevron.up", label: "Previous Match", id: "find.previous", side: 24)
    let nextButton = BarButton(symbol: "chevron.down", label: "Next Match", id: "find.next", side: 24)
    let doneButton = BarButton(symbol: "xmark", label: "Close Find Bar", id: "find.done", side: 24)

    var onQueryChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onDismiss: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.sheetCorner
        shadow = Theme.cardShadow()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find in page")
        identifier = NSUserInterfaceItemIdentifier("find")

        let glass = NSImageView(image: Theme.symbol("magnifyingglass", "Find", pointSize: 12, weight: .semibold)!)
        glass.contentTintColor = .secondaryLabelColor
        glass.setContentHuggingPriority(.required, for: .horizontal)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = "Find in page"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.setAccessibilityLabel("Find in page")
        field.identifier = NSUserInterfaceItemIdentifier("find.field")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.identifier = NSUserInterfaceItemIdentifier("find.status")
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        for (button, action) in [(previousButton, #selector(previous)), (nextButton, #selector(next)),
                                 (doneButton, #selector(dismiss))] {
            button.target = self
            button.action = action
        }
        previousButton.toolTip = "Previous Match  ⇧⌘G"
        nextButton.toolTip = "Next Match  ⌘G"

        let pill = FindFieldBackground()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(glass)
        pill.addSubview(field)
        glass.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: 26),
            glass.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            glass.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
        let row = NSStackView(views: [pill, statusLabel, previousButton, nextButton, doneButton])
        row.orientation = .horizontal
        row.spacing = 4
        row.setCustomSpacing(8, after: pill)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            // Only below required: one pane of a three-page split at its minimum is narrower than the bar's
            // usual least width, and the field gives way there instead of a constraint breaking.
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).withPriority(.init(999)),
            widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The fill is opaque, so the outline casts the same shadow the drawn bar did.
    override func layout() {
        super.layout()
        castShadowFromOutline(cornerRadius: Theme.sheetCorner)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.sheetFill.cgColor
        layer?.borderColor = Theme.hairline.cgColor
        layer?.borderWidth = 1
    }

    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    var isEditing: Bool { field.currentEditor() != nil }

    /// "No matches" after a miss; empty otherwise.
    func show(noMatches: Bool) {
        statusLabel.stringValue = noMatches ? "No matches" : ""
        field.textColor = noMatches ? .systemRed : .labelColor
        setAccessibilityValue(noMatches ? "No matches" : nil)
    }

    /// Puts the caret in the field with the query selected, so typing replaces it.
    func focus() {
        guard let window else { return }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @objc private func next() { onNext?() }
    @objc private func previous() { onPrevious?() }
    @objc private func dismiss() { onDismiss?() }

    // MARK: Field events

    func controlTextDidChange(_ notification: Notification) { onQueryChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // The field editor reports Shift-Return as a plain Return; the key press being handled says which.
            if Self.isShiftOnly(NSApp.currentEvent?.modifierFlags) {
                onPrevious?()
            } else {
                onNext?()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onDismiss?()
            return true
        default:
            return false
        }
    }

    /// Shift held with no command, option or control (caps lock and the keypad bit do not matter).
    private static func isShiftOnly(_ flags: NSEvent.ModifierFlags?) -> Bool {
        guard let flags else { return false }
        return flags.contains(.shift) && flags.isDisjoint(with: [.command, .option, .control])
    }

    /// Shift-Return reaches a field editor as a plain Return, so the bar claims it first, when
    /// NSApplication offers the key press to the window's key equivalents.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditing, Self.isShiftOnly(event.modifierFlags), event.keyCode == 36 || event.keyCode == 76 else {
            return super.performKeyEquivalent(with: event)
        }
        onPrevious?()
        return true
    }
}

/// The rounded well behind the query field, drawn like the sidebar's address field.
@MainActor
private final class FindFieldBackground: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.controlFill.cgColor }
}
