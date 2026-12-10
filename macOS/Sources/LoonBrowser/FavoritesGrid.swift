// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The profile's favorites at the top of the sidebar, as a grid of small tiles: each one its page's icon,
/// with the title in its tooltip and for VoiceOver. The grid takes no room while the profile has no
/// favorites, except during a drag from the sidebar, when an empty tile offers a place to drop one.
///
/// Tiles do what favorite rows did: a click shows the page (the same live page, no reload), a drag moves it
/// (within the grid, into the sidebar's list, onto a space's button or into another window), a drop of a tab
/// or app makes it a favorite, and the menu is the row menu. The arrow keys move between tiles while the grid
/// has the keyboard, Return or Space shows the page, and Tab moves on to the list.
@MainActor
final class FavoritesGridView: NSView {
    weak var sidebar: SidebarViewController?
    private(set) var tiles: [FavoriteTile] = []
    /// The drop slot offered while nothing is a favorite yet and a drag is under way.
    let placeholder = FavoritePlaceholderTile()
    private var height: NSLayoutConstraint!
    /// Set while a drag from this window's sidebar is under way.
    var isDragging = false {
        didSet { if isDragging != oldValue { updateVisibility() } }
    }
    /// Where a drop would land, drawn as a line before that tile; nil when nothing is being dropped.
    private(set) var dropIndex: Int? { didSet { if dropIndex != oldValue { needsDisplay = true } } }
    /// The tile the keyboard is on while the grid has it.
    private(set) var focusedIndex = 0 { didSet { updateKeyboardFocus() } }
    private var compact = false

