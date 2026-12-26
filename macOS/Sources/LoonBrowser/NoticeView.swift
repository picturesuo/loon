// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A short message in the sidebar: an error that changed nothing, live drag feedback, or what an action did with a
/// button that takes it back.
@MainActor
final class NoticeView: NSView {
    enum Style { case error, refusal, info }
    /// A button at the notice's end, offered as long as the notice shows. A click hides the notice first.
    struct Action {
        let title: String
        let perform: () -> Void
    }
    /// A friendlier notice for an offer or a result (`show(card:text:duration:choices:folded:)`): a round mark, a title,
    /// a line under it, count chips and, folded under Details, the rest of what there is to say with its own buttons.
    struct Card: Equatable {
        enum Mark { case offer, done }
        var mark: Mark
        var title: String
        var message: String?
        var chips: [String] = []
        var details: String?
    }
    let icon = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)
    /// Choices under the text, for a notice that asks between two or more (`show(_:style:duration:choices:)`): rows of
    /// at most two buttons, so a third goes under the first two instead of widening the notice past a narrow sidebar.
    let choiceRow = NSStackView()
    private static let choicesPerRow = 2
    private var action: Action?
    /// Every choice the notice offers, the card's folded ones last, in the order `choiceTitles` names them.
    private var choices: [Action] = []
    /// The shown card, nil for a plain notice.
    private(set) var card: Card?
    /// The color of a card's buttons: the window's highlight color (`BrowserWindowController.highlightColor`).
    var accent: NSColor = .controlAccentColor { didSet { cardButtons.forEach { $0.accent = accent } } }
    let cardStack = NSStackView()
    let cardMark = NSImageView()
    private let cardMarkPlate = NSView()
    let cardTitle = NSTextField(labelWithString: "")
    let cardMessage = NSTextField(wrappingLabelWithString: "")
    let cardChips = ChipFlowView()
    let cardDetails = NSTextField(wrappingLabelWithString: "")
    private let cardFolded = NSStackView()
    private let cardDetailsStack = NSStackView()
    private let cardButtonRow = NSStackView()
    let detailsButton = CapsuleButton("Details", kind: .quiet)
    private var cardButtons: [CapsuleButton] = []
    private var cardAtBottom: NSLayoutConstraint!
    /// Whether the card's details are unfolded.
    var detailsShown: Bool { card != nil && !cardDetailsStack.isHidden }
    private var hideTimer: Timer?
    /// When the shown notice goes by itself; nil for none, or drag feedback that goes with the drag.
    private(set) var hideDate: Date?
    private var style: Style = .info
    private var collapsed: NSLayoutConstraint!
    private var labelToEdge: NSLayoutConstraint!
    private var labelToAction: NSLayoutConstraint!
    private var labelAtBottom: NSLayoutConstraint!
    private var choicesAtBottom: NSLayoutConstraint!
    /// Whether the current text is drag feedback, cleared when the drag ends.
    private(set) var isHint = false

    private let overPage: Bool

    init(overPage: Bool = false) {
        self.overPage = overPage
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.corner
        identifier = NSUserInterfaceItemIdentifier(overPage ? "page.notice" : "sidebar.notice")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.preferredMaxLayoutWidth = 220
        actionButton.isBordered = false
        actionButton.font = .systemFont(ofSize: 11, weight: .semibold)
        actionButton.contentTintColor = .controlAccentColor
        actionButton.identifier = NSUserInterfaceItemIdentifier(overPage ? "page.notice.action" : "sidebar.notice.action")
        actionButton.target = self
        actionButton.action = #selector(actionClicked)
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(icon)
        addSubview(label)
        addSubview(actionButton)
        choiceRow.orientation = .vertical
        choiceRow.alignment = .leading
        choiceRow.spacing = 6
        choiceRow.translatesAutoresizingMaskIntoConstraints = false
        choiceRow.isHidden = true
        addSubview(choiceRow)
        buildCard()
        collapsed = heightAnchor.constraint(equalToConstant: 0)
        labelAtBottom = label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6).withPriority(.defaultHigh)
        choicesAtBottom = choiceRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6).withPriority(.defaultHigh)
        labelToEdge = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        labelToAction = label.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -6)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            // Centered on the first line's capitals.
            icon.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -(label.font?.capHeight ?? 7.75) / 2),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            labelToEdge,
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            actionButton.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            labelAtBottom,
            choiceRow.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            choiceRow.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            choiceRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        hide()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildCard() {
        cardMarkPlate.wantsLayer = true
        cardMarkPlate.layer?.cornerRadius = 13
        cardMark.translatesAutoresizingMaskIntoConstraints = false
        cardMarkPlate.addSubview(cardMark)
        cardTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        cardTitle.lineBreakMode = .byTruncatingTail
        cardTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cardMessage.font = .systemFont(ofSize: 11.5)
        cardMessage.textColor = .secondaryLabelColor
        cardDetails.font = .systemFont(ofSize: 11)
        cardDetails.textColor = .secondaryLabelColor
        let words = NSStackView(views: [cardTitle, cardMessage])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        let header = NSStackView(views: [cardMarkPlate, words])
        header.alignment = .top
        header.spacing = 10
        cardFolded.spacing = 6
        cardDetailsStack.orientation = .vertical
        cardDetailsStack.alignment = .leading
        cardDetailsStack.spacing = 6
        cardDetailsStack.addArrangedSubview(cardDetails)
        cardDetailsStack.addArrangedSubview(cardFolded)
        cardButtonRow.spacing = 4
        detailsButton.identifier = NSUserInterfaceItemIdentifier("sidebar.notice.details")
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        // Under the title, past the mark: the mark's width and the header's spacing.
        let body = NSStackView(views: [cardChips, cardDetailsStack, cardButtonRow])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 10
        body.edgeInsets = NSEdgeInsets(top: 0, left: 36, bottom: 0, right: 0)
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 8
        cardStack.addArrangedSubview(header)
        cardStack.addArrangedSubview(body)
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.isHidden = true
        addSubview(cardStack)
        cardAtBottom = cardStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12).withPriority(.defaultHigh)
        NSLayoutConstraint.activate([
            cardMarkPlate.widthAnchor.constraint(equalToConstant: 26),
            cardMarkPlate.heightAnchor.constraint(equalToConstant: 26),
            cardMark.centerXAnchor.constraint(equalTo: cardMarkPlate.centerXAnchor),
            cardMark.centerYAnchor.constraint(equalTo: cardMarkPlate.centerYAnchor),
            cardStack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            cardStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            cardStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            body.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            cardChips.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            cardDetailsStack.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            cardDetails.widthAnchor.constraint(equalTo: cardDetailsStack.widthAnchor),
            words.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            cardMessage.widthAnchor.constraint(equalTo: words.widthAnchor),
        ])
    }

    var text: String? { isHidden ? nil : label.stringValue }
    /// The shown notice's button title, if it has one.
    var actionTitle: String? { isHidden ? nil : action?.title }
    /// The shown notice's choices, in order.
    var choiceTitles: [String] { isHidden ? [] : choices.map(\.title) }

    /// Shows `text` for `duration` seconds, or, when `duration` is nil, until a button is clicked or another notice
    /// replaces it.
    func show(_ text: String, style: Style, duration: TimeInterval? = 6, action: Action? = nil) {
        isHint = false
        present(text, style: style, action: action)
        schedule(duration)
    }

    /// Shows `text` with a row of buttons under it, one per choice; a click hides the notice, then runs the choice.
    func show(_ text: String, style: Style, duration: TimeInterval? = nil, choices: [Action]) {
        isHint = false
        present(text, style: style, action: nil)
        setChoices(choices)
        schedule(duration)
    }

    /// Shows `card`, with `text` as what VoiceOver reads and `text` returns: the whole of what the card says, its
    /// folded details included. `choices` are its buttons, the first drawn filled; `folded` are drawn under Details.
    func show(card: Card, text: String, duration: TimeInterval? = nil, choices: [Action], folded: [Action] = []) {
        isHint = false
        present(text, style: .info, action: nil)
        setCard(card, choices: choices, folded: folded)
        schedule(duration)
    }

    /// Clicks the shown choice titled `title`, as a person would, folded or not; false when there is none.
    @discardableResult
    func choose(_ title: String) -> Bool {
        guard !isHidden, let choice = choices.first(where: { $0.title == title }) else { return false }
        hide()
        choice.perform()
        return true
    }

    private func setCard(_ new: Card?, choices visible: [Action] = [], folded: [Action] = []) {
        card = new
        cardButtons.forEach { $0.removeFromSuperview() }
        cardButtons = []
        cardButtonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        cardFolded.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let plain = new == nil
        for view in [icon, label] as [NSView] { view.isHidden = !plain }
        if !plain { actionButton.isHidden = true }
        cardStack.isHidden = plain
        guard let new else {
            cardAtBottom.isActive = false
            layer?.cornerRadius = Theme.corner
            return
        }
        choiceRow.isHidden = true
        labelAtBottom.isActive = false
        choicesAtBottom.isActive = false
        cardAtBottom.isActive = true
        layer?.cornerRadius = 12
        choices = visible + folded
        cardTitle.stringValue = new.title
        cardMessage.stringValue = new.message ?? ""
        cardMessage.isHidden = new.message == nil
        cardChips.set(new.chips)
        cardChips.isHidden = new.chips.isEmpty
        cardDetails.stringValue = new.details ?? ""
        cardDetails.isHidden = new.details == nil
        cardDetailsStack.isHidden = true
        let markSymbol = new.mark == .offer ? "square.and.arrow.down" : "checkmark"
        cardMark.image = NSImage(systemSymbolName: markSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        for (index, choice) in visible.enumerated() {
            let button = CapsuleButton(choice.title, kind: index == 0 ? (new.mark == .offer ? .prominent : .soft) : .quiet)
            button.tag = index
            button.target = self
            button.action = #selector(choiceClicked(_:))
            cardButtons.append(button)
            cardButtonRow.addArrangedSubview(button)
        }
        for (index, choice) in folded.enumerated() {
            let button = CapsuleButton(choice.title, kind: .soft, size: 11, height: 22, padding: 16)
            button.tag = visible.count + index
            button.target = self
            button.action = #selector(choiceClicked(_:))
            cardButtons.append(button)
            cardFolded.addArrangedSubview(button)
        }
        cardFolded.isHidden = folded.isEmpty
        if new.details != nil || !folded.isEmpty {
            detailsButton.title = "Details"
            cardButtonRow.addArrangedSubview(detailsButton)
        }
        cardButtons.forEach { $0.accent = accent }
        updateCardColors()
        setAccessibilityRole(.group)
    }

    @objc func toggleDetails() {
        cardDetailsStack.isHidden.toggle()
        detailsButton.title = cardDetailsStack.isHidden ? "Details" : "Hide Details"
        superview?.needsLayout = true
    }

    private func updateCardColors() {
        guard let card else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint: NSColor = card.mark == .offer ? accent : .systemGreen
            cardMarkPlate.layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
            cardMark.contentTintColor = card.mark == .offer ? accent : NSColor.systemGreen.blended(withFraction: 0.25, of: .black)
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCardColors()
    }

    private func schedule(_ duration: TimeInterval?) {
        hideTimer?.invalidate()
        hideTimer = nil
        hideDate = duration.map { Date(timeIntervalSinceNow: $0) }
        guard let duration else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func setChoices(_ new: [Action]) {
        choiceRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        choices = new
        var row: NSStackView?
        for (index, choice) in new.enumerated() {
            let button = NSButton(title: choice.title, target: self, action: #selector(choiceClicked(_:)))
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.tag = index
            if index % Self.choicesPerRow == 0 {
                let next = NSStackView()
                next.orientation = .horizontal
                next.spacing = 6
                choiceRow.addArrangedSubview(next)
                row = next
            }
            row?.addArrangedSubview(button)
        }
        choiceRow.isHidden = new.isEmpty
        // The one going off first, so the two never hold at once.
        if new.isEmpty {
            choicesAtBottom.isActive = false
            labelAtBottom.isActive = true
        } else {
            labelAtBottom.isActive = false
            choicesAtBottom.isActive = true
        }
        setAccessibilityRole(new.isEmpty && action == nil ? .staticText : .group)
    }

    private var choiceButtons: [NSButton] {
        choiceRow.arrangedSubviews.flatMap { ($0 as? NSStackView)?.arrangedSubviews ?? [] }.compactMap { $0 as? NSButton }
    }

    @objc private func choiceClicked(_ sender: NSButton) {
        guard choices.indices.contains(sender.tag) else { return }
        let choice = choices[sender.tag]
        hide()
        choice.perform()
    }

    func showHint(_ text: String, style: Style) {
        guard isHint || isHidden || label.stringValue != text else { return }
        isHint = true
        hideTimer?.invalidate()
        hideDate = nil
        present(text, style: style, action: nil)
    }

    func clearHint() {
        if isHint { hide() }
    }

    private func present(_ text: String, style: Style, action: Action?) {
        self.style = style
        self.action = action
        setCard(nil)
        setChoices([])
        label.stringValue = text
        setAccessibilityLabel(text)
        // With a button the notice is a group VoiceOver enters, so the button can be reached.
        setAccessibilityRole(action == nil ? .staticText : .group)
        actionButton.title = action?.title ?? ""
        actionButton.isHidden = action == nil
        // The one going off first, so the two never hold at once.
        if action == nil {
            labelToAction.isActive = false
            labelToEdge.isActive = true
        } else {
            labelToEdge.isActive = false
            labelToAction.isActive = true
        }
        let (symbol, tint): (String, NSColor) = switch style {
        case .error: ("exclamationmark.triangle.fill", .systemOrange)
        case .refusal: ("nosign", .systemRed)
        case .info: ("info.circle.fill", .secondaryLabelColor)
        }
        icon.image = Theme.symbol(symbol, "Notice", pointSize: 14, weight: .medium)
        icon.contentTintColor = tint
        collapsed.isActive = false
        Motion.set(self, hidden: false)
        needsDisplay = true
    }

    func hide() {
        isHint = false
        hideTimer?.invalidate()
        hideDate = nil
        action = nil
        // Before the button goes, as the picture that fades shows it.
        Motion.set(self, hidden: true)
        actionButton.isHidden = true
        collapsed.isActive = true
    }

    @objc private func actionClicked() {
        guard let action else { return }
        hide()
        action.perform()
    }

    /// The label wraps at the width it gets, so a narrow sidebar shows more lines instead of cutting the last ones off.
    /// The width is the label's alignment rect, as its intrinsic size is; its frame reaches past it.
    override func layout() {
        super.layout()
        for wrapping in [label, cardMessage, cardDetails] {
            let width = wrapping.alignmentRect(forFrame: wrapping.frame).width
            if width > 0, abs(wrapping.preferredMaxLayoutWidth - width) > 0.5 {
                wrapping.preferredMaxLayoutWidth = width
                // The new height is the sidebar's to place: one more pass, after which the width is settled.
                superview?.needsLayout = true
            }
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let base: NSColor = switch style {
        case .error: .systemOrange
        case .refusal: .systemRed
        case .info: .labelColor
        }
        // A notice drawn over arbitrary web content needs its own opaque surface.
        layer?.backgroundColor = overPage ? NSColor.windowBackgroundColor.cgColor : base.withAlphaComponent(0.10).cgColor
        if card != nil {
            // A card is a raised white surface in Light, and a faint lift in Dark, over the sidebar's tint.
            layer?.backgroundColor = Theme.cardSurface.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        layer?.borderWidth = card != nil ? 1 : 0
    }
}

/// Says why Loon opened in safe mode (`LaunchRecovery`) and offers Continue Normally. Unlike `NoticeView` it does
/// not go by itself: it stays until that click, while the sidebar's other notices come and go below it.
@MainActor
final class SafeModeNoticeView: NSView {
    let titleLabel = NSTextField(labelWithString: "Safe Mode")
    let label = NSTextField(wrappingLabelWithString: "")
    let continueButton = NSButton(title: "Continue Normally", target: nil, action: nil)
    /// The gap to the notice below, 6 pt while this one shows and nothing while it is hidden. The sidebar makes it.
    var spacingBelow: NSLayoutConstraint? {
        didSet { spacingBelow?.constant = isHidden ? 0 : 6 }
    }
    private var onContinue: (() -> Void)?
    private var collapsed: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.corner
        identifier = NSUserInterfaceItemIdentifier("sidebar.safeMode")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Safe Mode")
        let icon = NSImageView(image: Theme.symbol("exclamationmark.triangle.fill", "Safe Mode", pointSize: 14, weight: .medium) ?? NSImage())
        icon.contentTintColor = .systemOrange
        icon.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11)
        label.preferredMaxLayoutWidth = 200
        label.translatesAutoresizingMaskIntoConstraints = false
        continueButton.isBordered = false
        continueButton.font = .systemFont(ofSize: 11, weight: .semibold)
        continueButton.contentTintColor = .controlAccentColor
        continueButton.identifier = NSUserInterfaceItemIdentifier("sidebar.safeMode.continue")
        continueButton.target = self
        continueButton.action = #selector(continueClicked)
        continueButton.translatesAutoresizingMaskIntoConstraints = false
        for view in [icon, titleLabel, label, continueButton] { addSubview(view) }
        collapsed = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            // Centered on the title's capitals, as a notice's icon is on its first line's.
            icon.centerYAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor, constant: -(titleLabel.font?.capHeight ?? 7.75) / 2),
            icon.widthAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            // A borderless button draws its title 2 pt inside its frame; this lines the title up with the text.
            continueButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor, constant: -2),
            continueButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            continueButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6).withPriority(.defaultHigh),
        ])
        hide()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The shown explanation, nil while hidden.
    var text: String? { isHidden ? nil : label.stringValue }

    func show(_ text: String, onContinue: @escaping () -> Void) {
        label.stringValue = text
        setAccessibilityHelp(text)
        self.onContinue = onContinue
        collapsed.isActive = false
        Motion.set(self, hidden: false)
        spacingBelow?.constant = 6
        needsDisplay = true
    }

    func hide() {
        onContinue = nil
        Motion.set(self, hidden: true)
        collapsed.isActive = true
        spacingBelow?.constant = 0
    }

    @objc private func continueClicked() {
        let action = onContinue
        hide()
        action?()
    }

    /// The label wraps at the width it gets, as a notice's does (`NoticeView.layout`).
    override func layout() {
        super.layout()
        let width = label.alignmentRect(forFrame: label.frame).width
        if width > 0, abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
            superview?.needsLayout = true
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.10).cgColor
    }
}
