// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import LoonRuntime
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// The window's sidebar Library: the sidebar widened to 420 pt over the page, with a switch at its top between
/// Files and Archived tabs. Files lists this session's downloads and page captures of the window's profile and the
/// screenshots macOS saved, all together in one grid of pictures grouped by day, newest first, under Search files
/// and the date filter, with Capture Page… at the foot; Archived tabs is `ArchivedTabsView`, the profile's archived
/// tabs. Back sits at the foot of both. It opens on Files from the strip's File Library button, View > Show File
/// Library (⇧⌘J) or the launcher's File Library, and on Archived tabs from History > Show Library (⇧⌘L) or the
/// launcher's Library; Escape, Back or a click outside it returns to the tabs. The page under it is never resized: the Library is a
/// window overlay, not a change of the split view's divider.
@MainActor
final class ShelfController: NSObject {
    unowned let browser: BrowserWindowController
    let overlay = ShelfOverlayView()
    /// Every item shown, in the grid's order (section by section).
    private(set) var items: [ShelfItem] = []
    /// The grid's day groups, newest first.
    private(set) var sections: [(title: String, items: [ShelfItem])] = []
    /// Every file at the last reload, shown or not: a progress tick of one the search or date filter hides changes
    /// nothing on screen.
    private var known: Set<UUID> = []
    /// How many times the files were listed again, for tests.
    private(set) var reloadCount = 0
    /// The half the switch shows.
    private(set) var category: ShelfCategory = .files
    private weak var previousResponder: NSResponder?
    /// Replaces opening a file and showing it in Finder in tests, which must not bring other apps forward.
    static var openOverride: ((URL) -> Void)?
    static var revealOverride: ((URL) -> Void)?
    /// Stands in for the system's Reduce Motion setting in tests, which must not depend on the Mac's own setting.
    static var reduceMotionOverride: Bool?

    static var reduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        overlay.grid.dataSource = self
        overlay.grid.delegate = self
        overlay.grid.owner = self
        overlay.onDismiss = { [weak self] in self?.close(restoringFocus: true) }
        overlay.onFilterChanged = { [weak self] in self?.reload() }
        overlay.grid.onOpen = { [weak self] in self?.openSelected() }
        NotificationCenter.default.addObserver(self, selector: #selector(calendarDayChanged), name: .NSCalendarDayChanged, object: nil)
        overlay.captureButton.target = browser
        overlay.captureButton.action = #selector(BrowserWindowController.capturePage(_:))
        overlay.librarySwitch.onChoose = { [weak self] in self?.choose($0) }
        overlay.archive.icons = browser.context.favoriteIcons
        overlay.archive.onRestore = { [weak self] in self?.restore($0) }
        overlay.archive.onDelete = { [weak self] in self?.delete($0) }
        overlay.archive.onDismiss = { [weak self] in self?.close(restoringFocus: true) }
        overlay.archive.onQueryChanged = { [weak self] in self?.reload() }
    }

    var isOpen: Bool { overlay.superview != nil && !overlay.isHidden }
    /// Whether the files show: open on Files rather than Archived tabs.
    var showsFiles: Bool { isOpen && category.isFiles }

    /// The Library's view while it is open, for snapshots.
    var shownOverlay: NSView? { isOpen ? overlay : nil }

    func toggle() { if isOpen { close(restoringFocus: true) } else { show() } }

