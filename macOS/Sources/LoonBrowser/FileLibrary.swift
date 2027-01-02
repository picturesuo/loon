// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import LoonRuntime
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// The window's Library, in the sidebar's place: a rail of Media, Downloads and Archived Tabs beside the chosen
/// section's search and list. Media shows the screenshots macOS saved, page captures and downloaded pictures and movies
/// as square tiles, with Capture Page at its foot; Downloads lists every download of this session; Archived Tabs is
/// `ArchivedTabsView`. While it is open the sidebar is `LibraryView.width` wide and the page beside it takes the rest;
/// with the sidebar hidden it comes out in the floating sidebar over the page, and a click outside returns to the tabs.
/// The File Library button and View > Show File Library (⌥⌘L) open the section this window showed last, or the one of a
/// new file not looked at yet; ⇧⌘J opens Downloads and ⇧⌘L Archived Tabs. Escape or Back returns to the tabs.
@MainActor
final class ShelfController: NSObject {
    unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    let view = LibraryView()
    /// Every file the shown section lists, in its order (day by day).
    private(set) var items: [ShelfItem] = []
    /// The shown files' day groups, newest first.
    private(set) var sections: [(title: String, items: [ShelfItem])] = []
    /// The Downloads list's rows: each day's heading, then its downloads.
    var rows: [LibraryRow] = []
    /// Every file at the last reload, shown or not: a progress tick of one the search or date filter hides changes
    /// nothing on screen.
    private var known: Set<UUID> = []
    /// The files the grid last laid out, by day.
    private var gridShape: [(String, [UUID])] = []
    /// How many times the files were listed again, for tests.
    private(set) var reloadCount = 0
    /// The section the rail shows, which this window opens on again.
    private(set) var section: LibrarySection = .media
    private(set) var isOpen = false
    /// Whether the sidebar is the Library's, as wide as it, which it stays a little longer than the Library is open.
    var isDrawn: Bool { isOpen || isLeaving }
    /// Closed, while the page slides back over its room or the floating sidebar slides away with it still drawn
    /// (`finishLeaving`).
    private var isLeaving = false
    private weak var previousResponder: NSResponder?
    /// Replaces opening a file and showing it in Finder in tests, which must not bring other apps forward.
    static var openOverride: ((URL) -> Void)?
    static var revealOverride: ((URL) -> Void)?

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        view.grid.dataSource = self
        view.grid.delegate = self
        view.grid.owner = self
        view.onDismiss = { [weak self] in self?.close(restoringFocus: true) }
        view.onFilterChanged = { [weak self] in self?.reload() }
        view.onEnterList = { [weak self] in self?.focusList() }
        view.grid.onOpen = { [weak self] in self?.openSelected() }
        setUpDownloadsTable()
        NotificationCenter.default.addObserver(self, selector: #selector(calendarDayChanged), name: .NSCalendarDayChanged, object: nil)
        view.captureButton.target = browser
        view.captureButton.action = #selector(BrowserWindowController.capturePage(_:))
        view.rail.onChoose = { [weak self] in self?.choose($0) }
        view.archive.icons = browser.context.favoriteIcons
        view.archive.onRestore = { [weak self] in self?.restore($0) }
        view.archive.onDelete = { [weak self] in self?.delete($0) }
        view.archive.onDismiss = { [weak self] in self?.close(restoringFocus: true) }
        view.archive.onQueryChanged = { [weak self] in self?.reload() }
    }

    /// Whether the Library shows `item`'s section, so the file counts as seen.
    func isShowing(_ item: ShelfItem) -> Bool { isOpen && item.belongs(in: section) }

    /// Opens on the section this window showed last, or returns to the tabs. A new file not looked at yet opens its own
    /// section instead, the newest file's when there are several.
    func toggle() {
        guard !isOpen else { return close(restoringFocus: true) }
        let new = Self.items(for: browser).filter { browser.unseenDownloads.contains($0.id) }
        show(new.contains { $0.belongs(in: section) } ? section : new.first?.section ?? section)
    }

    /// Opens the Library on `start`, or moves the open Library there.
    func show(_ start: LibrarySection) {
        guard !isOpen else { return choose(start) }
        let panelShow = FlowTrace.begin("DownloadsPanelShow")
        defer { FlowTrace.end(panelShow) }
        guard let window = browser.window else { return }
        guard browser.fullScreenPage == nil else { return browser.afterFullScreen { [weak self] _ in self?.show(start) } }
        finishLeaving()
        browser.closeOverlays(except: view)
        browser.recentFiles?.hide()
        browser.sidebarSlide.finish()
        let responder = window.firstResponder
        previousResponder = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        isOpen = true
        browser.sidebar.spaceBar.trayButton.state = .on
        section = start
        clearSearch()
        view.archive.search.stringValue = ""
        view.archive.feedback = nil
        // Each opening starts at the newest archived tab.
        view.archive.table.deselectAll(nil)
        applySurface()
        browser.sidebar.showLibrary(view)
        reload()
        markSectionSeen()
        browser.sidebarSlide.widenForLibrary()
        window.contentView?.layoutSubtreeIfNeeded()
        if start.isFiles { focusList() } else { focusArchiveSearch() }
    }

    private func clearSearch() {
        view.search.stringValue = ""
        view.dateFilter.selectItem(at: 0)
    }

    /// Puts the keyboard on the shown files, choosing the first when none is chosen.
    private func focusList() {
        browser.window?.makeFirstResponder(section == .media ? view.grid : view.downloads)
        selectFirstIfNone()
    }

