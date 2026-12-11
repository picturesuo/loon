// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

// MARK: - Rows

@MainActor
final class TabRowView: NSTableRowView {
    var accent = NSColor.controlAccentColor
    /// The chrome of what the row sits on: the sidebar's, or a panel's ink over the window background. It
    /// gives the background the plate is worked out over and the window's Increase Contrast decision; without one the
    /// row assumes the window background and no Increase Contrast.
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; cell?.setHover(true); newTabRow?.setHover(true) }
    override func mouseExited(with event: NSEvent) { hovering = false; cell?.setHover(false); newTabRow?.setHover(false) }

    private var cell: NodeCellView? { subviews.compactMap { $0 as? NodeCellView }.first }

    /// AppKit can mark a new row selected before it adds the row's cell, so a cell also learns the row's
    /// state when it arrives.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let newTab = subview as? NewTabRowView { newTab.setHover(hovering) }
        guard let cell = subview as? NodeCellView else { return }
        cell.setSelected(isSelected)
        cell.setHover(hovering)
    }

    private var newTabRow: NewTabRowView? { subviews.compactMap { $0 as? NewTabRowView }.first }

    /// The hover pill, the same for a node's row and the New Tab row (whose cell starts right of the pill and
    /// cannot draw it), below the New Tab row's line. Nil for a row with neither.
    private var pill: NSRect? {
        let pill = plate(in: bounds)
        if cell != nil { return pill }
        guard let newTab = newTabRow else { return nil }
        let top = newTab.frame.minY + (newTab.showsLine ? NewTabRowView.lineHeight : 0) - 1   // row views are flipped
        return plate(in: NSRect(x: bounds.minX, y: top, width: bounds.width, height: bounds.maxY - top))
    }

    /// The selection plate's and hover pill's corner, and the most they stand tall, centered in the row; nil for the
    /// row's whole height. The sidebar's rows take Arc's (`Theme.sidebarCorner`, `Theme.rowPlateHeight`).
    var plateCorner = Theme.corner
    var plateHeight: CGFloat?

    /// The plate in `rect`: 8 pt from each side and at most `plateHeight` tall, centered.
    private func plate(in rect: NSRect) -> NSRect {
        rect.insetBy(dx: Theme.sidebarInset, dy: plateHeight.map { max(0, (rect.height - $0) / 2) } ?? 0)
    }

    private var pillShape: NSBezierPath? {
        pill.map { NSBezierPath(roundedRect: $0, xRadius: plateCorner, yRadius: plateCorner) }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hovering, !isSelected, let pillShape else { return }
        Theme.hoverFill.setFill()
        pillShape.fill()
    }

    /// The New Tab row's button covers its cell, which starts a level to the right of the pill; a click on the
    /// rest of the pill (inside its rounded corners, as drawn) opens a new tab too.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if cell == nil, let newTab = newTabRow, let pillShape, pillShape.contains(point) {
            newTab.performClick()
        } else {
            super.mouseDown(with: event)
        }
    }

    var selectionStyle: SelectionStyle {
        SelectionStyle.plate(accent: accent, background: chrome?.background, appearance: effectiveAppearance,
                             increaseContrast: chrome?.increaseContrast ?? false, emphasized: isEmphasized)
    }

    /// The plate's shadow falls below the row; the row below draws no background of its own there.
    override var clipsToBounds: Bool { get { false } set {} }

    /// File rows can include a date heading above the selectable item body.
    var selectionBodyHeight: CGFloat?

    override func drawSelection(in dirtyRect: NSRect) {
        let style = selectionStyle
        var body = bounds
        if let height = selectionBodyHeight, height < body.height {
            body.origin.y = isFlipped ? body.maxY - height : body.minY
            body.size.height = height
        }
        let shape = NSBezierPath(roundedRect: plate(in: body), xRadius: plateCorner, yRadius: plateCorner)
        style.draw(in: shape)
    }

    /// AppKit emphasizes the selection while the list has the keyboard in the key window; the plate's accent
    /// ring shows it. The row's text keeps its own colors.
    override var isEmphasized: Bool { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool { didSet { cell?.setSelected(isSelected) } }
}

