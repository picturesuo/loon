// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import Observation

/// History > Show History (⌘Y): the pages one profile visited, newest first under day headings, with a search
/// field. Return or a double-click opens the selected page as a new tab, Delete removes it, and Clear History…
/// removes the last hour, today, today and yesterday, or everything. One window serves the whole app and shows
/// the profile of the window it was last opened from. The list is read from the library on a reader of its own,
/// off the main thread; nothing of history is kept in memory beyond the rows on show.
@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate,
                                      NSTableViewDataSource, NSTableViewDelegate {
    enum Row: Equatable {
        case heading(String)
        case visit(HistoryVisit)
    }

    /// How many visits one listing reads; scrolling near its end reads this many more.
    static let pageSize = 1_000
    static let rowHeight: CGFloat = 36
    static let headingHeight: CGFloat = 28

    /// Strong, so a search or a layout pass that lands after the browser let go never reads a freed browser;
    /// `BrowserApplication.shutDown()` drops the window, which ends the cycle.
    let application: BrowserApplication
    private(set) var profileID: ProfileID
    let search = NSSearchField()
    let clearButton = NSButton(title: "Clear History…", target: nil, action: nil)
    let table = HistoryTableView()
    let emptyLabel = NSTextField(labelWithString: "")
    private(set) var rows: [Row] = []
    /// The listing on show was cut at `limit`; scrolling to its end asks for more.
    private(set) var limit = HistoryWindowController.pageSize
    private(set) var hasMore = false
    /// The Clear History… choice waiting for an answer: shown as a sheet, or only built in a hidden run, where tests
    /// answer it with `confirmClear(_:)`.
    private(set) var clearPrompt: NSAlert?
    private var reader: HistoryReader?
    private var generation = 0
    private var isWatching = false
    /// The search running now, for tests to wait on.
    private(set) var listing: Task<Void, Never>?

    init(application: BrowserApplication, profile: ProfileID) {
        self.application = application
        self.profileID = profile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        window.setFrameAutosaveName("LoonHistoryWindow")
        super.init(window: window)
        window.delegate = self
        build()
        if window.frame.origin == .zero { window.center() }
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }
        search.placeholderString = "Search History"
        search.setAccessibilityLabel("Search History")
        search.identifier = NSUserInterfaceItemIdentifier("history.search")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        clearButton.target = self
        clearButton.action = #selector(clearHistory(_:))
        clearButton.identifier = NSUserInterfaceItemIdentifier("history.clear")
        clearButton.bezelStyle = .rounded

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history.column"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.identifier = NSUserInterfaceItemIdentifier("history.list")
        table.headerView = nil
        table.style = .inset
        table.rowHeight = Self.rowHeight
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.setAccessibilityLabel("History")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        emptyLabel.font = .systemFont(ofSize: 13, weight: .medium)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.identifier = NSUserInterfaceItemIdentifier("history.empty")

        for view in [search, clearButton, scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            clearButton.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            clearButton.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 12),
            clearButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        window?.initialFirstResponder = search
    }

    private func updateTitle() {
        let name = application.state.profiles[profileID]?.name ?? ""
        window?.title = application.state.profiles.count > 1 && !name.isEmpty ? "History — \(name)" : "History"
    }

    // MARK: Showing

    /// Shows the window on `profile`'s history with its search holding the keyboard, starting at the newest visit.
    func show(profile: ProfileID) {
        if profile != profileID {
            profileID = profile
            search.stringValue = ""
        }
        updateTitle()
        limit = Self.pageSize
        reload(selectingFirst: true)
        if !application.isHidden { showWindow(nil) }
        focusSearch()
        watchHistory()
    }

    func focusSearch() {
        window?.contentView?.layoutSubtreeIfNeeded()
        if search.currentEditor() == nil { window?.makeFirstResponder(search) }
        search.currentEditor()?.selectAll(nil)
    }

    /// Searches again whenever the library's history changes (a page visited, a title, a deletion, a clear), while
    /// the window is open.
    private func watchHistory() {
        guard !isWatching else { return }
        isWatching = true
        withObservationTracking {
            _ = application.store.historyRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWatching = false
                guard self.reader != nil else { return }
                self.reload(selectingFirst: false)
                self.watchHistory()
            }
        }
    }

    /// Lists the profile's visits matching the search again, off the main thread; a later call replaces an
    /// earlier one still running. Keeps the selected visit while it is listed, else selects the first with
    /// `selectingFirst`.
    func reload(selectingFirst: Bool) {
        generation += 1
        let current = generation
        let profile = profileID, query = search.stringValue, limit = limit
        if reader == nil { reader = try? application.store.makeHistoryReader() }
        guard let reader else {
            show([], hasMore: false, query: query, selectingFirst: selectingFirst)
            return
        }
        listing = Task { [weak self] in
            // One more than shown tells whether more remain.
            let visits = (try? await reader.visits(in: profile, matching: query, limit: limit + 1)) ?? []
            guard let self, current == self.generation else { return }
            self.show(Array(visits.prefix(limit)), hasMore: visits.count > limit, query: query, selectingFirst: selectingFirst)
        }
    }

    /// Waits until no listing is running, including one a history change started while an earlier one ran.
    func settled() async {
        while true {
            let current = generation
            await listing?.value
            if current == generation { return }
        }
    }

    private func show(_ visits: [HistoryVisit], hasMore: Bool, query: String, selectingFirst: Bool) {
        let selected = selectedVisit?.id
        rows = Self.rows(visits, calendar: .autoupdatingCurrent, now: Date())
        self.hasMore = hasMore
        table.reloadData()
        if let selected, let row = rows.firstIndex(where: { if case .visit(let v) = $0 { v.id == selected } else { false } }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        } else if selectingFirst || selected != nil {
            selectVisit(from: -1, step: 1)
        }
        if selectingFirst { table.scrollRowToVisible(0) }
        let isEmpty = !rows.contains { if case .visit = $0 { true } else { false } }
        emptyLabel.stringValue = !isEmpty ? "" : query.trimmingCharacters(in: .whitespaces).isEmpty ? "No history" : "No matching pages"
        emptyLabel.isHidden = !isEmpty
    }

    /// The list under day headings, Today, Yesterday or the date, for visits already newest first.
    static func rows(_ visits: [HistoryVisit], calendar: Calendar, now: Date) -> [Row] {
        var rows: [Row] = []
        rows.reserveCapacity(visits.count + 8)
        for day in ShelfController.byDay(visits, date: \.visitedAt, calendar: calendar, now: now) {
            rows.append(.heading(day.title))
            rows.append(contentsOf: day.items.lazy.map(Row.visit))
        }
        return rows
    }

    var visits: [HistoryVisit] { rows.compactMap { if case .visit(let v) = $0 { v } else { nil } } }

    var selectedVisit: HistoryVisit? {
        guard table.selectedRow >= 0, table.selectedRow < rows.count, case .visit(let visit) = rows[table.selectedRow] else { return nil }
        return visit
    }

    /// Moves the selection to the next visit row after `row` in `step`'s direction, past headings.
    func selectVisit(from row: Int, step: Int) {
        var next = row + step
        while next >= 0, next < rows.count {
            if case .visit = rows[next] {
                table.selectRowIndexes([next], byExtendingSelection: false)
                table.scrollRowToVisible(next)
                return
            }
            next += step
        }
        if row < 0 { table.deselectAll(nil) }
    }

    // MARK: Actions

    /// Opens the visit as a new tab in a browser window of its profile (one already showing it, else a new one
    /// on the profile's last space), which comes to the front.
    @discardableResult
    func open(_ visit: HistoryVisit) -> BrowserTab? {
        guard visit.profileID == profileID, let profile = application.state.profiles[profileID] else { return nil }
        let browser = application.window(showing: profileID) ?? application.openWindow(space: profile.lastSelectedSpaceID)
        let tab = browser.newTab(url: visit.url)
        if !application.isHidden { browser.window?.makeKeyAndOrderFront(nil) }
        return tab
    }

    func openSelected() {
        guard let visit = selectedVisit else { return }
        open(visit)
    }

    /// Removes the selected visit and selects the one after it (or before, at the end).
    func deleteSelected() {
        guard let visit = selectedVisit else { return }
        let row = table.selectedRow
        do {
            try application.store.deleteHistoryVisit(visit.id, in: profileID)
        } catch {
            application.report(error, in: application.window(showing: profileID))
            return
        }
        application.historyRemoved(in: profileID)
        rows.remove(at: row)
        // A day left without visits loses its heading.
        if row - 1 >= 0, case .heading = rows[row - 1], row >= rows.count || { if case .heading = rows[row] { true } else { false } }() {
            rows.remove(at: row - 1)
        }
        table.reloadData()
        let next = min(row, rows.count) - 1
        selectVisit(from: max(next, -1), step: 1)
        if selectedVisit == nil { selectVisit(from: rows.count, step: -1) }
        if visits.isEmpty { show([], hasMore: false, query: search.stringValue, selectingFirst: false) }
    }

    /// History > Show History while this window is key keeps it and gives the search the keyboard.
    @objc func showHistory(_ sender: Any?) { focusSearch() }

    /// Clear History…: asks which range to remove, as a sheet on this window. All history also clears site
    /// suggestions; every range touches this profile only.
    @objc func clearHistory(_ sender: Any?) {
        let alert = NSAlert()
        let name = application.state.profiles[profileID]?.name ?? "this profile"
        alert.messageText = "Clear History"
        alert.informativeText = "Removes the pages \(name) visited in the time you choose. Clearing all history also clears site suggestions."
        let ranges = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26), pullsDown: false)
        ranges.identifier = NSUserInterfaceItemIdentifier("history.clear.range")
        for range in HistoryClearRange.allCases {
            ranges.addItem(withTitle: Self.title(of: range))
            ranges.lastItem?.representedObject = range.rawValue
        }
        alert.accessoryView = ranges
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        clearPrompt = alert
        guard !application.isHidden, let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.clearPrompt = nil
            guard response == .alertFirstButtonReturn, let raw = ranges.selectedItem?.representedObject as? String,
                  let range = HistoryClearRange(rawValue: raw) else { return }
            self.confirmClear(range)
        }
    }

    /// Removes `range` of this profile's history; all also clears the profile's site suggestions.
    func confirmClear(_ range: HistoryClearRange) {
        clearPrompt = nil
        do {
            try application.store.clearHistory(range, in: profileID)
        } catch {
            application.report(error, in: application.window(showing: profileID))
            return
        }
        if range == .all { application.siteSuggestionsCleared(in: profileID) } else { application.historyRemoved(in: profileID) }
        reload(selectingFirst: true)
    }

    static func title(of range: HistoryClearRange) -> String {
        switch range {
        case .lastHour: "The last hour"
        case .today: "Today"
        case .todayAndYesterday: "Today and yesterday"
        case .all: "All history"
        }
    }

    // MARK: Search field

    func controlTextDidChange(_ obj: Notification) {
        limit = Self.pageSize
        reload(selectingFirst: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): selectVisit(from: table.selectedRow, step: 1)
        case #selector(NSResponder.moveUp(_:)): selectVisit(from: max(table.selectedRow, rows.count), step: -1)
        case #selector(NSResponder.insertNewline(_:)): openSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            guard !search.stringValue.isEmpty else { window?.performClose(nil); return true }
            search.stringValue = ""
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        default: return false
        }
        return true
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .heading = rows[row] { return Self.headingHeight }
        return Self.rowHeight
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .heading = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .visit = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // Near the end of a listing cut at its limit, read the next page.
        if hasMore, row >= rows.count - 20 {
            hasMore = false
            limit += Self.pageSize
            reload(selectingFirst: false)
        }
        switch rows[row] {
        case .heading(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return label
        case .visit(let visit):
            let cell = tableView.makeView(withIdentifier: HistoryCellView.identifier, owner: nil) as? HistoryCellView ?? HistoryCellView()
            let icons = application.context(for: profileID)?.favoriteIcons
            cell.show(visit, artwork: icons?.image(for: visit.url), surface: tableView.backgroundColor, in: tableView.effectiveAppearance)
            return cell
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        generation += 1
        reader?.close()
        reader = nil
        clearPrompt = nil
    }

    /// Closes the window and its reader, for a browser that is shutting down.
    func shutDown() {
        windowWillClose(Notification(name: NSWindow.willCloseNotification))
        close()
    }

    /// What the window lists, for tests and background-check receipts.
    func summary() -> [[String: Any]] {
        var sections: [[String: Any]] = []
        for row in rows {
            switch row {
            case .heading(let title): sections.append(["section": title, "entries": [[String: Any]]()])
            case .visit(let visit):
                let entry: [String: Any] = ["title": visit.title, "address": visit.url.absoluteString,
                                            "selected": visit.id == selectedVisit?.id]
                if var last = sections.popLast() {
                    last["entries"] = (last["entries"] as? [[String: Any]] ?? []) + [entry]
                    sections.append(last)
                }
            }
        }
        return sections
    }
}

