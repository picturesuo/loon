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
    var accent = NSColor.controlAccentColor { didSet { if accent != oldValue { needsDisplay = true } } }
    /// The chrome of what the row sits on: the sidebar's, or a panel's ink over the window background. It
    /// gives the background the plate is worked out over and the window's Increase Contrast decision; without one the
    /// row assumes the window background and no Increase Contrast.
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    /// Held down by the pointer: the row answers the press at once, before the click is let go and acts.
    var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseEntered(with event: NSEvent) { hovering = true; cell?.setHover(true); newTabRow?.setHover(true) }
    override func mouseExited(with event: NSEvent) { endHover() }

    private func endHover() { hovering = false; cell?.setHover(false); newTabRow?.setHover(false) }

    /// A row that moved out from under a resting pointer hears of it only once the pointer moves.
    func dropStaleHover() {
        guard hovering, let window, !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        endHover()
    }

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

    weak var sidebar: SidebarViewController?
    var hasKeyboardFocus = false { didSet { needsDisplay = true } }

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

    private var plateShape: NSBezierPath {
        NSBezierPath(roundedRect: plate(in: bounds), xRadius: plateCorner, yRadius: plateCorner)
    }

    private var pillShape: NSBezierPath? {
        pill.map { NSBezierPath(roundedRect: $0, xRadius: plateCorner, yRadius: plateCorner) }
    }

    /// Draws the plate of the selected row, or another's hover pill and keyboard ring, as they are now: kept, it still
    /// does once the row has changed.
    var plateDrawing: () -> Void {
        let shape = plateShape, pressed = isPressed
        if isSelected {
            let style = selectionStyle
            return {
                style.draw(in: shape)
                if pressed {
                    Theme.pressFill.setFill()
                    shape.fill()
                }
            }
        }
        let hover = hovering || pressed ? pillShape : nil
        let ring = hasKeyboardFocus ? pillShape ?? shape : nil, accent = accent, chrome = chrome
        return {
            if let hover {
                (pressed ? Theme.pressFill : Theme.hoverFill).setFill()
                hover.fill()
            }
            if let ring {
                SelectionStyle.focusEdge(accent: accent, background: chrome?.background ?? .windowBackgroundColor,
                                         ink: (chrome?.secondary ?? .secondaryLabelColor).withAlphaComponent(1)).setStroke()
                ring.lineWidth = SelectionStyle.focusedEdgeWidth
                ring.stroke()
            }
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if !isSelected { plateDrawing() }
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
                             increaseContrast: chrome?.increaseContrast ?? false,
                             emphasized: sidebar?.ring != nil ? hasKeyboardFocus : isEmphasized)
    }

    /// The plate's shadow falls below the row; the row below draws no background of its own there.
    override var clipsToBounds: Bool { get { false } set {} }

    override func drawSelection(in dirtyRect: NSRect) { plateDrawing() }

    /// Lists without their own keyboard ring still follow AppKit's emphasis. Text keeps its own colors.
    override var isEmphasized: Bool { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool {
        didSet {
            cell?.setSelected(isSelected)
            if oldValue, !isSelected, let sidebar, !sidebar.isChangingRows { selectionStyle.leave(in: plateShape, of: self) }
        }
    }
}