    private func selectFirstIfNone() {
        guard selectedItem == nil, !items.isEmpty else { return }
        select(IndexPath(item: 0, section: 0))
        // From the top, so the first day's heading shows above the newest file.
        if section == .downloads { view.downloads.scrollRowToVisible(0) }
    }

    /// Chooses the file at `path` in `sections` and scrolls it into view.
    func select(_ path: IndexPath) {
        guard let item = item(at: path) else { return }
        if section == .media {
            view.grid.selectionIndexPaths = [path]
            view.grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        } else if let row = downloadRow(of: item.id) {
            view.downloads.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            view.downloads.scrollRowToVisible(row)
        }
    }

    /// The rail chose a section: it shows, with an empty search, and the keyboard leaves the list that hides.
    func choose(_ next: LibrarySection) {
        guard isOpen, next != section else { return }
        // A field's editor sits inside its field, so a descendant check finds a search being typed in.
        if let responder = browser.window?.firstResponder as? NSView, responder.isDescendant(of: view),
           !responder.isDescendant(of: view.rail) {
            browser.window?.makeFirstResponder(view.rail.button(for: next))
        }
        section = next
        Motion.crossfade(view)
        if next.isFiles { clearSearch() }
        reload()
        markSectionSeen()
        if next.isFiles { selectFirstIfNone() }
    }

    /// Files count as seen once their section shows.
    private func markSectionSeen() {
        guard !browser.unseenDownloads.isEmpty else { return }
        let seen = Self.items(for: browser).filter { $0.belongs(in: section) }.map(\.id)
        browser.unseenDownloads.subtract(seen)
        browser.updateTray()
    }

