// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// One archived tab as the sidebar Library's Archived tabs lists it, read from the store. It carries ids, not
/// authority: restoring looks the id up in the live state again.
struct ArchivedTab: Equatable, Identifiable, Sendable {
    /// The archived tab's id, which it gets back when restored.
    let id: NodeID
    var profileID: ProfileID
    var title: String
    var url: URL?
    /// The space it was closed in; nil once that space was deleted.
    var spaceID: SpaceID?
    var spaceName: String?
    var archivedAt: Date

    /// The row's quiet second part: the site and the space it was closed in.
    var detail: String {
        [url?.host(), spaceName ?? "Space deleted"].compactMap { $0 }.joined(separator: " · ")
    }

    /// Everything a search looks at: the title, the address and the space (archived tabs have no folder path).
    var searchText: String {
        [title, url?.absoluteString, spaceName].compactMap { $0 }.joined(separator: "\n")
    }
}

/// Archived tabs are a view over `BrowserState`'s archive: nothing here is stored.
enum ArchivedTabs {
    enum Row: Equatable {
        case heading(String)
        case tab(ArchivedTab)
    }

    /// The profile's archived tabs, newest first.
    static func entries(in state: BrowserState, profile: ProfileID) -> [ArchivedTab] {
        state.archiveEntries(in: profile).map { entry in
            let space = entry.spaceID.flatMap { state.spaces[$0] }
            return ArchivedTab(id: entry.id, profileID: profile, title: title(entry.title, url: entry.url), url: entry.url,
                               spaceID: space?.id, spaceName: space?.name, archivedAt: entry.archivedAt)
        }
    }

    /// How many archived tabs the profile has, without building their rows.
    static func count(in state: BrowserState, profile: ProfileID) -> Int {
        state.archive.values.lazy.filter { $0.profileID == profile }.count
    }

    /// Every word of the query appears in the title, the address or the space, ignoring case and accents.
    static func matches(_ tab: ArchivedTab, query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = tab.searchText
        return terms.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The list under day headings, Today, Yesterday or the date, for tabs already newest first.
    static func rows(_ tabs: [ArchivedTab], calendar: Calendar, now: Date) -> [Row] {
        let today = calendar.startOfDay(for: now)
        var rows: [Row] = []
        rows.reserveCapacity(tabs.count + 8)
        // Newest first, so a tab belongs to the current day until one is older than that day's start; the
        // calendar is asked once per day rather than once per tab.
        var dayStart = Date.distantFuture
        for tab in tabs {
            if tab.archivedAt < dayStart {
                dayStart = calendar.startOfDay(for: tab.archivedAt)
                rows.append(.heading(ShelfController.dayHeading(dayStart, calendar: calendar, today: today)))
            }
            rows.append(.tab(tab))
        }
        return rows
    }

    /// A page without a title is named by its site.
    private static func title(_ text: String, url: URL?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return url?.host() ?? url?.absoluteString ?? "Untitled"
    }
}

// MARK: - The sidebar Library on Archived tabs

extension ShelfController {
    /// Opens the Library on Archived tabs with its search holding the keyboard, or, when it is open, moves it there.
    /// Either way the list starts at the newest tab.
    func showArchivedTabs() {
        if isOpen {
            choose(.archived)
            overlay.archive.table.deselectAll(nil)
            reloadArchive()
        } else {
            show(.archived)
        }
        focusArchiveSearch()
    }

    func focusArchiveSearch() {
        let field = overlay.archive.search
        // The field editor takes its frame from the field when editing starts, so the field is laid out first.
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        if field.currentEditor() == nil { browser.window?.makeFirstResponder(field) }
        field.currentEditor()?.selectAll(nil)
    }

    /// Lists the archive again from the store, keeping the selection while its tab is listed. The same rows
    /// leave the table as it is.
    func reloadArchive() {
        let archive = overlay.archive
        let all = ArchivedTabs.entries(in: browser.state, profile: browser.profileID)
        let query = archive.search.stringValue
        let shown = query.trimmingCharacters(in: .whitespaces).isEmpty ? all : all.filter { ArchivedTabs.matches($0, query: query) }
        let rows = ArchivedTabs.rows(shown, calendar: .autoupdatingCurrent, now: Date())
        archive.show(rows: rows, total: all.count, query: query)
    }

