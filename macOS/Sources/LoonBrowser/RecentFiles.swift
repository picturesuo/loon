// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The recent files: up to six of this session's downloads, page captures and screenshots, newest first and mixed, in
/// a list that rises from the bottom strip inside the sidebar, over the lower tabs, headed Recent files with Show all.
/// Resting the pointer on the strip's File Library button for `dwell` shows it; it stays while the pointer is
/// on the button or the list (or a row's drag or menu is under way) and goes once the pointer has left both.
/// A click on the button opens the Library instead, as does Show all.
@MainActor
final class RecentFilesController: NSObject {
    unowned let browser: BrowserWindowController
    let view = RecentFilesView()
    static let limit = 6
    /// How long the pointer rests on the button before the list shows.
    static var dwell: TimeInterval = 0.3
    /// How long after the pointer leaves the button or list it is looked for again, so crossing the gap between
    /// them, or a pass back over the button, keeps the list.
    static var leaveGrace: TimeInterval = 0.15
    /// Where the pointer is in the window, in tests: synthetic events never move the real pointer.
    static var pointerOverride: ((NSWindow) -> NSPoint)?
    private(set) var items: [ShelfItem] = []
    /// Every file at the last reload, shown or not: a progress tick of one below the six newest changes nothing here.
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
        view.showAllButton.target = self
        view.showAllButton.action = #selector(showAll)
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
        let areas = [button.convert(button.bounds, to: nil)] + (isOpen ? [view.convert(view.bounds, to: nil)] : [])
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
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            view.bottomAnchor.constraint(equalTo: sidebar.spaceBar.topAnchor, constant: -2),
            view.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 8),
        ])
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

/// The recent files' view: a rounded panel on the sidebar's own surface, with its heading and Show all above
/// the rows, or a line saying there is nothing yet.
@MainActor
final class RecentFilesView: NSView {
    static let headingHeight: CGFloat = 32
    let surface = SidebarSurfaceView()
    let table = ShelfTableView()
    let heading = NSTextField(labelWithString: "Recent files")
    let showAllButton = NSButton(title: "Show all", target: nil, action: nil)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "Downloads and screenshots from this session show up here.")
    private var tableHeight: NSLayoutConstraint!
    var chrome: SidebarChrome? { didSet { if chrome != oldValue { applyChrome() } } }
    var onPointer: ((Bool) -> Void)?
    static let risingAnimationKey = "recent.rising"

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("recentFiles")
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Recent files")
        surface.translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.translatesAutoresizingMaskIntoConstraints = false
        showAllButton.isBordered = false
        showAllButton.font = .systemFont(ofSize: 12, weight: .medium)
        showAllButton.identifier = NSUserInterfaceItemIdentifier("recentFiles.showAll")
        showAllButton.toolTip = "Show all in the File Library  ⌥⌘L"
        showAllButton.translatesAutoresizingMaskIntoConstraints = false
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
        for view in [surface, heading, showAllButton, table, emptyLabel] { addSubview(view) }
        tableHeight = table.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor), surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            heading.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.headingHeight / 2 + 2),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: showAllButton.leadingAnchor, constant: -8),
            showAllButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            showAllButton.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            table.topAnchor.constraint(equalTo: topAnchor, constant: Self.headingHeight + 2),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableHeight,
            table.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            emptyLabel.topAnchor.constraint(equalTo: topAnchor, constant: Self.headingHeight),
        ])
        applyChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Sizes the list for `count` rows, or for the line saying there are none.
    func showRows(_ count: Int) {
        tableHeight.constant = count == 0 ? 48 : CGFloat(count) * ShelfRowStyle.rowHeight
        emptyLabel.isHidden = count != 0
        table.isHidden = count == 0
    }

    /// The empty list's line, or nil while it has rows.
    var emptyText: String? { emptyLabel.isHidden ? nil : emptyLabel.stringValue }

    private func applyChrome() {
        let secondary = chrome?.secondary ?? .secondaryLabelColor
        heading.textColor = secondary
        emptyLabel.textColor = secondary
        showAllButton.contentTintColor = secondary
        showAllButton.attributedTitle = NSAttributedString(string: "Show all", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: secondary,
        ])
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }

    // Clicks on the list's padding stay here rather than reaching the tabs under it.
    override func mouseDown(with event: NSEvent) {}

    override func cancelOperation(_ sender: Any?) { table.onDismiss?() }
}