    func show(_ start: ShelfCategory = .files) {
        let panelShow = FlowTrace.begin("DownloadsPanelShow")
        defer { FlowTrace.end(panelShow) }
        guard !isOpen, let window = browser.window, let host = window.contentView else { return }
        browser.closeOverlays(except: overlay)
        browser.recentFiles?.hide()
        let responder = window.firstResponder
        previousResponder = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        // A window overlay, not an NSSplitView subview: the system sidebar material sits above split children,
        // and the page keeps its frame while the Library covers it. Closing hides it rather than removing it, so
        // opening again keeps its laid-out tiles instead of solving every constraint afresh, which was most of the
        // opening time; it is added again only when it is not already the frontmost view.
        if overlay.superview !== host || host.subviews.last !== overlay {
            overlay.removeFromSuperview()
            overlay.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(overlay, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: host.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
        }
        overlay.isHidden = false
        browser.sidebar.spaceBar.trayButton.state = .on
        // Files count as seen only when the files show.
        if start.isFiles { browser.markDownloadsSeen() }
        category = start
        overlay.search.stringValue = ""
        overlay.dateFilter.selectItem(at: 0)
        overlay.archive.search.stringValue = ""
        overlay.archive.feedback = nil
        // Each opening starts at the newest archived tab.
        overlay.archive.table.deselectAll(nil)
        applySurface()
        host.layoutSubtreeIfNeeded()
        let startWidth = place()
        reload()
        host.layoutSubtreeIfNeeded()
        if start.isFiles { focusFirstItem() } else { focusArchiveSearch() }
        overlay.animateOpening(from: startWidth, reduceMotion: Self.reduceMotion)
    }

    private func focusFirstItem() {
        browser.window?.makeFirstResponder(overlay.grid)
        guard !items.isEmpty else { return }
        select(IndexPath(item: 0, section: 0))
    }

    func select(_ path: IndexPath) {
        overlay.grid.selectionIndexPaths = [path]
        overlay.grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
    }

    /// The switch chose a half: it shows, and the keyboard leaves the half that hides.
    func choose(_ next: ShelfCategory) {
        guard isOpen, next != category else { return }
        // A field's editor sits inside its field, so a descendant check finds a search being typed in.
        let hiding: [NSView] = next.isFiles ? [overlay.archive]
            : [overlay.search, overlay.dateFilter, overlay.grid, overlay.captureButton]
        if let view = browser.window?.firstResponder as? NSView, hiding.contains(where: { view.isDescendant(of: $0) }) {
            browser.window?.makeFirstResponder(overlay.librarySwitch.button(for: next))
        }
        if next.isFiles { browser.markDownloadsSeen() }
        category = next
        reload()
        if next.isFiles, !items.isEmpty { select(IndexPath(item: 0, section: 0)) }
    }

    func close(restoringFocus: Bool) {
        guard isOpen, let window = browser.window else { return }
        if overlay.search.currentEditor() != nil { window.endEditing(for: overlay.search) }
        if overlay.archive.search.currentEditor() != nil { window.endEditing(for: overlay.archive.search) }
        // A hidden view keeps the keyboard unless told otherwise, so the window takes it before the Library hides.
        if let view = window.firstResponder as? NSView, view.isDescendant(of: overlay) { window.makeFirstResponder(nil) }
        overlay.isHidden = true
        browser.sidebar.spaceBar.trayButton.state = .off
        browser.updateTray()
        let previous = previousResponder
        previousResponder = nil
        guard restoringFocus else { return }
        if let view = previous as? NSView, view.window === window { window.makeFirstResponder(view) } else { browser.focusShownPage() }
    }

    /// Over the sidebar from its leading edge, as tall as the window, 420 pt wide (wider than the sidebar can be)
    /// and never wider than the window. With the sidebar hidden and not peeking it sits at the window's leading edge.
    /// Returns the sidebar's shown width, where the opening starts from.
    @discardableResult
    func place() -> CGFloat {
        guard isOpen else { return 0 }
        // The sidebar's content, which is in the peek while that is out: the Library covers the peek as it covers
        // the docked sidebar.
        let sidebar = browser.sidebar.contentView!
        let shown = (!browser.sidebarItem.isCollapsed || browser.peek.isShown) && sidebar.window != nil && sidebar.bounds.width > 1
        let frame = shown ? sidebar.convert(sidebar.bounds, to: overlay) : .zero
        // The overlay fills its host, which is laid out before the overlay is on its first opening.
        let room = overlay.superview?.bounds.width ?? overlay.bounds.width
        let width = min(ShelfOverlayView.panelWidth, max(room, ShelfOverlayView.buttonsInset * 2))
        overlay.place(leading: shown ? frame.minX : 0, width: width)
        return shown ? frame.width : ShelfOverlayView.buttonsInset
    }

    /// The Library is drawn like the sidebar: the space's tint over the system material, or the solid estimate
    /// of it when transparency is reduced or contrast increased, as the sidebar itself does.
    private func applySurface() {
        let sidebar = browser.sidebar
        overlay.surface.apply(tint: sidebar.background.tint, solid: sidebar.drawsSolidBackground, chrome: sidebar.chrome)
        overlay.chrome = sidebar.chrome
        overlay.grid.accent = sidebar.accent
        overlay.librarySwitch.chrome = sidebar.chrome
        overlay.archive.chrome = sidebar.chrome
        overlay.archive.accent = sidebar.accent
    }

    /// The sidebar worked out its colors again (Light and Dark, the space's look, Reduce Transparency): the open
    /// Library follows, keeping its tiles, selection and scroll position.
    func sidebarChromeChanged() {
        guard isOpen else { return }
        applySurface()
        for case let header as LibrarySectionHeader in overlay.grid.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader) {
            header.label.textColor = overlay.chrome?.secondary ?? .secondaryLabelColor
        }
        overlay.archive.restyle()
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

    /// The day heading for `date`: Today, Yesterday or the date written out.
    nonisolated static func dayHeading(_ day: Date, calendar: Calendar, today: Date) -> String {
        // Yesterday counts from `today`, not the clock, so a list drawn for another day heads its days alike.
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        return day.formatted(date: .long, time: .omitted)
    }

    func reload() {
        let panelReload = FlowTrace.begin("DownloadsPanelReload")
        defer { FlowTrace.end(panelReload) }
        guard isOpen else { return }
        reloadCount += 1
        let archived = ArchivedTabs.count(in: browser.state, profile: browser.profileID)
        // Archived tabs leave the grid as it was: it is hidden, and its files are listed again when it shows.
        guard category.isFiles else {
            reloadArchive()
            overlay.show(category, archivedCount: archived, accent: browser.sidebar.accent, isEmpty: false)
            return
        }
        let selected = selectedItem?.id
        let all = Self.items(for: browser)
        known = Set(all.map(\.id))
        let query = overlay.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendar = Calendar.autoupdatingCurrent, today = calendar.startOfDay(for: Date())
        let since: Date? = switch overlay.dateFilter.indexOfSelectedItem {
        case 1: today
        case 2: calendar.date(byAdding: .day, value: -6, to: today)
        default: nil
        }
        items = all.filter { item in
            (query.isEmpty || item.name.localizedStandardContains(query)) && (since.map { item.date >= $0 } ?? true)
        }
        let shape = sections.map { ($0.title, $0.items.map(\.id)) }
        sections.removeAll(keepingCapacity: true)
        // Newest first, so a file belongs to the current day until one is older than that day's start; the
        // calendar is asked once per day rather than once per file.
        var dayStart = Date.distantFuture
        for item in items {
            if item.date < dayStart {
                dayStart = calendar.startOfDay(for: item.date)
                sections.append((Self.dayHeading(dayStart, calendar: calendar, today: today), []))
            }
            sections[sections.count - 1].items.append(item)
        }
        // The same files under the same headings restate the tiles in view, keeping them, their pictures and the
        // scroll position; anything else lays the grid out again.
        if shape.elementsEqual(sections.map { ($0.title, $0.items.map(\.id)) }, by: { $0.0 == $1.0 && $0.1 == $1.1 }) {
            for path in overlay.grid.indexPathsForVisibleItems() {
                guard let shown = self.item(at: path) else { continue }
                (overlay.grid.item(at: path) as? LibraryTile)?.configure(shown, owner: self)
            }
        } else {
            overlay.grid.reloadData()
        }
        overlay.show(category, archivedCount: archived, accent: browser.sidebar.accent, isEmpty: items.isEmpty)
        overlay.captureButton.isEnabled = browser.canCapturePage
        if let selected, let path = indexPath(of: selected) {
            overlay.grid.selectionIndexPaths = [path]
        } else if !items.isEmpty, overlay.window?.firstResponder === overlay.grid {
            overlay.grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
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

    /// One download changed: a progress tick restates its tile in place, or changes nothing for one not shown;
    /// anything else lists the files again.
    func refresh(_ download: DownloadCenter.Item) {
        guard showsFiles else { return }
        guard download.state == .inProgress else { return reload() }
        guard let path = indexPath(of: download.id) else {
            if !known.contains(download.id) { reload() }
            return
        }
        (overlay.grid.item(at: path) as? LibraryTile)?.configure(.download(download), owner: self)
    }

    var selectedItem: ShelfItem? { overlay.grid.selectionIndexPaths.first.flatMap(item(at:)) }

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

    /// A file's menu, the same in the recent list and the Library: Open, Show in Finder, and Cancel Download
    /// while it downloads.
    static func menu(for item: ShelfItem, in browser: BrowserWindowController) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, enabled: Bool, _ action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, action: action)
            entry.isEnabled = enabled
            menu.addItem(entry)
        }
        menu.autoenablesItems = false
        add("Open", enabled: item.fileExists) { open(item) }
        add("Show in Finder", enabled: item.fileExists) { reveal(item) }
        if item.isInProgress { add("Cancel Download", enabled: true) { [weak browser] in browser.map { cancel(item, in: $0) } } }
        return menu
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
        overlay.grid.layoutSubtreeIfNeeded()
        return overlay.grid.indexPathsForVisibleItems().sorted().compactMap { path -> TileState? in
            guard let tile = overlay.grid.item(at: path) as? LibraryTile else { return nil }
            return TileState(id: tile.shelfItem?.id, name: tile.tileView.nameLabel.stringValue,
                             status: tile.tileView.statusLabel.stringValue,
                             progress: tile.tileView.progress.isHidden ? nil : tile.tileView.progress.doubleValue,
                             cancelHidden: tile.tileView.cancelButton.isHidden, isSelected: tile.isSelected)
        }
    }