    /// Restores an archived tab with the core restore command, so its entry leaves the archive in the same
    /// transaction: at the top of the space it was closed in, or of the space this window shows when that space
    /// was deleted, never in another profile. The Library then returns to the tabs, showing it. Returns whether
    /// it restored.
    @discardableResult
    func restore(_ tab: ArchivedTab) -> Bool {
        let profile = browser.profileID
        guard tab.profileID == profile, let entry = browser.state.archive[tab.id], entry.profileID == profile else {
            return refuse(tab)
        }
        let destination = restoreDestination(for: entry)
        do {
            try browser.application.tryPerform([.restoreArchived(tab.id, at: Location(.temporary(destination.space), index: 0))])
        } catch {
            overlay.archive.feedback = BrowserApplication.describe(error)
            reload()
            return false
        }
        close(restoringFocus: false)
        if browser.spaceID != destination.space { browser.show(space: destination.space) }
        browser.select(node: tab.id)
        if destination.isFallback {
            let name = browser.state.spaces[destination.space]?.name ?? "this space"
            browser.sidebar.showNotice("Its space was deleted, so “\(tab.title)” was restored to \(name).", style: .info)
        }
        browser.focusShownPage()
        return true
    }

    /// Where an archived tab comes back: its own space while that is still in this window's profile, else the
    /// space this window shows.
    func restoreDestination(for entry: ArchiveEntry) -> (space: SpaceID, isFallback: Bool) {
        if let space = entry.spaceID, browser.state.spaces[space]?.profileID == browser.profileID { return (space, false) }
        return (browser.spaceID, true)
    }

    func restoreSelectedArchivedTab() {
        guard let tab = overlay.archive.selectedTab else { return }
        restore(tab)
    }

    /// Deletes an archived tab with the core delete command, which also drops its saved back and forward history,
    /// and selects the tab listed after it, or before it when it was the last. A tab no longer in this profile's
    /// archive is refused, as Restore refuses it. Returns whether it deleted.
    @discardableResult
    func delete(_ tab: ArchivedTab) -> Bool {
        let profile = browser.profileID
        guard tab.profileID == profile, let entry = browser.state.archive[tab.id], entry.profileID == profile else {
            return refuse(tab)
        }
        let archive = overlay.archive
        let listed = archive.tabs.map(\.id)
        let next = listed.firstIndex(of: tab.id).flatMap { index in
            index + 1 < listed.count ? listed[index + 1] : index > 0 ? listed[index - 1] : nil
        }
        do {
            try browser.application.tryPerform([.deleteArchived([tab.id])])
        } catch {
            archive.feedback = BrowserApplication.describe(error)
            reload()
            return false
        }
        if let next, let row = archive.row(of: next) { archive.select(row: row, scroll: true) }
        return true
    }

    /// The tab is gone, or not in this profile's archive: say so, change nothing, list again.
    private func refuse(_ tab: ArchivedTab) -> Bool {
        overlay.archive.feedback = "“\(tab.title)” is no longer in this profile’s archive."
        reload()
        return false
    }

    /// What Archived tabs lists, for background-check receipts and tests.
    func archiveSummary() -> [String: Any] {
        let archive = overlay.archive
        var sections: [[String: Any]] = []
        for row in archive.rows {
            switch row {
            case .heading(let title):
                sections.append(["section": title, "entries": [[String: Any]]()])
            case .tab(let tab):
                let entry: [String: Any] = [
                    "id": tab.id.description, "title": tab.title, "address": tab.url?.absoluteString ?? NSNull(),
                    "detail": tab.detail, "space": tab.spaceName ?? NSNull(), "selected": tab.id == archive.selectedTab?.id,
                ]
                if var last = sections.popLast() {
                    last["entries"] = (last["entries"] as? [[String: Any]] ?? []) + [entry]
                    sections.append(last)
                }
            }
        }
        return [
            "profile": browser.state.profiles[browser.profileID]?.name ?? "", "query": archive.search.stringValue,
            "sections": sections, "count": archive.total, "empty": archive.emptyText ?? NSNull(),
            "feedback": archive.feedback ?? NSNull(), "open": isOpen && category == .archived,
        ]
    }
}

/// Archived tabs inside the sidebar Library, under the switch whose chosen half names it: a search field and the
/// tabs under day headings, each a
/// 36 pt row with the site's icon, the title, and the site and space it was closed in; the selected row shows
/// Restore. Return, a double-click or Restore restores; Escape clears the search first, then returns to the tabs.
@MainActor
final class ArchivedTabsView: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 36
    static let headingHeight: CGFloat = 26