    func close(restoringFocus: Bool) {
        guard isOpen, let window = browser.window else { return }
        // Read first: ending a field's editing moves the keyboard to the window.
        let hadKeyboard = view.hasKeyboard
        if view.search.currentEditor() != nil { window.endEditing(for: view.search) }
        if view.archive.search.currentEditor() != nil { window.endEditing(for: view.archive.search) }
        // A hidden view keeps the keyboard unless told otherwise, so the window takes it before the Library goes.
        if hadKeyboard { window.makeFirstResponder(nil) }
        browser.sidebarSlide.finish()
        // The floating sidebar came out for the Library, or outlived the pointer because of it, so it leaves with the
        // Library still drawn rather than turning to the tabs on its way out.
        let peek = browser.peek
        let slidesAway = restoringFocus && peek.isShown && !peek.pointerInside
        if slidesAway { peek.hide() }
        isOpen = false
        isLeaving = true
        if !slidesAway { browser.sidebarSlide.narrowFromLibrary() }
        browser.sidebar.spaceBar.trayButton.state = .off
        browser.updateTray()
        let previous = previousResponder
        previousResponder = nil
        // The page may have taken the keyboard since, and keeps it.
        guard restoringFocus, hadKeyboard else { return }
        if let view = previous as? NSView, view.window === window, !view.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(view)
        } else {
            browser.focusShownPage()
        }
    }

    /// Takes the closed Library's view away and gives the sidebar back its tabs and its width.
    func finishLeaving() {
        guard isLeaving else { return }
        isLeaving = false
        browser.sidebar.hideLibrary()
        browser.applySidebarWidth()
        browser.updateWindowMinimumSize()
    }

    /// The Library is drawn as the sidebar it stands in: the same wash and tint over the same glass.
    private func applySurface() {
        let sidebar = browser.sidebar
        view.lightWash.tint = sidebar.lightWash.tint
        view.background.tint = sidebar.background.tint
        view.chrome = sidebar.chrome
        view.accent = sidebar.accent
    }

    /// The sidebar worked out its colors again (Light and Dark, the space's look, Reduce Transparency): the open
    /// Library follows, keeping its tiles, selection and scroll position.
    func sidebarChromeChanged() {
        guard isOpen else { return }
        applySurface()
        for case let header as DayHeadingView in view.grid.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader) {
            header.apply(view.chrome)
        }
        restyleDownloads()
        view.archive.restyle()
        reload()
    }

    /// The profile's downloads and captures of this session and the screenshots macOS saved, newest first.
    static func items(for browser: BrowserWindowController) -> [ShelfItem] {
        let profile = browser.profileID
        let downloads = browser.application.downloads.items(for: profile).map(ShelfItem.download)
        let captures = browser.application.captures.filter { $0.profileID == profile }.map(ShelfItem.capture)
        let screenshots = browser.application.screenshots.map(ShelfItem.screenshot)
        return (downloads + captures + screenshots).sorted { $0.date > $1.date }
    }

    @objc nonisolated private func calendarDayChanged() {
        Task { @MainActor [weak self] in self?.reload() }
    }

    /// `items`, newest first, under their days' headings (`dayHeading`), in order.
    nonisolated static func byDay<Item>(_ items: [Item], date: (Item) -> Date, calendar: Calendar,
                                        now: Date) -> [(title: String, items: [Item])] {
        let today = calendar.startOfDay(for: now)
        var days: [(title: String, items: [Item])] = []
        // Newest first, so an item belongs to the current day until one is older than that day's start; the
        // calendar is asked once per day rather than once per item.
        var dayStart = Date.distantFuture
        for item in items {
            let date = date(item)
            if date < dayStart {
                dayStart = calendar.startOfDay(for: date)
                days.append((dayHeading(dayStart, calendar: calendar, today: today), []))
            }
            days[days.count - 1].items.append(item)
        }
        return days
    }

    /// The day heading for `date`: Today, Yesterday or the date written out.
    nonisolated static func dayHeading(_ day: Date, calendar: Calendar, today: Date) -> String {
        // Yesterday counts from `today`, not the clock, so a list drawn for another day heads its days alike.
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        // `day` starts a day of `calendar`; written in any other time zone it could name the day before or after.
        return day.formatted(Date.FormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone))
    }

    func reload() {
        let panelReload = FlowTrace.begin("DownloadsPanelReload")
        defer { FlowTrace.end(panelReload) }
        guard isOpen else { return }
        reloadCount += 1
        // Archived Tabs leaves the files as they were: they are hidden, and listed again when they show.
        guard section.isFiles else {
            reloadArchive()
            view.show(section, isEmpty: false)
            return
        }
        let selected = selectedItem?.id
        let all = Self.items(for: browser).filter { $0.belongs(in: section) }
        known = Set(all.map(\.id))
        let query = view.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendar = Calendar.autoupdatingCurrent, now = Date(), today = calendar.startOfDay(for: now)
        let since: Date? = switch view.dateFilter.indexOfSelectedItem {
        case 1: today
        case 2: calendar.date(byAdding: .day, value: -6, to: today)
        default: nil
        }
        let shown = all.filter { item in
            (query.isEmpty || item.name.localizedStandardContains(query)) && (since.map { item.date >= $0 } ?? true)
        }
        sections = Self.byDay(shown, date: { $0.date }, calendar: calendar, now: now)
        if section == .downloads {
            // What is still downloading comes first in its day.
            sections = sections.map { ($0.title, $0.items.filter(\.isInProgress) + $0.items.filter { !$0.isInProgress }) }
        }
        items = sections.flatMap(\.items)
        if section == .media { reloadGrid() } else { reloadDownloads() }
        view.show(section, isEmpty: items.isEmpty)
        view.captureButton.isEnabled = browser.canCapturePage
        if let selected, let path = indexPath(of: selected) {
            if selectedItem?.id != selected { reselect(path) }
        } else {
            reselect(items.isEmpty || !listHasKeyboard ? nil : IndexPath(item: 0, section: 0))
        }
    }

    private var listHasKeyboard: Bool {
        let responder = view.window?.firstResponder
        return responder === view.grid || responder === view.downloads
    }

    /// Chooses the file at `path`, or none, leaving the scroll position alone.
    private func reselect(_ path: IndexPath?) {
        if section == .media {
            view.grid.selectionIndexPaths = path.map { [$0] } ?? []
        } else {
            let row = path.flatMap(item(at:)).flatMap { downloadRow(of: $0.id) }
            view.downloads.selectRowIndexes(row.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
        }
    }

    /// The same files under the same headings restate the tiles in view, keeping them, their pictures and the scroll
    /// position; anything else lays the grid out again.
    private func reloadGrid() {
        let shape = sections.map { ($0.title, $0.items.map(\.id)) }
        defer { gridShape = shape }
        guard shape.elementsEqual(gridShape, by: { $0.0 == $1.0 && $0.1 == $1.1 }) else { return view.grid.reloadData() }
        for path in view.grid.indexPathsForVisibleItems() {
            guard let shown = self.item(at: path) else { continue }
            (view.grid.item(at: path) as? LibraryTile)?.configure(shown, owner: self)
        }
    }

    func indexPath(of id: UUID) -> IndexPath? {
        for (section, group) in sections.enumerated() {
            if let item = group.items.firstIndex(where: { $0.id == id }) { return IndexPath(item: item, section: section) }
        }
        return nil
    }

    func item(at path: IndexPath) -> ShelfItem? {
        guard sections.indices.contains(path.section), sections[path.section].items.indices.contains(path.item) else { return nil }
        return sections[path.section].items[path.item]
    }

    /// One download changed: a progress tick restates its tile or row in place, or changes nothing for one not shown;
    /// anything else lists the files again.
    func refresh(_ download: DownloadCenter.Item) {
        guard isOpen, section.isFiles else { return }
        guard download.state == .inProgress else { return reload() }
        let item = ShelfItem.download(download)
        guard let path = indexPath(of: download.id) else {
            if item.belongs(in: section), !known.contains(download.id) { reload() }
            return
        }
        sections[path.section].items[path.item] = item
        if section == .media {
            (view.grid.item(at: path) as? LibraryTile)?.configure(item, owner: self)
        } else {
            refreshDownloadRow(item)
        }
    }

    /// The chosen file of the shown section.
    var selectedItem: ShelfItem? {
        switch section {
        case .media: view.grid.selectionIndexPaths.first.flatMap(item(at:))
        case .downloads: downloadItem(at: view.downloads.selectedRow)
        case .archived: nil
        }
    }

    // MARK: Acting

    func openSelected() { selectedItem.map(Self.open) }

    /// Opens the file with its default app, as Finder would; only a file that is still there.
    static func open(_ item: ShelfItem) {
        guard item.fileExists, let file = item.file else { return }
        if let override = openOverride { override(file) } else { NSWorkspace.shared.open(file) }
    }

    static func reveal(_ item: ShelfItem) {
        guard item.fileExists, let file = item.file else { return }
        if let override = revealOverride { override(file) } else { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    static func cancel(_ item: ShelfItem, in browser: BrowserWindowController) {
        guard case .download(let download) = item, download.state == .inProgress else { return }
        browser.application.downloads.cancel(download)
    }

    /// A file's menu, the same in the recent list and the Library: Open, Show in Finder, and Cancel Download while it
    /// downloads, each with the key that does it for the chosen file (`performKey`).
    static func menu(for item: ShelfItem, in browser: BrowserWindowController) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, key: String, _ modifiers: NSEvent.ModifierFlags = [], enabled: Bool, _ action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, action: action)
            entry.keyEquivalent = key
            entry.keyEquivalentModifierMask = modifiers
            entry.isEnabled = enabled
            menu.addItem(entry)
        }
        menu.autoenablesItems = false
        add("Open", key: "\r", enabled: item.fileExists) { open(item) }
        add("Show in Finder", key: "\r", .command, enabled: item.fileExists) { reveal(item) }
        if item.isInProgress {
            add("Cancel Download", key: "\u{8}", enabled: true) { [weak browser] in browser.map { cancel(item, in: $0) } }
        }
        return menu
    }

    /// Does what `event` asks of the chosen file: ⌘Return shows it in Finder and Delete cancels its download. False for
    /// any other key.
    static func performKey(_ event: NSEvent, on item: ShelfItem?, in browser: BrowserWindowController) -> Bool {
        guard event.type == .keyDown, let item else { return false }
        switch (event.keyCode, event.modifierFlags.intersection([.command, .shift, .option, .control])) {
        case (36, .command), (76, .command): reveal(item)
        case (51, []), (117, []):
            guard item.isInProgress else { return false }
            cancel(item, in: browser)
        default: return false
        }
        return true
    }

    /// What a drag of a file carries: its URL, for the page, Finder or any app that takes files. Nothing while
    /// there is no file, as for a download under way or a file moved since.
    static func pasteboardWriter(for item: ShelfItem) -> (any NSPasteboardWriting)? {
        guard item.fileExists, let file = item.file else { return nil }
        return file as NSURL
    }

    /// What one tile shows, as `tileStates()` reads it from its view.
    struct TileState: Equatable {
        var id: UUID?
        var name: String
        var status: String
        var progress: Double?
        var cancelHidden: Bool
        var isSelected: Bool
    }

    /// Every tile the grid has made, in the grid's order, for tests.
    func tileStates() -> [TileState] {
        view.grid.layoutSubtreeIfNeeded()
        return view.grid.indexPathsForVisibleItems().sorted().compactMap { path -> TileState? in
            guard let tile = view.grid.item(at: path) as? LibraryTile else { return nil }
            return TileState(id: tile.shelfItem?.id, name: tile.tileView.shownName,
                             status: tile.tileView.shownStatus,
                             progress: tile.tileView.progress.isHidden ? nil : tile.tileView.progress.doubleValue,
                             cancelHidden: tile.tileView.cancelButton.isHidden, isSelected: tile.isSelected)
        }
    }

    /// Short names arrived: tiles in view whose name changed show it; the others are left alone.
    func displayNamesArrived() {
        guard isOpen, section.isFiles else { return }
        let names = browser.context.displayNames
        guard section == .media else { return displayNamesArrivedInDownloads(names) }
        for path in view.grid.indexPathsForVisibleItems() {
            guard let item = item(at: path), let tile = view.grid.item(at: path) as? LibraryTile,
                  let name = item.shortName(from: names, exists: item.fileExists),
                  name != tile.tileView.shownName else { continue }
            tile.configure(item, owner: self)
        }
    }

    /// What the Library lists, for receipts and tests.
    func summary() -> [[String: Any]] {
        items.map { item in
            let exists = item.fileExists
            return ["name": item.name, "status": item.status(exists: exists), "fileExists": exists, "kind": item.kind]
        }
    }
}