/// A folder, tab or web app row.
@MainActor
final class NodeCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("NodeCell")

    let icon = NSImageView()
    let spinner = NSProgressIndicator()
    let titleLabel = NSTextField(labelWithString: "")
    let badge = NSImageView()
    let closeButton = NSButton()
    /// While the page uses them, a camera and a microphone glyph; while it makes sound or is muted, a speaker that mutes
    /// or unmutes it. Before the badge.
    let cameraGlyph = NSImageView()
    let microphoneGlyph = NSImageView()
    let speakerButton = NSButton()
    let mediaStack = NSStackView()
    /// The well behind the title while it is renamed.
    let renameWell = RenameWell()
    private(set) var nodeID: NodeID?
    private(set) var kind: NodeKind = .tab
    var chrome: SidebarChrome?
    private var isHovering = false
    private var isRowSelected = false
    /// Where the title, the media glyphs and the badge end: each before the next thing showing to its right, or at the
    /// row's end, so a hidden accessory does not keep its space and cut the title short.
    private var accessoryEnds: [NSLayoutConstraint] = []
    /// Which of the media glyphs, the badge and the close button `accessoryEnds` was made for.
    private var accessoriesShown: [Bool] = []
    /// The short name and its shorter forms, longest first; the title shows the longest that fits.
    private var nameForms: [String] = []
    /// Whether the row still shows today's text while its short name is worked out.
    private(set) var awaitsName = false

    /// Whether `point`, in the cell's coordinates, is on the icon, give or take 3 pt around it.
    func isOnIcon(_ point: NSPoint) -> Bool {
        !icon.isHidden && icon.frame.insetBy(dx: -3, dy: -3).contains(point)
    }

    /// One page's half of a split row (`SplitRowCellView`): a 16 pt icon and a short title on a rounded chip,
    /// whose close button shows only while the pointer is over it and which never shows a badge.
    let isHalf: Bool
    /// The chip is outlined in the space's accent: its page has the keyboard in the split.
    var isFocusedHalf = false { didSet { if isFocusedHalf != oldValue { needsDisplay = true } } }
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }
    private var iconLeading: NSLayoutConstraint!
    private var iconCentered: NSLayoutConstraint!
    /// How far a full row's icon starts into its cell (`SidebarOutlineView.frameOfCell`).
    static let iconInset: CGFloat = 5
    /// The narrowest a half shows its title at; narrower, its icon stands alone in the middle.
    static let halfTitleMinimumWidth: CGFloat = 46

    init(half: Bool = false) {
        isHalf = half
        super.init(frame: .zero)
        identifier = half ? nil : Self.reuseID
        icon.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Loading")
        spinner.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: Theme.rowTitleSize)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.contentTintColor = .tertiaryLabelColor
        closeButton.image = Theme.symbol("xmark", "Close Tab", pointSize: 10, weight: .bold)
        closeButton.isBordered = false
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.setAccessibilityLabel("Close Tab")
        closeButton.toolTip = "Close Tab"
        closeButton.identifier = NSUserInterfaceItemIdentifier("tab.close")
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.isHidden = true
        renameWell.translatesAutoresizingMaskIntoConstraints = false
        for glyph in [cameraGlyph, microphoneGlyph] {
            glyph.translatesAutoresizingMaskIntoConstraints = false
            glyph.widthAnchor.constraint(equalToConstant: 16).isActive = true
            glyph.isHidden = true
        }
        speakerButton.isBordered = false
        speakerButton.bezelStyle = .accessoryBarAction
        speakerButton.identifier = NSUserInterfaceItemIdentifier("tab.speaker")
        speakerButton.translatesAutoresizingMaskIntoConstraints = false
        speakerButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
        speakerButton.heightAnchor.constraint(equalToConstant: 20).isActive = true
        speakerButton.isHidden = true
        mediaStack.orientation = .horizontal
        mediaStack.spacing = 1
        mediaStack.translatesAutoresizingMaskIntoConstraints = false
        mediaStack.setHuggingPriority(.required, for: .horizontal)
        for view in [cameraGlyph, microphoneGlyph, speakerButton] { mediaStack.addArrangedSubview(view) }
        mediaStack.isHidden = true
        for view in [renameWell, icon, spinner, titleLabel, badge, mediaStack, closeButton] { addSubview(view) }
        NSLayoutConstraint.activate([
            renameWell.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor, constant: -4),
            renameWell.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            renameWell.centerYAnchor.constraint(equalTo: centerYAnchor),
            renameWell.heightAnchor.constraint(equalToConstant: 24),
            // A 16 pt site icon in full rows and halves alike.
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.siteIconSize),
            icon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: half ? 6 : Theme.rowIconGap),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 16),
            mediaStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: half ? -3 : -14),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: half ? 18 : 24),
            closeButton.heightAnchor.constraint(equalToConstant: half ? 18 : 24),
        ])
        iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: half ? 7 : Self.iconInset)
        iconCentered = icon.centerXAnchor.constraint(equalTo: centerXAnchor)
        iconLeading.isActive = true
        layoutAccessories()
        textField = titleLabel
        imageView = icon
        if half {
            wantsLayer = true
            layer?.cornerRadius = 6
            closeButton.image = Theme.symbol("xmark", "Close Tab", pointSize: 9, weight: .bold)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }
    }

    // MARK: Half of a split row

    private var hoverArea: NSTrackingArea?
    /// What VoiceOver's press on a half does: what a click on it does.
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard isHalf, let onPress else { return super.accessibilityPerformPress() }
        onPress()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard isHalf else { return }
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { if isHalf { setHover(true) } else { super.mouseEntered(with: event) } }
    override func mouseExited(with event: NSEvent) { if isHalf { setHover(false) } else { super.mouseExited(with: event) } }

    /// Too narrow for words, a half shows its icon alone in its middle; the title stays its accessible name.
    func setTitleShown(_ shown: Bool) {
        guard isHalf, titleLabel.isHidden == shown else { return }
        titleLabel.isHidden = !shown
        iconLeading.isActive = shown
        iconCentered.isActive = !shown
    }

    override var wantsUpdateLayer: Bool { isHalf }

    override func updateLayer() {
        guard isHalf, let layer else { return }
        // The chip: quiet at rest so the halves read as equal parts of one row, firmer under the pointer and for the
        // page with the keyboard, which the accent outlines.
        let fill: NSColor = isFocusedHalf ? Theme.focusedHalfFill : isHovering ? Theme.controlFill : Theme.hoverFill
        layer.backgroundColor = fill.cgColor
        layer.borderWidth = isFocusedHalf ? SelectionStyle.focusedEdgeWidth : 0
        layer.borderColor = accent.cgColor
    }

    /// Ends the title, the media glyphs and the badge at the first thing showing to their right.
    private func layoutAccessories() {
        let shown = [!mediaStack.isHidden, !badge.isHidden, !closeButton.isHidden]
        guard shown != accessoriesShown else { return }
        accessoriesShown = shown
        NSLayoutConstraint.deactivate(accessoryEnds)
        var ends: [NSLayoutConstraint] = []
        // From the row's end leftward: the close button sits at the end; each accessory ends where the last began.
        var edge = closeButton.isHidden ? trailingAnchor : closeButton.leadingAnchor
        var atRowEnd = closeButton.isHidden
        var atClose = !closeButton.isHidden
        for accessory in [badge, mediaStack] as [NSView] where !accessory.isHidden {
            ends.append(accessory.trailingAnchor.constraint(equalTo: edge, constant: atRowEnd ? -14 : -2))
            edge = accessory.leadingAnchor
            atRowEnd = false
            atClose = false
        }
        let title = titleLabel.trailingAnchor.constraint(equalTo: edge, constant: atRowEnd ? (isHalf ? -7 : -14)
                                                         : atClose && isHalf ? -2 : -4)
        // A half is sized by its row, as narrow as a quarter of the narrowest sidebar and briefly zero wide before
        // its first layout; its title gives way there instead of AppKit breaking a constraint.
        if isHalf { title.priority = .defaultHigh }
        ends.append(title)
        NSLayoutConstraint.activate(ends)
        accessoryEnds = ends
    }

    /// The speaker's tooltip and spoken name: what a click does, and on a page that makes sound through Web Audio,
    /// that muting leaves that sound playing.
    static func speakerHelp(muted: Bool, unmutable: Bool) -> String {
        let action = muted ? "Unmute Tab" : "Mute Tab"
        return unmutable ? action + "\nThis page also plays sound through Web Audio, which muting can’t silence." : action
    }

    /// Shows the page's camera, microphone and sound, or hides them all for a half, a folder or no live page.
    private func showMedia(of tab: BrowserTab?) {
        guard !isHalf, let tab, tab.hasPageView else {
            mediaStack.isHidden = true
            return
        }
        func show(_ glyph: NSImageView, _ state: WKMediaCaptureState, on: String, off: String, name: String, tint: NSColor) {
            glyph.isHidden = state == .none
            guard state != .none else { return }
            let muted = state == .muted
            glyph.image = Theme.symbol(muted ? off : on, muted ? "\(name) paused" : "Using \(name.lowercased())",
                                       pointSize: 10, weight: .semibold)
            glyph.contentTintColor = muted ? (chrome?.secondary ?? .secondaryLabelColor) : tint
            glyph.toolTip = muted ? "This page’s \(name.lowercased()) is paused" : "This page is using your \(name.lowercased())"
        }
        show(cameraGlyph, tab.cameraCaptureState, on: "video.fill", off: "video.slash.fill", name: "Camera", tint: .systemGreen)
        show(microphoneGlyph, tab.microphoneCaptureState, on: "mic.fill", off: "mic.slash.fill", name: "Microphone",
             tint: .systemOrange)
        speakerButton.isHidden = !(tab.playsSound || tab.isMuted)
        if !speakerButton.isHidden {
            let help = Self.speakerHelp(muted: tab.isMuted, unmutable: tab.makesUnmutableSound)
            let spoken = String(help.prefix { $0 != "\n" })
            speakerButton.image = Theme.symbol(tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", spoken,
                                               pointSize: 10, weight: .semibold)
            speakerButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
            speakerButton.toolTip = help
            speakerButton.setAccessibilityLabel(spoken)
        }
        mediaStack.isHidden = cameraGlyph.isHidden && microphoneGlyph.isHidden && speakerButton.isHidden
    }

    /// What VoiceOver hears after a row's title about its page's camera, microphone and sound.
    static func mediaDescription(of tab: BrowserTab?) -> String {
        guard let tab, tab.hasPageView else { return "" }
        var parts: [String] = []
        if tab.cameraCaptureState == .active { parts.append("using camera") }
        if tab.microphoneCaptureState == .active { parts.append("using microphone") }
        if tab.isMuted { parts.append("muted") } else if tab.playsSound { parts.append("playing sound") }
        return parts.map { ", " + $0 }.joined()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// What a node's row says before any short name: a folder's name, the name you set, an easel's own title,
    /// the live page's title, the saved title, the host or New Tab. `isPageTitle` is whether it is a page's own title, which a short
    /// name may stand in for; a name you set is never shortened.
    static func title(of node: Node, tab: BrowserTab?) -> (text: String, isPageTitle: Bool) {
        if node.kind == .folder { return (node.title, false) }
        if let custom = node.customTitle { return (custom, false) }
        if !node.kind.isPage { return (node.title, false) }
        // A restoring page has no real title until it commits; the saved one is truer.
        if let tab, !tab.title.isEmpty, tab.committedNavigationCount > 0 || node.title.isEmpty { return (tab.title, true) }
        if !node.title.isEmpty { return (node.title, true) }
        if let host = node.url?.host() { return (host, false) }
        return ("New Tab", false)
    }

    /// The page a node's row names: a web app's home, otherwise the live page's address or the saved one.
    static func pageURL(of node: Node, tab: BrowserTab?) -> URL? {
        node.kind == .webApp ? node.homeURL ?? node.url : tab?.url ?? node.url
    }

    /// A row's short name: its forms, longest first, and the site whose name it left out, if it did.
    struct ShortName: Equatable {
        var forms: [String]
        var droppedSite: String?
    }

    /// Shows a node, using its live page for the title and state when it has one. `split` is the side of
    /// its space's split view the page is on, if it is one of the two. `name` is the short name standing in
    /// for a page title once it is known; `awaitingName` keeps today's text until it arrives.
    func configure(node: Node, tab: BrowserTab?, compact: Bool, split: SplitPosition?, icons: FavoriteIcons,
                   name: ShortName? = nil, awaitingName: Bool = false) {
        nodeID = node.id
        kind = node.kind
        let title = Self.title(of: node, tab: tab).text
        let shown = name?.forms.first ?? title
        awaitsName = awaitingName
        let forms = name?.forms ?? []
        // A row drawn again with the same forms keeps the one `layout` picked, which it picks again when the width
        // changes; new forms start from the longest and ask `layout` to pick, even when it equals the text shown.
        if titleLabel.currentEditor() == nil, forms != nameForms || forms.count < 2 {
            if titleLabel.stringValue != shown { titleLabel.stringValue = shown }
            if forms.count > 1 { needsLayout = true }
        }
        nameForms = forms
        titleLabel.font = .systemFont(ofSize: compact || isHalf ? Theme.compactRowTitleSize : Theme.rowTitleSize,
                                      weight: isRowSelected ? .medium : .regular)
        // The original title and address stay findable here, whatever the row shows.
        toolTip = node.url.map { "\(title)\n\($0.absoluteString)" } ?? title
        let loaded = tab?.hasPageView == true
        // An unloaded kept tab reads quieter than one with a live page, its icon too, as in the Library.
        let quiet = node.kind.isPage && !loaded && tab == nil
        titleLabel.textColor = quiet ? (chrome?.secondary ?? .secondaryLabelColor) : .labelColor
        let url = node.kind == .webApp ? node.homeURL ?? node.url : tab?.iconURL ?? node.url
        let artwork = node.kind.isPage ? icons.artwork(for: url) : nil
        icon.alphaValue = Theme.siteIconAlpha(quiet: quiet, hasArtwork: artwork != nil)
        var accessibility = shown
        // The row shows no site; its icon does, so VoiceOver hears the site a short name left out.
        if let site = name?.droppedSite { accessibility += ", \(site)" }
        switch node.kind {
        case .folder:
            // With no disclosure triangle, the glyph says whether the folder is open: filled while it is.
            icon.image = Theme.symbol(node.isExpanded ? "folder.fill" : "folder", "Folder", pointSize: 12)
            icon.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
            accessibility += ", folder"
        case .easel:
            icon.image = Theme.symbol("easel", "Easel", pointSize: 12)
            icon.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
            accessibility += ", easel"
        case .webApp:
            icon.image = artwork ?? Theme.monogram(for: url?.host(), size: Theme.siteIconSize, rounded: true)
            icon.contentTintColor = nil
            accessibility += ", web app"
        case .tab:
            if let tab, tab.isCrashed || tab.pageError != nil {
                icon.image = Theme.symbol("exclamationmark.triangle.fill", "Problem", pointSize: 12)
                icon.contentTintColor = .systemOrange
            } else if BrowserTab.isBlankURL(node.url), tab?.hasPageView != true {
                icon.image = Theme.symbol("circle.dashed", "New Tab", pointSize: 12)
                icon.contentTintColor = .tertiaryLabelColor
            } else {
                icon.image = artwork ?? Theme.monogram(for: url?.host(), size: Theme.siteIconSize)
                icon.contentTintColor = nil
            }
        }
        badge.contentTintColor = chrome?.tertiary ?? .tertiaryLabelColor
        closeButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
        if isHalf {
            // The split row itself shows that its pages are a split.
            badge.isHidden = true
            if let split { accessibility += ", in split view \(split.spoken)" }
        } else if let split {
            // Selecting any of its pages shows the split again.
            badge.image = Theme.symbol(split.symbol, "In split view, \(split.spoken)", pointSize: 12, weight: .medium)
            badge.isHidden = false
            accessibility += ", in split view \(split.spoken)"
        } else if node.kind == .webApp {
            badge.image = Theme.symbol(node.displayMode == .window ? "macwindow" : "square.on.square", "App", pointSize: 9)
            badge.isHidden = false
        } else if node.isKept, node.kind == .tab, let home = node.homeURL, let url = node.url,
                  home.host() != url.host() || home.path() != url.path() {
            // A kept tab that wandered from its home page.
            badge.image = Theme.symbol("arrow.uturn.backward", "Away from home page", pointSize: 9)
            badge.isHidden = false
            accessibility += ", away from its home page"
        } else {
            badge.isHidden = true
        }
        if !loaded, node.kind.isPage, node.isKept { accessibility += ", closed" }
        if node.kind.isPage { accessibility += Self.mediaDescription(of: tab) }
        setAccessibilityLabel(accessibility)
        showMedia(of: node.kind.isPage ? tab : nil)
        closeButton.setAccessibilityLabel(node.isKept ? "Close (keeps the row)" : "Close Tab")
        // A site with a saved icon shows it from the moment its page starts loading; the spinner is for one
        // that has only its letter.
        let loading = (tab?.isLoading ?? false) && !(tab?.isCrashed ?? false) && artwork == nil
        icon.isHidden = loading
        if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        updateClose()
    }

    /// Shows the longest form of the short name that fits the title's width, cutting at a colon or dash rather
    /// than ending in an ellipsis; when none fits, the shortest is cut off as before.
    override func layout() {
        super.layout()
        guard nameForms.count > 1, titleLabel.currentEditor() == nil, let font = titleLabel.font else { return }
        // The label's cell keeps a little padding on each side of its text.
        let room = titleLabel.bounds.width - 4
        let fitting = nameForms.first { ($0 as NSString).size(withAttributes: [.font: font]).width <= room } ?? nameForms[nameForms.count - 1]
        if titleLabel.stringValue != fitting { titleLabel.stringValue = fitting }
    }

    /// `edge` is the ring around the title while it is renamed, the address field's editing ring color.
    func beginEditing(text: String, delegate: NSTextFieldDelegate, edge: NSColor) {
        nameForms = []
        renameWell.edge = edge
        renameWell.isHidden = false
        titleLabel.textColor = .labelColor
        titleLabel.isEditable = true
        titleLabel.isSelectable = true
        titleLabel.isBordered = false
        titleLabel.drawsBackground = false
        titleLabel.stringValue = text
        titleLabel.delegate = delegate
        titleLabel.identifier = NSUserInterfaceItemIdentifier("node.rename")
    }

    func endEditing() {
        renameWell.isHidden = true
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.delegate = nil
        titleLabel.identifier = nil
    }

    func setHover(_ hovering: Bool) {
        isHovering = hovering
        if isHalf { needsDisplay = true }
        updateClose()
    }
    func setSelected(_ selected: Bool) {
        isRowSelected = selected
        titleLabel.font = .systemFont(ofSize: titleLabel.font?.pointSize ?? Theme.rowTitleSize, weight: selected ? .medium : .regular)
        updateClose()
    }
    private func updateClose() {
        closeButton.isHidden = !kind.isPage || !(isHovering || (isRowSelected && !isHalf))
        layoutAccessories()
    }
}

