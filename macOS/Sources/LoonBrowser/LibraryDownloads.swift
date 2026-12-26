// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonRuntime
import UniformTypeIdentifiers

/// A row of the Library's Downloads: a day's heading, or a download.
enum LibraryRow {
    case heading(String)
    case file(ShelfItem)
}

extension ShelfItem {
    /// Whether the Library's `section` lists it. Media takes screenshots, page captures and the downloads that are
    /// pictures or movies, unless the download failed or was cancelled and left nothing to see; Downloads takes every
    /// download, so a downloaded picture is in both.
    func belongs(in section: LibrarySection) -> Bool {
        switch (section, self) {
        case (.archived, _): return false
        case (.media, .capture), (.media, .screenshot): return true
        case (.downloads, .capture), (.downloads, .screenshot): return false
        case (.downloads, .download): return true
        case (.media, .download(let download)):
            guard download.state == .finished || download.state == .inProgress,
                  let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
    }

    /// The section a new file opens the Library on.
    var section: LibrarySection { belongs(in: .media) ? .media : .downloads }
}

// MARK: - The Library on Downloads

extension ShelfController {
    func setUpDownloadsTable() {
        let table = view.downloads
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClickedDownload)
        table.onReturn = { [weak self] in self?.openSelected() }
        table.onMove = { [weak self] in self?.moveDownloadSelection(by: $0) }
        table.onKey = { [weak self] event in
            guard let self else { return false }
            return Self.performKey(event, on: self.selectedItem, in: self.browser)
        }
    }

    /// Lists `sections` again. The same rows restate the ones in view, keeping the selection and the scroll position.
    func reloadDownloads() {
        let old = rows.map(Self.key)
        rows = sections.flatMap { [.heading($0.title)] + $0.items.map(LibraryRow.file) }
        guard rows.map(Self.key) == old else { return view.downloads.reloadData() }
        view.downloads.enumerateAvailableRowViews { rowView, row in
            guard let item = downloadItem(at: row) else { return }
            (rowView.view(atColumn: 0) as? ShelfRowView)?.configure(item)
        }
    }

    private static func key(_ row: LibraryRow) -> String {
        switch row {
        case .heading(let title): title
        case .file(let item): item.id.uuidString
        }
    }

    func refreshDownloadRow(_ item: ShelfItem) {
        guard let row = downloadRow(of: item.id) else { return }
        rows[row] = .file(item)
        (view.downloads.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView)?.configure(item)
    }

    func downloadItem(at row: Int) -> ShelfItem? {
        guard rows.indices.contains(row), case .file(let item) = rows[row] else { return nil }
        return item
    }

    func downloadRow(of id: UUID) -> Int? {
        rows.firstIndex { if case .file(let item) = $0 { item.id == id } else { false } }
    }

    /// Moves the selection to the previous or next download, past headings, stopping at either end.
    private func moveDownloadSelection(by offset: Int) {
        let files = rows.indices.filter { downloadItem(at: $0) != nil }
        guard !files.isEmpty else { return }
        let current = files.firstIndex(of: view.downloads.selectedRow)
        let target = files[current.map { min(max($0 + offset, 0), files.count - 1) } ?? (offset > 0 ? 0 : files.count - 1)]
        view.downloads.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        // Above the first download is only its day's heading, which comes back into view with it.
        view.downloads.scrollRowToVisible(target == files.first ? 0 : target)
    }

    @objc private func openClickedDownload() { downloadItem(at: view.downloads.clickedRow).map(Self.open) }

    func displayNamesArrivedInDownloads(_ names: DisplayNames) {
        view.downloads.enumerateAvailableRowViews { rowView, row in
            guard let item = downloadItem(at: row), let cell = rowView.view(atColumn: 0) as? ShelfRowView,
                  let name = item.shortName(from: names, exists: item.fileExists), name != cell.nameLabel.stringValue else { return }
            cell.configure(item)
        }
    }

    /// Recolors the rows in view; `reload` restates their text.
    func restyleDownloads() {
        view.downloads.enumerateAvailableRowViews { rowView, _ in
            (rowView as? ShelfRowBackgroundView)?.accent = browser.sidebar.accent
            (rowView.view(atColumn: 0) as? DayHeadingView)?.apply(view.chrome)
        }
    }

    /// Every download row in view, top to bottom, for tests.
    func downloadRowStates() -> [RowState] { Self.rowStates(of: view.downloads) }

    /// What the file rows `table` has made show, top to bottom, for tests.
    static func rowStates(of table: NSTableView) -> [RowState] {
        (0..<table.numberOfRows).compactMap { row in
            guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView else { return nil }
            return RowState(
                id: cell.item?.id, name: cell.nameLabel.stringValue, site: cell.siteLine, status: cell.statusLabel.stringValue,
                details: cell.detailsLabel.isHidden ? nil : cell.detailsLabel.stringValue,
                progressHidden: cell.progress.isHidden, progress: cell.progress.isHidden ? nil : cell.progress.doubleValue,
                revealHidden: cell.revealButton.isHidden, cancelHidden: cell.cancelButton.isHidden,
                isSelected: table.selectedRowIndexes.contains(row))
        }
    }
}

extension ShelfController: ShelfRowOwner {
    func reveal(_ item: ShelfItem) { Self.reveal(item) }
    func cancel(_ item: ShelfItem) { Self.cancel(item, in: browser) }
    func menu(for item: ShelfItem) -> NSMenu { Self.menu(for: item, in: browser) }
    var rowSurface: NSColor? { view.chrome?.background }
    var displayNames: DisplayNames? { browser.context.displayNames }
}

extension ShelfController: NSTableViewDataSource, NSTableViewDelegate {
    private static let headingRowID = NSUserInterfaceItemIdentifier("DownloadHeadingRow")

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        downloadItem(at: row) == nil ? DayHeadingView.height : ShelfRowStyle.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { downloadItem(at: row) != nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard downloadItem(at: row) != nil else {
            return tableView.makeView(withIdentifier: Self.headingRowID, owner: nil) as? ArchiveHeadingRowView
                ?? { let view = ArchiveHeadingRowView(); view.identifier = Self.headingRowID; return view }()
        }
        let rowView = ShelfRowBackgroundView()
        rowView.sideInset = ShelfRowMetrics.library.sideInset
        rowView.accent = browser.sidebar.accent
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .heading(let title):
            let heading = tableView.makeView(withIdentifier: DayHeadingView.reuseID, owner: nil) as? DayHeadingView ?? DayHeadingView()
            heading.show(title, chrome: view.chrome)
            return heading
        case .file(let item):
            let cell = tableView.makeView(withIdentifier: ShelfRowView.reuseID, owner: nil) as? ShelfRowView ?? ShelfRowView(metrics: .library)
            cell.owner = self
            cell.configure(item)
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        downloadItem(at: row).flatMap(Self.pasteboardWriter)
    }
}
