// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The command bar's view: a lightly shaded layer over the window that sets the card apart from what is
/// under it and closes the bar when clicked, holding a card with the search field, the results and a hint
/// line. Where the card goes is not this view's to decide: it applies the frame it is given (`place(card:)`),
/// which its controller gets from `LauncherLayout`.
@MainActor
final class CommandBarView: NSView {
    nonisolated static let rowHeight: CGFloat = 36
    nonisolated static let headingHeight: CGFloat = 24
    static let fieldHeight: CGFloat = 52
    /// The tallest the list grows before it scrolls: the fullest list with nothing typed, ten rows under three
    /// headings.
    static let listHeightLimit: CGFloat = 10 * rowHeight + 3 * headingHeight
    static let cornerRadius: CGFloat = 16

    /// A line of the list, by what sets its height.
    enum ListLine {
        case heading, row

        var height: CGFloat { self == .heading ? CommandBarView.headingHeight : CommandBarView.rowHeight }
    }

    /// Modal-like over its scrim, so its shadow is deeper than the small cards'.
    let card = CommandBarCard(shadow: Theme.cardShadow(alpha: 0.28, blur: 22, y: -8), cornerRadius: CommandBarView.cornerRadius)
    let field = NSTextField()
    let table = CommandBarTable()
    private let searchIcon = NSImageView()
    private let divider = NSView()
    private let scroll = NSScrollView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private var resultsHeight: NSLayoutConstraint!
    private var cardTop: NSLayoutConstraint!
    private var cardLeading: NSLayoutConstraint!
    private var cardWidth: NSLayoutConstraint!
    /// The tallest the card may be where it was placed; a longer list scrolls inside it.
    private var roomForCard = CGFloat.greatestFiniteMagnitude
    /// The lines the list was last given, in order.
    private var listLines: [ListLine] = []
    /// Called at the start of each layout pass, so the controller can place the card for the window as it is now.
    var onLayout: (() -> Void)?
    /// Called when an Escape the field did not take reaches this view, and for a click outside the card unless
    /// `onClickOutside` takes it.
    var onDismiss: (() -> Void)?
    /// Called with the window location of a click outside the card, instead of `onDismiss`.
    var onClickOutside: ((NSPoint) -> Void)?
    /// Called for ⌘↩, which opens the typed text whatever is selected.
    var onOpenTyped: (() -> Void)?
    private(set) var noticeText: String?

    var accent = NSColor.controlAccentColor
    /// Text colors readable on the card (WCAG 4.5:1) in the current appearance, for the hint line, the
    /// placeholder and the results' details.
    private(set) var ink = SidebarChrome.make(appearance: NSAppearance(named: .aqua)!)
    /// Called after the ink changed with the appearance, so the results can be drawn again in it.
    var onInkChange: (() -> Void)?

    /// The empty or no-match message, nil while there are results.
    var messageText: String? { messageLabel.isHidden ? nil : messageLabel.stringValue }

    private static let hint = "↑↓ Select    ↩ Open    ⌘↩ Open as typed    esc Close"

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("commandbar")
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Launcher")

        card.identifier = NSUserInterfaceItemIdentifier("commandbar.card")
        card.translatesAutoresizingMaskIntoConstraints = false

        searchIcon.image = Theme.symbol("magnifyingglass", "Search", pointSize: 16, weight: .medium)
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.identifier = NSUserInterfaceItemIdentifier("commandbar.field")
        field.setAccessibilityLabel("Search tabs, spaces and commands, or type an address or a search")
        field.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.rowHeight = Self.rowHeight
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.identifier = NSUserInterfaceItemIdentifier("commandbar.results")
        table.setAccessibilityLabel("Results")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 3
        // A wrapping label is selectable by default, and a click on selectable text takes the keyboard from the field.
        messageLabel.isSelectable = false
        messageLabel.identifier = NSUserInterfaceItemIdentifier("commandbar.message")
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        footer.font = .systemFont(ofSize: 11)
        footer.lineBreakMode = .byTruncatingTail
        footer.stringValue = Self.hint
        footer.identifier = NSUserInterfaceItemIdentifier("commandbar.footer")
        footer.translatesAutoresizingMaskIntoConstraints = false

        addSubview(card)
        for view in [searchIcon, field, divider, scroll, messageLabel, footer] { card.addSubview(view) }

        resultsHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        // The card's left edge, top and width are whatever `place(card:)` was last given.
        cardTop = card.topAnchor.constraint(equalTo: topAnchor, constant: 64)
        cardLeading = card.leftAnchor.constraint(equalTo: leftAnchor, constant: 24)
        cardWidth = card.widthAnchor.constraint(equalToConstant: 640)
        NSLayoutConstraint.activate([
            cardTop,
            cardLeading,
            cardWidth,

            searchIcon.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            searchIcon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 20),
            field.centerYAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight / 2),
            field.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            divider.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            resultsHeight,

            messageLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            messageLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),

            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        applyInk()
    }

    static let placeholder = "Search or enter address"
    private var prompt = placeholder

    func setAddingPane(_ adding: Bool) {
        prompt = adding ? "Add pane: search or enter address" : Self.placeholder
        field.setAccessibilityLabel(adding ? "Add a pane: choose an open tab, enter an address, or search"
                                          : "Search tabs, spaces and commands, or type an address or a search")
        setAccessibilityLabel(adding ? "Add Pane" : "Launcher")
        applyInk()
    }

    /// Works out the readable colors for the current appearance and gives them to the bar's own text.
    private func applyInk() {
        ink = SidebarChrome.make(appearance: effectiveAppearance)
        searchIcon.contentTintColor = ink.tertiary
        messageLabel.textColor = ink.secondary
        showFooter()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [
            .foregroundColor: ink.tertiary, .font: field.font ?? NSFont.systemFont(ofSize: 20), .paragraphStyle: paragraph,
        ])
        onInkChange?()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Sizes the list for its `lines`, its rows and group headings in order, or shows what to do when there
    /// are no results.
    func showResults(lines: [ListLine], query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        listLines = lines
        if !lines.isEmpty {
            messageLabel.isHidden = true
        } else {
            messageLabel.stringValue = trimmed.isEmpty
                ? "Type an address or a search."
                : "Nothing to show for “\(trimmed)”."
            messageLabel.isHidden = false
            messageLabel.setAccessibilityLabel(messageLabel.stringValue)
        }
        sizeResults()
        table.isHidden = lines.isEmpty
        scroll.isHidden = lines.isEmpty
        layoutSubtreeIfNeeded()
    }

    /// The height of the empty or no-match message's area where there is room for it.
    static let messageHeight: CGFloat = 96

    /// The card's height apart from its results: the field, the divider, the hint line and the gaps between.
    private var chromeHeight: CGFloat {
        Self.fieldHeight + 1 + 4 + 6 + footer.intrinsicContentSize.height.rounded(.up) + 10
    }

    /// The tallest the list may be where the card was placed: `listHeightLimit` where the card has the room,
    /// less in a short pane or window.
    var listRoom: CGFloat {
        min(Self.listHeightLimit, (roomForCard - chromeHeight).rounded(.down))
    }

    /// The height of the lines through the last whole row that fits in `listRoom`, and never less than the
    /// lines through the first row: the list never ends partway through a line at the hint line, or on a
    /// heading whose rows are all below it. A longer list scrolls.
    private var fittedListHeight: CGFloat {
        var height: CGFloat = 0, fitted: CGFloat = 0
        for line in listLines {
            if fitted > 0, height + line.height > listRoom { break }
            height += line.height
            if line == .row { fitted = height }
        }
        return fitted
    }

    /// The list's height for what it holds and the room the card has.
    private func sizeResults() {
        let height = !listLines.isEmpty
            ? fittedListHeight
            : min(Self.messageHeight, max(Self.rowHeight, roomForCard - chromeHeight))
        if resultsHeight.constant != height { resultsHeight.constant = height }
    }

    /// Puts the card at `frame`, given in this view's bounds with the origin at the top left: its left edge,
    /// top and width as given, and no taller than the frame.
    func place(card frame: CGRect) {
        if abs(cardLeading.constant - frame.minX) > 0.01 { cardLeading.constant = frame.minX }
        if abs(cardTop.constant - frame.minY) > 0.01 { cardTop.constant = frame.minY }
        if abs(cardWidth.constant - frame.width) > 0.01 { cardWidth.constant = frame.width }
        if roomForCard != frame.height {
            roomForCard = frame.height
            sizeResults()
        }
    }

    /// Replaces the hint line with a short message (an entry that went away), or restores it.
    func setNotice(_ text: String?) {
        noticeText = text
        showFooter()
        footer.setAccessibilityLabel(text ?? Self.hint)
    }

    /// The key hints in the quiet readable color, or a notice drawn like the sidebar's: an orange warning
    /// sign and the words in the label color, so the warning reads at full contrast.
    private func showFooter() {
        let font = footer.font ?? .systemFont(ofSize: 11)
        guard let text = noticeText else {
            footer.attributedStringValue = NSAttributedString(string: Self.hint, attributes: [.font: font, .foregroundColor: ink.tertiary])
            return
        }
        let notice = NSMutableAttributedString()
        if let sign = Theme.symbol("exclamationmark.triangle.fill", "Notice", pointSize: 10, weight: .semibold)?
            .withSymbolConfiguration(.init(paletteColors: [.white, .systemOrange])) {
            let attachment = NSTextAttachment()
            attachment.image = sign
            notice.append(NSAttributedString(attachment: attachment))
            notice.append(NSAttributedString(string: " ", attributes: [.font: font]))
        }
        notice.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        footer.attributedStringValue = notice
    }

    /// How strongly the page under the card is shaded: enough to set the card apart, not a modal dim.
    static func scrimAlpha(for appearance: NSAppearance) -> CGFloat {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.28 : 0.12
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.scrimAlpha(for: effectiveAppearance)).cgColor
        divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
        applyInk()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { applyInk() }
    }

    /// Each layout pass places the card for the window as it is now, before the pass uses the constraints.
    override func layout() {
        onLayout?()
        super.layout()
    }

    // MARK: Events

    // A click outside the card lands on this view, not on the page underneath, and goes to the bar.
    override func mouseDown(with event: NSEvent) {
        guard !card.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        if let onClickOutside { onClickOutside(event.locationInWindow) } else { onDismiss?() }
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    // ⌘↩ never reaches the field editor as a command; the window offers it to the views first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard isReturn, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        onOpenTyped?()
        return true
    }
}

