// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A non-modal question anchored to the top of the page it belongs to. The requesting
/// origin is always the first thing it says.
@MainActor
final class PromptBar: NSView {
    /// The requesting site's icon, or its letter when it has none saved.
    let iconView = NSImageView()
    /// The requesting site's display name: host and any non-default port, the scheme only when not HTTPS.
    let siteLabel = NSTextField(wrappingLabelWithString: "")
    /// The header's second line: “embedded in …” when a frame of another site asks, or the site under Loon's own
    /// password question.
    let embeddedLabel = NSTextField(wrappingLabelWithString: "")
    let requestGlyph = NSImageView()
    /// What the site asks or says: “wants to use your camera”, “says”, or the other-app notice.
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// The page's own message, for an alert, confirm or prompt.
    let bodyLabel = NSTextField(wrappingLabelWithString: "")
    let inputField = NSTextField()
    /// Keeps a camera or microphone answer for the site, shown when the page's own site asks.
    let rememberCheckbox = NSButton(checkboxWithTitle: "Remember for This Site", target: nil, action: nil)
    /// One button for each account a passkey can sign in to.
    let accounts = NSStackView()
    /// The account and the password's dots, in a box under the header of the save question.
    let accountBox = PromptAccountBox()
    let primaryButton = PromptButton(title: "", target: nil, action: nil)
    let secondaryButton = PromptButton(title: "", target: nil, action: nil)
    /// Never for This Site, a plain word at the leading edge, apart from the answers that ask again.
    let neverButton = PromptButton(title: "Never", target: nil, action: nil)
    var onAnswer: ((PagePrompt, PagePrompt.Response) -> Void)?
    private(set) var prompt: PagePrompt?
    /// The request, the page's message and what answers it, under the header.
    private let body = NSStackView()
    /// The sheet's stack and its header, whose gap under it is wider above the save question's box.
    private var headerSpacing: (stack: NSStackView, header: NSView)?

    static let width: CGFloat = 400
    static let iconSize: CGFloat = 20
    /// The request, message and field start under the site's name, past the icon and its gap.
    static let bodyIndent: CGFloat = iconSize + 9
    private static let inset = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

    /// Drawn after Don’t Allow, so the key that refuses is visible before it is pressed. A push button lowers its
    /// title about 1.5 pt to line it up with a symbol image's baseline; drawn into a plain 10 pt template image,
    /// which has no such baseline, the symbol leaves Don’t Allow on Allow's baseline and height. The symbol is
    /// 12 pt tall with its ink in the middle 10, so the canvas cuts none of it.
    private static let returnGlyph = makeReturnGlyph()