extension Node {
    /// A kept tab, favorite or web app on another page than its home page. Only the host and path count, so a page
    /// that changes its query or anchor as it is used (a mail inbox's folders) is still at home.
    var isAwayFromHome: Bool {
        guard kind.isPage, isKept, let home = homeURL, let url else { return false }
        return home.host() != url.host() || home.path() != url.path()
    }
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
    /// While a folder's front still moves: whether it is opening, and when it began, on `CACurrentMediaTime`'s clock.
    private(set) var folderMotion: (opening: Bool, start: CFTimeInterval)?
    private lazy var folderClock = MotionClock { [weak self] in self?.showFolderFrame() }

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
    // The row's other measures, in points. Its constraints place its parts by them, and a space swipe's drawing of the
    // row (`SpaceSwipeDrawing`) puts the same parts in the same places.
    /// A half's icon from its start, and its title from its end.
    static let halfIconInset: CGFloat = 7
    static let halfIconGap: CGFloat = 6
    static let halfCorner: CGFloat = 6
    /// From the row's end to the last thing in it.
    static let endInset: CGFloat = 14
    static let closeSide: CGFloat = 24
    /// Between the badge, the media glyphs and the close button.
    static let accessoryGap: CGFloat = 2
    /// Between the title and the first thing after it.
    static let titleGap: CGFloat = 4
    static let badgeWidth: CGFloat = 16
    static let glyphWidth: CGFloat = 16
    static let speakerSide: CGFloat = 20
    static let mediaGap: CGFloat = 1
    static var closeMark: NSImage? { Theme.symbol("xmark", "Close Tab", pointSize: 10, weight: .bold) }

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
        closeButton.image = Self.closeMark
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
            glyph.widthAnchor.constraint(equalToConstant: Self.glyphWidth).isActive = true
            glyph.isHidden = true
        }
        speakerButton.isBordered = false
        speakerButton.bezelStyle = .accessoryBarAction
        speakerButton.identifier = NSUserInterfaceItemIdentifier("tab.speaker")
        speakerButton.translatesAutoresizingMaskIntoConstraints = false
        speakerButton.widthAnchor.constraint(equalToConstant: Self.speakerSide).isActive = true
        speakerButton.heightAnchor.constraint(equalToConstant: Self.speakerSide).isActive = true
        speakerButton.isHidden = true
        mediaStack.orientation = .horizontal
        mediaStack.spacing = Self.mediaGap
        mediaStack.translatesAutoresizingMaskIntoConstraints = false
        mediaStack.setHuggingPriority(.required, for: .horizontal)
        for view in [cameraGlyph, microphoneGlyph, speakerButton] { mediaStack.addArrangedSubview(view) }
        mediaStack.isHidden = true
        for view in [icon, titleLabel] { addSubview(view) }
        NSLayoutConstraint.activate([
            // A 16 pt site icon in full rows and halves alike.
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.siteIconSize),
            icon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: half ? Self.halfIconGap : Theme.rowIconGap),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Its size stays with the button while it is out of the row; `place` gives it its position.
            closeButton.widthAnchor.constraint(equalToConstant: half ? 18 : Self.closeSide),
            closeButton.heightAnchor.constraint(equalToConstant: half ? 18 : Self.closeSide),
        ])
        iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: half ? Self.halfIconInset : Self.iconInset)
        iconCentered = icon.centerXAnchor.constraint(equalTo: centerXAnchor)
        iconLeading.isActive = true
        layoutAccessories()
        textField = titleLabel
        imageView = icon
        if half {
            wantsLayer = true
            layer?.cornerRadius = Self.halfCorner
            closeButton.image = Theme.symbol("xmark", "Close Tab", pointSize: 9, weight: .bold)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }
    }

    // MARK: Half of a split row

    private var hoverArea: NSTrackingArea?
    /// What VoiceOver's press on a half does: what a click on it does.
    var onPress: (() -> Void)?

    /// A half held down by the pointer; a whole row's press is drawn by its row view.
    var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }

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

    /// Whether a half `width` wide has room beside its icon for its title's first two letters and the ellipsis (with
    /// the label cell's 4 pt of padding). Narrower, a title would show as an ellipsis alone, which says nothing.
    func fitsTitle(inWidth width: CGFloat) -> Bool {
        guard isHalf, let font = titleLabel.font else { return false }
        return Self.halfFits(titleLabel.stringValue, font: font, inWidth: width)
    }

    static func halfFits(_ title: String, font: NSFont, inWidth width: CGFloat) -> Bool {
        // The icon's inset, the icon, the gap before the title and the title's inset from the half's end.
        let room = width - (halfIconInset + Theme.siteIconSize + halfIconGap + halfIconInset)
        let least = (String(title.prefix(2)) + "…") as NSString
        return room >= least.size(withAttributes: [.font: font]).width + 4
    }

    /// Too narrow for words, a half shows its icon alone in its middle; the title stays its accessible name.
    func setTitleShown(_ shown: Bool) {
        guard isHalf, titleLabel.isHidden == shown else { return }
        titleLabel.isHidden = !shown
        // Release the old position first. When a split widens, the two required positions cannot coexist.
        (shown ? iconCentered : iconLeading).isActive = false
        (shown ? iconLeading : iconCentered).isActive = true
    }

    override var wantsUpdateLayer: Bool { isHalf }

    override func updateLayer() {
        guard isHalf, let layer else { return }
        // The chip: quiet at rest so the halves read as equal parts of one row, firmer under the pointer and for the
        // page with the keyboard, which the accent outlines.
        let fill: NSColor = isPressed ? Theme.pressFill : isFocusedHalf ? Theme.focusedHalfFill
            : isHovering ? Theme.controlFill : Theme.hoverFill
        layer.backgroundColor = fill.cgColor
        layer.borderWidth = isFocusedHalf ? SelectionStyle.focusedEdgeWidth : 0
        layer.borderColor = accent.cgColor
    }

    /// Puts one of the parts few rows show into the row the first time it shows; the close button, which every
    /// page's row shows in turn, each time it shows (`layoutAccessories` takes it out again). AppKit lays out hidden
    /// views too, and with all of them in every row a space switch spent most of its time there. However late a part
    /// comes, the row's parts keep one order, which VoiceOver reads them in: the title, the media glyphs and the
    /// badge as they came, the close button, the spinner.
    private func place(_ part: NSView) {
        guard part.superview == nil else { return }
        switch part {
        case closeButton:
            if spinner.superview === self { addSubview(closeButton, positioned: .below, relativeTo: spinner) } else { addSubview(closeButton) }
            NSLayoutConstraint.activate([
                closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: isHalf ? -3 : -Self.endInset),
                closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        case renameWell:
            addSubview(renameWell, positioned: .below, relativeTo: nil)
            NSLayoutConstraint.activate([
                renameWell.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor, constant: -4),
                renameWell.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
                renameWell.centerYAnchor.constraint(equalTo: centerYAnchor),
                renameWell.heightAnchor.constraint(equalToConstant: 24),
            ])
        case spinner:
            addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
                spinner.widthAnchor.constraint(equalToConstant: 16),
                spinner.heightAnchor.constraint(equalToConstant: 16),
            ])
        default:
            if let next = [closeButton, spinner].first(where: { $0.superview === self }) {
                addSubview(part, positioned: .below, relativeTo: next)
            } else {
                addSubview(part)
            }
            part.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            if part === badge { badge.widthAnchor.constraint(equalToConstant: Self.badgeWidth).isActive = true }
        }
    }

    /// Ends the title, the media glyphs and the badge at the first thing showing to their right.
    private func layoutAccessories() {
        let shown = [!mediaStack.isHidden, !badge.isHidden, !closeButton.isHidden]
        guard shown != accessoriesShown else { return }
        accessoriesShown = shown
        NSLayoutConstraint.deactivate(accessoryEnds)
        if closeButton.isHidden { closeButton.removeFromSuperview() } else { place(closeButton) }
        var ends: [NSLayoutConstraint] = []
        // From the row's end leftward: the close button sits at the end; each accessory ends where the last began.
        var edge = closeButton.isHidden ? trailingAnchor : closeButton.leadingAnchor
        var atRowEnd = closeButton.isHidden
        var atClose = !closeButton.isHidden
        for accessory in [badge, mediaStack] as [NSView] where !accessory.isHidden {
            place(accessory)
            ends.append(accessory.trailingAnchor.constraint(equalTo: edge, constant: atRowEnd ? -Self.endInset : -Self.accessoryGap))
            edge = accessory.leadingAnchor
            atRowEnd = false
            atClose = false
        }
        let title = titleLabel.trailingAnchor.constraint(equalTo: edge, constant: atRowEnd ? (isHalf ? -Self.halfIconInset : -Self.endInset)
                                                         : atClose && isHalf ? -2 : -Self.titleGap)
        // A half is sized by its row, as narrow as a quarter of the narrowest sidebar and briefly zero wide before
        // its first layout; its title gives way there instead of AppKit breaking a constraint.
        if isHalf { title.priority = .defaultHigh }
        ends.append(title)
        NSLayoutConstraint.activate(ends)
        accessoryEnds = ends
    }

    /// The speaker's tooltip and spoken name: what a click does, and on a page whose Web Audio Loon cannot mute
    /// (`BrowserTab.makesUnmutableSound`), that muting leaves that sound playing.
    static func speakerHelp(muted: Bool, unmutable: Bool) -> String {
        let action = muted ? "Unmute Tab" : "Mute Tab"
        return unmutable ? action + "\nThis page also plays sound through Web Audio, which muting can’t silence." : action
    }

    /// A camera or microphone glyph, or the speaker, of a live page's row.
    struct MediaMark {
        var image: NSImage?
        var tint: NSColor
        var help: String
    }

    /// The camera glyph, the microphone glyph and the speaker `tab`'s row shows, each nil while it shows none. `ink` is
    /// the row's quiet color, which a paused camera or microphone and the speaker take.
    static func media(of tab: BrowserTab, ink: NSColor) -> (camera: MediaMark?, microphone: MediaMark?, speaker: MediaMark?) {
        func glyph(_ state: WKMediaCaptureState, on: String, off: String, name: String, tint: NSColor) -> MediaMark? {
            guard state != .none else { return nil }
            let muted = state == .muted
            return MediaMark(image: Theme.symbol(muted ? off : on, muted ? "\(name) paused" : "Using \(name.lowercased())",
                                                 pointSize: 10, weight: .semibold),
                             tint: muted ? ink : tint,
                             help: muted ? "This page’s \(name.lowercased()) is paused" : "This page is using your \(name.lowercased())")
        }
        var speaker: MediaMark?
        if tab.playsSound {
            let help = speakerHelp(muted: tab.isMuted, unmutable: tab.makesUnmutableSound)
            speaker = MediaMark(image: Theme.symbol(tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                                    String(help.prefix { $0 != "\n" }), pointSize: 10, weight: .semibold),
                                tint: ink, help: help)
        }
        return (glyph(tab.cameraCaptureState, on: "video.fill", off: "video.slash.fill", name: "Camera", tint: .systemGreen),
                glyph(tab.microphoneCaptureState, on: "mic.fill", off: "mic.slash.fill", name: "Microphone", tint: .systemOrange),
                speaker)
    }

    /// Shows the page's camera, microphone and sound, or hides them all for a half, a folder or no live page.
    private func showMedia(of tab: BrowserTab?) {
        guard !isHalf, let tab, tab.hasPageView else {
            mediaStack.isHidden = true
            return
        }
        let marks = Self.media(of: tab, ink: chrome?.secondary ?? .secondaryLabelColor)
        for (glyph, mark) in [(cameraGlyph, marks.camera), (microphoneGlyph, marks.microphone)] {
            glyph.isHidden = mark == nil
            guard let mark else { continue }
            glyph.image = mark.image
            glyph.contentTintColor = mark.tint
            glyph.toolTip = mark.help
        }
        speakerButton.isHidden = marks.speaker == nil
        if let mark = marks.speaker {
            speakerButton.image = mark.image
            speakerButton.contentTintColor = mark.tint
            speakerButton.toolTip = mark.help
            speakerButton.setAccessibilityLabel(String(mark.help.prefix { $0 != "\n" }))
        }
        mediaStack.isHidden = cameraGlyph.isHidden && microphoneGlyph.isHidden && speakerButton.isHidden
    }

    /// What VoiceOver hears after a row's title about its page's camera, microphone and sound.
    static func mediaDescription(of tab: BrowserTab?) -> String {
        guard let tab, tab.hasPageView else { return "" }
        var parts: [String] = []
        if tab.cameraCaptureState == .active { parts.append("using camera") }
        if tab.microphoneCaptureState == .active { parts.append("using microphone") }
        if tab.playsSound { parts.append(tab.isMuted ? "muted" : "playing sound") }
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
    /// for a page title once it is known; `awaitingName` keeps today's text until it arrives. `folderMoved` is when a
    /// folder last opened or shut while its row showed, so its front moves from that moment. `closeDeletes` is
    /// `BrowserWindowController.closeButtonDeletes`.
    func configure(node: Node, tab: BrowserTab?, compact: Bool, split: SplitPosition?, icons: FavoriteIcons,
                   name: ShortName? = nil, awaitingName: Bool = false, folderMoved: CFTimeInterval? = nil,
                   closeDeletes: Bool = false) {
        nodeID = node.id
        kind = node.kind
        if node.kind != .folder { stopFolderMotion() }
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
                                      weight: titleWeight)
        // The original title and address, whatever the row shows. For VoiceOver only: a tooltip here covers the
        // sidebar with a link.
        setAccessibilityHelp(node.url.map { "\(title)\n\($0.absoluteString)" } ?? title)
        let loaded = tab?.hasPageView == true
        let site = Self.siteIcon(of: node, tab: tab, icons: icons, chrome: chrome)
        titleLabel.textColor = site.quiet ? (chrome?.secondary ?? .secondaryLabelColor) : .labelColor
        icon.alphaValue = site.alpha
        var accessibility = shown
        // The row shows no site; its icon does, so VoiceOver hears the site a short name left out.
        if let site = name?.droppedSite { accessibility += ", \(site)" }
        switch node.kind {
        case .folder:
            // With no disclosure triangle, the glyph says whether the folder is open: its front tips open while it is.
            showFolder(open: node.isExpanded, movedAt: folderMoved)
            icon.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
            accessibility += ", folder"
        case .easel, .webApp, .tab:
            (icon.image, icon.contentTintColor) = Self.icon(of: node, tab: tab, site: site, chrome: chrome)
            accessibility += node.kind == .easel ? ", easel" : node.kind == .webApp ? ", web app" : ""
        }
        badge.contentTintColor = chrome?.tertiary ?? .tertiaryLabelColor
        closeButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
        if isHalf {
            // The split row itself shows that its pages are a split.
            badge.isHidden = true
            if let split { accessibility += ", in split view \(split.spoken)" }
        } else if let split {
            // Selecting any of its pages shows the split again.
            badge.image = Self.splitBadge(split)
            badge.isHidden = false
            accessibility += ", in split view \(split.spoken)"
        } else if node.kind == .webApp {
            badge.image = Self.appBadge(node)
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }
        // A page in a split says its place there instead, and a tab whose home address gave a download has a blank
        // address, no page that could be away; both rows' menus still have Go to Home Page.
        if badge.isHidden, !isHalf, node.kind == .tab, node.isAwayFromHome, !BrowserTab.isBlankURL(node.url) {
            accessibility += ", away from its home page"
        }
        if !loaded, node.kind.isPage, node.isKept { accessibility += ", closed" }
        if node.kind.isPage { accessibility += Self.mediaDescription(of: tab) }
        setAccessibilityLabel(accessibility)
        showMedia(of: node.kind.isPage ? tab : nil)
        closeButton.setAccessibilityLabel(closeDeletes ? "Delete" : node.isKept ? "Close (keeps the row)" : "Close Tab")
        closeButton.toolTip = closeDeletes ? "Delete" : "Close Tab"
        icon.isHidden = site.loading
        if site.loading { place(spinner); spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        updateClose()
    }

    /// What a row shows of its page's site, from the store.
    struct SiteIcon {
        /// The page the icon is of: a web app's home, otherwise the live page's or the saved address.
        var url: URL?
        /// The site's saved icon, on a plate where it would not show on the sidebar; nil leaves the site's letter.
        var artwork: NSImage?
        /// An unloaded kept tab reads quieter than one with a live page, its icon too, as in the Library.
        var quiet: Bool
        var alpha: CGFloat
        /// A site with a saved icon shows it from the moment its page starts loading; the spinner is for one that has
        /// only its letter.
        var loading: Bool
    }

    static func siteIcon(of node: Node, tab: BrowserTab?, icons: FavoriteIcons, chrome: SidebarChrome?) -> SiteIcon {
        let quiet = node.kind.isPage && tab == nil
        let url = node.kind == .webApp ? node.homeURL ?? node.url : tab?.iconURL ?? node.url
        var artwork = node.kind.isPage ? icons.artwork(for: url) : nil
        if let own = artwork, let chrome { artwork = SiteIconPlate.image(own, on: chrome.background) }
        return SiteIcon(url: url, artwork: artwork, quiet: quiet, alpha: Theme.siteIconAlpha(quiet: quiet, hasArtwork: artwork != nil),
                        loading: (tab?.isLoading ?? false) && !(tab?.isCrashed ?? false) && artwork == nil)
    }

    /// A tab's icon and the tint it takes: a warning for a page that crashed or failed, a dashed circle for a blank tab
    /// with no page, else its site's icon or letter.
    static func tabIcon(of node: Node, tab: BrowserTab?, site: SiteIcon) -> (image: NSImage?, tint: NSColor?) {
        if let tab, tab.isCrashed || tab.pageError != nil {
            return (Theme.symbol("exclamationmark.triangle.fill", "Problem", pointSize: 12), .systemOrange)
        }
        if BrowserTab.isBlankURL(node.url), tab?.hasPageView != true {
            return (Theme.symbol("circle.dashed", "New Tab", pointSize: 12), .tertiaryLabelColor)
        }
        return (site.artwork ?? Theme.monogram(for: site.url?.host(), size: Theme.siteIconSize), nil)
    }

    /// The icon at rest of any node's row and the tint it takes.
    static func icon(of node: Node, tab: BrowserTab?, site: SiteIcon, chrome: SidebarChrome?) -> (image: NSImage?, tint: NSColor?) {
        switch node.kind {
        case .folder: (FolderGlyph.image(openness: node.isExpanded ? 1 : 0), chrome?.secondary ?? .secondaryLabelColor)
        case .easel: (Theme.symbol("easel", "Easel", pointSize: 12), chrome?.secondary ?? .secondaryLabelColor)
        case .webApp: (site.artwork ?? Theme.monogram(for: site.url?.host(), size: Theme.siteIconSize, rounded: true), nil)
        case .tab: tabIcon(of: node, tab: tab, site: site)
        }
    }

    /// The badge of a web app's row: whether it opens in its own window.
    static func appBadge(_ node: Node) -> NSImage? {
        Theme.symbol(node.displayMode == .window ? "macwindow" : "square.on.square", "App", pointSize: 9)
    }

    /// The badge of a page in a split whose pages do not share one row.
    static func splitBadge(_ split: SplitPosition) -> NSImage? {
        Theme.symbol(split.symbol, "In split view, \(split.spoken)", pointSize: 12, weight: .medium)
    }

    /// Draws the folder open or shut, or, within `IconMotion.folderDuration` of `movedAt`, the frame of its front's
    /// motion for now and each frame after it until it rests.
    private func showFolder(open: Bool, movedAt: CFTimeInterval?) {
        if let movedAt, CACurrentMediaTime() - movedAt < IconMotion.folderDuration {
            folderMotion = (open, movedAt)
            showFolderFrame()
            folderClock.run(until: movedAt + IconMotion.folderDuration)
        } else {
            stopFolderMotion()
            icon.image = FolderGlyph.image(openness: open ? 1 : 0)
        }
    }

    private func showFolderFrame() {
        guard let motion = folderMotion else { return }
        let elapsed = CACurrentMediaTime() - motion.start
        let travel = IconMotion.settle(elapsed)
        // Shutting stops at shut rather than passing it, where the front would stand out of the back.
        icon.image = FolderGlyph.image(openness: motion.opening ? travel : max(0, 1 - travel))
        if elapsed >= IconMotion.folderDuration { stopFolderMotion() }
    }

    private func stopFolderMotion() {
        folderMotion = nil
        folderClock.stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A row put away mid-motion rests at once rather than redraw unseen; it is configured again before it shows.
        if window == nil, let motion = folderMotion {
            stopFolderMotion()
            icon.image = FolderGlyph.image(openness: motion.opening ? 1 : 0)
        }
    }

    /// Shows the longest form of the short name that fits the title's width, cutting at a colon or dash rather
    /// than ending in an ellipsis; when none fits, the shortest is cut off as before.
    override func layout() {
        super.layout()
        guard nameForms.count > 1, titleLabel.currentEditor() == nil, let font = titleLabel.font else { return }
        let fitting = Self.form(of: nameForms, fitting: titleLabel.bounds.width, font: font)
        if titleLabel.stringValue != fitting { titleLabel.stringValue = fitting }
    }

    /// The longest of a short name's `forms` that fits a title `width` wide, the shortest when none does.
    static func form(of forms: [String], fitting width: CGFloat, font: NSFont) -> String {
        // The label's cell keeps a little padding on each side of its text.
        let room = width - 4
        return forms.first { ($0 as NSString).size(withAttributes: [.font: font]).width <= room } ?? forms[forms.count - 1]
    }

    /// `edge` is the ring around the title while it is renamed, the address field's editing ring color.
    func beginEditing(text: String, delegate: NSTextFieldDelegate, edge: NSColor) {
        nameForms = []
        place(renameWell)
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
    /// A folder's name is bold, as in Arc; the selected page's is medium.
    static func titleWeight(_ kind: NodeKind, selected: Bool) -> NSFont.Weight { kind == .folder ? .bold : selected ? .medium : .regular }
    private var titleWeight: NSFont.Weight { Self.titleWeight(kind, selected: isRowSelected) }
    func setSelected(_ selected: Bool) {
        isRowSelected = selected
        titleLabel.font = .systemFont(ofSize: titleLabel.font?.pointSize ?? Theme.rowTitleSize, weight: titleWeight)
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
        (halves.first { point.x < $0.frame.maxX + Self.gap / 2 } ?? halves.last)?.nodeID
    }

    /// A half this wide has room beside its icon for about ten characters of its title.
    static let readableWidth: CGFloat = 96
    /// A half this wide shows its icon alone.
    static let iconWidth: CGFloat = NodeCellView.halfIconInset * 2 + Theme.siteIconSize

    /// Where each of `count` halves starts and how wide it is, between `start` and `end`. Two halves are always equal,
    /// and more while each has `readableWidth`; narrower (three or four pages in a narrow sidebar), the half at `wide`, the page with
    /// the keyboard, takes the room the others leave by showing their icons alone, so its title reads instead of
    /// every title being cut to a few letters.
    static func spans(count: Int, from start: CGFloat, to end: CGFloat, wide: Int?) -> [(x: CGFloat, width: CGFloat)] {
        guard count > 0 else { return [] }
        let parts = CGFloat(count), room = max(0, end - start - gap * (parts - 1))
        var widths = Array(repeating: room / parts, count: count)
        if count > 2, let wide, widths.indices.contains(wide), room / parts < readableWidth, room - iconWidth * (parts - 1) > room / parts {
            widths = widths.indices.map { $0 == wide ? room - iconWidth * (parts - 1) : iconWidth }
        }
        var spans: [(x: CGFloat, width: CGFloat)] = [], edge = start
        for width in widths {
            let x = edge.rounded(), next = (edge + width).rounded()
            spans.append((x, max(0, next - x)))
            edge += width + gap
        }
        return spans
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
        let spans = Self.spans(count: halves.count, from: start, to: end, wide: halves.firstIndex(where: \.isFocusedHalf))
        for (half, span) in zip(halves, spans) {
            half.frame = NSRect(x: span.x, y: Self.inset, width: span.width, height: max(0, bounds.height - 2 * Self.inset))
            half.setTitleShown(half.fitsTitle(inWidth: half.frame.width))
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

/// The row under the kept items: a thin line (only while kept rows show above it) and a quiet
/// New Tab row, whose button opens the launcher. It stands for the Tabs section, which has no heading. While the
/// pointer is over it and there is something to clear, Clear shows at the line's right end.
@MainActor
final class NewTabRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("NewTabRow")
    /// The room the line takes above the New Tab row: Arc's 17 pt, with the line `lineTop` into it, which puts New
    /// Tab's center 58 pt below the last kept row's and the line midway between them.
    static let lineHeight: CGFloat = 17
    static let lineTop: CGFloat = 7
    static var plusMark: NSImage? { Theme.symbol("plus", "New Tab", pointSize: 12, weight: .medium) }
    static let words = "New Tab"
    let plus = NSImageView()
    let label = NSTextField(labelWithString: words)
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
        plus.image = Self.plusMark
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
    func host(_ button: PressButton) {
        guard button.superview !== self else { return }
        button.pressed = { [weak self] in (self?.superview as? TabRowView)?.isPressed = $0 }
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
        line.frame = NSRect(x: lineStart, y: Self.lineTop, width: max(0, lineEnd - lineStart), height: 1)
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

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