/// The card: a rounded panel in the window's own colors with a hairline and a soft shadow.
@MainActor
final class CommandBarCard: NSView {
    init(shadow: NSShadow = Theme.cardShadow(), cornerRadius: CGFloat = 14) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        self.shadow = shadow
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// One result on one line: an icon, the title, what it is and where it lives, and at the right the selected
/// row's action with ↩, or a command's shortcut.
@MainActor
final class CommandBarCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("CommandBarCell")
    static let iconSize: CGFloat = 16

    private let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let trailingLabel = NSTextField(labelWithString: "")
    private var cue = ""
    private var shortcut = ""
    private var ink = SidebarChrome.make(appearance: NSAppearance(named: .aqua)!)
    private(set) var isSelectedRow = false

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseID
        icon.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.lineBreakMode = .byTruncatingTail
        trailingLabel.font = .systemFont(ofSize: 12)
        trailingLabel.alignment = .right
        for label in [titleLabel, detailLabel, trailingLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        // Where the line is too short, the location gives way first, then the title; the action never does.
        titleLabel.setContentCompressionResistancePriority(.init(260), for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(252), for: .horizontal)
        trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            detailLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingLabel.leadingAnchor, constant: -12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingLabel.leadingAnchor, constant: -12),
            trailingLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            trailingLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
        ])
        textField = titleLabel
        imageView = icon
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows an entry under `title` (its short name, or its row title), with its detail in the card's readable
    /// colors. `cue` is what Return does on it, shown with ↩ while the row is selected; other rows show the
    /// entry's shortcut, if it has one. The full title stays in the tooltip.
    func configure(_ entry: CommandBarEntry, title: String, cue: String, icon image: NSImage, tint: NSColor?, ink: SidebarChrome,
                   selected: Bool) {
        icon.image = image
        icon.contentTintColor = tint
        self.ink = ink
        self.cue = cue
        shortcut = entry.kind == .command ? entry.address ?? "" : ""
        detailLabel.textColor = ink.tertiary
        titleLabel.stringValue = title
        toolTip = title == entry.rowTitle ? nil : entry.rowTitle
        detailLabel.stringValue = entry.detail
        detailLabel.isHidden = entry.detail.isEmpty
        setAccessibilityLabel([title, entry.detail, entry.address]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        isSelectedRow = selected
        showSelection()
    }

    /// The selected row's title is medium and its right side says what Return does.
    func setSelected(_ selected: Bool) {
        guard selected != isSelectedRow else { return }
        isSelectedRow = selected
        showSelection()
    }

    private func showSelection() {
        titleLabel.font = .systemFont(ofSize: 13, weight: isSelectedRow ? .medium : .regular)
        trailingLabel.stringValue = isSelectedRow ? "\(cue) ↩" : shortcut
        trailingLabel.textColor = isSelectedRow ? ink.secondary : ink.tertiary
        trailingLabel.isHidden = trailingLabel.stringValue.isEmpty
    }
}

/// A group's heading: not selectable, and skipped by the arrow keys.
@MainActor
final class CommandBarHeadingCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("CommandBarHeadingCell")

    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseID
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            // Nearer the rows it names than the group above.
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        textField = label
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ title: String, ink: SidebarChrome) {
        label.stringValue = title
        label.textColor = ink.tertiary
        setAccessibilityLabel(title)
    }
}

/// The launcher's list. The field keeps the keyboard while the launcher is open, so a click that chooses
/// nothing (on a group heading) must not move it here: typing, the arrow keys and Return would stop working.
final class CommandBarTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}