    private nonisolated static func makeReturnGlyph() -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "return", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) else { return nil }
        let size = NSSize(width: symbol.size.width, height: 10)
        let glyph = NSImage(size: size, flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: (size.height - symbol.size.height) / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            return true
        }
        glyph.isTemplate = true
        return glyph
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.sheetCorner
        shadow = Theme.cardShadow()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Page request")
        identifier = NSUserInterfaceItemIdentifier("prompt")

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 5
        iconView.layer?.masksToBounds = true
        iconView.setAccessibilityElement(false)
        iconView.identifier = NSUserInterfaceItemIdentifier("prompt.icon")
        siteLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        // A long host wraps instead of being cut: the end of a host is where the real domain sits.
        siteLabel.lineBreakMode = .byCharWrapping
        siteLabel.identifier = NSUserInterfaceItemIdentifier("prompt.site")
        embeddedLabel.font = .systemFont(ofSize: 11)
        embeddedLabel.textColor = .secondaryLabelColor
        embeddedLabel.lineBreakMode = .byCharWrapping
        embeddedLabel.identifier = NSUserInterfaceItemIdentifier("prompt.embedded")
        requestGlyph.contentTintColor = .secondaryLabelColor
        requestGlyph.setAccessibilityElement(false)
        requestGlyph.setContentHuggingPriority(.required, for: .horizontal)
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.identifier = NSUserInterfaceItemIdentifier("prompt.request")
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.isSelectable = true
        bodyLabel.identifier = NSUserInterfaceItemIdentifier("prompt.message")
        for label in [siteLabel, embeddedLabel, messageLabel, bodyLabel] {
            label.preferredMaxLayoutWidth = Self.width - Self.inset.left - Self.inset.right - Self.bodyIndent
        }
        inputField.placeholderString = ""
        inputField.identifier = NSUserInterfaceItemIdentifier("prompt.input")
        inputField.delegate = self
        rememberCheckbox.font = .systemFont(ofSize: 12)
        rememberCheckbox.identifier = NSUserInterfaceItemIdentifier("prompt.remember")
        rememberCheckbox.target = self
        rememberCheckbox.action = #selector(rememberToggled)
        primaryButton.bezelStyle = .push
        primaryButton.keyEquivalent = "\r"
        primaryButton.identifier = NSUserInterfaceItemIdentifier("prompt.primary")
        primaryButton.target = self
        primaryButton.action = #selector(primary)
        secondaryButton.bezelStyle = .push
        secondaryButton.keyEquivalent = "\u{1b}"
        secondaryButton.imagePosition = .imageTrailing
        secondaryButton.imageHugsTitle = true
        secondaryButton.identifier = NSUserInterfaceItemIdentifier("prompt.secondary")
        secondaryButton.target = self
        secondaryButton.action = #selector(secondary)
        neverButton.bezelStyle = .push
        neverButton.look = .plain
        neverButton.setAccessibilityLabel("Never for This Site")
        neverButton.toolTip = "Never for This Site"
        neverButton.identifier = NSUserInterfaceItemIdentifier("prompt.never")
        neverButton.target = self
        neverButton.action = #selector(never)
        neverButton.isHidden = true

        let names = NSStackView(views: [siteLabel, embeddedLabel])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        let header = NSStackView(views: [iconView, names])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = Self.bodyIndent - Self.iconSize
        let request = NSStackView(views: [requestGlyph, messageLabel])
        request.orientation = .horizontal
        request.alignment = .centerY
        request.spacing = 7
        accounts.orientation = .vertical
        accounts.alignment = .leading
        accounts.spacing = 6
        accounts.identifier = NSUserInterfaceItemIdentifier("prompt.accounts")
        for view in [request, bodyLabel, inputField, rememberCheckbox, accounts] { body.addArrangedSubview(view) }
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.edgeInsets = NSEdgeInsets(top: 0, left: Self.bodyIndent, bottom: 0, right: 0)
        // The answers sit at the trailing edge, as in macOS alerts.
        let buttons = NSStackView()
        buttons.setViews([neverButton], in: .leading)
        buttons.setViews([secondaryButton, primaryButton], in: .trailing)
        buttons.spacing = 8
        accountBox.isHidden = true
        let stack = NSStackView(views: [header, accountBox, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(6, after: header)
        headerSpacing = (stack, header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSize),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset.top),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset.right),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset.bottom),
            body.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            accountBox.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            accountBox.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            buttons.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            inputField.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            accounts.trailingAnchor.constraint(equalTo: body.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A wrapping label measures its height at its preferred width, which is the width the sheet offers it:
    /// the sheet less its insets and the indent under the icon, and for the request also less its glyph. One side
    /// of a split can make the sheet narrower than 400 pt. A label's own frame is no measure, since the leading-
    /// aligned stacks size it to its text, and copying that back narrows it again on every pass.
    override func layout() {
        super.layout()
        // The fill is opaque, so the outline casts the same shadow the drawn sheet did.
        castShadowFromOutline(cornerRadius: Theme.sheetCorner)
        guard bounds.width > 0 else { return }
        let offered = bounds.width - Self.inset.left - Self.inset.right - Self.bodyIndent
        let glyph = requestGlyph.isHidden ? 0 : requestGlyph.intrinsicContentSize.width + 7
        var changed = false
        for (label, width) in [(siteLabel, offered), (embeddedLabel, offered), (messageLabel, offered - glyph), (bodyLabel, offered)]
        where abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
            changed = true
        }
        if changed { super.layout() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.sheetFill.cgColor
        layer?.borderColor = Theme.hairline.cgColor
        layer?.borderWidth = 1
    }

    /// The shown site's saved icon as it was handed in, before any plate.
    private var artwork: NSImage?

    /// A bar on show when its window turns dark, or light, draws its icon again for the new fill.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let artwork { iconView.image = SiteIconPlate.image(artwork, on: Theme.sheetFill, in: effectiveAppearance) }
    }

    /// Shows `prompt`. `icon` is the requesting site's saved icon; without one the header shows the site's letter.
    /// One lost on the bar's fill takes `SiteIconPlate`'s plate.
    /// Calling it again for the same prompt only refreshes the icon, which may arrive after the prompt.
    func configure(with prompt: PagePrompt, icon: NSImage? = nil) {
        artwork = icon
        iconView.image = icon.map { SiteIconPlate.image($0, on: Theme.sheetFill, in: effectiveAppearance) }
            ?? prompt.origin.map { Theme.monogram(for: $0.host, size: Self.iconSize) }
            ?? Theme.symbol("globe", "Page", pointSize: 15)
        iconView.contentTintColor = icon == nil && prompt.origin == nil ? .secondaryLabelColor : nil
        guard self.prompt !== prompt else { return }
        self.prompt = prompt
        siteLabel.stringValue = prompt.siteName
        siteLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        embeddedLabel.stringValue = prompt.embeddingNote ?? ""
        embeddedLabel.isHidden = prompt.embeddingNote == nil
        messageLabel.stringValue = prompt.request
        body.isHidden = false
        accountBox.isHidden = true
        headerSpacing.map { $0.stack.setCustomSpacing(6, after: $0.header) }
        for button in [primaryButton, secondaryButton] { button.look = .system }
        bodyLabel.stringValue = prompt.message
        inputField.isHidden = true
        rememberCheckbox.isHidden = !prompt.offersRemember
        rememberCheckbox.state = prompt.remembersAnswer ? .on : .off
        accounts.arrangedSubviews.forEach { $0.removeFromSuperview() }
        accounts.isHidden = true
        primaryButton.isHidden = false
        secondaryButton.isHidden = false
        secondaryButton.image = nil
        neverButton.isHidden = true
        requestGlyph.isHidden = true
        switch prompt.kind {
        case .permission(let permission):
            requestGlyph.image = NSImage(systemSymbolName: permission.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            requestGlyph.isHidden = false
            primaryButton.title = "Allow"
            secondaryButton.title = "Don’t Allow"
            secondaryButton.image = Self.returnGlyph
            // Refusing is the default action so a stray Return never grants access.
            primaryButton.keyEquivalent = ""
            secondaryButton.keyEquivalent = "\r"
        case .alert, .externalApp, .passkeyNotice:
            primaryButton.title = if case .passkeyNotice(.none) = prompt.kind { "Sign In Another Way" } else { "OK" }
            primaryButton.keyEquivalent = "\r"
            secondaryButton.title = "Use USB Key"
            secondaryButton.keyEquivalent = ""
            secondaryButton.isHidden = prompt.kind != .passkeyNotice(.none(takesKeys: true))
        case .passkeyAccount(let names):
            // No account is the default, so a stray Return signs in to none.
            for (index, name) in names.enumerated() { accounts.addArrangedSubview(accountButton(name, index)) }
            for button in accounts.arrangedSubviews { button.widthAnchor.constraint(equalTo: accounts.widthAnchor).isActive = true }
            accounts.isHidden = false
            primaryButton.isHidden = true
            primaryButton.keyEquivalent = ""
            secondaryButton.title = "Cancel"
            secondaryButton.keyEquivalent = "\u{1b}"
        case .passkeyOffer:
            primaryButton.title = "Set Up"
            secondaryButton.title = "Not Now"
            // Return presses neither: it may be meant for the page that just appeared.
            primaryButton.keyEquivalent = ""
            secondaryButton.keyEquivalent = "\u{1b}"
        case .passwordSave(let account, let update):
            // Loon's own question leads, with the site it is about under it.
            siteLabel.stringValue = update ? "Update password?" : "Save password?"
            siteLabel.font = .systemFont(ofSize: 14, weight: .semibold)
            embeddedLabel.stringValue = prompt.siteName
            embeddedLabel.isHidden = false
            body.isHidden = true
            accountBox.show(account: account)
            accountBox.isHidden = false
            headerSpacing.map { $0.stack.setCustomSpacing(12, after: $0.header) }
            primaryButton.title = update ? "Update" : "Save"
            secondaryButton.title = "Not Now"
            neverButton.isHidden = false
            // The answer Loon suggests is solid blue whether or not the window is active, yet Return presses none: it
            // may be meant for the page that just appeared.
            primaryButton.look = .solid
            secondaryButton.look = .quiet
            primaryButton.keyEquivalent = ""
            secondaryButton.keyEquivalent = "\u{1b}"
        case .confirm:
            primaryButton.title = "OK"
            secondaryButton.title = "Cancel"
            primaryButton.keyEquivalent = "\r"
            secondaryButton.keyEquivalent = "\u{1b}"
        case .textInput(let defaultText):
            primaryButton.title = "OK"
            secondaryButton.title = "Cancel"
            primaryButton.keyEquivalent = "\r"
            secondaryButton.keyEquivalent = "\u{1b}"
            inputField.stringValue = prompt.draftText ?? defaultText ?? ""
            inputField.isHidden = false
        }
        // Permission requests and the other-app notice have no page message; a page's own dialog may have none too.
        bodyLabel.isHidden = prompt.message.isEmpty
        setAccessibilityLabel(prompt.title)
        needsLayout = true
    }

    private func accountButton(_ name: String, _ index: Int) -> NSButton {
        let button = NSButton(title: name, target: self, action: #selector(accountChosen))
        button.bezelStyle = .push
        button.controlSize = .large
        button.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.lineBreakMode = .byTruncatingMiddle
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.toolTip = name
        button.tag = index
        button.identifier = NSUserInterfaceItemIdentifier("prompt.account.\(index)")
        return button
    }

    func clear() {
        prompt = nil
        artwork = nil
    }

    // MARK: Keyboard

    /// Whether a key press answers a prompt: Return and Enter choose its default button, Escape its
    /// safe answer. Keys with Command, Control or Option never do.
    static func answers(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            && ["\r", "\u{3}", "\u{1b}"].contains(event.charactersIgnoringModifiers ?? "")
    }

    /// Answers the shown prompt for a Return, Enter or Escape key press; false for any other key.
    func answer(key event: NSEvent) -> Bool {
        guard prompt != nil, Self.answers(event) else { return false }
        answeringKeyCode = event.keyCode
        if event.charactersIgnoringModifiers == "\u{1b}" { escape() } else { defaultButton?.performClick(nil) }
        return true
    }

    /// The key whose press just answered a prompt from the keyboard. The page gets the keyboard back
    /// as soon as its dialog is answered, so that press's auto-repeats and release would reach a page
    /// that never saw it go down (and would act on them, as on any key); the page area drops them.
    private var answeringKeyCode: UInt16?

    /// Whether `event`, reaching the page, is the rest of the press that answered a prompt: an
    /// auto-repeat or the release of that key. Its release ends that press, and so does any new press
    /// reaching the page; the page then gets every key as usual.
    func isRestOfAnsweringPress(_ event: NSEvent) -> Bool {
        guard let code = answeringKeyCode else { return false }
        switch event.type {
        case .keyUp where event.keyCode == code:
            answeringKeyCode = nil
            return true
        case .keyDown where event.isARepeat && event.keyCode == code:
            return true
        case .keyDown:
            answeringKeyCode = nil
            return false
        default:
            return false
        }
    }

    /// The button Return chooses: OK, or Don’t Allow for a permission request.
    private var defaultButton: NSButton? {
        [primaryButton, secondaryButton].first { !$0.isHidden && $0.keyEquivalent == "\r" }
    }

    /// Gives the prompt the keyboard: its text field when it asks for text, otherwise the bar itself.
    func takeKeyboard() {
        window?.makeFirstResponder(inputField.isHidden ? self : inputField)
    }

    /// Whether the keyboard is in the prompt: the bar, a control in it, or its text field's editor.
    var hasKeyboard: Bool {
        guard let responder = window?.firstResponder else { return false }
        let view = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? responder as? NSView
        return view.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }

    override var acceptsFirstResponder: Bool { prompt != nil }

    override func keyDown(with event: NSEvent) {
        if !answer(key: event) { super.keyDown(with: event) }
    }

    @objc func primary() {
        guard let prompt else { return }
        let response: PagePrompt.Response = switch prompt.kind {
        case .permission, .passkeyOffer, .passwordSave: .allow
        case .alert, .confirm, .externalApp, .passkeyNotice: .ok
        case .textInput: .text(inputField.stringValue)
        case .passkeyAccount: .cancel
        }
        onAnswer?(prompt, response)
    }

    @objc func secondary() {
        guard let prompt, prompt.kind == .passkeyNotice(.none(takesKeys: true)) else { return escape() }
        onAnswer?(prompt, .allow)
    }

    @objc func never() {
        guard let prompt else { return }
        onAnswer?(prompt, .never)
    }

    private func escape() {
        guard let prompt else { return }
        onAnswer?(prompt, prompt.safeDefault)
    }

    @objc private func accountChosen(_ sender: NSButton) {
        guard let prompt else { return }
        onAnswer?(prompt, .account(sender.tag))
    }

    @objc private func rememberToggled() {
        prompt?.remembersAnswer = rememberCheckbox.state == .on
    }
}

extension PromptBar: NSTextFieldDelegate {
    /// Return in the prompt's text field answers with its text, Escape cancels.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))].contains(selector) else {
            return false
        }
        if let event = NSApp.currentEvent, event.type == .keyDown { answeringKeyCode = event.keyCode }
        if selector == #selector(NSResponder.cancelOperation(_:)) { escape() } else { defaultButton?.performClick(nil) }
        return true
    }

    /// Typing keeps the text with the prompt, so it outlives this bar showing it.
    func controlTextDidChange(_ notification: Notification) {
        prompt?.draftText = inputField.stringValue
    }
}