    static let gap: CGFloat = 6
    static let horizontalInset: CGFloat = 10
    static let bottomInset: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar.favorites")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Favorites")
        registerForDraggedTypes([.loonNode, .URL])
        placeholder.isHidden = true
        addSubview(placeholder)
        height = heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var browser: BrowserWindowController? { sidebar?.browser }

    /// How many tiles fit in a row: three in a narrow sidebar, more as it widens, at most six.
    static func columns(forWidth width: CGFloat) -> Int {
        let available = width - 2 * horizontalInset
        return min(6, max(3, Int((available + gap) / (88 + gap))))
    }

    static func tileHeight(compact: Bool) -> CGFloat { compact ? 38 : 46 }

    /// The height the grid needs for `count` tiles at `width`, nothing when there are none.
    static func height(count: Int, width: CGFloat, compact: Bool) -> CGFloat {
        guard count > 0 else { return 0 }
        let rows = (count + columns(forWidth: width) - 1) / columns(forWidth: width)
        return CGFloat(rows) * tileHeight(compact: compact) + CGFloat(rows - 1) * gap + bottomInset
    }

    // MARK: Contents

    /// Makes one tile per favorite, in order, and states each one's page, selection and load.
    func reload() {
        guard let browser else { return }
        let state = browser.state
        compact = browser.space.settings.compactMode
        let favorites = state.children(of: .favorites(browser.profileID)).filter { $0.kind != .folder }
        if tiles.map(\.nodeID) != favorites.map(\.id) {
            tiles.forEach { $0.removeFromSuperview() }
            tiles = favorites.map { FavoriteTile(nodeID: $0.id, grid: self) }
            tiles.forEach { addSubview($0) }
        }
        for (tile, node) in zip(tiles, favorites) { configure(tile, node: node) }
        focusedIndex = min(focusedIndex, max(0, tiles.count - 1))
        updateVisibility()
    }

    /// Restates one tile from the store and its live page (its title, load state or selection changed).
    func refresh(_ id: NodeID) {
        guard let tile = tiles.first(where: { $0.nodeID == id }), let node = browser?.state.nodes[id] else { return }
        configure(tile, node: node)
    }

    func refreshSelection() {
        for tile in tiles { tile.isSelected = tile.nodeID == browser?.selectedNodeID }
    }

    /// What one favorite tile shows, for tests.
    struct TileState: Equatable {
        var id: NodeID
        var isSelected: Bool
        var isLoaded: Bool
        var isLoading: Bool
        var iconAlpha: CGFloat
        var accessibilityLabel: String?
    }

    func tileStates() -> [TileState] {
        tiles.map { TileState(id: $0.nodeID, isSelected: $0.isSelected, isLoaded: $0.isLoaded, isLoading: $0.isLoading,
                              iconAlpha: $0.icon.alphaValue, accessibilityLabel: $0.accessibilityLabel()) }
    }

    private func configure(_ tile: FavoriteTile, node: Node) {
        guard let browser, let sidebar else { return }
        let tab = browser.application.liveTabs[node.id]
        let title = FavoriteTile.title(of: node, tab: tab)
        let url = node.kind == .webApp ? node.homeURL ?? node.url : tab?.iconURL ?? node.url
        let artwork = browser.context.favoriteIcons.artwork(for: url)
        tile.icon.image = artwork ?? Theme.monogram(for: url?.host(), size: FavoriteTile.artworkSize, rounded: node.kind == .webApp)
        tile.isLoaded = tab != nil
        tile.icon.alphaValue = Theme.siteIconAlpha(quiet: !tile.isLoaded, hasArtwork: artwork != nil)
        // As in rows: a saved icon stands in for the spinner while the page loads.
        tile.isLoading = (tab?.isLoading ?? false) && !(tab?.isCrashed ?? false) && artwork == nil
        tile.isSelected = node.id == browser.selectedNodeID
        tile.accent = sidebar.accent
        tile.chrome = sidebar.chrome
        tile.toolTip = node.url.map { "\(title)\n\($0.absoluteString)" } ?? title
        var label = title + (node.kind == .webApp ? ", web app" : ", favorite")
        let position = browser.splitPosition(of: node.id)
        tile.splitBadge.image = position.flatMap { Theme.symbol($0.symbol, $0.spoken, pointSize: 9, weight: .semibold) }
        tile.splitBadge.contentTintColor = sidebar.chrome.secondary
        tile.splitBadge.isHidden = position == nil
        if let position { label += ", in split view \(position.spoken)" }
        if tab == nil { label += ", closed" }
        tile.setAccessibilityLabel(label)
    }

    private func updateVisibility() {
        let showsPlaceholder = tiles.isEmpty && isDragging
        placeholder.isHidden = !showsPlaceholder
        isHidden = tiles.isEmpty && !showsPlaceholder
        needsLayout = true
        layoutTiles()
    }

    override func layout() {
        super.layout()
        layoutTiles()
    }

    /// Places the tiles row by row and makes the grid exactly as tall as they need.
    private func layoutTiles() {
        let width = bounds.width
        let columns = Self.columns(forWidth: width)
        let tileHeight = Self.tileHeight(compact: compact)
        let tileWidth = max(1, ((width - 2 * Self.horizontalInset - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)).rounded(.down))
        for (index, tile) in tiles.enumerated() {
            tile.frame = frame(ofSlot: index, columns: columns, tileWidth: tileWidth, tileHeight: tileHeight)
        }
        placeholder.frame = frame(ofSlot: 0, columns: columns, tileWidth: tileWidth, tileHeight: tileHeight)
        let needed = isHidden ? 0 : Self.height(count: max(tiles.count, placeholder.isHidden ? 0 : 1), width: width, compact: compact)
        if abs(height.constant - needed) > 0.5 {
            height.constant = needed
            // The new height is the sidebar's to place.
            superview?.needsLayout = true
        }
    }

    private func frame(ofSlot index: Int, columns: Int, tileWidth: CGFloat, tileHeight: CGFloat) -> NSRect {
        let row = index / columns, column = index % columns
        return NSRect(x: Self.horizontalInset + CGFloat(column) * (tileWidth + Self.gap),
                      y: CGFloat(row) * (tileHeight + Self.gap), width: tileWidth, height: tileHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let dropIndex, !tiles.isEmpty else { return }
        // A short accent bar before the tile a drop would land in front of, or after the last one.
        let target = dropIndex < tiles.count ? tiles[dropIndex].frame : tiles[tiles.count - 1].frame
        let x = dropIndex < tiles.count ? target.minX - Self.gap / 2 : target.maxX + Self.gap / 2
        (sidebar?.accent ?? .controlAccentColor).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 1.5, y: target.minY + 4, width: 3, height: target.height - 8),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func scrollWheel(with event: NSEvent) {
        if sidebar?.handleSpaceSwipe(event) != true { super.scrollWheel(with: event) }
    }

    // MARK: Acting

    /// Shows a favorite's page, as a click on its row did.
    func activate(_ tile: FavoriteTile) {
        guard let browser else { return }
        focusedIndex = tiles.firstIndex(of: tile) ?? focusedIndex
        browser.select(node: tile.nodeID)
        refreshSelection()
    }

    /// ⌥-click on a favorite, as in Arc: its page opens in a split beside the page on screen.
    func openBeside(_ tile: FavoriteTile) {
        guard let browser else { return }
        focusedIndex = tiles.firstIndex(of: tile) ?? focusedIndex
        browser.openBesideShownPage(tile.nodeID)
        refreshSelection()
    }

    func menu(for tile: FavoriteTile) -> NSMenu? {
        guard let browser else { return nil }
        let menu = NSMenu()
        browser.contextMenuItems(for: tile.nodeID).forEach(menu.addItem)
        return menu
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { !tiles.isEmpty }
    override var canBecomeKeyView: Bool { !tiles.isEmpty && !isHiddenOrHasHiddenAncestor }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        // The window makes the grid its first responder only after this returns, so the grid keeps its own note.
        hasKeyboard = true
        if let selected = tiles.firstIndex(where: \.isSelected) { focusedIndex = selected } else { updateKeyboardFocus() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboard = false
        updateKeyboardFocus()
        return true
    }

    /// Whether the grid has the keyboard, which then shows on the focused tile.
    private(set) var hasKeyboard = false

    private func updateKeyboardFocus() {
        for (index, tile) in tiles.enumerated() { tile.hasKeyboardFocus = hasKeyboard && index == focusedIndex }
    }

    override func keyDown(with event: NSEvent) {
        guard !tiles.isEmpty else { return super.keyDown(with: event) }
        let columns = Self.columns(forWidth: bounds.width)
        switch event.specialKey {
        case .leftArrow?: moveFocus(by: -1)
        case .rightArrow?: moveFocus(by: 1)
        case .upArrow?: moveFocus(by: -columns)
        case .downArrow?: moveFocus(by: columns)
        case .carriageReturn?, .enter?: activate(tiles[focusedIndex])
        default:
            if event.charactersIgnoringModifiers == " " { activate(tiles[focusedIndex]) } else { super.keyDown(with: event) }
        }
    }

    func moveFocus(by offset: Int) {
        let target = focusedIndex + offset
        guard tiles.indices.contains(target) else { return }
        focusedIndex = target
        NSAccessibility.post(element: tiles[target], notification: .focusedUIElementChanged)
    }

    // MARK: Dropping

    /// The favorites slot a drop at `point` lands in: before the tile under it (or the nearest one in its row),
    /// counting the dragged item where it is now, as the outline's drops do.
    func dropIndex(at point: NSPoint) -> Int {
        guard !tiles.isEmpty else { return 0 }
        var best = tiles.count
        for (index, tile) in tiles.enumerated() where point.y <= tile.frame.maxY + Self.gap / 2 {
            if point.y >= tile.frame.minY - Self.gap / 2 && point.x < tile.frame.midX { return index }
            if point.y < tile.frame.minY - Self.gap / 2 { return index }
            best = index + 1
        }
        return best
    }

    /// Whether the dragged items may become favorites at `index`; a refusal says why, as the list's drops do.
    func validateDrop(_ info: any NSDraggingInfo, at index: Int) -> NSDragOperation {
        guard let browser, let sidebar else { return [] }
        let ids = SidebarViewController.draggedNodeIDs(info.draggingPasteboard)
        if ids.isEmpty {
            guard SidebarViewController.draggedURL(info.draggingPasteboard) != nil else { return [] }
            dropIndex = index
            return .copy
        }
        switch browser.validateMove(ids, to: Location(.favorites(browser.profileID), index: index)) {
        case .success(let notice):
            if let notice {
                let name = browser.state.profiles[notice.targetProfileID]?.name ?? "another profile"
                sidebar.showDropHint("Moves to the “\(name)” profile and reloads there.", style: .info)
            } else {
                sidebar.showDropHint(nil)
            }
            dropIndex = index
            return .move
        case .failure(let error):
            sidebar.showDropHint(BrowserApplication.describe(error), style: .refusal)
            dropIndex = nil
            return []
        }
    }

    func acceptDrop(_ info: any NSDraggingInfo, at index: Int) -> Bool {
        dropIndex = nil
        sidebar?.showDropHint(nil)
        guard let browser else { return false }
        let location = Location(.favorites(browser.profileID), index: index)
        let ids = SidebarViewController.draggedNodeIDs(info.draggingPasteboard)
        if ids.isEmpty {
            guard let url = SidebarViewController.draggedURL(info.draggingPasteboard) else { return false }
            return browser.openDroppedURL(url, at: location)
        }
        let fromOtherWindow = (info.draggingSource as? NSView)?.window !== window
        return browser.moveNodes(ids, to: location, takeSelection: fromOtherWindow)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateDrop(sender, at: dropIndex(at: convert(sender.draggingLocation, from: nil)))
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateDrop(sender, at: dropIndex(at: convert(sender.draggingLocation, from: nil)))
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropIndex = nil
        sidebar?.showDropHint(nil)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        acceptDrop(sender, at: dropIndex(at: convert(sender.draggingLocation, from: nil)))
    }

    // MARK: Dragging out

    /// The pasteboard item a tile's drag carries: the same as a sidebar row's.
    func pasteboardWriter(for tile: FavoriteTile) -> NSPasteboardItem? {
        guard let browser, let node = browser.state.nodes[tile.nodeID] else { return nil }
        let item = NSPasteboardItem()
        item.setString(tile.nodeID.rawValue.uuidString, forType: .loonNode)
        if let url = node.url, AddressInput.isWebAddress(url) { item.setString(url.absoluteString, forType: .URL) }
        return item
    }

    func beginDrag(_ tile: FavoriteTile, with event: NSEvent) {
        guard let writer = pasteboardWriter(for: tile) else { return }
        let item = NSDraggingItem(pasteboardWriter: writer)
        let image = NSImage(size: tile.bounds.size)
        if let rep = tile.bitmapImageRepForCachingDisplay(in: tile.bounds) {
            tile.cacheDisplay(in: tile.bounds, to: rep)
            image.addRepresentation(rep)
        }
        item.setDraggingFrame(tile.frame, contents: image)
        sidebar?.sidebarDragDidBegin()
        beginDraggingSession(with: [item], event: event, source: self)
    }
}

extension FavoritesGridView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        sidebar?.sidebarDragDidEnd()
    }
}