extension ShelfController: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    // Two tiles across whatever width the grid has: a scroll bar shown always (a mouse attached, or the
    // setting) takes its width from the grid, and a fixed size would then fit only one tile per row.
    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        let width = collectionView.enclosingScrollView?.contentView.bounds.width ?? collectionView.bounds.width
        return LibraryView.tileSize(forContentWidth: width > 0 ? width : LibraryView.listWidth)
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections.indices.contains(section) ? sections[section].items.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: LibraryTile.reuseID, for: indexPath)
        if let tile = tile as? LibraryTile, let item = item(at: indexPath) { tile.configure(item, owner: self) }
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: DayHeadingView.reuseID, for: indexPath)
        if let header = view as? DayHeadingView, sections.indices.contains(indexPath.section) {
            header.show(sections[indexPath.section].title, chrome: self.view.chrome)
        }
        return view
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.contains { item(at: $0)?.fileExists == true }
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        item(at: indexPath).flatMap(Self.pasteboardWriter)
    }
}

/// The Library's view, in the sidebar's place: the rail, then the chosen section's search over its list, with Capture
/// Page at Media's foot. Its sizes are Arc's.
@MainActor
final class LibraryView: NSView, NSSearchFieldDelegate {
    static let width: CGFloat = 417
    /// The list beside the rail; the rest of the width is the page card's gap.
    static let listWidth: CGFloat = 304
    /// How far the search and the rows' plates sit in from the list's sides, and the headings and tiles.
    static let fieldInset: CGFloat = 8, contentInset: CGFloat = 12
    static let tileGap: CGFloat = 16, tileLineGap: CGFloat = 8
    static let searchTop: CGFloat = 10