/// A button of the prompt sheet: the system's push button, or for Loon's own save question a pill drawn by Loon, so
/// Save keeps its solid blue in a window that is not active, where the system's button turns gray.
@MainActor
final class PromptButton: NSButton {
    enum Look {
        case system
        /// The suggested answer: white words on the accent.
        case solid
        /// Another answer: plain words on a soft fill.
        case quiet
        /// A word with no fill, in the secondary color.
        case plain
    }

    var look: Look = .system {
        didSet {
            guard look != oldValue else { return }
            isBordered = look == .system
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    static let pillHeight: CGFloat = 28
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    override var intrinsicContentSize: NSSize {
        guard look != .system else { return super.intrinsicContentSize }
        let words = (title as NSString).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: ceil(words) + (look == .plain ? 12 : 30), height: Self.pillHeight)
    }

    override var alignmentRectInsets: NSEdgeInsets { look == .system ? super.alignmentRectInsets : NSEdgeInsetsZero }

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard look != .system else { return super.draw(dirtyRect) }
        switch look {
        case .solid: NSColor.controlAccentColor.setFill(); shape.fill()
        case .quiet: BoostTile.fill.setFill(); shape.fill()
        case .plain, .system: break
        }
        if isHighlighted {
            Theme.pressFill.setFill()
            shape.fill()
        }
        let ink: NSColor = switch look {
        case .solid: .white
        case .quiet, .system: .labelColor
        case .plain: isHighlighted ? .labelColor : .secondaryLabelColor
        }
        let words = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: ink])
        let size = words.size()
        words.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func drawFocusRingMask() {
        guard look != .system else { return super.drawFocusRingMask() }
        shape.fill()
    }

    override var focusRingMaskBounds: NSRect { look == .system ? super.focusRingMaskBounds : bounds }
}

/// The account the save question is about, and dots for its password, in a soft box. The dots are always twelve, so
/// the box tells nothing of the password's length.
@MainActor
final class PromptAccountBox: NSView {
    let userLabel = NSTextField(labelWithString: "")
    let dotsLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("prompt.account")
        userLabel.font = .systemFont(ofSize: 13)
        userLabel.lineBreakMode = .byTruncatingMiddle
        userLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dotsLabel.attributedStringValue = NSAttributedString(string: String(repeating: "•", count: 12), attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold), .kern: 2, .foregroundColor: NSColor.secondaryLabelColor])
        dotsLabel.setAccessibilityLabel("Password")
        let lines = NSStackView(views: [userLabel, dotsLabel])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 2
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            lines.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `account`; a password sent with no name shows only its dots.
    func show(account: String) {
        userLabel.stringValue = account.isEmpty ? "" : PasskeyStore.shownName(account)
        userLabel.isHidden = account.isEmpty
        userLabel.toolTip = account.isEmpty ? nil : account
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = BoostTile.fill.cgColor }
    }
}
