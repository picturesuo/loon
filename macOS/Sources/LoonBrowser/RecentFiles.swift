// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The recent files, as Arc's library hover: up to four of this session's downloads, page captures and screenshots,
/// newest first and mixed, in rows that rise from the bottom strip over the sidebar's lower part, and in the strip,
/// where the spaces were, a View Library pill with the File Library's shortcut. Resting the pointer on the strip's
/// File Library button for `dwell` shows them; they stay while the pointer is on the button, the rows or the pill
/// (or a row's drag or menu is under way) and go once it has left all three. A click on the button opens the
/// Library instead, as does the pill.
@MainActor
final class RecentFilesController: NSObject {
    unowned let browser: BrowserWindowController
    let view = RecentFilesView()
    static let limit = 4
    /// How long the pointer rests on the button before the list shows.
    static var dwell: TimeInterval = 0.3
    /// How long after the pointer leaves the button or list it is looked for again, so crossing the gap between
    /// them, or a pass back over the button, keeps the list.
    static var leaveGrace: TimeInterval = 0.15
    /// Where the pointer is in the window, in tests: synthetic events never move the real pointer.
    static var pointerOverride: ((NSWindow) -> NSPoint)?
    private(set) var items: [ShelfItem] = []
    /// Every file at the last reload, shown or not: a progress tick of one below the four newest changes nothing here.
    private var known: Set<UUID> = []
    /// How many times the files were listed again, for tests.
    private(set) var reloadCount = 0
    private var dwellTimer: Timer?
    private var leaveTimer: Timer?
    /// Set while a row is dragged out or its menu is open: the pointer may leave without the list going.
    var isHeld = false { didSet { if !isHeld, oldValue { scheduleLeaveCheck() } } }

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        view.table.dataSource = self
        view.table.delegate = self
        view.table.target = self
        view.table.doubleAction = #selector(openClicked)
        view.table.onReturn = { [weak self] in self?.openSelected() }
        view.table.onDismiss = { [weak self] in self?.hide() }
        view.table.setDraggingSourceOperationMask(.copy, forLocal: false)
        view.table.setDraggingSourceOperationMask(.copy, forLocal: true)
        view.libraryPill.target = self
        view.libraryPill.action = #selector(showAll)
        view.onPointer = { [weak self] inside in inside ? self?.pointerEnteredList() : self?.scheduleLeaveCheck() }
    }

    var isOpen: Bool { view.superview != nil }

    // MARK: Pointer

    /// The pointer came onto the File Library button: the list shows once it has rested there for `dwell`.
    func pointerEnteredButton() {
        leaveTimer?.invalidate()
        guard !isOpen else { return }
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwell, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dwellEnded() }
        }
    }

    func pointerExitedButton() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        scheduleLeaveCheck()
    }

    private func pointerEnteredList() { leaveTimer?.invalidate() }

    private func dwellEnded() {
        dwellTimer = nil
        // The pointer may have left in the meantime without an exit (a window that stopped being key, say).
        guard pointerIsOverButtonOrList else { return }
        show()
    }

    private func scheduleLeaveCheck() {
        guard isOpen else { return }
        leaveTimer?.invalidate()
        leaveTimer = Timer.scheduledTimer(withTimeInterval: Self.leaveGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.isHeld, !self.pointerIsOverButtonOrList else { return }
                self.hide()
            }
        }
    }

    var pointerIsOverButtonOrList: Bool {
        guard let window = browser.window else { return false }
        let point = Self.pointerOverride?(window) ?? window.mouseLocationOutsideOfEventStream
        let button = browser.sidebar.spaceBar.trayButton
        let areas = [button.convert(button.bounds, to: nil)]
            + (isOpen ? view.pointerAreas.map { view.convert($0, to: nil) } : [])
        return areas.contains { $0.contains(point) }
    }

    // MARK: Showing

    func show() {
        dwellTimer?.invalidate()
        guard !isOpen, browser.shelf?.isOpen != true, browser.commandBar?.isOpen != true else { return }
        let sidebar = browser.sidebar
        // On the sidebar's content, which is in the peek while that is out, so the list shows over either.
        guard !browser.sidebarItem.isCollapsed || browser.peek.isShown, sidebar.isViewLoaded, let root = sidebar.contentView else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view, positioned: .above, relativeTo: nil)
        let bar = sidebar.spaceBar
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 8),
            view.surface.bottomAnchor.constraint(equalTo: bar.trayButton.centerYAnchor, constant: -RecentFilesView.listAboveStripCenter),
            view.libraryPill.leadingAnchor.constraint(equalTo: bar.trayButton.trailingAnchor, constant: RecentFilesView.pillGap),
            view.libraryPill.trailingAnchor.constraint(lessThanOrEqualTo: bar.createButton.leadingAnchor, constant: -RecentFilesView.pillGap),
            view.libraryPill.centerYAnchor.constraint(equalTo: bar.trayButton.centerYAnchor),
        ])
        // The pill stands where the spaces are.
        bar.chipStrip.isHidden = true
        view.libraryPill.colors = Theme.accentMenu(sidebar.accent)
        applySurface()
        browser.markDownloadsSeen()
        reload()
        root.layoutSubtreeIfNeeded()
        view.animateRising(reduceMotion: ShelfController.reduceMotion)
        NSAccessibility.post(element: view, notification: .created)
    }

    private func applySurface() {
        let sidebar = browser.sidebar
        view.surface.apply(tint: sidebar.background.tint, solid: sidebar.drawsSolidBackground, chrome: sidebar.chrome)
        view.chrome = sidebar.chrome
    }

    /// The sidebar worked out its colors again: the shown list follows, keeping its rows and selection.
    func sidebarChromeChanged() {
        guard isOpen else { return }
        applySurface()
        reload()
    }

    func hide() {
        dwellTimer?.invalidate()
        leaveTimer?.invalidate()
        guard isOpen else { return }
        if view.window?.firstResponder === view.table { browser.focusShownPage() }
        view.removeFromSuperview()
        browser.sidebar.spaceBar.chipStrip.isHidden = browser.application.isPrivate
        isHeld = false
    }

    @objc func showAll() {
        hide()
        if browser.shelf == nil { browser.shelf = ShelfController(browser: browser) }
        browser.shelf?.show()
    }

    func reload() {
        guard isOpen else { return }
        reloadCount += 1
        let selected = selectedItem?.id
        let ids = items.map(\.id)
        let all = ShelfController.items(for: browser)
        known = Set(all.map(\.id))
        items = Array(all.prefix(Self.limit))
        if items.map(\.id) == ids {
            view.table.enumerateAvailableRowViews { rowView, row in
                guard row < items.count, let cell = rowView.view(atColumn: 0) as? ShelfRowView else { return }
                cell.configure(items[row])
            }
        } else {
            view.table.reloadData()
        }
        view.showRows(items.count)
        if let selected, let row = items.firstIndex(where: { $0.id == selected }) {
            view.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    /// One download changed: a progress tick restates its row in place, or changes nothing for one not shown;
    /// anything else lists the files again.
    func refresh(_ download: DownloadCenter.Item) {
        guard isOpen else { return }
        guard download.state == .inProgress else { return reload() }
        guard let row = items.firstIndex(where: { $0.id == download.id }) else {
            if !known.contains(download.id) { reload() }
            return
        }
        items[row] = .download(download)
        (view.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView)?.configure(items[row])
    }

    var selectedItem: ShelfItem? {
        let row = view.table.selectedRow
        return items.indices.contains(row) ? items[row] : nil
    }

    // MARK: Acting

    @objc func openClicked() {
        let row = view.table.clickedRow >= 0 ? view.table.clickedRow : view.table.selectedRow
        guard items.indices.contains(row) else { return }
        ShelfController.open(items[row])
    }

    func openSelected() { selectedItem.map(ShelfController.open) }

    /// Short names arrived: rows in view whose name changed show it; the others are left alone.
    func displayNamesArrived() {
        guard isOpen else { return }
        let names = browser.context.displayNames
        view.table.enumerateAvailableRowViews { rowView, row in
            guard row < items.count, let cell = rowView.view(atColumn: 0) as? ShelfRowView,
                  let name = items[row].shortName(from: names, exists: items[row].fileExists),
                  name != cell.nameLabel.stringValue else { return }
            cell.configure(items[row])
        }
    }

    /// Every row in view, top to bottom, for tests.
    func rowStates() -> [ShelfController.RowState] {
        let table = view.table
        return (0..<table.numberOfRows).compactMap { row -> ShelfController.RowState? in
            guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView else { return nil }
            return ShelfController.RowState(
                id: cell.item?.id, name: cell.nameLabel.stringValue, site: cell.siteLine, status: cell.statusLabel.stringValue,
                details: cell.detailsLabel.isHidden ? nil : cell.detailsLabel.stringValue,
                progressHidden: cell.progress.isHidden, progress: cell.progress.isHidden ? nil : cell.progress.doubleValue,
                revealHidden: cell.revealButton.isHidden, cancelHidden: cell.cancelButton.isHidden,
                isSelected: table.selectedRowIndexes.contains(row))
        }
    }
}

extension RecentFilesController: ShelfRowOwner {
    func reveal(_ item: ShelfItem) { ShelfController.reveal(item) }
    func cancel(_ item: ShelfItem) { ShelfController.cancel(item, in: browser) }

    func menu(for item: ShelfItem) -> NSMenu {
        let menu = ShelfController.menu(for: item, in: browser)
        menu.delegate = self
        return menu
    }

    var rowSurface: NSColor? { view.chrome?.background }
    var displayNames: DisplayNames? { browser.context.displayNames }
}

extension RecentFilesController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { isHeld = true }
    func menuDidClose(_ menu: NSMenu) { isHeld = false }
}