/// One favorite: its icon on a small rounded tile, filled with the space's accent while it is shown.
@MainActor
final class FavoriteTile: NSView {
    static let artworkSize = Theme.siteIconSize
    let splitBadge = NSImageView()
    let nodeID: NodeID
    private weak var grid: FavoritesGridView?
    let icon = NSImageView()
    let spinner = NSProgressIndicator()
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    var isSelected = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isSelected)
            setAccessibilityValue(isSelected ? "shown" : nil)
        }
    }
    /// A favorite whose page is closed reads quieter, as a closed kept row does.
    var isLoaded = true
    var isLoading = false {
        didSet {
            icon.isHidden = isLoading
            if isLoading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }
    }
    var hasKeyboardFocus = false { didSet { if hasKeyboardFocus != oldValue { needsDisplay = true } } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(nodeID: NodeID, grid: FavoritesGridView) {
        self.nodeID = nodeID
        self.grid = grid
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("favorite.tile")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Loading")
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        splitBadge.translatesAutoresizingMaskIntoConstraints = false
        splitBadge.setAccessibilityElement(false)
        addSubview(splitBadge)
        addSubview(spinner)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.artworkSize),
            icon.heightAnchor.constraint(equalToConstant: Self.artworkSize),
            splitBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            splitBadge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The title a favorite reads as: its own name, its page's title once the page has one, or its host.
    static func title(of node: Node, tab: BrowserTab?) -> String {
        if let custom = node.customTitle { return custom }
        if let tab, !tab.title.isEmpty, tab.committedNavigationCount > 0 || node.title.isEmpty { return tab.title }
        if !node.title.isEmpty { return node.title }
        return node.url?.host() ?? "New Tab"
    }

    var selectionStyle: SelectionStyle {
        SelectionStyle.plate(accent: accent, background: chrome?.background, appearance: effectiveAppearance,
                             increaseContrast: chrome?.increaseContrast ?? false, emphasized: false)
    }

    /// The plate's shadow falls below the tile.
    override var clipsToBounds: Bool { get { false } set {} }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 10, yRadius: 10)
        if isSelected {
            selectionStyle.draw(in: shape)
        } else {
            Theme.controlFill.setFill()
            shape.fill()
            if hovering {
                Theme.hoverFill.setFill()
                shape.fill()
            }
        }
        if hasKeyboardFocus {
            let background = chrome?.background ?? NSColor.windowBackgroundColor
            SelectionStyle.focusEdge(accent: accent, background: background,
                                     ink: (chrome?.secondary ?? .secondaryLabelColor).withAlphaComponent(1)).setStroke()
            shape.lineWidth = SelectionStyle.focusedEdgeWidth
            shape.stroke()
        }
    }

    // A click shows the page; moving the pointer a few points first drags the tile instead.
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                guard bounds.contains(convert(next.locationInWindow, from: nil)) else { return }
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if modifiers == .option { grid?.openBeside(self) } else { grid?.activate(self) }
                return
            }
            if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 3 {
                grid?.beginDrag(self, with: event)
                return
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { grid?.menu(for: self) }

    override func accessibilityPerformPress() -> Bool {
        grid?.activate(self)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = grid?.menu(for: self) else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height), in: self)
        return true
    }
}

/// The empty slot shown during a drag while the profile has no favorites: a dashed outline with a star.
@MainActor
final class FavoritePlaceholderTile: NSView {
    private let star = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("favorite.placeholder")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drop here to add to Favorites")
        star.image = Theme.symbol("star", "Favorites", pointSize: 13, weight: .medium)
        star.contentTintColor = .tertiaryLabelColor
        star.translatesAutoresizingMaskIntoConstraints = false
        addSubview(star)
        NSLayoutConstraint.activate([
            star.centerXAnchor.constraint(equalTo: centerXAnchor),
            star.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        shape.setLineDash([4, 3], count: 2, phase: 0)
        shape.lineWidth = 1.5
        NSColor.tertiaryLabelColor.setStroke()
        shape.stroke()
    }
}
