// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

extension CommandBarSearch {
    /// The most suggestions the address field lists.
    static let addressSuggestionLimit = 6

    /// What the address field suggests for `query`: the profile's open tabs, kept tabs, favorites and
    /// web apps whose title or address matches, the way the command bar matches them, and only those
    /// that hold a web address. Nothing but the store is read and nothing is fetched; a visited site the
    /// typed text starts is completed in the field itself (`InlineSiteCompletion`), not listed here.
    /// When it completed to one of the site's often visited pages, the site's home page is listed first. Often
    /// visited pages holding the typed words (`historyPageEntries`) follow the profile's pages, within the limit.
    static func addressSuggestions(in state: BrowserState, profile: ProfileID, currentSpace: SpaceID,
                                   query: String) -> [CommandBarEntry] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return addressSuggestions(list(in: state, profile: profile, currentSpace: currentSpace), query: query)
    }

    /// `addressSuggestions(in:)` for a `query` that is not blank, over a library already read, with the field's
    /// `completion` and the profile's often visited `pages`.
    static func addressSuggestions(_ list: SearchList, query: String, completion: SiteCompletion? = nil,
                                   pages: [SearchRow] = []) -> [CommandBarEntry] {
        let home = completion.flatMap(homeEntry(for:)).map { [$0] } ?? []
        let items = matching(list.items.lazy.filter(\.isWebPage), words: searchWords(query), limit: addressSuggestionLimit)
        let visited = historyPageEntries(pages, query: query, completion: completion, listed: items)
        return Array((home + items + visited).prefix(addressSuggestionLimit))
    }
}

/// The suggestions under the address field while it is being edited: pages of the window's profile
/// that match what is typed. None is chosen until the person picks one with the arrow keys or a
/// click, so Return still opens what the field reads, a completed visited site included (`InlineSiteCompletion`).
/// A chosen page is shown the way a sidebar click shows
/// it: the same live page when it is open, or the kept page reopened. A chosen page of History opens in the tab
/// the field belongs to, as Return on its address would.
@MainActor
final class AddressSuggestionsController {
    unowned let sidebar: SidebarViewController // lint-allow: no-unowned owner reference, to become weak
    let view = AddressSuggestionsView()
    private(set) var entries: [CommandBarEntry] = []
    /// The suggestion the arrow keys or a click chose; nil while none is.
    private(set) var highlighted: CommandBarEntry.Target?
    /// Whether the list follows the field: from an edit or Down until Escape, Tab or the end of editing.
    private(set) var isActive = false

    init(sidebar: SidebarViewController) {
        self.sidebar = sidebar
        view.onPress = { [weak self] id in self?.activate(id) }
    }

    var isShown: Bool { !view.isHidden }

    private var field: AddressField { sidebar.addressField }

    // MARK: Showing

    /// Lists what matches the typed text, keeping the chosen suggestion while it is still listed.
    /// Hidden while the field is not being edited, nothing is typed or nothing matches.
    func update(iconsChanged: Bool = false) {
        guard field.isEditing, let browser = sidebar.browser else { return dismiss() }
        isActive = true
        let typed = field.typedText
        let fresh = CommandBarController.isBlank(typed) ? [] : CommandBarSearch.addressSuggestions(
            browser.searchList, query: typed, completion: field.siteCompletion.completion,
            pages: browser.application.oftenPages.rows(in: browser.profileID))
        guard !fresh.isEmpty else { return hideList() }
        if iconsChanged || fresh != entries || !isShown {
            entries = fresh
            view.show(entries, accent: browser.highlightColor, state: browser.state, artwork: field.artwork)
        }
        if let highlighted, !entries.contains(where: { $0.target == highlighted }) { self.highlighted = nil }
        view.highlight(highlighted)
    }

    /// Recomputes the list after the store or a page title changed, while it follows the field.
    func reload(iconsChanged: Bool = false) {
        if isActive { update(iconsChanged: iconsChanged) }
    }

    /// Hides the list until the typed text changes again or Down is pressed.
    func dismiss() {
        isActive = false
        hideList()
        sidebar.browser?.dropSearchListIfUnused()
    }

