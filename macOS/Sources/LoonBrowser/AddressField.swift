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
    /// A click while the field is not being edited; true when it was handled instead of editing the address.
    var onRestingClick: ((NSEvent) -> Bool)?
    /// Set while `AddressField.focus()` gives this field the keyboard.
    var isTakingFocus = false

    // The window gives the view under a press the keyboard before it sends the view the press, so a field at rest would
    // be edited already when `mouseDown` runs and the click would place a caret. At rest the press decides there instead.
    override var acceptsFirstResponder: Bool {
        if currentEditor() == nil, !isTakingFocus, let event = NSApp.currentEvent, event.type == .leftMouseDown,
           event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) {
            return false
        }
        return super.acceptsFirstResponder
    }

    /// How far, in points, a click may move before it lets go and still be a click: a trackpad click often moves a
    /// few points, which the field editor takes for a drag across a character or two.
    static let clickSlop: CGFloat = 6

    // At rest the field shows the site over this text, which is the full address, so a caret placed where
    // the click landed would sit at an unrelated spot in it: a click selects it all instead. A drag still selects
    // the part it crosses.
    override func mouseDown(with event: NSEvent) {
        if let editor = currentEditor() {
            // The window sends a double click's second press to the view that took its first, so a click that selected
            // the whole address at rest is followed here by one the field editor would take as a word to select.
            let whole = NSRange(location: 0, length: (editor.string as NSString).length)
            if event.clickCount > 1, editor.selectedRange == whole { return }
            return super.mouseDown(with: event)
        }
        if onRestingClick?(event) == true { return }
        (superview as? AddressField)?.focus()
        // The field editor follows the press until the release, placing a caret or selecting what a drag crosses.
        super.mouseDown(with: event)
        guard let editor = currentEditor() else { return }
        let release = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp ? $0.locationInWindow : nil } ?? event.locationInWindow
        let travel = hypot(release.x - event.locationInWindow.x, release.y - event.locationInWindow.y)
        if editor.selectedRange.length == 0 || travel <= Self.clickSlop { editor.selectAll(nil) }
    }

    // For a secondary click at rest AppKit starts editing without making the field first responder, so `onEditingChange`
    // would not hear of it and the site would stay drawn over the text being edited. Editing starts here first instead.
    override func rightMouseDown(with event: NSEvent) {
        if currentEditor() == nil { (superview as? AddressField)?.focus() }
        super.rightMouseDown(with: event)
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
        didSet { if opensSitePanel != oldValue { setAccessibilityHelp(opensSitePanel ? "Shows this site’s settings" : nil) } }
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
/// every editing behavior. Editing shows the full address; hovering shows a button that copies it and, where the page
/// has a site panel, one that opens it, as Arc's does. A page that can have a Boost keeps the Boosts button at the field's end.
@MainActor
final class AddressField: NSView, NSTextFieldDelegate {
    static let placeholder = "Search or enter address"
    /// Arc's glyphs: 28 pt apart, the last 10 pt from the field's end (its 16 pt glyph centered 18 pt in).
    private static let glyphPitch: CGFloat = 28
    private static let lastGlyphInset: CGFloat = 18
    /// Arc's plate behind each glyph, square.
    private static let glyphPlate: CGFloat = 28
    private static let siteGap: CGFloat = 2
    /// The site icon and the gap after it.
    private static let iconRoom = Theme.siteIconSize + 3

    /// The text field, and its editor, keep scroll events to themselves; the sidebar switches spaces with them.
    /// The text field is a 16 pt strip of the 36 pt field, so a press on the rest of it, or on the site icon, comes
    /// here for `mouseDown`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, let event = NSApp.currentEvent else { return hit }
        switch event.type {
        case .scrollWheel: return self
        case .leftMouseDown where hit === siteIcon: return self
        default: return hit
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !isEditing { textField.mouseDown(with: event) }
    }

    let securityIcon = SiteButton()
    // Site-supplied artwork must not stand in for the browser's connection or warning symbol.
    let siteIcon = NSImageView()
    private var iconWidth: NSLayoutConstraint!
    /// At rest, the site icon makes room for a site that would not fit whole even with every glyph gone.
    private var iconGivesWay = false
    var artwork: ((URL) -> NSImage?)?
    let textField = AddressTextField()
    let siteLabel = AddressSiteLabel(labelWithString: "")
    let copyButton = AddressGlyphButton()
    /// Opens the site panel; hidden where there is none (`offersSitePanel`).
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
    private var copyCenter: NSLayoutConstraint!
    private var siteControlsCenter: NSLayoutConstraint!
    /// The editing ring's color, readable against the sidebar (`SelectionStyle.focusEdge`).
    var focusColor = NSColor.controlAccentColor { didSet { showRing() } }
    /// The link, site controls and Boosts glyphs (`SidebarChrome.fieldGlyph`); a little window keeps the system's.
    var glyphColor = NSColor.secondaryLabelColor { didSet { showGlyphColors() } }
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
    /// Whether the page shown is a web page with a site the site panel can show. A little window has no site panel.
    var offersSitePanel = false {
        didSet {
            guard offersSitePanel != oldValue else { return }
            showSecurityIcon()
            showSite()
        }
    }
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
        textField.onRestingClick = { [weak self] event in self?.pressButtonMissedByHover(at: event) ?? false }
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
                        siteLabel.trailingAnchor.constraint(equalTo: boostButton.leadingAnchor, constant: -Self.siteGap),
                        siteLabel.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -Self.siteGap)]
        copyCenter = copyButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Self.lastGlyphInset)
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
            copyCenter,
            siteControlsCenter,
            boostButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -Self.lastGlyphInset),
        ])
        for button in [copyButton, siteControlsButton, boostButton] {
            NSLayoutConstraint.activate([
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: Self.glyphPlate),
                button.heightAnchor.constraint(equalToConstant: Self.glyphPlate),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { if let moveMonitor { NSEvent.removeMonitor(moveMonitor) } }

    /// The field's fill over the sidebar (`SidebarChrome.fieldFill`).
    var fill: NSColor = Theme.sidebarFill {
        didSet { if fill != oldValue { needsDisplay = true } }
    }

    // The site's room beside the glyphs is known only once the field has its width, and a glyph that gives way or comes
    // back then moves the site's end, which is laid out again in the same pass rather than a frame late.
    override func layout() {
        super.layout()
        if showSite() { super.layout() }
    }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        showRing()
    }
    override var wantsUpdateLayer: Bool { true }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    private func pointerMoved(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        hovering = visibleRect.contains(convert(event.locationInWindow, from: nil))
    }

    /// At rest, the site over the transparent full address, the Boosts button where the page can have a Boost, and, while
    /// the pointer is over the field, the copy button and, where the page has a site panel, the site controls button;
    /// while editing, or with no site (a blank page's placeholder), the text field alone. A glyph without room for the
    /// whole site beside it is not shown (`glyphsWithRoom`), and where the site is still cut short beside none, the site
    /// icon gives way too; the security icon stays. True when that moved a glyph or the site's end.
    @discardableResult
    private func showSite() -> Bool {
        let resting = !isEditing
        let showsSite = resting && !display.site.isEmpty
        if showsSite, !siteLabel.isHidden, siteLabel.stringValue != display.site { Motion.crossfade(siteLabel) }
        // Called on every layout, and a new value, even an equal one, asks for another.
        if siteLabel.stringValue != display.site { siteLabel.stringValue = display.site }
        siteLabel.isHidden = !showsSite
        textField.alphaValue = showsSite ? 0 : 1
        let glyphs = glyphsWithRoom()
        let hovered = resting && (hovering || isShowingSiteControls || copiedSign.isShowing)
        copyButton.isHidden = !(hovered && glyphs.contains(copyButton))
        siteControlsButton.isHidden = !(hovered && glyphs.contains(siteControlsButton))
        boostButton.isHidden = !(resting && glyphs.contains(boostButton))
        // Editing hides every glyph, and they come back where they were. A button not offered leaves no gap.
        let siteControls = -Self.lastGlyphInset - (glyphs.contains(boostButton) ? Self.glyphPitch : 0)
        let copy = siteControls - (glyphs.contains(siteControlsButton) ? Self.glyphPitch : 0)
        let trailing = siteTrailing[!copyButton.isHidden ? 2 : !boostButton.isHidden ? 1 : 0]
        let iconGivesWay = showsSite && glyphs.isEmpty && siteIcon.image != nil
            && siteRoom(beside: 0) < siteLabel.intrinsicContentSize.width
        // Called on every layout: the constraints change only when the glyphs or the icon do.
        let moved = siteControlsCenter.constant != siteControls || copyCenter.constant != copy || !trailing.isActive
            || iconGivesWay != self.iconGivesWay
        if moved {
            self.iconGivesWay = iconGivesWay
            iconWidth.constant = siteIcon.image == nil || iconGivesWay ? 0 : Self.iconRoom
            siteControlsCenter.constant = siteControls
            copyCenter.constant = copy
            NSLayoutConstraint.deactivate(siteTrailing)
            trailing.isActive = true
        }
        textField.toolTip = resting && !display.link.isEmpty ? display.link : nil
        return moved
    }

    /// The glyphs the page offers at the field's end that leave the whole site room beside them, all counted as shown so
    /// that nothing moves when the pointer comes. As the field narrows they give way in turn, each to something else
    /// that does the same: Site Controls to the site button, Copy Link to ⇧⌘C, then Boosts to the site panel's row.
    private func glyphsWithRoom() -> [AddressGlyphButton] {
        var glyphs: [AddressGlyphButton] = display.link.isEmpty ? [] : offersSitePanel ? [siteControlsButton, copyButton] : [copyButton]
        if boost != nil { glyphs.append(boostButton) }
        let site = siteLabel.intrinsicContentSize.width
        while !glyphs.isEmpty, siteRoom(beside: glyphs.count) < site { glyphs.removeFirst() }
        return glyphs
    }

    /// How wide the site can be beside `count` glyphs at the field's end, with the site icon shown.
    private func siteRoom(beside count: Int) -> CGFloat {
        let end = count == 0 ? textField.frame.maxX
            : bounds.maxX - Self.lastGlyphInset - CGFloat(count - 1) * Self.glyphPitch - Self.glyphPlate / 2 - Self.siteGap
        return end - textField.frame.minX - (iconGivesWay ? Self.iconRoom : 0)
    }

    private func showBoost() {
        let label = boost?.active.map { "Edit Boost \($0)" } ?? "Boost This Site"
        boostButton.setAccessibilityLabel(label)
        boostButton.toolTip = label
        boostButton.layer?.backgroundColor = boost?.isPanelOpen == true ? Theme.hoverFill.cgColor : nil
        showSite()
    }

    /// The copied sign's checkmark keeps its own color until it goes, when the sign asks for the link's again.
    private func showGlyphColors() {
        if !copiedSign.isShowing { copyButton.contentTintColor = glyphColor }
        siteControlsButton.contentTintColor = glyphColor
        boostButton.contentTintColor = glyphColor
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
        let glyphs = glyphsWithRoom()
        if glyphs.contains(copyButton), copyButton.frame.contains(point) {
            copyLink()
        } else if glyphs.contains(siteControlsButton), siteControlsButton.frame.contains(point) {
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

    @objc private func siteControlsPressed() { onSiteButton?(siteControlsButton) }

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
        // Every page event comes here, and nearly all leave the icon as it is. The label names its one symbol.
        if securityIcon.toolTip != label {
            securityIcon.image = Theme.symbol(symbol, label, pointSize: 11, weight: .semibold)
            securityIcon.setAccessibilityLabel(label)
            securityIcon.toolTip = label
        }
        if securityIcon.contentTintColor != tint { securityIcon.contentTintColor = tint }
        securityIcon.hasSite = offersSitePanel
        securityIcon.opensSitePanel = !isEditing && offersSitePanel
        refreshSiteIcon()
    }

    func refreshSiteIcon() {
        let url = isEditing ? completedSite?.url : URL(string: display.link)
        let image = url.flatMap { artwork?($0) }
        siteIcon.image = image
        iconWidth?.constant = image == nil || iconGivesWay ? 0 : Self.iconRoom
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
        textField.isTakingFocus = true
        window.makeFirstResponder(textField)
        textField.isTakingFocus = false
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