    /// Short names arrived: tiles in view whose name changed show it; the others are left alone.
    func displayNamesArrived() {
        guard isOpen else { return }
        let names = browser.context.displayNames
        for path in overlay.grid.indexPathsForVisibleItems() {
            guard let item = item(at: path), let tile = overlay.grid.item(at: path) as? LibraryTile,
                  let name = item.shortName(from: names, exists: item.fileExists),
                  name != tile.tileView.nameLabel.stringValue else { continue }
            tile.configure(item, owner: self)
        }
    }

    /// What the Library lists, for receipts and tests.
    func summary() -> [[String: Any]] {
        items.map { ["name": $0.name, "status": $0.status(), "fileExists": $0.fileExists, "kind": $0.kind] }
    }
}

extension ShelfController: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    // Two tiles across whatever width the grid has: a scroll bar shown always (a mouse attached, or the
    // setting) takes its width from the grid, and a fixed size would then fit only one tile per row.
    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        let width = collectionView.enclosingScrollView?.contentView.bounds.width ?? collectionView.bounds.width
        return ShelfOverlayView.tileSize(forContentWidth: width > 0 ? width : ShelfOverlayView.panelWidth)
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
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: LibrarySectionHeader.reuseID, for: indexPath)
        if let header = view as? LibrarySectionHeader, sections.indices.contains(indexPath.section) {
            header.label.stringValue = sections[indexPath.section].title
            header.label.textColor = overlay.chrome?.secondary ?? .secondaryLabelColor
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

/// The Library's view: a transparent layer over the window that returns to the tabs when clicked outside the
/// panel, and the panel itself, the sidebar widened over the page: the switch at its top, then the files or the
/// archived tabs, then Back (and, for the files, Capture Page…) at its foot.
@MainActor
final class ShelfOverlayView: NSView, NSSearchFieldDelegate {
    static let panelWidth: CGFloat = 420
    /// Room at the top left for the window's buttons, which stay drawn over the Library: the switch starts after it.
    static let buttonsInset: CGFloat = 76
    static let openingAnimationKey = "shelf.opening"

    let panel = NSView()
    let surface = SidebarSurfaceView()
    let librarySwitch = LibrarySwitch()
    let archive = ArchivedTabsView()
    let search = ShelfSearchField()
    let dateFilter = ShelfDateFilterButton()
    let grid = ShelfGridView()
    let scroll = ShelfGridScrollView()
    let backButton = ShelfFooterButton(title: "Back", symbol: "arrow.left", label: "Back to Tabs", id: "shelf.back")
    let captureButton = ShelfFooterButton(title: "Capture Page…", symbol: "camera", label: "Capture Page", id: "shelf.capture")
    private let emptyGlyph = NSImageView()
    private var emptyGlyphName = ""
    private let emptyHeadline = NSTextField(labelWithString: "")
    private let emptyHintLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyState = NSStackView()
    private var leading: NSLayoutConstraint!
    private var width: NSLayoutConstraint!
    var chrome: SidebarChrome? { didSet { if chrome != oldValue { needsDisplay = true } } }
    var onDismiss: (() -> Void)?
    var onFilterChanged: (() -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("shelf")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Library")
        panel.identifier = NSUserInterfaceItemIdentifier("shelf.card")
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.wantsLayer = true
        // Where the Library covers the page, a shadow sets it apart, as the sidebar's own edge would.
        panel.shadow = Theme.cardShadow(alpha: 0.25, blur: 24, y: 0)
        surface.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(surface)

        backButton.target = self
        backButton.action = #selector(dismissLibrary)
        backButton.toolTip = "Back to Tabs  Esc"

        search.placeholder = "Search files"
        search.setAccessibilityLabel("Search files")
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        dateFilter.addItems(withTitles: ["All Dates", "Today", "Last 7 Days"])
        dateFilter.setAccessibilityLabel("Filter by date")
        dateFilter.toolTip = "Filter files by date"
        dateFilter.target = self
        dateFilter.action = #selector(filterChanged)
        dateFilter.setContentHuggingPriority(.required, for: .horizontal)
        dateFilter.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateFilter.translatesAutoresizingMaskIntoConstraints = false
        captureButton.toolTip = "Capture Page  ⇧⌘2"

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = Self.gridGap
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: 2, left: Self.gridInset, bottom: 14, right: Self.gridInset)
        layout.headerReferenceSize = NSSize(width: 0, height: LibrarySectionHeader.height)
        layout.itemSize = Self.tileSize(forContentWidth: Self.panelWidth)
        grid.collectionViewLayout = layout
        grid.register(LibraryTile.self, forItemWithIdentifier: LibraryTile.reuseID)
        grid.register(LibrarySectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                      withIdentifier: LibrarySectionHeader.reuseID)
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.backgroundColors = [.clear]
        grid.identifier = NSUserInterfaceItemIdentifier("shelf.list")
        grid.setAccessibilityLabel("Files")
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask(.copy, forLocal: true)
        grid.onDismiss = { [weak self] in self?.onDismiss?() }
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // The glyph only repeats the headline, so VoiceOver reads the two lines alone.
        emptyGlyph.setAccessibilityElement(false)
        emptyHeadline.font = .systemFont(ofSize: 13, weight: .semibold)
        emptyHeadline.alignment = .center
        emptyHintLabel.font = .systemFont(ofSize: 11.5)
        emptyHintLabel.alignment = .center
        emptyHintLabel.maximumNumberOfLines = 3
        for view in [emptyGlyph, emptyHeadline, emptyHintLabel] { emptyState.addArrangedSubview(view) }
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 3
        emptyState.setCustomSpacing(8, after: emptyGlyph)
        emptyState.translatesAutoresizingMaskIntoConstraints = false

        librarySwitch.translatesAutoresizingMaskIntoConstraints = false
        archive.translatesAutoresizingMaskIntoConstraints = false
        archive.isHidden = true
        addSubview(panel)
        for view in [librarySwitch, search, dateFilter, scroll, emptyState, archive, backButton, captureButton] { panel.addSubview(view) }
        // The overlay joins the window only while open, so the window's computed loop never includes it: link it here.
        // Only one half shows, and Tab passes over the hidden one.
        let loop: [NSView] = librarySwitch.buttons + [search, dateFilter, grid, archive.search, archive.table, backButton, captureButton]
        for (view, next) in zip(loop, loop.dropFirst() + [loop[0]]) { view.nextKeyView = next }

        leading = panel.leadingAnchor.constraint(equalTo: leadingAnchor)
        width = panel.widthAnchor.constraint(equalToConstant: Self.panelWidth)
        // The content keeps the Library's final width while the panel opens, so the grid is laid out once and
        // the opening reveals it rather than reflowing it.
        NSLayoutConstraint.activate([
            leading, width,
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.topAnchor.constraint(equalTo: panel.topAnchor),
            surface.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            surface.bottomAnchor.constraint(equalTo: panel.bottomAnchor),

            librarySwitch.topAnchor.constraint(equalTo: panel.topAnchor, constant: 10),
            librarySwitch.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.buttonsInset + Self.gridInset),
            librarySwitch.trailingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.panelWidth - Self.gridInset),

            search.topAnchor.constraint(equalTo: librarySwitch.bottomAnchor, constant: 10),
            search.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.gridInset),
            search.heightAnchor.constraint(equalToConstant: ShelfSearchField.height),
            dateFilter.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 8),
            dateFilter.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            dateFilter.heightAnchor.constraint(equalTo: search.heightAnchor),
            dateFilter.trailingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.panelWidth - Self.gridInset),

            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scroll.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            scroll.bottomAnchor.constraint(equalTo: captureButton.topAnchor, constant: -8),
            emptyState.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyState.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 24),
            emptyState.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -24),

            archive.topAnchor.constraint(equalTo: librarySwitch.bottomAnchor, constant: 10),
            archive.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            archive.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            archive.bottomAnchor.constraint(equalTo: captureButton.topAnchor, constant: -8),

            backButton.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.gridInset),
            backButton.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -12),
            captureButton.trailingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.panelWidth - Self.gridInset),
            captureButton.bottomAnchor.constraint(equalTo: backButton.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let gridInset: CGFloat = 12
    static let gridGap: CGFloat = 10

    /// Two tiles side by side across the content: a 4:3 picture, then the name and the age.
    static func tileSize(forContentWidth content: CGFloat) -> NSSize {
        let tile = ((content - 2 * gridInset - gridGap) / 2).rounded(.down)
        return NSSize(width: tile, height: (tile * 3 / 4).rounded() + LibraryTileView.captionHeight)
    }

    func place(leading x: CGFloat, width panelWidth: CGFloat) {
        leading.constant = x
        width.constant = panelWidth
    }

    /// Widens the panel from the sidebar's width to its own over 0.2 s, easing out; with Reduce Motion it is
    /// simply there. Only a mask on the drawn layer moves: the panel's frame is final from the first frame, so
    /// clicks and keys reach it while it opens, and returning to the tabs mid-way leaves nothing to undo.
    func animateOpening(from startWidth: CGFloat, reduceMotion: Bool) {
        layoutSubtreeIfNeeded()
        guard let layer = panel.layer else { return }
        layer.mask = nil
        guard !reduceMotion, startWidth < panel.bounds.width - 0.5 else { return }
        let mask = CALayer()
        mask.backgroundColor = NSColor.black.cgColor
        mask.anchorPoint = .zero
        // Wide enough below and beside the panel for its shadow once open.
        let full = NSRect(x: -40, y: -40, width: panel.bounds.width + 80, height: panel.bounds.height + 80)
        mask.frame = full
        let start = NSRect(x: full.minX, y: full.minY, width: startWidth + 40, height: full.height)
        let animation = CABasicAnimation(keyPath: "bounds")
        animation.fromValue = NSValue(rect: NSRect(origin: .zero, size: start.size))
        animation.toValue = NSValue(rect: NSRect(origin: .zero, size: full.size))
        animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer, weak mask] in
            if let layer, layer.mask === mask { layer.mask = nil }
        }
        layer.mask = mask
        mask.add(animation, forKey: Self.openingAnimationKey)
        CATransaction.commit()
    }

    /// The opening's animation while it runs, for tests.
    var openingAnimation: CAAnimation? { panel.layer?.mask?.animation(forKey: Self.openingAnimationKey) }

    @objc private func dismissLibrary() { onDismiss?() }
    @objc private func filterChanged() {
        dateFilter.choiceChanged()
        onFilterChanged?()
    }
    func controlTextDidChange(_ obj: Notification) { onFilterChanged?() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { onDismiss?(); return true }
        if command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(grid)
            if grid.selectionIndexPaths.isEmpty, grid.numberOfSections > 0, grid.numberOfItems(inSection: 0) > 0 {
                grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            }
            return true
        }
        return false
    }

    /// Shows the chosen half, the switch's count of archived tabs and, for the files, the empty grid's words.
    func show(_ category: ShelfCategory, archivedCount: Int, accent: NSColor, isEmpty: Bool) {
        librarySwitch.show(category, archivedCount: archivedCount)
        let files = category.isFiles
        for view in [search, dateFilter, scroll, captureButton] as [NSView] { view.isHidden = !files }
        archive.isHidden = files
        guard files else {
            emptyState.isHidden = true
            needsDisplay = true
            return
        }
        dateFilter.accent = accent
        dateFilter.choiceChanged()
        let filtering = !search.stringValue.isEmpty || dateFilter.indexOfSelectedItem > 0
        let (glyph, headline, hint) = filtering ? ("magnifyingglass", "No matching files", "Try another name or date.")
                                                : ("tray", "No files this session", "Downloads and screenshots show up here.")
        if glyph != emptyGlyphName {
            emptyGlyphName = glyph
            emptyGlyph.image = Theme.symbol(glyph, "", pointSize: 22)
        }
        emptyHeadline.stringValue = headline
        emptyHintLabel.stringValue = hint
        emptyState.isHidden = !isEmpty
        needsDisplay = true
    }

    /// The empty grid's headline and hint, or nil while the grid has tiles.
    var emptyText: String? { emptyState.isHidden ? nil : emptyHeadline.stringValue }
    var emptyHint: String? { emptyState.isHidden ? nil : emptyHintLabel.stringValue }

    override func updateLayer() {
        let chrome = chrome ?? SidebarChrome.make(appearance: effectiveAppearance)
        emptyGlyph.contentTintColor = chrome.secondary
        emptyHeadline.textColor = .labelColor
        emptyHintLabel.textColor = chrome.secondary
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // A click outside the panel lands here, not on what is under it, and returns to the tabs.
    override func mouseDown(with event: NSEvent) {
        if !panel.frame.contains(convert(event.locationInWindow, from: nil)) { onDismiss?() }
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    // Command-F searches the Library while it is open, ahead of the menu's Find in page. Closed, the Library stays
    // in the window hidden, where it passes every key equivalent on.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isHiddenOrHasHiddenAncestor, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            return window?.makeFirstResponder(archive.isHidden ? search : archive.search) ?? false
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The sidebar Library's two halves, as the switch at its top chooses them.
enum ShelfCategory: String {
    case files = "Files"
    case archived = "Archived tabs"

    /// Whether it lists files; Archived tabs lists tabs instead.
    var isFiles: Bool { self == .files }
}

/// The switch at the top of the sidebar Library, beside the window's buttons: Files, and Archived tabs with its
/// count, as two halves of one filled pill, the chosen half on a raised plate. Each half is a button in the
/// Library's Tab loop, so a click, or Space once Tab reaches it, chooses it.
@MainActor
final class LibrarySwitch: NSView {
    static let height: CGFloat = 28
    static let inset: CGFloat = 2

    let files = LibrarySwitchButton(.files)
    let archived = LibrarySwitchButton(.archived)
    var buttons: [LibrarySwitchButton] { [files, archived] }
    var onChoose: ((ShelfCategory) -> Void)?
    var chrome: SidebarChrome? {
        didSet {
            guard chrome != oldValue else { return }
            for button in buttons { button.chrome = chrome }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("shelf.switch")
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Library view")
        for button in buttons {
            button.target = self
            button.action = #selector(chosen(_:))
            addSubview(button)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            files.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            files.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            files.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
            archived.leadingAnchor.constraint(equalTo: files.trailingAnchor),
            archived.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            archived.topAnchor.constraint(equalTo: files.topAnchor),
            archived.bottomAnchor.constraint(equalTo: files.bottomAnchor),
            archived.widthAnchor.constraint(equalTo: files.widthAnchor),
        ])
        show(.files, archivedCount: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func button(for category: ShelfCategory) -> LibrarySwitchButton { category.isFiles ? files : archived }

    var chosen: ShelfCategory { archived.isChosen ? .archived : .files }

    func show(_ category: ShelfCategory, archivedCount: Int) {
        files.isChosen = category == .files
        archived.isChosen = category == .archived
        archived.count = archivedCount
    }

    @objc private func chosen(_ sender: LibrarySwitchButton) { onChoose?(sender.category) }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.controlFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// One half of the Library's switch: its name and, for Archived tabs, the count, on a raised plate while chosen.
@MainActor
final class LibrarySwitchButton: NSButton {
    let category: ShelfCategory
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            needsDisplay = true
            updateAccessibility()
        }
    }
    /// How many archived tabs the profile has; nil for Files, which shows no count.
    var count: Int? {
        didSet {
            guard count != oldValue else { return }
            needsDisplay = true
            updateAccessibility()
        }
    }
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?

    init(_ category: ShelfCategory) {
        self.category = category
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .default
        identifier = NSUserInterfaceItemIdentifier(category.isFiles ? "shelf.switch.files" : "shelf.switch.archived")
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.radioButton)
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // In the Library's Tab loop even with Keyboard Navigation off, as Back and Capture Page are.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    private func updateAccessibility() {
        setAccessibilityLabel(count.map { "\(category.rawValue), \($0)" } ?? category.rawValue)
        setAccessibilityValue(isChosen ? 1 : 0)
    }

    private var plate: NSBezierPath {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isChosen {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.set()
            Theme.focusedHalfFill.setFill()
            plate.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else if hovering || isHighlighted {
            Theme.hoverFill.setFill()
            plate.fill()
        }
        let secondary = chrome?.secondary ?? .secondaryLabelColor
        let text = NSMutableAttributedString(string: category.rawValue, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: isChosen ? .semibold : .medium),
            .foregroundColor: isChosen ? NSColor.labelColor : secondary,
        ])
        if let count {
            text.append(NSAttributedString(string: "  \(count)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: secondary,
            ]))
        }
        let size = text.size()
        text.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { plate.fill() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovering = false
    }
}

/// What the sidebar's own surface is drawn with, for the Library and the recent files that sit on it: the system
/// sidebar material under the space's tint, or the solid estimate of both when the sidebar is drawn solid.
@MainActor
final class SidebarSurfaceView: NSView {
    private let material = NSVisualEffectView()
    private let wash = TintedView()
    private(set) var isSolid = false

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

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

/// The Library's grid. Return opens the chosen file, Escape returns to the tabs, a double-click opens the file
/// under the pointer, and the secondary click offers the file's menu.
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
        switch event.keyCode {
        case 36, 76: onOpen?()
        case 53: onDismiss?()
        default: super.keyDown(with: event)
        }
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

/// A day's heading above its tiles: Today, Yesterday or the date.
@MainActor
final class LibrarySectionHeader: NSView, NSCollectionViewElement {
    static let reuseID = NSUserInterfaceItemIdentifier("LibrarySectionHeader")
    static let height: CGFloat = 26
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShelfOverlayView.gridInset + 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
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
        let focused = owner.map { $0.overlay.window?.firstResponder === $0.overlay.grid } ?? false
        tileView.setState(selected: isSelected, focused: focused, accent: owner?.overlay.grid.accent ?? .controlAccentColor,
                          chrome: owner?.overlay.chrome)
    }

    override var isSelected: Bool { didSet { restate() } }

    override func prepareForReuse() {
        super.prepareForReuse()
        tileView.clear()
    }
}

/// A tile's view: a 4:3 picture of the file (a page capture's top, Quick Look's picture of an image or document,
/// or the file type's large icon), its name, and its age or state; while it downloads, a progress bar along the
/// picture's foot and a Cancel button at its corner.
@MainActor
final class LibraryTileView: NSView {
    static let captionHeight: CGFloat = 38
    let picture = ShelfIconTile()
    let image = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    let progress = ShelfProgressBar()
    let cancelButton = ShelfRowButton(symbol: "xmark", label: "Cancel Download", id: "shelf.cancel", glyphSize: 9)
    weak var owner: ShelfController?
    private(set) var item: ShelfItem?
    /// The item and phase the picture was drawn for.
    private var pictureKey: RowKey?
    private var thumbnailRequest: QLThumbnailGenerator.Request?
    private var imageInset: [NSLayoutConstraint] = []
    private(set) var isSelected = false
    private var isFocused = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var accent = NSColor.controlAccentColor
    /// How the picture fills its box: a file type's icon sits in the middle, a picture fills it.
    private(set) var fillsPicture = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.layer?.cornerRadius = 10
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown
        picture.addSubview(image)
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.isHidden = true
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        for label in [nameLabel, statusLabel] { label.translatesAutoresizingMaskIntoConstraints = false }
        for view in [picture, nameLabel, statusLabel, progress, cancelButton] { addSubview(view) }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: topAnchor),
            picture.leadingAnchor.constraint(equalTo: leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: trailingAnchor),
            picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: 0.75),
            nameLabel.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            statusLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1),
            statusLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            progress.leadingAnchor.constraint(equalTo: picture.leadingAnchor, constant: 10),
            progress.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -10),
            progress.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: -10),
            progress.heightAnchor.constraint(equalToConstant: ShelfProgressBar.height),
            cancelButton.topAnchor.constraint(equalTo: picture.topAnchor, constant: 6),
            cancelButton.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -6),
        ])
        setPictureFill(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A picture fills the box edge to edge; an icon sits in the middle at a little under half the box's height.
    private func setPictureFill(_ fill: Bool) {
        fillsPicture = fill
        NSLayoutConstraint.deactivate(imageInset)
        imageInset = fill ? [
            image.topAnchor.constraint(equalTo: picture.topAnchor), image.bottomAnchor.constraint(equalTo: picture.bottomAnchor),
            image.leadingAnchor.constraint(equalTo: picture.leadingAnchor), image.trailingAnchor.constraint(equalTo: picture.trailingAnchor),
        ] : [
            image.centerXAnchor.constraint(equalTo: picture.centerXAnchor), image.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
            image.heightAnchor.constraint(equalTo: picture.heightAnchor, multiplier: 0.55),
            image.widthAnchor.constraint(equalTo: image.heightAnchor),
        ]
        image.imageScaling = fill ? .scaleAxesIndependently : .scaleProportionallyUpOrDown
        NSLayoutConstraint.activate(imageInset)
    }

    func clear() {
        if let request = thumbnailRequest { QLThumbnailGenerator.shared.cancel(request) }
        thumbnailRequest = nil
        pictureKey = nil
        image.image = nil
        hovering = false
    }

    func setState(selected: Bool, focused: Bool, accent: NSColor, chrome: SidebarChrome?) {
        isSelected = selected
        isFocused = focused
        self.accent = accent
        statusLabel.textColor = statusColor(chrome: chrome)
        needsDisplay = true
    }

    private func statusColor(chrome: SidebarChrome?) -> NSColor {
        if case .download(let download) = item, case .failed = download.state {
            return ShelfRowStyle.ink(over: chrome?.background ?? .windowBackgroundColor, appearance: effectiveAppearance).failure
        }
        return chrome?.secondary ?? .secondaryLabelColor
    }

    func configure(_ item: ShelfItem) {
        let changed = pictureKey != item.rowKey
        self.item = item
        // The short name, or the file name while it is worked out; the file name stays in the tooltip and in search.
        let shown = owner.flatMap { item.shortName(from: $0.browser.context.displayNames, exists: item.fileExists) } ?? item.name
        if nameLabel.stringValue != shown { nameLabel.stringValue = shown }
        let status = item.status()
        statusLabel.stringValue = status
        if case .download(let download) = item, download.state == .inProgress {
            progress.isHidden = false
            progress.doubleValue = download.progress
            progress.accent = accent
        } else {
            progress.isHidden = true
        }
        cancelButton.isHidden = !item.isInProgress
        toolTip = item.fileExists ? "\(item.name)\nDouble-click to open" : item.name
        if changed || image.image == nil {
            pictureKey = item.rowKey
            showPicture(for: item)
        }
    }

    // Worked out when VoiceOver asks rather than on every configure: the file's size and kind are read from disk.
    override func accessibilityLabel() -> String? {
        guard let item else { return nil }
        return ([nameLabel.stringValue, item.kind, item.site, item.status()].compactMap { $0 } + item.fileFacts()).joined(separator: ", ")
    }

    /// The file type's icon at once, then a picture of the file itself: the top of a page capture, or what Quick
    /// Look makes of any other file. Pictures of images and captures fill the box; others sit framed in it.
    private func showPicture(for item: ShelfItem) {
        if let request = thumbnailRequest { QLThumbnailGenerator.shared.cancel(request) }
        thumbnailRequest = nil
        let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        setPictureFill(false)
        image.image = item.fileExists ? NSWorkspace.shared.icon(forFile: item.file!.path(percentEncoded: false))
                                      : NSWorkspace.shared.icon(for: type)
        guard item.fileExists, let file = item.file else { return }
        let scale = window?.backingScaleFactor ?? 2
        let box = ShelfOverlayView.tileSize(forContentWidth: ShelfOverlayView.panelWidth)
        let pixels = CGSize(width: box.width * scale, height: (box.width * 3 / 4) * scale)
        let id = item.id
        if case .capture = item {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let top = Self.pageTop(of: file, pixels: pixels) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.item?.id == id else { return }
                        self.setPictureFill(true)
                        self.image.image = NSImage(cgImage: top, size: NSSize(width: pixels.width / scale, height: pixels.height / scale))
                    }
                }
            }
            return
        }
        let fills = type.conforms(to: .image)
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: box.width, height: box.width * 3 / 4),
                                                   scale: scale, representationTypes: .thumbnail)
        thumbnailRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let picture = representation?.cgImage else { return }
            let drawn = fills ? Self.filled(picture, pixels: pixels) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.item?.id == id else { return }
                    if let drawn {
                        self.setPictureFill(true)
                        self.image.image = NSImage(cgImage: drawn, size: NSSize(width: pixels.width / scale, height: pixels.height / scale))
                    } else {
                        let image = NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) / scale,
                                                                           height: CGFloat(picture.height) / scale))
                        self.image.image = ShelfRowView.framedThumbnail(image, box: box.width * 0.6)
                    }
                }
            }
        }
    }

    /// The top of a page capture at the box's 4:3 shape: the page's full width and the height that shape gives it
    /// (all of a shorter page), drawn into `pixels`. Drawn small here, off the main thread, so the decoded page is
    /// not kept for as long as the tile shows it.
    nonisolated static func pageTop(of file: URL, pixels: CGSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let page = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let height = min(page.height, Int((CGFloat(page.width) * pixels.height / pixels.width).rounded()))
        // CGImage counts rows from the top, so y 0 is the page's top edge.
        guard height > 0, let top = page.cropping(to: CGRect(x: 0, y: 0, width: page.width, height: height)) else { return nil }
        return filled(top, pixels: pixels)
    }

    /// `picture` scaled to cover `pixels` and centred, the overflow cut off, as a photo fills a frame.
    nonisolated static func filled(_ picture: CGImage, pixels: CGSize) -> CGImage? {
        let width = Int(pixels.width), height = Int(pixels.height)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = max(pixels.width / CGFloat(picture.width), pixels.height / CGFloat(picture.height))
        let drawn = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        context.interpolationQuality = .high
        // Kept to the top when the picture is taller than the box, so a page's heading stays in view.
        context.draw(picture, in: CGRect(x: (pixels.width - drawn.width) / 2, y: pixels.height - drawn.height,
                                         width: drawn.width, height: drawn.height))
        return context.makeImage()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override var wantsUpdateLayer: Bool { false }

    /// The chosen tile's picture is ringed in the space's accent, thicker while the grid has the keyboard; a
    /// pointed-at tile sits on the hover fill.
    override func draw(_ dirtyRect: NSRect) {
        let frame = picture.frame
        if hovering, !isSelected {
            Theme.hoverFill.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: -4), xRadius: 13, yRadius: 13).fill()
        }
        if isSelected {
            let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -2.5, dy: -2.5), xRadius: 12.5, yRadius: 12.5)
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
