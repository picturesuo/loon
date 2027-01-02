// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// One Boost's editor: a card over the page's top-right corner with the Boost's name and switch, Reset, a tint
/// picker, a grid of fonts, Size and Case, Zap with the parts it hid, the Boost's own CSS behind Code, and Share.
/// Every change applies to the page as it is made.
@MainActor
final class BoostEditor: NSViewController, NSTextViewDelegate, NSTextFieldDelegate {
    unowned let library: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let id: UUID
    let name = NSTextField()
    let enabled = NSSwitch()
    let closeButton = NSButton()
    let resetButton = BoostTile(label: "Reset", symbol: "arrow.counterclockwise", form: .pill)
    let colorPad = BoostColorPad()
    let swatches = Boost.tints.map { BoostSwatch(color: $0.color, name: $0.name) } + [BoostSwatch(color: nil, name: "No Tint")]
    let fontTiles = Boost.fonts.map { BoostFontTile(family: $0) }
    let sizeTile = BoostMenuTile(label: "Size")
    let caseTile = BoostMenuTile(label: "Case")
    let zapButton = BoostTile(label: "Zap", symbol: "bolt.fill")
    let codeButton = BoostTile(label: "Code", symbol: "curlybraces")
    let shareTile = BoostMenuTile(label: "Share")
    let css = BoostCodeView()
    let hiddenParts = NSStackView()
    weak var pane: ContentViewController?
    private(set) var zap: BoostZap?
    private let partsScroll = NSScrollView()
    private lazy var partsHeight = partsScroll.heightAnchor.constraint(equalToConstant: 0)
    private let codeSection = NSStackView()
    private let cssUndo = UndoManager()
    private var listed: [String] = []
    /// What Reset took away, until the next change: while it is kept, Reset reads Undo and puts it back.
    private(set) var undoReset: Boost?
    var dismiss: (() -> Void)?
    /// A new Boost, which joins the library with its first change; closing the panel before that keeps nothing.
    private var draft: Boost?
    var boost: Boost? { library.state.boosts.first { $0.id == id } ?? draft }
    var codeShown: Bool { !codeSection.isHidden }