/// The history list: Return opens the selected page, Delete or Forward Delete removes it.
@MainActor
final class HistoryTableView: NSTableView {
    weak var owner: HistoryWindowController?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: owner?.openSelected()
        case 51, 117: owner?.deleteSelected()
        default: super.keyDown(with: event)
        }
    }

    // A double-click is read here rather than through `doubleAction`, whose tracking loop waits for a mouse-up
    // that a hidden window never receives.
    override func mouseDown(with event: NSEvent) {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, clicked >= 0, owner?.tableView(self, shouldSelectRow: clicked) == true {
            selectRowIndexes([clicked], byExtendingSelection: false)
            owner?.openSelected()
            return
        }
        super.mouseDown(with: event)
    }
}

/// One visit: the site's icon, the page's title (its address when it has none), and the site with the time.
@MainActor
final class HistoryCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("history.visit")
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    /// The site's icon as it is kept and the list's background it is drawn over, which Light and Dark change.
    private var artwork: NSImage?
    private var surface = NSColor.controlBackgroundColor

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11.5)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.alignment = .right
        detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, title, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.siteIconSize),
            icon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `artwork` is the site's kept icon, nil for a site that shows its letter; `surface` is the list's background,
    /// read in the list's `appearance`: a row just made is not in the list yet and has the app's.
    func show(_ visit: HistoryVisit, artwork: NSImage?, surface: NSColor, in appearance: NSAppearance) {
        self.artwork = artwork
        self.surface = surface
        icon.image = artwork.map { SiteIconPlate.image($0, on: surface, in: appearance) }
            ?? Theme.monogram(for: visit.url.host(), size: Theme.siteIconSize, rounded: true)
        let trimmed = visit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        title.stringValue = trimmed.isEmpty ? visit.url.absoluteString : trimmed
        let host = visit.url.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let time = visit.visitedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: .autoupdatingCurrent,
                                                              timeZone: .autoupdatingCurrent))
        detail.stringValue = "\(host) · \(time)"
        setAccessibilityLabel("\(title.stringValue), \(detail.stringValue)")
    }

    /// A row on show when its window turns dark, or light, draws its icon again for the new background.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let artwork { icon.image = SiteIconPlate.image(artwork, on: surface, in: effectiveAppearance) }
    }
}

