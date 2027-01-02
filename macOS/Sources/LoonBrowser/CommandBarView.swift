// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonRuntime

/// The command bar's view: a lightly shaded layer over the window that sets the card apart from what is
/// under it and closes the bar when clicked, holding a card with the search field and up to five results,
/// drawn to the measurements of Arc's ⌘T bar (taken from its screenshots at 2 pixels a point). Where the card
/// goes is not this view's to decide: it applies the frame it is given (`place(card:)`), which its controller
/// gets from `LauncherLayout`.
@MainActor
final class CommandBarView: NSView {
    /// One row every 50 pt: a 46 pt plate with 2 pt above and below it.
    nonisolated static let rowHeight: CGFloat = 50
    nonisolated static let plateHeight: CGFloat = 46
    /// How far the selection plate stands in from the card's sides.
    nonisolated static let plateInset: CGFloat = 9.5
    static let fieldHeight: CGFloat = 64
    /// The center of the field's magnifier or site icon, and of each row's icon box, from the card's left.
    nonisolated static let iconCenter: CGFloat = 31.5
    /// Where the field's text and each row's title start, from the card's left.
    nonisolated static let textStart: CGFloat = 51.5
    /// How far the divider under the field stands in from the card's sides.
    static let dividerInset: CGFloat = 11.5
    /// The list starts 4 pt under the field, so the first plate is 6 pt below the divider, and ends 9.5 pt
    /// above the card's bottom, so the last plate is 11.5 pt above it.
    static let listTop: CGFloat = 4
    static let listBottom: CGFloat = 9.5
    /// The tallest the list grows before it scrolls: five rows, the most the launcher lists.
    static let listHeightLimit: CGFloat = CGFloat(CommandBarSearch.rowLimit) * rowHeight
    static let cornerRadius: CGFloat = 14

    /// Modal-like over its scrim, so its shadow is deeper than the small cards'.
    let card = CommandBarCard(shadow: Theme.cardShadow(alpha: 0.28, blur: 22, y: -8), cornerRadius: CommandBarView.cornerRadius)
    let field = NSTextField()
    let table = CommandBarTable()
    /// The field's magnifier, or the completed site's icon while a site completes in the field.
    let fieldIcon = NSImageView()
    private let divider = NSView()
    private let scroll = NSScrollView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// A short message under the list, such as an entry that went away; hidden while there is none.
    private let noticeLabel = NSTextField(labelWithString: "")
    private var resultsHeight: NSLayoutConstraint!
    private var cardTop: NSLayoutConstraint!
    private var cardLeading: NSLayoutConstraint!
    private var cardWidth: NSLayoutConstraint!
    /// The card ends under the list, under the notice while one shows, or at the field while nothing is listed.
    private var bottomUnderList: NSLayoutConstraint!
    private var bottomUnderNotice: NSLayoutConstraint!
    private var bottomAtField: NSLayoutConstraint!
    /// The tallest the card may be where it was placed; a longer list scrolls inside it.
    private var roomForCard = CGFloat.greatestFiniteMagnitude
    /// How many rows the list was last given.
    private var rowCount = 0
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
    /// Text colors readable on the card (WCAG 4.5:1) in the current appearance, for the placeholder, the
    /// notice and the results' quieter words.
    private(set) var ink = SidebarChrome.make(appearance: NSAppearance(named: .aqua)!)
    /// Called after the ink changed with the appearance, so the results can be drawn again in it.
    var onInkChange: (() -> Void)?

    /// The no-match message, nil while there are results or nothing is typed.
    var messageText: String? { messageLabel.isHidden ? nil : messageLabel.stringValue }

    /// The site icon the field shows instead of the magnifier, nil for the magnifier.
    private(set) var siteIcon: NSImage?
    private let magnifier = Theme.symbol("magnifyingglass", "Search", pointSize: 15, weight: .medium)

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("commandbar")
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Launcher")

        card.identifier = NSUserInterfaceItemIdentifier("commandbar.card")
        card.translatesAutoresizingMaskIntoConstraints = false