    /// The sidebar's own fills, over the glass of the column or the floating panel the Library stands in.
    let lightWash = TintedView()
    let background = TintedView()
    let rail = LibraryRail()
    let archive = ArchivedTabsView()
    let search = ShelfSearchField()
    let dateFilter = ShelfDateFilterButton()
    let grid = ShelfGridView()
    let scroll = ShelfGridScrollView()
    let downloads = ShelfTableView()
    let downloadsScroll = NSScrollView()
    let captureButton = ShelfFooterButton(title: "Capture Page", symbol: "camera", label: "Capture Page", id: "shelf.capture")
    /// The sidebar's messages while the Library stands in its place.
    let noticeView = NoticeView(overPage: true)
    private let emptyState = EmptyStateView()
    var chrome: SidebarChrome? {
        didSet {
            guard chrome != oldValue else { return }
            rail.chrome = chrome
            archive.chrome = chrome
            needsDisplay = true
        }
    }
    var accent = NSColor.controlAccentColor {
        didSet {
            grid.accent = accent
            rail.accent = accent
            archive.accent = accent
            dateFilter.accent = accent
        }
    }
    /// How much of the top full screen's title bar lies over: the search and its list start below it.
    var coveredTop: CGFloat = 0 {
        didSet { searchTopPin.constant = coveredTop + Self.searchTop }
    }
    private var searchTopPin: NSLayoutConstraint!
    var onDismiss: (() -> Void)?
    var onFilterChanged: (() -> Void)?
    /// Down or Return in the search: the keyboard goes to the list.
    var onEnterList: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 800))
        identifier = NSUserInterfaceItemIdentifier("shelf")
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Library")

        search.setAccessibilityLabel("Search")
        search.delegate = self
        dateFilter.addItems(withTitles: ["All Dates", "Today", "Last 7 Days"])
        dateFilter.setAccessibilityLabel("Filter by date")
        dateFilter.toolTip = "Filter by date"
        dateFilter.target = self
        dateFilter.action = #selector(filterChanged)
        dateFilter.setContentHuggingPriority(.required, for: .horizontal)
        dateFilter.setContentCompressionResistancePriority(.required, for: .horizontal)
        captureButton.toolTip = "Capture Page  ⇧⌘2"
        rail.onDismiss = { [weak self] in self?.onDismiss?() }

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = Self.tileGap
        layout.minimumLineSpacing = Self.tileLineGap
        layout.sectionInset = NSEdgeInsets(top: 2, left: Self.contentInset, bottom: 10, right: Self.contentInset)
        layout.headerReferenceSize = NSSize(width: 0, height: DayHeadingView.height)
        layout.itemSize = Self.tileSize(forContentWidth: Self.listWidth)
        grid.collectionViewLayout = layout
        grid.register(LibraryTile.self, forItemWithIdentifier: LibraryTile.reuseID)
        grid.register(DayHeadingView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                      withIdentifier: DayHeadingView.reuseID)
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.backgroundColors = [.clear]
        grid.identifier = NSUserInterfaceItemIdentifier("shelf.list")
        grid.setAccessibilityLabel("Media")
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask(.copy, forLocal: true)
        grid.onDismiss = { [weak self] in self?.onDismiss?() }
        downloads.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shelf.downloads.column")))
        downloads.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        downloads.headerView = nil
        downloads.style = .plain
        downloads.backgroundColor = .clear
        downloads.intercellSpacing = .zero
        downloads.focusRingType = .none
        downloads.identifier = NSUserInterfaceItemIdentifier("shelf.downloads")
        downloads.setAccessibilityLabel("Downloads")
        downloads.setDraggingSourceOperationMask(.copy, forLocal: false)
        downloads.setDraggingSourceOperationMask(.copy, forLocal: true)
        downloads.onDismiss = { [weak self] in self?.onDismiss?() }
        for (scroll, list) in [(scroll, grid), (downloadsScroll, downloads)] as [(NSScrollView, NSView)] {
            scroll.documentView = list
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.automaticallyAdjustsContentInsets = false
        }

        for fill in [lightWash, background] { fill.wantsLayer = true }
        for view in [lightWash, background, rail, search, dateFilter, scroll, downloadsScroll, emptyState, archive, captureButton,
                     noticeView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The Library joins the window only while open, so the window's computed loop never includes it: link it here.
        // Only one section's views show, and Tab passes over the hidden ones.
        let loop: [NSView] = rail.buttons + [search, dateFilter, grid, downloads, archive.search, archive.table, captureButton,
                                             rail.backButton]
        for (view, next) in zip(loop, loop.dropFirst() + [loop[0]]) { view.nextKeyView = next }

        let list = NSLayoutGuide()
        addLayoutGuide(list)
        let searchPin = search.topAnchor.constraint(equalTo: list.topAnchor, constant: Self.searchTop)
        searchTopPin = searchPin
        var constraints = [
            rail.topAnchor.constraint(equalTo: topAnchor), rail.bottomAnchor.constraint(equalTo: bottomAnchor),
            rail.leadingAnchor.constraint(equalTo: leadingAnchor), rail.widthAnchor.constraint(equalToConstant: LibraryRail.width),
            list.topAnchor.constraint(equalTo: topAnchor), list.bottomAnchor.constraint(equalTo: bottomAnchor),
            list.leadingAnchor.constraint(equalTo: rail.trailingAnchor), list.widthAnchor.constraint(equalToConstant: Self.listWidth),

            searchPin,
            search.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: Self.fieldInset),
            search.heightAnchor.constraint(equalToConstant: ShelfSearchField.height),
            dateFilter.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 4),
            dateFilter.topAnchor.constraint(equalTo: search.topAnchor),
            dateFilter.heightAnchor.constraint(equalTo: search.heightAnchor),
            dateFilter.trailingAnchor.constraint(equalTo: list.trailingAnchor, constant: -Self.fieldInset),

            scroll.bottomAnchor.constraint(equalTo: captureButton.topAnchor, constant: -8),
            downloadsScroll.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            emptyState.centerYAnchor.constraint(equalTo: list.centerYAnchor),
            emptyState.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: 24),
            emptyState.trailingAnchor.constraint(equalTo: list.trailingAnchor, constant: -24),

            archive.topAnchor.constraint(equalTo: search.topAnchor),
            archive.leadingAnchor.constraint(equalTo: list.leadingAnchor), archive.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            archive.bottomAnchor.constraint(equalTo: list.bottomAnchor),

            captureButton.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: Self.fieldInset),
            captureButton.trailingAnchor.constraint(equalTo: list.trailingAnchor, constant: -Self.fieldInset),
            captureButton.centerYAnchor.constraint(equalTo: rail.backButton.centerYAnchor),
            noticeView.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: Self.fieldInset),
            noticeView.trailingAnchor.constraint(equalTo: list.trailingAnchor, constant: -Self.fieldInset),
            noticeView.bottomAnchor.constraint(equalTo: captureButton.topAnchor, constant: -8),
        ]
        for fill in [lightWash, background] {
            constraints += [
                fill.topAnchor.constraint(equalTo: topAnchor), fill.bottomAnchor.constraint(equalTo: bottomAnchor),
                fill.leadingAnchor.constraint(equalTo: leadingAnchor), fill.trailingAnchor.constraint(equalTo: trailingAnchor),
            ]
        }
        for scroll in [scroll, downloadsScroll] {
            constraints += [
                scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
                scroll.leadingAnchor.constraint(equalTo: list.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        show(.media, isEmpty: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Two square tiles side by side across the content.
    static func tileSize(forContentWidth content: CGFloat) -> NSSize {
        let side = ((content - 2 * contentInset - tileGap) / 2).rounded(.down)
        return NSSize(width: side, height: side)
    }

    @objc private func filterChanged() {
        dateFilter.choiceChanged()
        onFilterChanged?()
    }
    func controlTextDidChange(_ obj: Notification) { onFilterChanged?() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): onDismiss?()
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)): onEnterList?()
        default: return false
        }
        return true
    }

    /// Shows the chosen section and, for files, the empty list's words.
    func show(_ section: LibrarySection, isEmpty: Bool) {
        rail.show(section)
        for view in [search, dateFilter] as [NSView] { view.isHidden = !section.isFiles }
        for view in [scroll, captureButton] as [NSView] { view.isHidden = section != .media }
        downloadsScroll.isHidden = section != .downloads
        archive.isHidden = section.isFiles
        needsDisplay = true
        guard section.isFiles else {
            emptyState.isHidden = true
            return
        }
        search.placeholder = section.searchPrompt
        search.setAccessibilityLabel(section.searchPrompt)
        dateFilter.choiceChanged()
        let filtering = !search.stringValue.isEmpty || dateFilter.isFiltering
        let (headline, hint) = switch (filtering, section) {
        case (true, _): ("No matching files", "Try another name or date.")
        case (false, .media): ("No media this session", "Screenshots, page captures and downloaded pictures show up here.")
        case (false, _): ("No downloads this session", "Files you download show up here.")
        }
        emptyState.show(glyph: filtering ? "magnifyingglass" : section.symbol, headline: headline, hint: hint)
        emptyState.isHidden = !isEmpty
    }

    /// The empty list's headline and hint, or nil while it has files.
    var emptyText: String? { emptyState.shownHeadline }
    var emptyHint: String? { emptyState.shownHint }

    override func updateLayer() { emptyState.apply(chrome ?? SidebarChrome.make(appearance: effectiveAppearance)) }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // Clicks between the lists' rows stay here rather than reaching what the Library stands over.
    override func mouseDown(with event: NSEvent) {}

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    /// Whether the keyboard is on something in the Library, a search being typed in included.
    var hasKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

    // Command-F searches the Library while it has the keyboard, ahead of the menu's Find in page, which the page beside
    // the Library keeps.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if hasKeyboard, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            return window?.makeFirstResponder(archive.isHidden ? search : archive.search) ?? false
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// What the sidebar's own surface is drawn with, for the recent files that sit on it: the system sidebar material
/// under the space's tint, or the solid estimate of both when the sidebar is drawn solid. Its top `topFade` points
/// fade in from clear, so the tabs it covers fade out under it instead of being cut by its edge.
@MainActor
final class SidebarSurfaceView: NSView {
    private let material = NSVisualEffectView()
    private let wash = FadingWash()
    private(set) var isSolid = false
    var topFade: CGFloat = 0 {
        didSet {
            guard topFade != oldValue else { return }
            wash.topFade = topFade
            material.maskImage = topFade > 0 ? Self.fadeMask(topFade) : nil
        }
    }