    let search = ShelfSearchField()
    let feedbackLabel = NSTextField(wrappingLabelWithString: "")
    let table = ArchivedTabsTableView()
    let scroll = NSScrollView()
    private let emptyHeadline = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(wrappingLabelWithString: "")
    private let emptyGlyph = NSImageView()
    private let emptyState = NSStackView()
    /// The list sits under the search, or under the refusal message while one shows, however many lines it takes.
    private var tableUnderSearch: NSLayoutConstraint!
    private var tableUnderMessage: NSLayoutConstraint!
    /// The search the rows were last listed for; a different one scrolls the selection into view.
    private var listedQuery = ""
    private var isRestating = false

    private(set) var rows: [ArchivedTabs.Row] = []
    /// How many archived tabs the profile has, before the search.
    private(set) var total = 0
    /// How many times the table laid every row out again, for tests and benchmarks.
    private(set) var reloadDataCount = 0
    /// The last refusal (a stale tab, a failed restore), shown under the search until the search or selection changes.
    var feedback: String? {
        didSet {
            feedbackLabel.stringValue = feedback ?? ""
            feedbackLabel.isHidden = feedback == nil
            tableUnderSearch?.isActive = feedback == nil
            tableUnderMessage?.isActive = feedback != nil
        }
    }
    var accent = NSColor.controlAccentColor
    var chrome: SidebarChrome? { didSet { if chrome != oldValue { needsDisplay = true } } }
    var icons: FavoriteIcons?
    var onRestore: ((ArchivedTab) -> Void)?
    var onDelete: ((ArchivedTab) -> Void)?
    var onDismiss: (() -> Void)?
    var onQueryChanged: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("shelf.archive")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Archived tabs")
        search.placeholder = "Search archived tabs"
        search.setAccessibilityLabel("Search archived tabs")
        search.identifier = NSUserInterfaceItemIdentifier("shelf.archive.search")
        search.delegate = self
        feedbackLabel.font = .systemFont(ofSize: 11.5)
        feedbackLabel.maximumNumberOfLines = 2
        feedbackLabel.isHidden = true
        feedbackLabel.identifier = NSUserInterfaceItemIdentifier("shelf.archive.feedback")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shelf.archive.column"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.identifier = NSUserInterfaceItemIdentifier("shelf.archive.list")
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = Self.rowHeight
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.setAccessibilityLabel("Archived tabs")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false

        emptyGlyph.setAccessibilityElement(false)
        emptyHeadline.font = .systemFont(ofSize: 13, weight: .semibold)
        emptyHeadline.alignment = .center
        emptyHint.font = .systemFont(ofSize: 11.5)
        emptyHint.alignment = .center
        emptyHint.maximumNumberOfLines = 3
        for view in [emptyGlyph, emptyHeadline, emptyHint] { emptyState.addArrangedSubview(view) }
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 3
        emptyState.setCustomSpacing(8, after: emptyGlyph)