    /// Edits `boost`, as a draft when the library does not hold it yet.
    init(library: BrowserApplication, boost: Boost) {
        self.library = library
        id = boost.id
        draft = library.state.boosts.contains { $0.id == boost.id } ? nil : boost
        super.init(nibName: nil, bundle: nil)
        library.boostEditors.add(self)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let panel = BoostPanelView()
        panel.onCancel = { [weak self] in self?.close() }

        closeButton.image = Theme.symbol("xmark.circle.fill", "Close Boost", pointSize: 15)
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.setAccessibilityLabel("Close Boost")
        closeButton.toolTip = "Close"
        name.delegate = self
        name.isBordered = false
        name.drawsBackground = false
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.placeholderString = "Name"
        name.lineBreakMode = .byTruncatingTail
        name.cell?.isScrollable = true
        name.setAccessibilityLabel("Boost name")
        name.toolTip = "Rename this Boost"
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        enabled.controlSize = .mini
        enabled.target = self
        enabled.action = #selector(toggle)
        enabled.setAccessibilityLabel("Enable Boost")
        resetButton.target = self
        resetButton.action = #selector(resetOrUndo)
        resetButton.setAccessibilityHelp("Takes this Boost’s changes off the page")
        let heading = NSStackView(views: [closeButton, name, enabled, resetButton])
        heading.spacing = 6

        colorPad.onPick = { [weak self] hex in self?.change { $0.look.tint = hex } }
        for swatch in swatches {
            swatch.target = self
            swatch.action = #selector(pickSwatch)
        }
        let swatchRow = NSStackView(views: swatches)
        swatchRow.distribution = .equalSpacing

        let fonts = NSGridView(views: stride(from: 0, to: fontTiles.count, by: 5).map { Array(fontTiles[$0..<min($0 + 5, fontTiles.count)]) })
        fonts.rowSpacing = 4
        fonts.columnSpacing = 3
        for tile in fontTiles {
            tile.target = self
            tile.action = #selector(pickFont)
        }
        let fontWell = BoostWell(content: fonts)

        sizeTile.choices = { [weak self] in
            guard let self else { return [] }
            let current = boost?.look.textSize
            return [.init(title: "Site default", isSelected: current == nil) { [weak self] in self?.change { $0.look.textSize = nil } }]
                + Boost.sizes.map { size in
                    .init(title: "\(size) px", isSelected: current == Double(size)) { [weak self] in self?.change { $0.look.textSize = Double(size) } }
                }
        }
        caseTile.choices = { [weak self] in
            guard let self else { return [] }
            let current = boost?.look.letterCase
            return [.init(title: "Site default", isSelected: current == nil) { [weak self] in self?.change { $0.look.letterCase = nil } }]
                + Boost.cases.map { casing in
                    .init(title: casing.capitalized, isSelected: current == casing) { [weak self] in self?.change { $0.look.letterCase = casing } }
                }
        }
        let typeRow = NSStackView(views: [sizeTile, caseTile])
        typeRow.distribution = .fillEqually
        typeRow.spacing = 8

        zapButton.target = self
        zapButton.action = #selector(toggleZap)
        partsScroll.hasVerticalScroller = true
        partsScroll.drawsBackground = false
        partsScroll.autohidesScrollers = true
        partsScroll.scrollerStyle = .overlay
        hiddenParts.orientation = .vertical
        hiddenParts.spacing = 2
        hiddenParts.translatesAutoresizingMaskIntoConstraints = false
        partsScroll.documentView = hiddenParts
        hiddenParts.widthAnchor.constraint(equalTo: partsScroll.contentView.widthAnchor).isActive = true
        partsHeight.isActive = true

        codeButton.target = self
        codeButton.action = #selector(toggleCode)
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        css.drawsBackground = false
        css.isRichText = false
        css.isAutomaticQuoteSubstitutionEnabled = false
        css.isAutomaticDashSubstitutionEnabled = false
        css.isAutomaticTextReplacementEnabled = false
        css.allowsUndo = true
        css.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        css.textContainerInset = NSSize(width: 4, height: 6)
        css.autoresizingMask = [.width]
        css.isVerticallyResizable = true
        css.textContainer?.widthTracksTextView = true
        css.setAccessibilityLabel("Boost CSS")
        css.delegate = self
        scroll.documentView = css
        scroll.documentCursor = .iBeam
        let cssHeight = scroll.heightAnchor.constraint(equalToConstant: 150).withPriority(.init(740))
        let note = NSTextField(wrappingLabelWithString: "Saved across profiles, including private windows. Only use CSS you trust. It can load remote content.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let codeWell = BoostWell(content: scroll, sideInset: 4)
        for part in [codeWell, note] { codeSection.addArrangedSubview(part) }
        codeSection.orientation = .vertical
        codeSection.spacing = 6
        codeSection.isHidden = true

        shareTile.symbol = "square.and.arrow.up"
        shareTile.setAccessibilityHelp("Copies a link to this Boost, or saves it as a file")
        shareTile.choices = { [weak self] in
            guard let self else { return [] }
            return BoostShare.choices(for: { [weak self] in self?.boost }, library: library, window: { [weak self] in self?.view.window },
                               copied: { [weak self] in self?.shareTile.value = "Link copied" })
        }

        let rows: [NSView] = [heading, colorPad, swatchRow, fontWell, typeRow, zapButton, partsScroll, codeButton, codeSection, shareTile]
        let stack = BoostStack(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(12, after: heading)
        stack.setCustomSpacing(6, after: colorPad)
        stack.setCustomSpacing(6, after: zapButton)
        stack.setCustomSpacing(6, after: codeButton)
        stack.setCustomSpacing(10, after: codeSection)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        for row in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        for part in [codeWell, note] { part.widthAnchor.constraint(equalTo: codeSection.widthAnchor).isActive = true }

        panel.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.topAnchor),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            panel.widthAnchor.constraint(equalToConstant: BoostPanelView.width),
            // A short page area takes its room from the CSS box first.
            cssHeight, scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 60)
        ])
        view = panel
        refresh()
    }

    func refresh() {
        guard let boost else { dismiss?(); return }
        if name.currentEditor() == nil { name.stringValue = boost.name }
        enabled.state = boost.enabled ? .on : .off
        let tint = boost.look.tint
        // Red sits at both ends of the hue row; a knob already on the saved color stays where it was put.
        if colorPad.picked.map({ Boost.hex(BoostColorPad.color($0.hue, $0.saturation)) }) != tint {
            colorPad.picked = BoostColorPad.position(of: tint)
        }
        for swatch in swatches { swatch.isOn = swatch.color == tint }
        for tile in fontTiles { tile.isOn = tile.family == boost.look.font }
        sizeTile.value = boost.look.textSize.map { "\(Int($0)) px" } ?? ""
        sizeTile.isOn = boost.look.textSize != nil
        caseTile.value = boost.look.letterCase.map { ["uppercase": "AA", "lowercase": "aa"][$0] ?? "Aa" } ?? ""
        caseTile.spokenValue = boost.look.letterCase?.capitalized
        caseTile.isOn = boost.look.letterCase != nil
        zapButton.isEnabled = boost.enabled && !library.holdsRestore
        if !zapButton.isEnabled { stopZap() }
        zapButton.label = zap == nil ? "Zap" : "Click to hide"
        zapButton.value = zap == nil ? "" : "Esc to stop"
        zapButton.isOn = zap != nil
        codeButton.value = boost.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "In use"
        codeButton.isOn = codeShown
        // An empty Boost has nothing to share.
        shareTile.isEnabled = boost.isStyled
        if undoReset != nil {
            resetButton.label = "Undo"
            resetButton.symbol = "arrow.uturn.backward"
            resetButton.isEnabled = true
            resetButton.setAccessibilityHelp("Puts back what Reset took away")
        } else {
            resetButton.label = "Reset"
            resetButton.symbol = "arrow.counterclockwise"
            resetButton.isEnabled = boost.isStyled
            resetButton.setAccessibilityHelp("Takes this Boost’s changes off the page")
        }
        partsScroll.isHidden = boost.selectors.isEmpty
        if listed != boost.selectors {
            listed = boost.selectors
            partsHeight.constant = listed.count == 1 ? 26 : 56
            for row in hiddenParts.arrangedSubviews { row.removeFromSuperview() }
            for (index, selector) in listed.enumerated() {
                let label = NSTextField(labelWithString: selector)
                label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                label.textColor = .secondaryLabelColor
                label.lineBreakMode = .byTruncatingMiddle
                label.toolTip = selector
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let remove = NSButton(title: "Remove", target: self, action: #selector(restorePart))
                remove.controlSize = .small
                remove.font = .systemFont(ofSize: 11)
                remove.bezelStyle = .push
                remove.tag = index
                remove.setAccessibilityLabel("Remove \(selector)")
                let row = NSStackView(views: [label, NSView(), remove])
                row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 4)
                hiddenParts.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: hiddenParts.widthAnchor).isActive = true
            }
        }
        if css.string != boost.css { css.string = boost.css }
    }

    /// Applies one change the person made and forgets what Reset took away, which no longer describes the page.
    private func change(_ edit: (inout Boost) -> Void) {
        guard var boost else { return }
        edit(&boost)
        undoReset = nil
        shareTile.value = ""
        save(boost)
    }

    private func save(_ boost: Boost) {
        // Picking what is already so, or leaving the name field untouched, is no change, so it saves no draft.
        if boost != self.boost {
            let command: Command = draft == nil ? .changeBoost(boost) : .addBoost(boost)
            if library.perform([command], in: nil, refresh: false) != nil { draft = nil }
        }
        refresh()
    }

    @objc func pickFont(_ tile: BoostFontTile) {
        let family = tile.isOn ? nil : tile.family
        change { $0.look.font = family }
    }

    @objc func pickSwatch(_ swatch: BoostSwatch) {
        change { $0.look.tint = swatch.color }
    }

    /// Reset takes this Boost's looks, hidden parts and CSS off the page, keeping its name and switch; pressed
    /// again before any other change, the same button puts them back.
    @objc func resetOrUndo() {
        guard var boost else { return }
        if let kept = undoReset {
            boost.look = kept.look
            boost.selectors = kept.selectors
            boost.css = kept.css
            undoReset = nil
        } else {
            guard boost.isStyled else { return }
            stopZap()
            undoReset = boost
            boost.look.font = nil
            boost.look.textSize = nil
            boost.look.letterCase = nil
            boost.look.tint = nil
            boost.selectors = []
            boost.css = ""
        }
        // The CSS's typing history describes text that is no longer there.
        cssUndo.removeAllActions()
        save(boost)
    }

    @objc func toggleCode() {
        codeSection.isHidden.toggle()
        refresh()
        if codeShown {
            view.window?.makeFirstResponder(css)
            view.layoutSubtreeIfNeeded()
            codeSection.scrollToVisible(codeSection.bounds)
        }
    }

    @objc func toggleZap() {
        if zap != nil { stopZap(); return }
        guard let pane, zapButton.isEnabled else { return }
        let overlay = BoostZap(frame: pane.webContainer.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.editor = self
        zap = overlay
        pane.webContainer.addSubview(overlay)
        view.window?.makeFirstResponder(overlay)
        refresh()
    }

    func stopZap() {
        zap?.removeFromSuperview()
        zap = nil
        zapButton.label = "Zap"
        zapButton.value = ""
        zapButton.isOn = false
    }

    func hide(_ selector: String) {
        guard let boost, boost.enabled, !boost.selectors.contains(selector) else { return }
        change { $0.selectors.append(selector) }
        view.layoutSubtreeIfNeeded()
        if let last = hiddenParts.arrangedSubviews.last { last.scrollToVisible(last.bounds) }
    }

    @objc func restorePart(_ button: NSButton) {
        guard boost?.selectors.indices.contains(button.tag) == true else { return }
        change { $0.selectors.remove(at: button.tag) }
    }

    @objc func close() { view.window?.makeFirstResponder(nil); dismiss?() }
    @objc func toggle() {
        guard var boost else { return }
        boost.enabled = enabled.state == .on
        save(boost)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard var boost else { return }
        boost.name = name.stringValue
        save(boost)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { cssUndo }

    func textDidChange(_ notification: Notification) {
        let text = css.string
        change { $0.css = text }
    }
}

/// The panel's content, laid out from the top.
private final class BoostStack: NSStackView {
    override var isFlipped: Bool { true }
}

extension Boost {
    /// Whether the Boost changes the page at all: what Reset takes away.
    var isStyled: Bool {
        look.font != nil || look.textSize != nil || look.letterCase != nil || look.tint != nil || !selectors.isEmpty || !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

extension BrowserWindowController {
    var boostURL: URL? {
        guard let tab = focusedPane.shownTab, tab.engine == .webkit, Boost.site(of: tab.committedURL) != nil,
              !application.boostLibrary.holdsRestore else { return nil }
        return tab.committedURL
    }

    func startZap() {
        guard let site = Boost.site(of: boostURL) else { return }
        if focusedPane.boostEditor?.boost?.enabled != true {
            editBoost(application.boostLibrary.state.boosts.last { $0.site == site && $0.enabled && $0.source == .local })
        }
        if let editor = focusedPane.boostEditor, editor.zap == nil { editor.toggleZap() }
    }

    func editBoost(_ existing: Boost? = nil) {
        guard let url = boostURL, let boost = existing ?? Boost(name: "New Boost", url: url),
              boost.site == Boost.site(of: url) else { return }
        focusedPane.showEditor(BoostEditor(library: application.boostLibrary, boost: boost))
    }

    /// The Boosts button: opens the site's own Boost, or a new one, and closes the panel when it is open.
    func toggleBoostPanel() {
        if let editor = focusedPane.boostEditor { editor.close() } else { editBoost(siteBoost) }
    }

    /// The site's Boost the button opens: the newest that is on, the person's own before a ready-made one, else the
    /// newest of their own that is off. A ready-made one switched off stays out of the way of a new Boost.
    private var siteBoost: Boost? {
        let boosts = siteBoosts
        let own = boosts.filter { $0.source != .preset }
        return own.last(where: \.enabled) ?? boosts.last(where: \.enabled) ?? own.last
    }

    private var siteBoosts: [Boost] {
        guard let site = Boost.site(of: boostURL) else { return [] }
        return application.boostLibrary.state.boosts.filter { $0.site == site }
    }

    /// What the address field's Boosts button shows; nil where the page can have no Boost.
    var addressBoost: AddressBoost? {
        guard boostURL != nil else { return nil }
        let changesPage = siteBoosts.contains { $0.enabled && $0.isStyled }
        return AddressBoost(active: changesPage ? siteBoost?.name : nil, isPanelOpen: focusedPane.boostEditor != nil)
    }
}

extension BrowserApplication {
    /// Settings > Boosts > Edit: shows `boost`'s site with its panel, in the tab already open on that site in a window
    /// that can boost pages, the front one first, or else in a new tab.
    func editOnItsSite(_ boost: Boost) {
        let front = frontWindow
        let able = ([front].compactMap { $0 } + windows.reversed().filter { $0 !== front })
            .filter { state.profiles[$0.profileID]?.engine == .webkit }
        if let (window, tab) = able.lazy.compactMap({ window in window.openTab(on: boost.site).map { (window, $0) } }).first {
            window.select(node: tab)
            window.edit(boost, in: tab)
            return
        }
        let window = able.first ?? openWindow()
        guard case .url(let url)? = window.context.addressInput.resolve(boost.site),
              let tab = window.newTab(url: url) else { return }
        window.edit(boost, in: tab.nodeID)
    }
}

extension BrowserWindowController {
    /// The tab this window shows on `site`, or else the one used last among those in its sidebar.
    fileprivate func openTab(on site: String) -> NodeID? {
        func isOn(_ node: Node) -> Bool {
            node.kind == .tab && isVisible(node) && Boost.site(of: application.liveTabs[node.id]?.committedURL ?? node.url) == site
        }
        if let shown = focusedPane.shownTab?.nodeID, let node = state.nodes[shown], isOn(node) { return shown }
        return state.nodes.values.filter(isOn).max { $0.lastActiveAt < $1.lastActiveAt }?.id
    }

    fileprivate func edit(_ boost: Boost, in tab: NodeID) {
        awaitedBoost = (tab, boost.id)
        showAwaitedBoost()
        if !application.isHidden { window?.makeKeyAndOrderFront(nil) }
    }

    /// Opens the panel Edit asked for once its tab shows the Boost's site, and forgets it when another tab is shown
    /// first or the site sends the tab to another.
    func showAwaitedBoost() {
        guard let (tab, id) = awaitedBoost else { return }
        guard focusedPane.shownTab?.nodeID == tab else { return awaitedBoost = nil }
        guard boostURL != nil else { return }
        awaitedBoost = nil
        guard let boost = application.boostLibrary.state.boosts.first(where: { $0.id == id }),
              boost.site == Boost.site(of: boostURL) else { return }
        editBoost(boost)
    }
}

/// Settings > Boosts: the person's own Boosts, then the ready-made ones Loon ships, a tile each.
@MainActor
final class BoostSettings: NSViewController {
    unowned let library: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    /// Offered from this many own Boosts, when the list no longer fits the window.
    static let searchFrom = 10
    let filter = NSSearchField()
    let yours = SettingsGroup("Yours")
    let readyMade = SettingsGroup("Ready-made")
    /// In place of a list with nothing to show: the Boost button's picture, then where to click it. VoiceOver cannot
    /// say "this" of a picture, so it hears the button's name.
    let emptyTile: SettingTile = {
        let tile = SettingTile("Click this at the end of any address to make one.", symbol: "wand.and.stars", tall: true)
        tile.titleLabel.setAccessibilityElement(false)
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.staticText)
        tile.setAccessibilityValue("Click the Boost button at the end of any address to make one.")
        return tile
    }()
    let noMatch = SettingsForm.note("No matching Boosts")
    private(set) var yourRows: [BoostRow] = []
    private(set) var readyMadeRows: [BoostRow] = []

    init(library: BrowserApplication) {
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        filter.placeholderString = "Search Boosts by name or site"
        filter.controlSize = .large
        filter.setAccessibilityLabel("Search Boosts")
        filter.target = self
        filter.action = #selector(reload)
        let page = SettingsPage("settings.boosts")
        page.show([filter, noMatch, yours, readyMade])
        view = page
        reload()
    }

    @objc func reload() {
        guard isViewLoaded else { return }
        let presets = library.presets
        let presetIDs = Set(presets.map(\.id))
        let kept = Dictionary(library.state.boosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let own = library.state.boosts.filter { $0.source != .preset }
        filter.isHidden = own.count < Self.searchFrom
        if filter.isHidden { filter.stringValue = "" }
        let query = filter.stringValue
        func matches(_ boost: Boost) -> Bool {
            query.isEmpty || boost.name.localizedCaseInsensitiveContains(query) || boost.site.localizedCaseInsensitiveContains(query)
        }
        // A ready-made Boost keeps its place, on or off; one turned on that this build of Loon no longer ships follows them.
        let shipped = presets.map { kept[$0.id] ?? $0.shared.boost(id: $0.id, source: .preset) }
        let retired = library.state.boosts.filter { $0.source == .preset && !presetIDs.contains($0.id) }
        yourRows = show(own.filter(matches), in: yours, reusing: yourRows, empty: query.isEmpty ? emptyTile : nil)
        readyMadeRows = show((shipped + retired).filter(matches), in: readyMade, reusing: readyMadeRows, empty: nil)
        noMatch.isHidden = !yours.isHidden || !readyMade.isHidden
        SettingsForm.linkKeyViews(in: view)
    }

    /// Lists `boosts` in `group`. The same Boosts keep their tiles, and so the keyboard and an open menu.
    private func show(_ boosts: [Boost], in group: SettingsGroup, reusing rows: [BoostRow], empty: NSView?) -> [BoostRow] {
        group.isHidden = boosts.isEmpty && empty == nil
        if !boosts.isEmpty, rows.map(\.id) == boosts.map(\.id) {
            for (row, boost) in zip(rows, boosts) { row.refresh(boost) }
            return rows
        }
        let rows = boosts.map { BoostRow($0, library: library) }
        group.show(rows.isEmpty ? [empty].compactMap { $0 } : rows)
        return rows
    }
}

/// A Boost's tile: its name over its site, Edit on the person's own, the dots with Share and Delete, and its switch.
@MainActor
final class BoostRow: SettingTile {
    unowned let library: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let id: UUID
    let isReadyMade: Bool
    let edit = BoostTile(label: "Edit", symbol: nil, form: .pill)
    let more = BoostMenuTile(label: "More", symbol: "ellipsis", form: .plain)
    let enabled = SettingsSwitch(label: "")
    /// The Boost as last shown: the library's, or a ready-made one that is off and not in the library.
    private var boost: Boost

    init(_ boost: Boost, library: BrowserApplication) {
        self.library = library
        self.boost = boost
        id = boost.id
        isReadyMade = boost.source == .preset
        super.init(boost.name, detail: boost.site, controls: isReadyMade ? [more, enabled] : [edit, more, enabled])
        edit.target = self
        edit.action = #selector(editOnSite)
        enabled.target = self
        enabled.action = #selector(toggle)
        more.choices = { [weak self] in self?.moreChoices ?? [] }
        if let preset { toolTip = preset.shared.about }
        refresh(boost)
    }

    required init?(coder: NSCoder) { nil }

    private var preset: BoostPreset? { library.presets.first { $0.id == id } }

    func refresh(_ boost: Boost) {
        self.boost = boost
        titleLabel.stringValue = boost.name
        let isKept = library.state.boosts.contains { $0.id == id }
        enabled.state = isKept && boost.enabled ? .on : .off
        enabled.setAccessibilityLabel(isKept ? "Enable \(boost.name)" : "Turn on \(boost.name) for \(boost.site)")
        edit.setAccessibilityLabel("Edit \(boost.name)")
        more.setAccessibilityLabel("More for \(boost.name)")
    }

    private var moreChoices: [SiteSettingRow.Choice] {
        let share = BoostShare.choices(for: { [weak self] in self?.boost }, library: library, window: { [weak self] in self?.window })
            .map { SiteSettingRow.Choice(title: $0.title, isEnabled: boost.isStyled, run: $0.run) }
        // A ready-made Boost this build of Loon no longer ships would otherwise be here for good.
        guard preset == nil else { return share }
        return share + [.init(title: "Delete", startsGroup: true) { [weak self] in
            guard let self else { return }
            library.perform([.deleteBoost(id)], in: nil, refresh: false)
        }]
    }

    @objc func editOnSite() { library.editOnItsSite(boost) }

    /// Turning a ready-made Boost on adds it to the library; off again it stays there, with any change made to it.
    @objc func toggle() {
        let on = enabled.state == .on
        let done = if on, let preset { library.turnOn(preset, in: nil) }
            else { library.perform([.switchBoost(id, enabled: on)], in: nil, refresh: false) != nil }
        if !done { refresh(boost) }
    }
}