    /// A mask for the material: clear at the top, opaque `fade` points down and below. Its middle row stretches to the
    /// surface's height. The material is masked with its own `maskImage`: a mask on a layer above a behind-window
    /// material can lose its blur.
    private static func fadeMask(_ fade: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 1, height: fade + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: 1, height: 1).fill()
            NSGradient(starting: .black, ending: .clear)?.draw(in: NSRect(x: 0, y: 1, width: 1, height: fade), angle: 90)
            return true
        }
        image.capInsets = NSEdgeInsets(top: fade, left: 0, bottom: 0, right: 0)
        image.resizingMode = .stretch
        return image
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        material.material = .sidebar
        material.blendingMode = .behindWindow
        material.state = .followsWindowActiveState
        wash.wantsLayer = true
        for view in [material, wash] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(tint: NSColor, solid: Bool, chrome: SidebarChrome) {
        isSolid = solid
        material.isHidden = solid
        wash.tint = solid ? chrome.background : tint
    }

    /// The color drawn on top, for tests: the tint over the material, or the solid estimate.
    var washColor: NSColor { wash.tint }

    /// The tint, its top `topFade` points fading in from clear.
    private final class FadingWash: NSView {
        var tint: NSColor = .clear { didSet { needsDisplay = true } }
        var topFade: CGFloat = 0 { didSet { needsDisplay = true } }

        override func draw(_ dirtyRect: NSRect) {
            let fade = min(topFade, bounds.height)
            let solid = NSRect(x: 0, y: isFlipped ? fade : 0, width: bounds.width, height: bounds.height - fade)
            tint.setFill()
            solid.fill(using: .sourceOver)
            guard fade > 0 else { return }
            let top = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - fade, width: bounds.width, height: fade)
            NSGradient(starting: tint, ending: tint.withAlphaComponent(0))?.draw(in: top, angle: isFlipped ? -90 : 90)
        }
    }

    /// The surface and its material take no clicks themselves; the view that holds the surface answers for them.
    /// Views placed on the surface, such as the recent files' rows, take their own clicks and drags.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self, !hit.isDescendant(of: material), !hit.isDescendant(of: wash) else {
            return nil
        }
        return hit
    }
}