/// A split whose pages all sit in one list, as one row in its first page's place: two to four equal halves in
/// the split's reading order, each a page's icon and short title (`NodeCellView(half:)`).
@MainActor
final class SplitRowCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SplitRowCell")
    /// Between two halves.
    static let gap: CGFloat = 4
    /// Above and below the halves, inside the row.
    static let inset: CGFloat = 3
    private(set) var halves: [NodeCellView] = []
    /// Called for each half the row makes, to wire its close button.
    var preparesHalf: ((NodeCellView) -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseID
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The pages' ids, in reading order.
    var members: [NodeID] { halves.compactMap(\.nodeID) }

    /// Gives the row `count` halves, keeping the ones it has.
    func setHalfCount(_ count: Int) {
        while halves.count > count { halves.removeLast().removeFromSuperview() }
        while halves.count < count {
            let half = NodeCellView(half: true)
            half.translatesAutoresizingMaskIntoConstraints = true
            preparesHalf?(half)
            addSubview(half)
            halves.append(half)
        }
        needsLayout = true
    }

    func half(for id: NodeID) -> NodeCellView? { halves.first { $0.nodeID == id } }

    /// The page whose half holds `point`, in this view's coordinates; a point in a gap belongs to the nearer half.
    func member(at point: NSPoint) -> NodeID? {
        guard !halves.isEmpty else { return nil }
        return halves.min { abs($0.frame.midX - point.x) < abs($1.frame.midX - point.x) }?.nodeID
    }

    /// How far into its folders the row is, in points: the halves start that much further in, so a split inside
    /// a folder still reads as inside it.
    var folderIndent: CGFloat = 0 { didSet { if folderIndent != oldValue { needsLayout = true } } }

    /// The halves sit 3 pt inside the row's rounded fill, which runs 8 pt in from each edge of the row (the cell
    /// itself starts further in, at its level's indentation, `SidebarOutlineView.frameOfCell`).
    override func layout() {
        super.layout()
        let rowStart = superview.map { convert(NSPoint(x: $0.bounds.minX + 11 + folderIndent, y: 0), from: $0).x } ?? 0
        let rowEnd = superview.map { convert(NSPoint(x: $0.bounds.maxX - 8, y: 0), from: $0).x } ?? bounds.maxX
        let start = rowStart, end = max(start, min(bounds.maxX, rowEnd) - 3)
        let count = CGFloat(max(halves.count, 1))
        let width = max(0, (end - start - Self.gap * (count - 1)) / count)
        for (index, half) in halves.enumerated() {
            let x = (start + CGFloat(index) * (width + Self.gap)).rounded()
            let next = (start + CGFloat(index + 1) * (width + Self.gap) - Self.gap).rounded()
            half.frame = NSRect(x: x, y: Self.inset, width: max(0, next - x), height: max(0, bounds.height - 2 * Self.inset))
            half.setTitleShown(half.frame.width >= NodeCellView.halfTitleMinimumWidth)
        }
    }
}