        for view in [search, feedbackLabel, scroll, emptyState] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset = ShelfOverlayView.gridInset
        tableUnderSearch = scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8)
        tableUnderMessage = scroll.topAnchor.constraint(equalTo: feedbackLabel.bottomAnchor, constant: 6)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            search.heightAnchor.constraint(equalToConstant: ShelfSearchField.height),
            feedbackLabel.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            feedbackLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset + 2),
            feedbackLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            tableUnderSearch,
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            emptyState.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyState.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            emptyState.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Showing

    private var monograms: [String: NSImage] = [:]

    /// Shows `rows`, keeping the selected tab while it is listed, else choosing the first. The same rows keep
    /// the table, its row views and its scroll position; rows for a different search scroll the selection into
    /// view, so Return never restores a tab out of sight.
    func show(rows newRows: [ArchivedTabs.Row], total: Int, query: String) {
        self.total = total
        // Listing again moves the selection without the person choosing anything, so a message stays.
        isRestating = true
        defer { isRestating = false }
        let selected = selectedTab?.id
        if newRows != rows {
            rows = newRows
            reloadDataCount += 1
            table.reloadData()
        }
        let queryChanged = query != listedQuery
        listedQuery = query
        if let selected, let row = row(of: selected) {
            select(row: row, scroll: queryChanged)
        } else if let first = firstTabRow {
            // From the top, so the first day's heading shows above the newest tab.
            select(row: first, scroll: false)
            table.scrollRowToVisible(0)
        } else {
            table.deselectAll(nil)
        }
        let (glyph, headline, hint): (String, String, String) = if total == 0 {
            ("archivebox", "No archived tabs", "Tabs you close, or that close after a while, show up here to restore.")
        } else {
            ("magnifyingglass", "No matching tabs", "Try part of a title, an address or a space’s name.")
        }
        emptyGlyph.image = Theme.symbol(glyph, "", pointSize: 22)
        emptyHeadline.stringValue = headline
        emptyHint.stringValue = hint
        emptyState.isHidden = !rows.isEmpty
        needsDisplay = true
    }

    /// The empty list's headline, or nil while it lists tabs.
    var emptyText: String? { emptyState.isHidden ? nil : emptyHeadline.stringValue }
    var emptyHintText: String? { emptyState.isHidden ? nil : emptyHint.stringValue }

    var tabs: [ArchivedTab] { rows.compactMap { if case .tab(let tab) = $0 { tab } else { nil } } }

    var selectedTab: ArchivedTab? { tab(at: table.selectedRow) }

    func tab(at row: Int) -> ArchivedTab? {
        guard rows.indices.contains(row), case .tab(let tab) = rows[row] else { return nil }
        return tab
    }

    func row(of id: NodeID) -> Int? {
        rows.firstIndex { if case .tab(let tab) = $0 { tab.id == id } else { false } }
    }

    private var firstTabRow: Int? { rows.firstIndex { if case .tab = $0 { true } else { false } } }

    func select(row: Int, scroll: Bool) {
        guard tab(at: row) != nil else { return }
        if table.selectedRow != row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        if scroll { table.scrollRowToVisible(row) }
    }

    /// Moves the selection to the previous or next tab, past headings, stopping at either end.
    func moveSelection(by offset: Int) {
        let tabRows = rows.indices.filter { tab(at: $0) != nil }
        guard !tabRows.isEmpty else { return }
        let current = tabRows.firstIndex(of: table.selectedRow)
        let target = current.map { min(max($0 + offset, 0), tabRows.count - 1) } ?? (offset > 0 ? 0 : tabRows.count - 1)
        select(row: tabRows[target], scroll: true)
    }

    // MARK: Search field

    func controlTextDidChange(_ obj: Notification) {
        feedback = nil
        onQueryChanged?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): selectedTab.map { onRestore?($0) }
        case #selector(NSResponder.cancelOperation(_:)):
            if search.stringValue.isEmpty {
                onDismiss?()
            } else {
                search.stringValue = ""
                feedback = nil
                onQueryChanged?()
            }
        default: return false
        }
        return true
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    private static let tabRowID = NSUserInterfaceItemIdentifier("ArchivedTabRow")
    private static let headingRowID = NSUserInterfaceItemIdentifier("ArchiveHeadingRow")

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tab(at: row) == nil ? Self.headingHeight : Self.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { tab(at: row) != nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tab(at: row) != nil else {
            return tableView.makeView(withIdentifier: Self.headingRowID, owner: nil) as? ArchiveHeadingRowView
                ?? { let view = ArchiveHeadingRowView(); view.identifier = Self.headingRowID; return view }()
        }
        let rowView = tableView.makeView(withIdentifier: Self.tabRowID, owner: nil) as? TabRowView
            ?? { let view = TabRowView(); view.identifier = Self.tabRowID; return view }()
        rowView.accent = accent
        rowView.chrome = chrome
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows.indices.contains(row) ? rows[row] : nil {
        case .heading(let title)?:
            let view = tableView.makeView(withIdentifier: ArchiveHeadingView.reuseID, owner: nil) as? ArchiveHeadingView ?? ArchiveHeadingView()
            view.label.stringValue = title
            view.label.textColor = chrome?.secondary ?? .secondaryLabelColor
            return view
        case .tab(let tab)?:
            let cell = tableView.makeView(withIdentifier: ArchivedTabCellView.reuseID, owner: nil) as? ArchivedTabCellView ?? ArchivedTabCellView()
            cell.configure(tab, icon: icon(for: tab), chrome: chrome)
            cell.onRestore = { [weak self] in self?.onRestore?(tab) }
            cell.setSelected(row == tableView.selectedRow)
            return cell
        case nil:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isRestating { feedback = nil }
        table.enumerateAvailableRowViews { rowView, row in
            (rowView.view(atColumn: 0) as? ArchivedTabCellView)?.setSelected(row == table.selectedRow)
        }
    }

    /// The site's icon at 16 pt, or its letter when Loon keeps no icon for the site, as is usual for archived
    /// tabs: icons go once no open or kept item uses the site. Letters are drawn once per site: a search redraws
    /// every visible row.
    private func icon(for tab: ArchivedTab) -> NSImage {
        if let artwork = icons?.artwork(for: tab.url) { return artwork }
        let host = tab.url?.host() ?? ""
        if let letter = monograms[host] { return letter }
        let letter = Theme.monogram(for: tab.url?.host(), size: 16)
        monograms[host] = letter
        return letter
    }

    /// Recolors the visible rows for the sidebar's current colors, keeping the rows themselves.
    func restyle() {
        table.enumerateAvailableRowViews { rowView, row in
            if let rowView = rowView as? TabRowView {
                rowView.accent = accent
                rowView.chrome = chrome
            }
            (rowView.view(atColumn: 0) as? ArchivedTabCellView)?.chrome = chrome
            (rowView.view(atColumn: 0) as? ArchiveHeadingView)?.label.textColor = chrome?.secondary ?? .secondaryLabelColor
        }
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let chrome = chrome ?? SidebarChrome.make(appearance: effectiveAppearance)
        emptyGlyph.contentTintColor = chrome.secondary
        emptyHeadline.textColor = .labelColor
        emptyHint.textColor = chrome.secondary
        feedbackLabel.textColor = ShelfRowStyle.ink(over: chrome.background, appearance: effectiveAppearance).failure
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// Archived tabs' list. Return restores the selected tab, Delete or Forward Delete deletes it, Escape returns to the
/// tabs, the arrows skip the day headings, and a double-click restores. A row's menu offers Restore and Delete.
@MainActor
final class ArchivedTabsTableView: NSTableView {
    weak var owner: ArchivedTabsView?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: owner?.selectedTab.map { owner?.onRestore?($0) }
        case 51, 117: owner?.selectedTab.map { owner?.onDelete?($0) }
        case 53: owner?.onDismiss?()
        case 125: owner?.moveSelection(by: 1)
        case 126: owner?.moveSelection(by: -1)
        default: super.keyDown(with: event)
        }
    }

    /// The menu of the tab under the pointer, which it selects; a heading has none.
    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard let owner, let tab = owner.tab(at: clicked) else { return nil }
        owner.select(row: clicked, scroll: false)
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Restore") { [weak owner] in owner?.onRestore?(tab) })
        menu.addItem(ClosureMenuItem(title: "Delete") { [weak owner] in owner?.onDelete?(tab) })
        return menu
    }

    /// A double-click restores the tab under the pointer; a heading does nothing.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let tab = owner?.tab(at: row(at: convert(event.locationInWindow, from: nil))) {
            owner?.onRestore?(tab)
            return
        }
        super.mouseDown(with: event)
    }

    // In the Library's Tab loop even with Keyboard Navigation off, as the switch is.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
}