/// The grid's scroll view. A scroll bar that comes or goes changes the grid's width without the flow layout
/// asking for new tile sizes, so the grid is laid out again here whenever that width changes.
final class ShelfGridScrollView: NSScrollView {
    private var laidOutWidth: CGFloat = -1

    override func tile() {
        super.tile()
        let width = contentView.bounds.width
        guard width != laidOutWidth else { return }
        laidOutWidth = width
        (documentView as? NSCollectionView)?.collectionViewLayout?.invalidateLayout()
    }
}

/// Media's grid. Return opens the chosen file, ⌘Return shows it in Finder, Delete cancels its download, Escape returns to
/// the tabs, a double-click opens the file under the pointer, and the secondary click offers the file's menu.
@MainActor
final class ShelfGridView: NSCollectionView {
    weak var owner: ShelfController?
    var onOpen: (() -> Void)?
    var onDismiss: (() -> Void)?
    var accent = NSColor.controlAccentColor
    /// How many times the grid laid every tile out again, for tests and benchmarks.
    private(set) var reloadDataCount = 0

    override func reloadData() {
        reloadDataCount += 1
        super.reloadData()
    }

    override func keyDown(with event: NSEvent) {
        if let owner, ShelfController.performKey(event, on: owner.selectedItem, in: owner.browser) { return }
        switch event.keyCode {
        case 36, 76: onOpen?()
        case 53: onDismiss?()
        default: super.keyDown(with: event)
        }
    }

    // A key with Command is offered here, to every view in the window, before it reaches the one with the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let owner, window?.firstResponder === self,
           ShelfController.performKey(event, on: owner.selectedItem, in: owner.browser) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
              let item = owner?.item(at: path) else { return }
        ShelfController.open(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
              let owner, let item = owner.item(at: path) else { return nil }
        selectionIndexPaths = [path]
        return ShelfController.menu(for: item, in: owner.browser)
    }

    /// Selection draws as the focused ring only while the grid has the keyboard.
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        visibleItems().forEach { ($0 as? LibraryTile)?.restate() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        visibleItems().forEach { ($0 as? LibraryTile)?.restate() }
        return resigned
    }
}

/// One file in the Library's grid.
@MainActor
final class LibraryTile: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("LibraryTile")
    let tileView = LibraryTileView()
    private(set) var shelfItem: ShelfItem?
    private weak var owner: ShelfController?

    override func loadView() { view = tileView }

    func configure(_ item: ShelfItem, owner: ShelfController) {
        self.owner = owner
        shelfItem = item
        tileView.owner = owner
        tileView.configure(item)
        restate()
    }

    func restate() {
        let focused = owner.map { $0.view.window?.firstResponder === $0.view.grid } ?? false
        tileView.setState(selected: isSelected, focused: focused, accent: owner?.view.grid.accent ?? .controlAccentColor,
                          chrome: owner?.view.chrome)
    }

    override var isSelected: Bool { didSet { restate() } }

    override func prepareForReuse() {
        super.prepareForReuse()
        tileView.clear()
    }
}