/// The well a row's title sits in while it is renamed: the editing fill with a ring, like the address
/// field's while it is edited. Hidden otherwise.
@MainActor
final class RenameWell: NSView {
    var edge = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 1.5
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.editingFill.cgColor
        layer?.borderColor = edge.cgColor
    }
}

/// The row under the kept items: a thin line (only while there are kept items to set apart) and a quiet
/// New Tab row, whose button opens the launcher. It stands for the Tabs section, which has no heading. While the
/// pointer is over it and there is something to clear, Clear shows at the line's right end.
@MainActor
final class NewTabRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("NewTabRow")
    /// The room the line takes above the New Tab row.
    static let lineHeight: CGFloat = 9
    let plus = NSImageView()
    let label = NSTextField(labelWithString: "New Tab")
    let line = NSView()
    private weak var button: NSButton?
    private weak var clear: ClearTabsButton?
    /// Whether the pointer is over the row, as its row view tracks it.
    private(set) var isHovering = false
    var showsLine = false { didSet { needsLayout = true } }
    var chrome: SidebarChrome? {
        didSet {
            plus.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
            label.textColor = chrome?.secondary ?? .secondaryLabelColor
            needsLayout = true
        }
    }

    /// Where the cell starts in its outline, which the line, the plus and the words are placed by.
    private var outlineX: CGFloat {
        var outline: NSView? = superview
        while let view = outline, !(view is NSOutlineView) { outline = view.superview }
        return outline.map { convert(NSPoint.zero, to: $0).x } ?? frame.minX
    }

    /// Where the line ends, and so where Clear ends: as far from the sidebar's right edge as it starts from the left.
    var lineEnd: CGFloat { bounds.width - Self.lineInset }
    /// Arc's line above New Tab keeps 18 pt from both edges of the sidebar.
    static let lineInset: CGFloat = 18

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseID
        setAccessibilityLabel("Tabs")
        plus.image = Theme.symbol("plus", "New Tab", pointSize: 12, weight: .medium)
        plus.imageScaling = .scaleNone
        plus.setAccessibilityElement(false)
        label.font = .systemFont(ofSize: Theme.rowTitleSize)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        line.wantsLayer = true
        for view in [line, plus, label] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Takes the sidebar's New Tab button, which covers the row so the whole row is its click target.
    func host(_ button: NSButton) {
        guard button.superview !== self else { return }
        button.removeFromSuperview()
        button.title = ""
        button.image = nil
        button.isTransparent = true
        button.translatesAutoresizingMaskIntoConstraints = true
        addSubview(button)
        self.button = button
        needsLayout = true
    }

    /// Takes the sidebar's Clear button, which shows over the row's right end.
    func hostClear(_ button: ClearTabsButton) {
        guard button.superview !== self else { return }
        button.removeFromSuperview()
        button.translatesAutoresizingMaskIntoConstraints = true
        // Above the New Tab button, which covers the whole row.
        addSubview(button)
        clear = button
        button.setShowing(false)
        refreshClear()
    }

    func setHover(_ hovering: Bool) {
        isHovering = hovering
        refreshClear()
    }

    /// Shows Clear while the pointer is over the row and the space has a tab to clear. The count is worked out only
    /// while the pointer is here, so tab changes elsewhere cost nothing.
    func refreshClear() {
        guard let clear, clear.superview === self else { return }
        let showing = isHovering && clear.clearableCount() > 0
        guard showing != clear.isShowing else { return }
        clear.setShowing(showing)
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    /// Clicks the row's New Tab button.
    func performClick() { button?.performClick(nil) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Lines the plus up with the rows' icons and the words with their titles, at the same distances from the
    /// sidebar's edge (`Theme.rowIconX`, `Theme.rowTitleX`).
    override func layout() {
        super.layout()
        let origin = outlineX
        let top = showsLine ? Self.lineHeight : 0
        line.isHidden = !showsLine
        let lineStart = Self.lineInset - origin
        line.frame = NSRect(x: lineStart, y: (Self.lineHeight / 2).rounded(.down), width: max(0, lineEnd - lineStart), height: 1)
        // A layer's color is resolved once, so it is set again whenever the appearance changes.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            line.layer?.backgroundColor = Theme.sidebarDivider.cgColor
        }
        let rowHeight = bounds.height - top
        plus.frame = NSRect(x: Theme.rowIconX - origin, y: top + (rowHeight - 16) / 2, width: 16, height: 16)
        let labelHeight = label.intrinsicContentSize.height
        // Placed by its alignment rect, as the rows' titles are by Auto Layout, so the words line up.
        let labelX = Theme.rowTitleX - origin
        // Clear keeps its place while hidden, so VoiceOver finds it where it shows; the words and the New Tab
        // button give way only while it shows.
        var end = bounds.width - 10
        var buttonEnd = bounds.width - 8
        if let clear {
            let size = clear.intrinsicContentSize
            clear.frame = NSRect(x: lineEnd - size.width, y: top + ((rowHeight - size.height) / 2).rounded(), width: size.width,
                                 height: size.height)
            if clear.isShowing {
                end = clear.frame.minX - 6
                buttonEnd = clear.frame.minX - 2
            }
        }
        label.frame = label.frame(forAlignmentRect: NSRect(x: labelX, y: top + (rowHeight - labelHeight) / 2,
                                                           width: max(0, end - labelX), height: labelHeight))
        // The hover pill is the row view's (`TabRowView`), as for every other row.
        button?.frame = NSRect(x: 0, y: top, width: max(0, buttonEnd), height: rowHeight)
    }
}