        fieldIcon.image = magnifier
        fieldIcon.imageScaling = .scaleProportionallyDown
        fieldIcon.identifier = NSUserInterfaceItemIdentifier("commandbar.fieldIcon")
        fieldIcon.translatesAutoresizingMaskIntoConstraints = false

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18, weight: .medium)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.identifier = NSUserInterfaceItemIdentifier("commandbar.field")
        field.setAccessibilityLabel("Search tabs, spaces and commands, or type an address or a search")
        field.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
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
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 3
        // A wrapping label is selectable by default, and a click on selectable text takes the keyboard from the field.
        messageLabel.isSelectable = false
        messageLabel.identifier = NSUserInterfaceItemIdentifier("commandbar.message")
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        noticeLabel.font = .systemFont(ofSize: 11)
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.identifier = NSUserInterfaceItemIdentifier("commandbar.notice")
        noticeLabel.isHidden = true
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(card)
        for view in [fieldIcon, field, divider, scroll, messageLabel, noticeLabel] { card.addSubview(view) }

        resultsHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        // The card's left edge, top and width are whatever `place(card:)` was last given.
        cardTop = card.topAnchor.constraint(equalTo: topAnchor, constant: 64)
        cardLeading = card.leftAnchor.constraint(equalTo: leftAnchor, constant: 24)
        cardWidth = card.widthAnchor.constraint(equalToConstant: LauncherLayout.standardWidth)
        bottomUnderList = card.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: Self.listBottom)
        bottomUnderNotice = card.bottomAnchor.constraint(equalTo: noticeLabel.bottomAnchor, constant: 10)
        bottomAtField = card.heightAnchor.constraint(equalToConstant: Self.fieldHeight)
        NSLayoutConstraint.activate([
            cardTop,
            cardLeading,
            cardWidth,

            fieldIcon.centerXAnchor.constraint(equalTo: card.leftAnchor, constant: Self.iconCenter),
            fieldIcon.centerYAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight / 2),
            fieldIcon.widthAnchor.constraint(equalToConstant: 18),
            fieldIcon.heightAnchor.constraint(equalToConstant: 18),
            field.centerYAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight / 2),
            // A borderless field draws its text 2 pt inside its frame.
            field.leftAnchor.constraint(equalTo: card.leftAnchor, constant: Self.textStart - 2),
            field.rightAnchor.constraint(equalTo: card.rightAnchor, constant: -20),

            divider.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight - 0.5),
            divider.leftAnchor.constraint(equalTo: card.leftAnchor, constant: Self.dividerInset),
            divider.rightAnchor.constraint(equalTo: card.rightAnchor, constant: -Self.dividerInset),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.fieldHeight + Self.listTop),
            scroll.leftAnchor.constraint(equalTo: card.leftAnchor),
            scroll.rightAnchor.constraint(equalTo: card.rightAnchor),
            resultsHeight,

            messageLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            messageLabel.leftAnchor.constraint(equalTo: card.leftAnchor, constant: 28),
            messageLabel.rightAnchor.constraint(equalTo: card.rightAnchor, constant: -28),

            noticeLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            noticeLabel.leftAnchor.constraint(equalTo: card.leftAnchor, constant: Self.textStart - 2),
            noticeLabel.rightAnchor.constraint(equalTo: card.rightAnchor, constant: -20),

            bottomUnderList,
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

    /// Shows `icon`, the completed site's, where the magnifier is; nil puts the magnifier back.
    func setSiteIcon(_ icon: NSImage?) {
        siteIcon = icon
        fieldIcon.image = icon ?? magnifier
        fieldIcon.contentTintColor = icon == nil ? ink.secondary : nil
    }

    /// Works out the readable colors for the current appearance and gives them to the bar's own text.
    private func applyInk() {
        ink = SidebarChrome.make(appearance: effectiveAppearance)
        if siteIcon == nil { fieldIcon.contentTintColor = ink.secondary }
        messageLabel.textColor = ink.secondary
        showNotice()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [
            .foregroundColor: ink.tertiary, .font: field.font ?? NSFont.systemFont(ofSize: 18, weight: .medium),
            .paragraphStyle: paragraph,
        ])
        onInkChange?()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Sizes the list for `rows` results, or says nothing matched what was typed. With nothing typed and
    /// nothing to list the card is the field alone.
    func showResults(rows: Int, query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        rowCount = rows
        if rows > 0 || trimmed.isEmpty {
            messageLabel.isHidden = true
        } else {
            messageLabel.stringValue = "Nothing to show for “\(trimmed)”."
            messageLabel.isHidden = false
            messageLabel.setAccessibilityLabel(messageLabel.stringValue)
        }
        sizeResults()
        table.isHidden = rows == 0
        scroll.isHidden = rows == 0
        layoutSubtreeIfNeeded()
    }

    /// The height of the no-match message's area where there is room for it.
    static let messageHeight: CGFloat = 96

    /// The card's height apart from its list: the field, the gaps above and below the list, and the notice
    /// while one shows.
    private var chromeHeight: CGFloat {
        let notice = noticeLabel.isHidden ? Self.listBottom : 4 + noticeLabel.intrinsicContentSize.height.rounded(.up) + 10
        return Self.fieldHeight + Self.listTop + notice
    }

    /// The tallest the list may be where the card was placed: `listHeightLimit` where the card has the room,
    /// less in a short pane or window.
    var listRoom: CGFloat {
        min(Self.listHeightLimit, (roomForCard - chromeHeight).rounded(.down))
    }

    /// Whether the card shows nothing under its field.
    private var isFieldAlone: Bool { rowCount == 0 && messageLabel.isHidden && noticeLabel.isHidden }

    /// The list's height for what it holds and the room the card has: the rows that fit whole, never fewer
    /// than one. A longer list scrolls.
    private func sizeResults() {
        let height: CGFloat
        if rowCount > 0 {
            height = CGFloat(min(rowCount, max(1, Int(listRoom / Self.rowHeight)))) * Self.rowHeight
        } else if !messageLabel.isHidden {
            height = min(Self.messageHeight, max(Self.rowHeight, roomForCard - chromeHeight))
        } else {
            height = 0
        }
        if resultsHeight.constant != height { resultsHeight.constant = height }
        divider.isHidden = isFieldAlone
        bottomUnderList.isActive = false
        bottomUnderNotice.isActive = false
        bottomAtField.isActive = false
        (isFieldAlone ? bottomAtField : noticeLabel.isHidden ? bottomUnderList : bottomUnderNotice).isActive = true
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

    /// Shows a short message under the list (an entry that went away), or takes it away.
    func setNotice(_ text: String?) {
        noticeText = text
        showNotice()
        sizeResults()
    }

    /// A notice drawn like the sidebar's: an orange warning sign and the words in the label color, so the
    /// warning reads at full contrast.
    private func showNotice() {
        guard let text = noticeText else {
            noticeLabel.isHidden = true
            noticeLabel.stringValue = ""
            return
        }
        let font = noticeLabel.font ?? .systemFont(ofSize: 11)
        let notice = NSMutableAttributedString()
        if let sign = Theme.symbol("exclamationmark.triangle.fill", "Notice", pointSize: 10, weight: .semibold)?
            .withSymbolConfiguration(.init(paletteColors: [.white, .systemOrange])) {
            let attachment = NSTextAttachment()
            attachment.image = sign
            notice.append(NSAttributedString(attachment: attachment))
            notice.append(NSAttributedString(string: " ", attributes: [.font: font]))
        }
        notice.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        noticeLabel.attributedStringValue = notice
        noticeLabel.setAccessibilityLabel(text)
        noticeLabel.isHidden = false
    }

    /// How strongly the page under the card is shaded. In Light none, as Arc's: the card's shadow sets it apart, and a
    /// grey shade over a white page made the whole window look dull. In Dark enough to set the card apart, not a modal dim.
    static func scrimAlpha(for appearance: NSAppearance) -> CGFloat {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.28 : 0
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

/// The card: a rounded panel on the chrome surface with a hairline and a soft shadow.
@MainActor
final class CommandBarCard: NSView {
    init(shadow: NSShadow, cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        self.shadow = shadow
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The fill is opaque, so the outline casts the same shadow the drawn card did; the launcher resizes on keystrokes.
    override func layout() {
        super.layout()
        castShadowFromOutline(cornerRadius: layer?.cornerRadius ?? 0)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.chromeSurface.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}


/// One result on one line, as Arc's ⌘T bar draws it: an icon in a 24 pt box, the title, a site's domain after
/// it, and at the right what Return does beside an arrow in a 24 pt box. An open tab always says Switch to Tab;
/// other rows say what Return does only while chosen, and a command shows its shortcut until then.
@MainActor
final class CommandBarCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("CommandBarCell")
    static let iconSize = Theme.siteIconSize
    static let boxSize: CGFloat = 24
    /// The arrow box's right edge from the card's right.
    static let arrowEnd: CGFloat = 22.5

    private let iconBox = NSView()
    private let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    /// " - domain" after a site's title.
    let suffixLabel = NSTextField(labelWithString: "")
    /// What Return does, such as Switch to Tab, or a command's shortcut while it is not chosen.
    let cueLabel = NSTextField(labelWithString: "")
    let arrowBox = NSView()
    private let arrow = NSImageView()
    private var ink = SidebarChrome.make(appearance: NSAppearance(named: .aqua)!)
    private var accent = NSColor.controlAccentColor
    private var hasIconBox = false
    private var tint: NSColor?
    private var showsCueUnchosen = false
    private var cue = ""
    private var shortcut = ""
    private var cueBesideArrow: NSLayoutConstraint!
    private var cueAtEnd: NSLayoutConstraint!
    private(set) var isSelectedRow = false

    /// Cells made so far, for tests.
    private(set) static var made = 0

    init() {
        super.init(frame: .zero)
        Self.made += 1
        identifier = Self.reuseID
        for box in [iconBox, arrowBox] {
            box.wantsLayer = true
            box.layer?.cornerRadius = 6
            box.translatesAutoresizingMaskIntoConstraints = false
            addSubview(box)
        }
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(icon)
        arrow.image = Theme.symbol("arrow.right", "Go", pointSize: 13, weight: .semibold)
        arrow.translatesAutoresizingMaskIntoConstraints = false
        arrowBox.addSubview(arrow)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        suffixLabel.font = .systemFont(ofSize: 13, weight: .medium)
        cueLabel.font = .systemFont(ofSize: 13, weight: .medium)
        cueLabel.alignment = .right
        for label in [titleLabel, suffixLabel, cueLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        // Where the line is too short, the domain gives way first, then the title; what Return does never does.
        titleLabel.setContentCompressionResistancePriority(.init(260), for: .horizontal)
        suffixLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(252), for: .horizontal)
        cueLabel.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            iconBox.centerXAnchor.constraint(equalTo: leftAnchor, constant: CommandBarView.iconCenter),
            iconBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: Self.boxSize),
            iconBox.heightAnchor.constraint(equalToConstant: Self.boxSize),
            icon.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            // A label draws its text 2 pt inside its frame.
            titleLabel.leftAnchor.constraint(equalTo: leftAnchor, constant: CommandBarView.textStart - 2),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Constraints already leave out the 2 pt at each side of a label, so the texts meet here and the suffix's
            // own leading space is the gap before its dash.
            suffixLabel.leftAnchor.constraint(equalTo: titleLabel.rightAnchor),
            suffixLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            suffixLabel.rightAnchor.constraint(lessThanOrEqualTo: cueLabel.leftAnchor, constant: -12),
            titleLabel.rightAnchor.constraint(lessThanOrEqualTo: cueLabel.leftAnchor, constant: -12),
            arrowBox.rightAnchor.constraint(equalTo: rightAnchor, constant: -Self.arrowEnd),
            arrowBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowBox.widthAnchor.constraint(equalToConstant: Self.boxSize),
            arrowBox.heightAnchor.constraint(equalToConstant: Self.boxSize),
            arrow.centerXAnchor.constraint(equalTo: arrowBox.centerXAnchor),
            arrow.centerYAnchor.constraint(equalTo: arrowBox.centerYAnchor),
            cueLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
        ])
        // A label draws its text 2 pt inside its frame, so the words end 9.5 pt before the arrow box.
        cueBesideArrow = cueLabel.rightAnchor.constraint(equalTo: arrowBox.leftAnchor, constant: -7.5)
        cueAtEnd = cueLabel.rightAnchor.constraint(equalTo: rightAnchor, constant: -Self.arrowEnd + 2)
        cueBesideArrow.isActive = true
        textField = titleLabel
        imageView = icon
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows an entry under `title` (its short name, or its row title). `domain` follows a site's title.
    /// `cue` is what Return does on it: an open tab (`isOpenTab`) always shows it, other rows only while chosen;
    /// until then a command shows its shortcut.
    /// A symbol `icon` sits on a quiet box, as Arc's commands do; a site's own icon stands alone. The full title
    /// stays in the tooltip.
    func configure(_ entry: CommandBarEntry, title: String, domain: String?, cue: String, isOpenTab: Bool,
                   icon image: NSImage, tint: NSColor?, ink: SidebarChrome, accent: NSColor, selected: Bool) {
        icon.image = image
        self.tint = tint
        hasIconBox = tint != nil
        self.ink = ink
        self.accent = accent
        showsCueUnchosen = isOpenTab
        titleLabel.stringValue = title
        toolTip = title == entry.rowTitle ? nil : entry.rowTitle
        suffixLabel.stringValue = domain.map { " - \($0)" } ?? ""
        suffixLabel.isHidden = domain == nil
        self.cue = cue
        shortcut = entry.kind == .command ? entry.address ?? "" : ""
        setAccessibilityLabel([title, entry.detail, entry.address]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        isSelectedRow = selected
        showSelection()
    }

    /// The chosen row sits on the space's accent, deepened as needed: its words turn white, and its arrow box turns
    /// white with the arrow in the fill color.
    func setSelected(_ selected: Bool) {
        guard selected != isSelectedRow else { return }
        isSelectedRow = selected
        showSelection()
    }

    private func showSelection() {
        // AppKit can report an appearance change while the cell is still being made.
        guard cueBesideArrow != nil else { return }
        let chosen = isSelectedRow
        titleLabel.textColor = chosen ? .white : .labelColor
        suffixLabel.textColor = chosen ? .white : ink.secondary
        let showsCue = chosen || showsCueUnchosen
        cueLabel.stringValue = showsCue ? cue : shortcut
        cueLabel.textColor = chosen ? .white : showsCue ? ink.secondary : ink.tertiary
        cueLabel.isHidden = cueLabel.stringValue.isEmpty
        arrowBox.isHidden = !showsCue || cueLabel.isHidden
        cueBesideArrow.isActive = false
        cueAtEnd.isActive = false
        (arrowBox.isHidden ? cueAtEnd : cueBesideArrow).isActive = true
        arrow.contentTintColor = chosen ? accent : ink.secondary
        effectiveAppearance.performAsCurrentDrawingAppearance {
            arrowBox.layer?.backgroundColor = (chosen ? NSColor.white : NSColor.labelColor.withAlphaComponent(0.1)).cgColor
            iconBox.layer?.backgroundColor = !hasIconBox ? nil
                : (chosen ? NSColor.white.withAlphaComponent(0.2) : NSColor.labelColor.withAlphaComponent(0.1)).cgColor
        }
        icon.contentTintColor = hasIconBox && chosen ? .white : tint
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showSelection()
    }
}

/// A result's line: the chosen one is filled with the space's accent (deepened only as far as its white words
/// need 4.5:1, `SidebarChrome.readableUnderWhite`) at radius 6, 46 pt tall and 9.5 pt in
/// from the card's sides.
@MainActor
final class CommandBarRowView: NSTableRowView {
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    private var cell: CommandBarCell? { subviews.compactMap { $0 as? CommandBarCell }.first }

    /// AppKit can mark a new row selected before it adds the row's cell, so a cell also learns the row's
    /// state when it arrives.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? CommandBarCell)?.setSelected(isSelected)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let inset = (bounds.height - CommandBarView.plateHeight) / 2
        let plate = bounds.insetBy(dx: CommandBarView.plateInset, dy: inset)
        accent.setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isEmphasized: Bool { get { true } set {} }
    override var isSelected: Bool { didSet { cell?.setSelected(isSelected) } }
}

/// The launcher's list. The field keeps the keyboard while the launcher is open, so a click on the list must
/// not move it here: typing, the arrow keys and Return would stop working.
final class CommandBarTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}