/// A tile's view: the file's whole picture in a white frame on a faint square plate, or its type's icon until there is
/// one; while it downloads, a progress bar along the foot and a Cancel button at the corner. Its name and age are its
/// tooltip and what VoiceOver reads.
@MainActor
final class LibraryTileView: NSView {
    static let corner: CGFloat = 14
    /// How far the framed picture stays from the tile's sides, and the frame's width.
    static let pictureInset: CGFloat = 9
    nonisolated static let frameWidth: CGFloat = 4
    let plate = ShelfIconTile(corner: LibraryTileView.corner)
    let image = NSImageView()
    let progress = ShelfProgressBar()
    let cancelButton = ShelfRowButton(symbol: "xmark", label: "Cancel Download", id: "shelf.cancel", glyphSize: 9)
    weak var owner: ShelfController?
    private(set) var item: ShelfItem?
    /// The short name, or the file name while it is worked out, and the age or state.
    private(set) var shownName = ""
    private(set) var shownStatus = ""
    /// The item and phase the picture was drawn for.
    private var pictureKey: RowKey?
    private var thumbnailRequest: QLThumbnailGenerator.Request?
    private(set) var isSelected = false
    private var isFocused = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var accent = NSColor.controlAccentColor
    /// Whether it shows the file itself rather than its type's icon.
    private(set) var showsPicture = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        wantsLayer = true
        image.imageScaling = .scaleProportionallyDown
        image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        progress.isHidden = true
        cancelButton.isHidden = true
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        for view in [plate, image, progress] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        for view in [plate, image, progress, cancelButton] { addSubview(view) }
        let inset = Self.pictureInset
        NSLayoutConstraint.activate([
            plate.topAnchor.constraint(equalTo: topAnchor), plate.bottomAnchor.constraint(equalTo: bottomAnchor),
            plate.leadingAnchor.constraint(equalTo: leadingAnchor), plate.trailingAnchor.constraint(equalTo: trailingAnchor),
            image.topAnchor.constraint(equalTo: topAnchor, constant: inset), image.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            image.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            progress.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            progress.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            progress.heightAnchor.constraint(equalToConstant: ShelfProgressBar.height),
            cancelButton.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func clear() {
        if let request = thumbnailRequest { QLThumbnailGenerator.shared.cancel(request) }
        thumbnailRequest = nil
        pictureKey = nil
        image.image = nil
        showsPicture = false
        hovering = false
    }

    func setState(selected: Bool, focused: Bool, accent: NSColor, chrome: SidebarChrome?) {
        isSelected = selected
        isFocused = focused
        self.accent = accent
        progress.accent = accent
        cancelButton.contentTintColor = chrome?.secondary ?? .secondaryLabelColor
        needsDisplay = true
    }

    func configure(_ item: ShelfItem) {
        let changed = pictureKey != item.rowKey
        self.item = item
        let exists = item.fileExists
        shownName = owner.flatMap { item.shortName(from: $0.browser.context.displayNames, exists: exists) } ?? item.name
        shownStatus = item.status(exists: exists)
        if case .download(let download) = item, download.state == .inProgress {
            progress.isHidden = false
            progress.doubleValue = download.progress
        } else {
            progress.isHidden = true
        }
        cancelButton.isHidden = !item.isInProgress
        // The file's own name, which search matches, whatever short name VoiceOver reads.
        toolTip = "\(item.name)\n\(shownStatus)"
        if changed || image.image == nil {
            pictureKey = item.rowKey
            showPicture(for: item, exists: exists)
        }
    }

    // Worked out when VoiceOver asks rather than on every configure: the file's size and kind are read from disk.
    override func accessibilityLabel() -> String? {
        guard let item else { return nil }
        return ([shownName, item.kind, item.site, item.status(exists: item.fileExists)].compactMap { $0 } + item.fileFacts()).joined(separator: ", ")
    }

    /// The file type's icon at once, then the picture Quick Look makes of the file, whole.
    private func showPicture(for item: ShelfItem, exists: Bool) {
        if let request = thumbnailRequest { QLThumbnailGenerator.shared.cancel(request) }
        thumbnailRequest = nil
        showsPicture = false
        let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        func icon(_ image: NSImage) -> NSImage {
            let icon = image.copy() as! NSImage
            icon.size = NSSize(width: 64, height: 64)
            return icon
        }
        guard exists, let file = item.file else {
            image.image = icon(NSWorkspace.shared.icon(for: type))
            return
        }
        image.image = icon(NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)))
        let scale = window?.backingScaleFactor ?? 2
        let side = LibraryView.tileSize(forContentWidth: LibraryView.listWidth).width - 2 * Self.pictureInset
        let id = item.id
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: side - 2 * Self.frameWidth, height: side - 2 * Self.frameWidth),
                                                   scale: scale, representationTypes: .thumbnail)
        thumbnailRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let picture = representation?.cgImage else { return }
            let framed = Self.framed(picture, scale: scale)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.item?.id == id else { return }
                    self.showsPicture = true
                    self.image.image = framed
                }
            }
        }
    }

    /// `picture` at its own size inside a white frame with a hairline around it, which keeps a white picture apart from
    /// a light sidebar.
    nonisolated static func framed(_ picture: CGImage, scale: CGFloat) -> NSImage {
        let size = NSSize(width: CGFloat(picture.width) / scale + 2 * frameWidth, height: CGFloat(picture.height) / scale + 2 * frameWidth)
        return NSImage(size: size, flipped: false) { rect in
            let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            edge.fill()
            NSImage(cgImage: picture, size: rect.insetBy(dx: frameWidth, dy: frameWidth).size).draw(in: rect.insetBy(dx: frameWidth, dy: frameWidth))
            NSColor.black.withAlphaComponent(0.12).setStroke()
            edge.lineWidth = 0.5
            edge.stroke()
            return true
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override var wantsUpdateLayer: Bool { false }

    /// The chosen tile is ringed in the space's accent, thicker while the grid has the keyboard; a pointed-at tile
    /// takes the hover fill.
    override func draw(_ dirtyRect: NSRect) {
        if hovering, !isSelected {
            Theme.hoverFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner).fill()
        }
        if isSelected {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: -1.5, dy: -1.5), xRadius: Self.corner + 1.5, yRadius: Self.corner + 1.5)
            ring.lineWidth = isFocused ? 3 : 2
            (isFocused ? accent : accent.withAlphaComponent(0.6)).setStroke()
            ring.stroke()
        }
    }

    @objc private func cancel() {
        guard let item, let owner else { return }
        ShelfController.cancel(item, in: owner.browser)
    }

    // The tile's own drawing reaches outside it for the selection ring.
    override var clipsToBounds: Bool { get { false } set {} }
}
