// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The address field's text field. It tells its container when editing starts and ends, so the
/// container can show that it has the keyboard.
@MainActor
final class AddressTextField: NSTextField {
    var onEditingChange: (() -> Void)?
    /// ⌘↩ while editing; true when it was handled.
    var onCommandReturn: (() -> Bool)?
    /// A click while the field is not being edited; true when it was handled instead of placing a caret.
    var onRestingClick: ((NSEvent) -> Bool)?

    // At rest the field shows the site over this text, which is the full address, so a caret placed where
    // the click landed would sit at an unrelated spot in it: the click selects it all instead.
    override func mouseDown(with event: NSEvent) {
        if currentEditor() == nil, onRestingClick?(event) == true { return }
        super.mouseDown(with: event)
    }

    // ⌘↩ never reaches the field editor as a command; the window offers it to the views first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard isReturn, currentEditor() != nil, let onCommandReturn,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, onCommandReturn() else {
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// At rest a secondary click shows the address field's own menu; while editing, the text menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        if currentEditor() == nil, let field = superview as? AddressField { return field.restingMenu }
        return super.menu(for: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        onEditingChange?()
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onEditingChange?()
    }
}

/// The site shown over the address at rest. Clicks go through it to the text field beneath.
final class AddressSiteLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The address field's icon: the page's security, and on a web page the button that opens the site panel. Anywhere
/// else it is only a picture, which clicks, the keyboard and VoiceOver pass over.
@MainActor
final class SiteButton: NSButton {
    /// Whether the page shown has a site. Shift-Tab from the address field asks whether the button can take the
    /// keyboard while that field is still being edited, when the button does not open the panel yet.
    var hasSite = false
    var opensSitePanel = false {
        didSet { setAccessibilityHelp(opensSitePanel ? "Shows this site’s settings" : nil) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { opensSitePanel ? super.hitTest(point) : nil }
    override var canBecomeKeyView: Bool { hasSite && super.canBecomeKeyView }
    override func accessibilityRole() -> NSAccessibility.Role? { opensSitePanel ? .button : .image }
    override func accessibilityPerformPress() -> Bool { opensSitePanel && super.accessibilityPerformPress() }
}

/// One of the glyphs at the address field's end, whose layer draws its plate.
@MainActor
final class AddressGlyphButton: NSButton {
    // The bezel's own insets would lay the layer out taller than the 28 pt plate and off the field's middle.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}

/// What the address field's Boosts button says of the page's site.
struct AddressBoost: Equatable {
    /// The Boost a click edits, by name, while a Boost changes the page; nil while none does.
    var active: String?
    /// Whether the page's Boost panel is open.
    var isPanelOpen = false
}

/// The address field: shows the committed page truthfully, edits freely, and never lets a
/// background page update overwrite what the person is typing. While it is being edited, a ring in the
/// space's accent goes around it.
///
/// At rest it shows only the site (`AddressDisplay.site`) in a label over the text field, which keeps the
/// full address but is drawn transparent, so the field keeps the keyboard path, the accessibility value and
/// every editing behavior. Editing shows the full address; hovering shows a button that copies it and one that opens
/// the site's controls, as Arc's does. A page that can have a Boost keeps the Boosts button at the field's end.
@MainActor
final class AddressField: NSView, NSTextFieldDelegate {
    static let placeholder = "Search or enter address"
    /// Arc's glyphs: 28 pt apart, the last 10 pt from the field's end (its 16 pt glyph centered 18 pt in).
    private static let glyphPitch: CGFloat = 28
    private static let lastGlyphInset: CGFloat = 18

    /// The text field, and its editor, keep scroll events to themselves; the sidebar switches spaces with them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && NSApp.currentEvent?.type == .scrollWheel ? self : hit
    }

    let securityIcon = SiteButton()
    // Site-supplied artwork must not stand in for the browser's connection or warning symbol.
    let siteIcon = NSImageView()
    private var iconWidth: NSLayoutConstraint!
    var artwork: ((URL) -> NSImage?)?
    let textField = AddressTextField()
    let siteLabel = AddressSiteLabel(labelWithString: "")
    let copyButton = AddressGlyphButton()
    /// The site's controls: the site panel on a web page, and elsewhere the menu a secondary click on the field at rest offers.
    let siteControlsButton = AddressGlyphButton()
    let boostButton = AddressGlyphButton()
    /// Where Copy Link writes; tests give their own so the person's clipboard is never touched.
    var pasteboard = NSPasteboard.general
    private lazy var copiedSign = CopiedSign(on: copyButton, pointSize: 15) { [weak self] in
        self?.showGlyphColors()
        self?.showSite()
    }
    private var hovering = false { didSet { if hovering != oldValue { showSite() } } }
    private var moveMonitor: Any?
    private var siteTrailing: [NSLayoutConstraint] = []
    private var siteControlsCenter: NSLayoutConstraint!
    /// The editing ring's color, readable against the sidebar (`SelectionStyle.focusEdge`).
    var focusColor = NSColor.controlAccentColor { didSet { showRing() } }
    /// The link, site controls and Boosts glyphs at rest (`SidebarChrome.fieldGlyph`); a little window keeps the system's.
    var glyphColor = NSColor.secondaryLabelColor { didSet { showGlyphColors() } }
    /// The Boosts glyph while a Boost changes the page (`SidebarChrome.fieldGlyph(lit:)`).
    var litGlyphColor = NSColor.controlAccentColor { didSet { showGlyphColors() } }
    weak var target: AnyObject?
    var action: Selector?
    /// Called once Return or Escape has ended editing, to give keyboard focus back to the page.
    var onFinishEditing: (() -> Void)?
    /// Called after each edit of the typed text, and once editing has ended however it ended.
    var onTextChange: (() -> Void)?
    var onEndEditing: (() -> Void)?
    /// A click on the site icon or the sliders glyph of a web page, which opens the site controls under the view clicked.
    var onSiteButton: ((NSView) -> Void)?
    /// While the site controls are open the sliders glyph stays shown on its plate, as Arc's does.
    var isShowingSiteControls = false {
        didSet {
            siteControlsButton.layer?.backgroundColor = isShowingSiteControls ? Theme.hoverFill.cgColor : nil
            showSite()
        }
    }
    /// The Boosts button's state, or nil where the page can have no Boost, which hides the button.
    var boost: AddressBoost? { didSet { if boost != oldValue { showBoost() } } }
    var onBoostButton: (() -> Void)?
    /// Whether the page shown is a web page with a site the site panel can show; set with each `show(_:)`.
    var offersSitePanel = false { didSet { showSecurityIcon() } }
    /// Offered each key command of the field editor first; true means it was handled.
    var commandHandler: ((Selector, NSTextView) -> Bool)?
    /// Completes a visited site as it is typed.
    let siteCompletion = InlineSiteCompletion()
    /// ⌘↩ while a visited site is completed: called with the typed text, without the completed part, to
    /// search for it, once editing has ended.
    var onSearchTyped: ((String) -> Void)?
    private(set) var display = AddressDisplay(text: "", security: .local)
    /// The page whose address the text field was last given. Editing keeps it while `display` follows the page on.
    private var filled = AddressDisplay(text: "", security: .local)
    /// What a secondary click on the field at rest offers, for the page it names. Its items act through the
    /// window's responder chain, which validates them for the shown page.
    let restingMenu: NSMenu = {
        let menu = NSMenu(title: "Address")
        menu.addItem(NSMenuItem(title: "Allow Ads on This Site", action: #selector(BrowserWindowController.toggleAdsOnSite(_:)),
                                keyEquivalent: ""))
        return menu
    }()
    /// The placeholder and search glyph color.
    private(set) var hintColor = NSColor.tertiaryLabelColor

    init() {
        super.init(frame: .zero)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        // AppKit queues one entered event per visit. When that one is lost, the tracking area is sent nothing more, not
        // even moves, until the pointer has left and come back, so the field also reads the moves the app is sent.
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved(event) }
            return event
        }
        wantsLayer = true
        layer?.cornerRadius = Theme.sidebarCorner
        identifier = NSUserInterfaceItemIdentifier("address")
        securityIcon.translatesAutoresizingMaskIntoConstraints = false
        securityIcon.setContentHuggingPriority(.required, for: .horizontal)
        securityIcon.isBordered = false
        securityIcon.imagePosition = .imageOnly
        securityIcon.imageScaling = .scaleNone
        securityIcon.identifier = NSUserInterfaceItemIdentifier("address.site-button")
        securityIcon.target = self
        securityIcon.action = #selector(siteButtonPressed)
        // Shift-Tab from the address reaches the site button.
        securityIcon.nextKeyView = textField
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 13)
        textField.placeholderString = Self.placeholder
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        textField.onEditingChange = { [weak self] in self?.showRing(); self?.showSecurityIcon(); self?.showSite() }
        textField.onCommandReturn = { [weak self] in self?.searchTyped() ?? false }
        textField.onRestingClick = { [weak self] event in
            guard let self else { return false }
            if pressButtonMissedByHover(at: event) { return true }
            guard !siteLabel.isHidden else { return false }
            focus()
            return true
        }
        textField.setAccessibilityLabel("Address and search")
        textField.identifier = NSUserInterfaceItemIdentifier("address.text")
        textField.translatesAutoresizingMaskIntoConstraints = false
        siteLabel.font = .systemFont(ofSize: 13)
        siteLabel.textColor = .labelColor
        // The end of a host is its registrable domain, the part a lookalike cannot copy, so a long one is cut
        // at its start.
        siteLabel.lineBreakMode = .byTruncatingHead
        siteLabel.cell?.wraps = false
        siteLabel.setAccessibilityElement(false)
        siteLabel.identifier = NSUserInterfaceItemIdentifier("address.site")
        siteLabel.translatesAutoresizingMaskIntoConstraints = false
        siteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        siteLabel.isHidden = true
        for (button, symbol, label, id, action) in [
            (copyButton, "link", "Copy Link", "address.copy", #selector(copyButtonPressed)),
            (siteControlsButton, "slider.horizontal.3", "Site Controls", "address.siteControls",
             #selector(siteControlsPressed)),
            (boostButton, "wand.and.stars", "Boost This Site", "address.boost", #selector(boostButtonPressed)),
        ] {
            button.image = Theme.symbol(symbol, label, pointSize: 15)
            button.isBordered = false
            button.bezelStyle = .accessoryBarAction
            button.imagePosition = .imageOnly
            button.contentTintColor = glyphColor
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            button.isHidden = true
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
        }
        siteIcon.translatesAutoresizingMaskIntoConstraints = false
        siteIcon.imageScaling = .scaleProportionallyDown
        siteIcon.setAccessibilityElement(false)
        iconWidth = siteIcon.widthAnchor.constraint(equalToConstant: 0)
        addSubview(siteIcon)
        addSubview(securityIcon)
        addSubview(textField)
        addSubview(siteLabel)
        addSubview(copyButton)
        addSubview(siteControlsButton)
        addSubview(boostButton)
        siteTrailing = [siteLabel.trailingAnchor.constraint(equalTo: textField.trailingAnchor),
                        siteLabel.trailingAnchor.constraint(equalTo: boostButton.leadingAnchor, constant: -2),
                        siteLabel.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -2)]
        siteControlsCenter = siteControlsButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Self.lastGlyphInset)
        NSLayoutConstraint.activate([
            securityIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            securityIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            securityIcon.widthAnchor.constraint(equalToConstant: 14),
            siteIcon.leadingAnchor.constraint(equalTo: securityIcon.trailingAnchor, constant: 3),
            siteIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            siteIcon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            iconWidth,
            textField.leadingAnchor.constraint(equalTo: siteIcon.trailingAnchor, constant: 3),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
            siteLabel.leadingAnchor.constraint(equalTo: textField.leadingAnchor),
            siteLabel.firstBaselineAnchor.constraint(equalTo: textField.firstBaselineAnchor),
            siteTrailing[0],
            siteControlsCenter,
            copyButton.centerXAnchor.constraint(equalTo: siteControlsButton.centerXAnchor, constant: -Self.glyphPitch),
            boostButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Self.lastGlyphInset),
        ])
        for button in [copyButton, siteControlsButton, boostButton] {
            NSLayoutConstraint.activate([
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                // Arc's 28 pt plate.
                button.widthAnchor.constraint(equalToConstant: 28),
                button.heightAnchor.constraint(equalToConstant: 28),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { if let moveMonitor { NSEvent.removeMonitor(moveMonitor) } }

    /// The field's fill over the sidebar (`SidebarChrome.fieldFill`).
    var fill: NSColor = Theme.sidebarFill {
        didSet { if fill != oldValue { needsDisplay = true } }
    }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        showRing()
    }
    override var wantsUpdateLayer: Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? { isEditing ? super.menu(for: event) : restingMenu }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    private func pointerMoved(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        hovering = visibleRect.contains(convert(event.locationInWindow, from: nil))
    }

    /// At rest, the site over the transparent full address, the Boosts button where the page can have a Boost, and the
    /// copy and site controls buttons while the pointer is over the field; while editing, or with no site (a blank page's placeholder), the text field alone.
    private func showSite() {
        let resting = !isEditing
        let showsSite = resting && !display.site.isEmpty
        if showsSite, !siteLabel.isHidden, siteLabel.stringValue != display.site { Motion.crossfade(siteLabel) }
        siteLabel.stringValue = display.site
        siteLabel.isHidden = !showsSite
        textField.alphaValue = showsSite ? 0 : 1
        let showsCopy = resting && (hovering || isShowingSiteControls || copiedSign.isShowing) && !display.link.isEmpty
        copyButton.isHidden = !showsCopy
        siteControlsButton.isHidden = !showsCopy
        let showsBoost = resting && boost != nil
        boostButton.isHidden = !showsBoost
        // Editing hides every glyph, and they come back where they were.
        siteControlsCenter.constant = -Self.lastGlyphInset - (boost == nil ? 0 : Self.glyphPitch)
        NSLayoutConstraint.deactivate(siteTrailing)
        siteTrailing[showsCopy ? 2 : showsBoost ? 1 : 0].isActive = true
        textField.toolTip = resting && !display.link.isEmpty ? display.link : nil
    }

    private func showBoost() {
        let label = boost?.active.map { "Edit Boost \($0)" } ?? "Boost This Site"
        boostButton.setAccessibilityLabel(label)
        boostButton.toolTip = label
        boostButton.layer?.backgroundColor = boost?.isPanelOpen == true ? Theme.hoverFill.cgColor : nil
        showGlyphColors()
        showSite()
    }

    /// The copied sign's checkmark keeps its own color until it goes, when the sign asks for the link's again.
    private func showGlyphColors() {
        if !copiedSign.isShowing { copyButton.contentTintColor = glyphColor }
        siteControlsButton.contentTintColor = glyphColor
        boostButton.contentTintColor = boost?.active == nil ? glyphColor : litGlyphColor
    }

    /// A click at rest on the place of a hover button that is hidden because the field missed the pointer coming in
    /// and it has not moved since: it does what that button does. True when it did.
    ///
    /// With the pointer seen, the button would be there under that click, so the click goes to it rather than starting
    /// to edit. Hidden buttons keep their laid-out frames.
    private func pressButtonMissedByHover(at event: NSEvent) -> Bool {
        guard !hovering, !display.link.isEmpty else { return false }
        layoutSubtreeIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        if copyButton.frame.contains(point) {
            copyLink()
        } else if siteControlsButton.frame.contains(point) {
            siteControlsPressed()
        } else {
            return false
        }
        return true
    }

    /// Writes the page's address, or `address`, to the pasteboard, as a URL and as text, without tracking parameters
    /// (`CleanLink`). False when there is none. The link glyph shows the copied sign only without `address`, which can
    /// be another row's or come from another button.
    @discardableResult
    func copyLink(_ address: String? = nil) -> Bool {
        let source = address ?? display.link
        guard !source.isEmpty else { return false }
        let link = CleanLink.cleaned(source)
        pasteboard.declareTypes([.string, .URL], owner: nil)
        guard pasteboard.setString(link, forType: .string), pasteboard.setString(link, forType: .URL) else { return false }
        if address == nil { copiedSign.show(for: source) }
        return true
    }

    @objc private func copyButtonPressed() { copyLink() }

    @objc private func boostButtonPressed() { onBoostButton?() }

    @objc private func siteButtonPressed() {
        if securityIcon.opensSitePanel { onSiteButton?(securityIcon) }
    }

    @objc private func siteControlsPressed() {
        if securityIcon.opensSitePanel {
            onSiteButton?(siteControlsButton)
        } else {
            let below = NSPoint(x: siteControlsButton.frame.minX, y: siteControlsButton.frame.minY - 4)
            restingMenu.popUp(positioning: nil, at: below, in: self)
        }
    }

    /// Set on the layer at once, not at the next display, so the ring follows the editing exactly. Called
    /// when editing starts and ends, and after the placeholder changes: changing it while editing makes
    /// AppKit end and quietly restart the editing.
    private func showRing() {
        layer?.borderColor = focusColor.cgColor
        layer?.borderWidth = isEditing ? SelectionStyle.focusedEdgeWidth : 0
    }

    var stringValue: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    var isEditing: Bool { textField.currentEditor() != nil }

    /// What the person typed, without a completed site after it.
    var typedText: String { isEditing ? siteCompletion.typed : stringValue }

    /// The visited site the field reads as completed, while its text is still that completion.
    var completedSite: SiteCompletion? { siteCompletion.site(for: stringValue) }

    /// The full address of the page the field names, as it was or edited on the same host; nil once another site or a
    /// search is typed. The text alone hides `https://`, so read as typed it could turn into plain http or a search.
    var pageAddress: URL? {
        guard let page = URL(string: filled.link) else { return nil }
        return stringValue == filled.text ? page : AddressInput.editedAddress(stringValue, of: page)
    }

    private func fillWithPageAddress() {
        textField.stringValue = display.text
        filled = display
    }

    /// Draws the placeholder and search glyph in the sidebar's contrast-checked color rather than the
    /// vibrant system colors, which a space's tint or an offscreen render can make unreadable.
    func applyHintColor(_ color: NSColor) {
        hintColor = color
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        textField.placeholderAttributedString = NSAttributedString(string: Self.placeholder, attributes: [
            .foregroundColor: color, .font: textField.font ?? NSFont.systemFont(ofSize: 13), .paragraphStyle: paragraph,
        ])
        show(display)
        showRing()
    }

    func show(_ display: AddressDisplay) {
        self.display = display
        copiedSign.pageShows(display.link)
        showSecurityIcon()
        if !isEditing { fillWithPageAddress() }
        showSite()
    }

    /// The page's security while the field shows it; while it is edited, what is typed is a search or a new
    /// address, so the icon says search.
    private func showSecurityIcon() {
        let (symbol, tint): (String, NSColor) = switch isEditing ? .local : display.security {
        case .secure: ("lock.fill", .secondaryLabelColor)
        case .mixed: ("lock.slash", .systemOrange)
        case .notSecure: ("exclamationmark.triangle", .systemOrange)
        case .local: ("magnifyingglass", hintColor)
        case .loopback: ("info.circle", .secondaryLabelColor)
        }
        let label = isEditing ? "Search" : Self.securityDescription(display.security)
        securityIcon.image = Theme.symbol(symbol, label, pointSize: 11, weight: .semibold)
        securityIcon.contentTintColor = tint
        securityIcon.setAccessibilityLabel(label)
        securityIcon.toolTip = label
        securityIcon.hasSite = offersSitePanel
        securityIcon.opensSitePanel = !isEditing && offersSitePanel
        refreshSiteIcon()
    }

    func refreshSiteIcon() {
        let url = isEditing ? completedSite?.homeURL : URL(string: display.link)
        let image = url.flatMap { artwork?($0) }
        siteIcon.image = image
        iconWidth?.constant = image == nil ? 0 : Theme.siteIconSize + 3
    }

    /// What a page's security is called, on the site button and in the site panel.
    static func securityDescription(_ security: AddressDisplay.Security) -> String {
        switch security {
        case .secure: "Secure connection"
        case .mixed: "Some content on this page is not secure"
        case .notSecure: "Not secure"
        case .local: "Search"
        case .loopback: "Local address on this Mac"
        }
    }

    /// Starts editing with all the text selected. A field already being edited starts over: making it first
    /// responder anew ends that editing, which puts back the page's address, so the completion is dropped with
    /// the text it added and Return never opens that text as if it were typed.
    func focus() {
        guard let window else { return }
        window.makeFirstResponder(textField)
        siteCompletion.reset()
        textField.currentEditor()?.selectAll(nil)
    }

    func abandonEditing() {
        if isEditing { window?.makeFirstResponder(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        siteCompletion.textDidChange(in: textField)
        refreshSiteIcon()
        onTextChange?()
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        siteCompletion.reset()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Leaving the field without committing restores the truth.
        if (notification.userInfo?["NSTextMovement"] as? Int) != NSTextMovement.return.rawValue {
            fillWithPageAddress()
        }
        onEndEditing?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if commandHandler?(selector, textView) == true { return true }
        siteCompletion.noteCommand(selector, in: textView)
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let action { NSApp.sendAction(action, to: target, from: self) }
            finishEditing()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            fillWithPageAddress()
            finishEditing()
            return true
        default:
            return false
        }
    }

    /// ⌘↩ while a visited site is completed: searches exactly what was typed, even text that reads as an
    /// address, leaving out the completed site, also when that site was forgotten while it showed. Without a
    /// completion ⌘↩ is not the field's.
    private func searchTyped() -> Bool {
        guard siteCompletion.shows(stringValue) else { return false }
        let typed = siteCompletion.typed
        textField.stringValue = typed
        onSearchTyped?(typed)
        finishEditing()
        return true
    }

    /// Drops a completion the profile no longer stands behind (`InlineSiteCompletion.revalidate`).
    func revalidateSiteCompletion() {
        if siteCompletion.revalidate(in: textField) { refreshSiteIcon(); onTextChange?() }
    }

    /// Ends editing, then lets the window hand keyboard focus on (to the shown page, if any).
    private func finishEditing() {
        window?.makeFirstResponder(nil)
        onFinishEditing?()
    }
}