/// Clear, at the right end of the Tabs line: archives the space's temporary tabs that no window shows. It is drawn
/// and takes clicks only while it shows; VoiceOver finds it whenever there is something to clear.
@MainActor
final class ClearTabsButton: NSButton {
    /// How many tabs a click would archive, asked only when the answer is needed.
    var clearableCount: () -> Int = { 0 }
    private(set) var isShowing = false

    func setShowing(_ showing: Bool) {
        isShowing = showing
        alphaValue = showing ? 1 : 0
    }

    // Invisible, it must not swallow a click meant for New Tab under it.
    override func hitTest(_ point: NSPoint) -> NSView? { isShowing ? super.hitTest(point) : nil }

    override func isAccessibilityElement() -> Bool { clearableCount() > 0 }
    override func accessibilityLabel() -> String? { "Clear tabs, \(clearableCount())" }
}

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
    let icon = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)
    /// Choices under the text, for a notice that asks between two or more (`show(_:style:duration:choices:)`).
    let choiceRow = NSStackView()
    private var action: Action?
    private var choices: [Action] = []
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
        choiceRow.orientation = .horizontal
        choiceRow.spacing = 6
        choiceRow.translatesAutoresizingMaskIntoConstraints = false
        choiceRow.isHidden = true
        addSubview(choiceRow)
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

    /// Clicks the shown choice titled `title`, as a person would; false when there is none.
    @discardableResult
    func choose(_ title: String) -> Bool {
        guard let button = choiceRow.arrangedSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == title }),
              !isHidden else { return false }
        button.performClick(nil)
        return true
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
        for (index, choice) in new.enumerated() {
            let button = NSButton(title: choice.title, target: self, action: #selector(choiceClicked(_:)))
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.tag = index
            choiceRow.addArrangedSubview(button)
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
        isHidden = false
        needsDisplay = true
    }

    func hide() {
        isHint = false
        hideTimer?.invalidate()
        hideDate = nil
        action = nil
        actionButton.isHidden = true
        isHidden = true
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
        let width = label.alignmentRect(forFrame: label.frame).width
        if width > 0, abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
            // The new height is the sidebar's to place: one more pass, after which the width is settled.
            superview?.needsLayout = true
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
        isHidden = false
        spacingBelow?.constant = 6
        needsDisplay = true
    }

    func hide() {
        onContinue = nil
        isHidden = true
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

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

// MARK: - Address field

/// The address field's text field. It tells its container when editing starts and ends, so the
/// container can show that it has the keyboard.
@MainActor
final class AddressTextField: NSTextField {
    var onEditingChange: (() -> Void)?
    /// ⌘↩ while editing; true when it was handled.
    var onCommandReturn: (() -> Bool)?
    /// A click while the field is not being edited; true when it was handled instead of placing a caret.
    var onRestingClick: (() -> Bool)?

    // At rest the field shows the site over this text, which is the full address, so a caret placed where
    // the click landed would sit at an unrelated spot in it: the click selects it all instead.
    override func mouseDown(with event: NSEvent) {
        if currentEditor() == nil, onRestingClick?() == true { return }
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

/// The address field: shows the committed page truthfully, edits freely, and never lets a
/// background page update overwrite what the person is typing. While it is being edited, a ring in the
/// space's accent goes around it.
///
/// At rest it shows only the site (`AddressDisplay.site`) in a label over the text field, which keeps the
/// full address but is drawn transparent, so the field keeps the keyboard path, the accessibility value and
/// every editing behavior. Editing shows the full address; hovering shows a button that copies it and one that opens
/// the site's controls, as Arc's does.
@MainActor
final class AddressField: NSView, NSTextFieldDelegate {
    static let placeholder = "Search or enter address"
    let securityIcon = SiteButton()
    let textField = AddressTextField()
    let siteLabel = AddressSiteLabel(labelWithString: "")
    let copyButton = NSButton()
    /// The site's controls: the site panel on a web page, and elsewhere the menu a secondary click on the field at rest offers.
    let siteControlsButton = NSButton()
    /// Where Copy Link writes; tests give their own so the person's clipboard is never touched.
    var pasteboard = NSPasteboard.general
    private var hovering = false
    private var siteTrailing: [NSLayoutConstraint] = []
    /// The editing ring's color, readable against the sidebar (`SelectionStyle.focusEdge`).
    var focusColor = NSColor.controlAccentColor { didSet { showRing() } }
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
        textField.onRestingClick = { [weak self] in
            guard let self, !siteLabel.isHidden else { return false }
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
        ] {
            button.image = Theme.symbol(symbol, label, pointSize: 15)
            button.isBordered = false
            button.bezelStyle = .accessoryBarAction
            button.imagePosition = .imageOnly
            button.contentTintColor = .secondaryLabelColor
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
        addSubview(securityIcon)
        addSubview(textField)
        addSubview(siteLabel)
        addSubview(copyButton)
        addSubview(siteControlsButton)
        siteTrailing = [siteLabel.trailingAnchor.constraint(equalTo: textField.trailingAnchor),
                        siteLabel.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -2)]
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            securityIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            securityIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            securityIcon.widthAnchor.constraint(equalToConstant: 14),
            textField.leadingAnchor.constraint(equalTo: securityIcon.trailingAnchor, constant: 6),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
            siteLabel.leadingAnchor.constraint(equalTo: textField.leadingAnchor),
            siteLabel.firstBaselineAnchor.constraint(equalTo: textField.firstBaselineAnchor),
            siteTrailing[0],
            // Arc's two glyphs: 28 pt apart, the site controls' 10 pt from the field's end (its 16 pt glyph centered
            // 18 pt in).
            siteControlsButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            copyButton.centerXAnchor.constraint(equalTo: siteControlsButton.centerXAnchor, constant: -28),
        ])
        for button in [copyButton, siteControlsButton] {
            NSLayoutConstraint.activate([
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                // Arc's 28 pt plate.
                button.widthAnchor.constraint(equalToConstant: 28),
                button.heightAnchor.constraint(equalToConstant: 28),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateLayer() {
        layer?.backgroundColor = Theme.sidebarFill.cgColor
        showRing()
    }
    override var wantsUpdateLayer: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func menu(for event: NSEvent) -> NSMenu? { isEditing ? super.menu(for: event) : restingMenu }

    override func mouseEntered(with event: NSEvent) { hovering = true; showSite() }
    override func mouseExited(with event: NSEvent) { hovering = false; showSite() }

    /// At rest, the site over the transparent full address, and the copy button while the pointer is over the
    /// field; while editing, or with no site (a blank page's placeholder), the text field alone.
    private func showSite() {
        let resting = !isEditing
        let showsSite = resting && !display.site.isEmpty
        siteLabel.stringValue = display.site
        siteLabel.isHidden = !showsSite
        textField.alphaValue = showsSite ? 0 : 1
        let showsCopy = resting && (hovering || isShowingSiteControls) && !display.link.isEmpty
        copyButton.isHidden = !showsCopy
        siteControlsButton.isHidden = !showsCopy
        NSLayoutConstraint.deactivate(siteTrailing)
        siteTrailing[showsCopy ? 1 : 0].isActive = true
        textField.toolTip = resting && !display.link.isEmpty ? display.link : nil
    }

    /// Writes the page's address to the pasteboard, as a URL and as text, without tracking parameters
    /// (`CleanLink`). False when there is none.
    @discardableResult
    func copyLink() -> Bool {
        guard !display.link.isEmpty else { return false }
        let link = CleanLink.cleaned(display.link)
        pasteboard.declareTypes([.string, .URL], owner: nil)
        pasteboard.setString(link, forType: .string)
        pasteboard.setString(link, forType: .URL)
        return true
    }

    @objc private func copyButtonPressed() { copyLink() }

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
        showSecurityIcon()
        if !isEditing { textField.stringValue = display.text }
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
        onTextChange?()
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        siteCompletion.reset()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Leaving the field without committing restores the truth.
        if (notification.userInfo?["NSTextMovement"] as? Int) != NSTextMovement.return.rawValue {
            textField.stringValue = display.text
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
            textField.stringValue = display.text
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
        if siteCompletion.revalidate(in: textField) { onTextChange?() }
    }

    /// Ends editing, then lets the window hand keyboard focus on (to the shown page, if any).
    private func finishEditing() {
        window?.makeFirstResponder(nil)
        onFinishEditing?()
    }
}