extension RecentFilesController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: ShelfRowView.reuseID, owner: nil) as? ShelfRowView) ?? ShelfRowView()
        cell.owner = self
        cell.configure(items[row])
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = ShelfRowBackgroundView()
        rowView.accent = browser.sidebar.accent
        return rowView
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { ShelfRowStyle.rowHeight }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        items.indices.contains(row) ? ShelfController.pasteboardWriter(for: items[row]) : nil
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        isHeld = true
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        isHeld = false
    }
}

/// The recent files' view, over the sidebar from its lower part to its bottom edge. It draws only the rows, on the
/// sidebar's own surface down to the strip, and the View Library pill in the strip; the File Library button and the
/// + stay the strip's own, and the rest lets clicks through to them.
@MainActor
final class RecentFilesView: NSView {
    /// The room above the first row, inside the surface.
    static let listPadding: CGFloat = 8
    /// How far the rows' bottom edge sits above the strip's center: at the 28 pt pill's top edge, as in Arc.
    static let listAboveStripCenter: CGFloat = 14
    /// The gap between the File Library button and the pill, and between the pill and the +.
    static let pillGap: CGFloat = 4
    let surface = SidebarSurfaceView()
    let table = ShelfTableView()
    let libraryPill = LibraryPill()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "Downloads and screenshots from this session show up here.")
    private var tableHeight: NSLayoutConstraint!
    var chrome: SidebarChrome? { didSet { if chrome != oldValue { applyChrome() } } }
    var onPointer: ((Bool) -> Void)?
    static let risingAnimationKey = "recent.rising"

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("recentFiles")
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Recent files")
        surface.translatesAutoresizingMaskIntoConstraints = false
        libraryPill.translatesAutoresizingMaskIntoConstraints = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.identifier = NSUserInterfaceItemIdentifier("recentFiles.list")
        table.setAccessibilityLabel("Recent files")
        table.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 11.5)
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        for view in [table, emptyLabel] { surface.addSubview(view) }
        addSubview(libraryPill)
        tableHeight = table.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor), surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.topAnchor.constraint(equalTo: surface.topAnchor, constant: Self.listPadding),
            table.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            tableHeight,
            table.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            emptyLabel.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            emptyLabel.centerYAnchor.constraint(equalTo: table.centerYAnchor),
        ])
        applyChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where the pointer keeps the list: the rows' surface and the pill, in this view's coordinates.
    var pointerAreas: [NSRect] { [surface.frame, libraryPill.frame] }

    /// Only the surface and the pill take clicks; the strip's buttons beside the pill stay reachable.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        guard pointerAreas.contains(where: { $0.contains(local) }) else { return nil }
        return super.hitTest(point)
    }

    /// Sizes the list for `count` rows, or for the line saying there are none.
    func showRows(_ count: Int) {
        tableHeight.constant = count == 0 ? 40 : CGFloat(count) * ShelfRowStyle.rowHeight
        emptyLabel.isHidden = count != 0
        table.isHidden = count == 0
    }

    /// The empty list's line, or nil while it has rows.
    var emptyText: String? { emptyLabel.isHidden ? nil : emptyLabel.stringValue }

    private func applyChrome() {
        emptyLabel.textColor = chrome?.secondary ?? .secondaryLabelColor
    }

    /// Rises 8 pt into place and fades in over 0.2 s, easing out; with Reduce Motion it is simply there. Only the
    /// drawn layer moves, so the rows take clicks from the first frame.
    func animateRising(reduceMotion: Bool) {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.risingAnimationKey)
        guard !reduceMotion else { return }
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = CATransform3DMakeTranslation(0, -8, 0)
        transform.toValue = CATransform3DIdentity
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [transform, opacity]
        group.duration = 0.2
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: Self.risingAnimationKey)
    }

    var risingAnimation: CAAnimation? { layer?.animation(forKey: Self.risingAnimationKey) }

    override func layout() {
        super.layout()
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        for rect in pointerAreas where !rect.isEmpty {
            addTrackingArea(NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }

    // Clicks on the list's padding stay here rather than reaching the tabs under it.
    override func mouseDown(with event: NSEvent) {}

    override func cancelOperation(_ sender: Any?) { table.onDismiss?() }
}

/// The View Library pill: its words, then the File Library's ⌥⌘L as three keys in small light boxes, on the
/// accent's dark fill with an edge in the accent, as Arc's. A click opens the File Library. In a sidebar too
/// narrow for the keys they give way first.
@MainActor
final class LibraryPill: NSButton {
    static let height: CGFloat = 28, keySide: CGFloat = 15, keyGap: CGFloat = 2, labelGap: CGFloat = 6
    static let leadingPadding: CGFloat = 9, trailingPadding: CGFloat = 5
    static let keys = ["⌥", "⌘", "L"]
    let label = NSTextField(labelWithString: "View Library")
    let keyBoxes: [KeyCapView]
    private let stack = NSStackView()
    var colors = Theme.accentMenu(.controlAccentColor) { didSet { if colors != oldValue { applyColors() } } }

    init() {
        keyBoxes = Self.keys.map { KeyCapView($0) }
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .noImage
        identifier = NSUserInterfaceItemIdentifier("recentFiles.viewLibrary")
        setAccessibilityLabel("View Library")
        setAccessibilityHelp("Open the File Library, Option-Command-L")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(label)
        stack.setCustomSpacing(Self.labelGap, after: label)
        for box in keyBoxes {
            box.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: Self.keySide), box.heightAnchor.constraint(equalToConstant: Self.keySide),
            ])
            stack.addArrangedSubview(box)
            stack.setVisibilityPriority(.detachOnlyIfNecessary, for: box)
        }
        stack.orientation = .horizontal
        stack.spacing = Self.keyGap
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The stack may be narrower than its keys need, which is what lets it detach them; the pill never holds
        // the sidebar wider.
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leadingPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailingPadding),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        let keys = CGFloat(Self.keys.count) * Self.keySide + CGFloat(Self.keys.count - 1) * Self.keyGap
        return NSSize(width: Self.leadingPadding + label.intrinsicContentSize.width + Self.labelGap + keys + Self.trailingPadding,
                      height: Self.height)
    }

    /// The keys shown, for tests: none once the sidebar is too narrow for them.
    var shownKeys: [String] { keyBoxes.filter { !$0.isHiddenOrHasHiddenAncestor && $0.superview != nil }.map(\.key) }

    private func applyColors() {
        needsDisplay = true
        for box in keyBoxes {
            box.fill = colors.keyBox
            box.ink = colors.keyInk
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.height / 2 - 0.5, yRadius: Self.height / 2 - 0.5)
        colors.fill.setFill()
        shape.fill()
        colors.divider.withAlphaComponent(1).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

/// One key of a shortcut, drawn in a small rounded box.
@MainActor
final class KeyCapView: NSView {
    let key: String
    var fill = NSColor.white { didSet { needsDisplay = true } }
    var ink = NSColor.black { didSet { needsDisplay = true } }

    init(_ key: String) {
        self.key = key
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        let text = NSAttributedString(string: key, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: ink])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