/// A day heading's row draws nothing of its own: no hover, no selection.
@MainActor
final class ArchiveHeadingRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
}

/// Today, Yesterday or the date, above its tabs.
@MainActor
final class ArchiveHeadingView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ArchiveHeading")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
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

/// One archived tab: the site's 16 pt icon, the title, the site and space in the sidebar's secondary ink, and
/// Restore while the row is selected.
@MainActor
final class ArchivedTabCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ArchivedTabCell")
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let restoreButton = ArchiveRestoreButton()
    private(set) var tab: ArchivedTab?
    var onRestore: (() -> Void)?
    var chrome: SidebarChrome? { didSet { detailLabel.textColor = chrome?.secondary ?? .secondaryLabelColor } }
    /// The text ends before Restore on the selected row and near the row's edge on the others: a hidden button
    /// still holds its constraints, so the two sets swap rather than relying on the button's frame.
    private var endBeforeRestore: [NSLayoutConstraint] = []
    private var endAtEdge: [NSLayoutConstraint] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        icon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        // The site and space give way before the title does.
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        restoreButton.isHidden = true
        restoreButton.target = self
        restoreButton.action = #selector(restorePressed)
        for view in [icon, titleLabel, detailLabel, restoreButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // A title keeps at least a third of the row, so a long site and space never hide it, and at most about
        // three fifths, so a long title still leaves the site and space room to show.
        let titleMinimum = titleLabel.widthAnchor.constraint(greaterThanOrEqualTo: widthAnchor, multiplier: 0.34)
        // Below the title's hugging, so a short title keeps its own width and leaves no gap before the site.
        titleMinimum.priority = .defaultHigh - 10
        let titleMaximum = titleLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.6)
        titleMaximum.priority = .defaultHigh
        endBeforeRestore = [
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: restoreButton.leadingAnchor, constant: -8),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: restoreButton.leadingAnchor, constant: -8),
        ]
        endAtEdge = [
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
        ]
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            titleLabel.firstBaselineAnchor.constraint(equalTo: centerYAnchor, constant: 4.5),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            detailLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            restoreButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            restoreButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleMinimum,
            titleMaximum,
        ] + endAtEdge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ tab: ArchivedTab, icon image: NSImage, chrome: SidebarChrome?) {
        self.tab = tab
        icon.image = image
        titleLabel.stringValue = tab.title
        detailLabel.stringValue = tab.detail
        self.chrome = chrome
        toolTip = [tab.title, tab.url?.absoluteString].compactMap { $0 }.joined(separator: "\n")
    }

    /// Restore shows on the selected row only; a hidden button keeps no room, so other rows' text reaches the end.
    func setSelected(_ selected: Bool) {
        restoreButton.isHidden = !selected
        NSLayoutConstraint.deactivate(selected ? endAtEdge : endBeforeRestore)
        NSLayoutConstraint.activate(selected ? endBeforeRestore : endAtEdge)
        titleLabel.font = .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
    }

    @objc private func restorePressed() { onRestore?() }
}