extension BrowserWindowController {
    /// History > Show History (⌘Y): the History window on this window's profile.
    @objc func showHistory(_ sender: Any?) {
        application.showHistory(for: profileID)
    }
}

extension WebAppWindowController {
    @objc func showHistory(_ sender: Any?) {
        guard let profile = application.state.profileID(ofNode: nodeID) else { return }
        application.showHistory(for: profile)
    }
}

extension BrowserApplication {
    /// Shows the one History window on `profile`, making it the first time.
    @discardableResult
    func showHistory(for profile: ProfileID) -> HistoryWindowController {
        let controller = historyWindow ?? HistoryWindowController(application: self, profile: profile)
        historyWindow = controller
        controller.show(profile: profile)
        return controller
    }

    /// Records a committed page in its profile's history. History must never interrupt browsing: a library that
    /// cannot take the write (read-only, full) misses this visit, and the next one tries again.
    func recordHistory(_ url: URL, title: String, in profile: ProfileID) {
        _ = try? store.recordHistoryVisit(to: url, title: title, in: profile)
    }

    /// Gives a page's latest visit its new title, on the same terms as `recordHistory`.
    func retitleHistory(_ url: URL, title: String, in profile: ProfileID) {
        try? store.updateHistoryTitle(title, for: url, in: profile)
    }
}