    private func hideList() {
        entries = []
        highlighted = nil
        view.hide()
    }

    // MARK: Keyboard

    /// Handles a key the address field's editor is about to act on; false leaves it to the field.
    /// The arrow keys move through the list, Return opens the chosen suggestion, Escape hides the list
    /// keeping the typed text. Keys that belong to an input method's composition are never taken.
    func handle(_ selector: Selector, in textView: NSTextView) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if !isShown {
                update()
                guard isShown else { return false }
            }
            moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            guard isShown else { return false }
            moveHighlight(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            guard isShown, let highlighted else { return false }
            activate(highlighted)
        case #selector(NSResponder.cancelOperation(_:)):
            guard isShown else { return false }
            dismiss()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            dismiss()
            return false
        default:
            return false
        }
        return true
    }

    /// Down from no choice picks the first suggestion and stops at the last; Up from the first goes
    /// back to no choice, where Return opens what is typed.
    private func moveHighlight(by offset: Int) {
        let targets = entries.map(\.target)
        let current = highlighted.flatMap { targets.firstIndex(of: $0) }
        let next = (current ?? -1) + offset
        highlighted = next < 0 ? nil : targets[min(next, targets.count - 1)]
        view.highlight(highlighted)
        if let entry = entries.first(where: { $0.target == highlighted }) {
            NSAccessibility.post(element: field.textField, notification: .announcementRequested,
                                 userInfo: [.announcement: view.accessibilityText(for: entry), .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    // MARK: Opening

    /// Shows the suggested page. It is looked up in the store again first: one that is gone, has moved
    /// to another profile or no longer holds a web address is dropped with a notice, and editing goes on;
    /// so is a page of History the profile no longer suggests.
    func activate(_ target: CommandBarEntry.Target) {
        guard let browser = sidebar.browser else { return }
        switch target {
        case .node(let id): activate(node: id, in: browser)
        case .page(let url): open(url, in: browser)
        default: return
        }
    }

    func activate(_ id: NodeID) { activate(.node(id)) }

    private func open(_ url: URL, in browser: BrowserWindowController) {
        let completion = field.siteCompletion.site(for: field.stringValue)
        guard browser.application.oftenPages.suggests(url, in: browser.profileID) || completion?.homeURL == url else {
            highlighted = nil
            update()
            sidebar.showNotice("That page is no longer suggested.", style: .info)
            return
        }
        dismiss()
        field.abandonEditing()
        browser.navigate(to: url, typed: true)
        // abandonEditing leaves the keyboard with the window, so the page is given it, as after Return in the field.
        browser.focusShownPage()
    }

    private func activate(node id: NodeID, in browser: BrowserWindowController) {
        let state = browser.state
        guard let node = state.nodes[id], node.kind != .folder, state.profileID(ofNode: id) == browser.profileID,
              node.url.map(AddressInput.isWebAddress) == true else {
            highlighted = nil
            update()
            sidebar.showNotice("That item is no longer available.", style: .info)
            return
        }
        dismiss()
        field.abandonEditing()
        if node.kind == .webApp, node.displayMode == .window {
            browser.application.openAppWindow(id)
            return
        }
        browser.showFound(node: id)
        browser.focusShownPage()
    }

    // MARK: Receipts

    /// What the list shows, for tests.
    var titles: [String] { entries.map(\.title) }
    var highlightedIndex: Int? { highlighted.flatMap { target in entries.firstIndex { $0.target == target } } }
}

/// The list under the address field: a rounded panel in the field's own fill with one row per
/// suggestion, which pushes the sidebar's contents down rather than covering them.
@MainActor
final class AddressSuggestionsView: NSView {
    static let rowHeight: CGFloat = 38
    /// The panel, set 4 points below the field; the view itself is transparent and takes no space hidden.
    private let card = NSView()
    private let stack = NSStackView()
    private var collapsed: NSLayoutConstraint!
    private var rows: [AddressSuggestionRow] = []
    var onPress: ((CommandBarEntry.Target) -> Void)?
    /// The details' color, readable on the card over the space's tint (the sidebar's `fieldHint`).
    var detailColor = NSColor.secondaryLabelColor {
        didSet { for row in rows { row.detailColor = detailColor } }
    }
    /// The address field's own fill (the sidebar's `fieldFill`).
    var fill = NSColor.clear {
        didSet { card.layer?.backgroundColor = fill.cgColor }
    }

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("address.suggestions")
        card.wantsLayer = true
        card.layer?.cornerRadius = Theme.sidebarCorner
        card.translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Suggestions")
        stack.orientation = .vertical
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        card.addSubview(stack)
        collapsed = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor).withPriority(.defaultHigh),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        hide()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The rows, top first.
    var shownRows: [AddressSuggestionRow] { isHidden ? [] : rows }

    func show(_ entries: [CommandBarEntry], accent: NSColor, state: BrowserState, artwork: ((URL) -> NSImage?)?) {
        for row in rows { row.removeFromSuperview() }
        rows = entries.compactMap { entry in
            let url: URL?
            switch entry.target {
            case .node(let id): url = state.nodes[id].flatMap { $0.homeURL ?? $0.url }
            case .page(let page): url = page
            default: return nil
            }
            let row = AddressSuggestionRow(target: entry.target)
            let icon = url.flatMap { artwork?($0) } ?? Theme.monogram(for: url?.host(), size: Theme.siteIconSize, rounded: entry.kind == .webApp)
            row.configure(entry, icon: icon,
                          accessibilityText: accessibilityText(for: entry), accent: accent)
            row.detailColor = detailColor
            let target = entry.target
            row.onPress = { [weak self] in self?.onPress?(target) }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
            return row
        }
        setAccessibilityChildren(rows)
        collapsed.isActive = false
        isHidden = false
    }

    func hide() {
        for row in rows { row.removeFromSuperview() }
        rows = []
        isHidden = true
        collapsed.isActive = true
    }

    func highlight(_ target: CommandBarEntry.Target?) {
        for row in rows { row.isHighlighted = row.target == target }
    }

    func accessibilityText(for entry: CommandBarEntry) -> String {
        [entry.title, entry.detail, entry.address].compactMap { $0 }.joined(separator: ", ")
    }
}

/// One suggestion: a site icon or monogram, the page's title, and what it is with its address. It never takes
/// the keyboard, so a click acts while the address field keeps editing.
@MainActor
final class AddressSuggestionRow: NSView {
    let target: CommandBarEntry.Target
    private let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    private var accent = NSColor.controlAccentColor
    var detailColor = NSColor.secondaryLabelColor { didSet { showSelection() } }

    var isHighlighted = false {
        didSet {
            guard isHighlighted != oldValue else { return }
            showSelection()
            setAccessibilitySelected(isHighlighted)
        }
    }

    init(target: CommandBarEntry.Target) {
        self.target = target
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("address.suggestion")
        wantsLayer = true
        layer?.cornerRadius = 6
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        icon.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 11)
        // Addresses read left to right whatever the page title's script, and a narrow row cuts the
        // path, never the host that says where the row goes.
        detailLabel.baseWritingDirection = .leftToRight
        detailLabel.lineBreakMode = .byTruncatingTail
        for label in [titleLabel, detailLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        addSubview(icon)
        addSubview(titleLabel)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: AddressSuggestionsView.rowHeight),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.siteIconSize),
            icon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Theme.rowIconGap),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleLabel.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: centerYAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ entry: CommandBarEntry, icon image: NSImage, accessibilityText: String, accent: NSColor) {
        icon.image = image
        titleLabel.stringValue = entry.title
        detailLabel.stringValue = [entry.kind.label, entry.address].compactMap { $0 }.joined(separator: " · ")
        self.accent = accent
        setAccessibilityLabel(accessibilityText)
        toolTip = entry.address
    }

    private func showSelection() {
        titleLabel.textColor = isHighlighted ? .white : .labelColor
        detailLabel.textColor = isHighlighted ? .white : detailColor
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The labels are part of the row: a click anywhere on it is the row's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onPress?() }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHighlighted ? SidebarChrome.readableUnderWhite(accent).cgColor : NSColor.clear.cgColor
        }
    }
}