/// The selected row's Restore: a small pill like the Library's other buttons.
@MainActor
final class ArchiveRestoreButton: NSButton {
    static let height: CGFloat = 22
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = "Restore"
        isBordered = false
        font = .systemFont(ofSize: 11.5, weight: .medium)
        contentTintColor = .labelColor
        identifier = NSUserInterfaceItemIdentifier("shelf.archive.restore")
        setAccessibilityLabel("Restore")
        toolTip = "Restore  ↩"
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 18
        return size
    }

    // Return restores from the search field and the list, so the pill is a pointer target and not a Tab stop.
    override var canBecomeKeyView: Bool { false }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.controlFill.setFill()
        shape.fill()
        if isHighlighted || hovering {
            Theme.hoverFill.setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

// MARK: - Menu

extension BrowserWindowController {
    /// History > Show Library (⇧⌘L) and the launcher's Library: the sidebar Library on Archived tabs, its search
    /// holding the keyboard.
    @objc func showLibrary(_ sender: Any?) {
        if shelf == nil { shelf = ShelfController(browser: self) }
        shelf?.showArchivedTabs()
    }

    /// File > Import Arc Export File…: adds the links in Arc's export file to this window's profile.
    @objc func importFromArc(_ sender: Any?) {
        ArcImportController.begin(in: self)
    }

    /// File > Import Bookmarks…: adds the bookmarks in a file another browser exported to this window's profile.
    @objc func importBookmarks(_ sender: Any?) {
        ArcImportController.begin(in: self, source: .bookmarks)
    }

    /// File > Import from Arc: brings Arc's sidebar over from Arc's own folder in one click.
    @objc func importArcFolder(_ sender: Any?) {
        Task { await ArcImportController.bringOver(in: self) }
    }
}

extension WebAppWindowController {
    /// A web app's window has no sidebar, so ⇧⌘L shows the archive of its profile in a browser window: one already
    /// showing the profile, else a new one on the profile's last space.
    @objc func showLibrary(_ sender: Any?) {
        guard let profile = application.state.profileID(ofNode: nodeID), let state = application.state.profiles[profile] else { return }
        let browser = application.window(showing: profile) ?? application.openWindow(space: state.lastSelectedSpaceID)
        if !application.isHidden { browser.window?.makeKeyAndOrderFront(nil) }
        browser.showLibrary(sender)
    }
}
