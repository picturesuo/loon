// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ImageIO
import LoonCore
import LoonRuntime
import QuickLookThumbnailing
import UniformTypeIdentifiers
import WebKit

/// A page Loon saved as a picture with Capture Page, in the folder macOS saves screenshots in. Captures, like
/// downloads, are listed for the session they were made in; nothing is read back from disk at launch.
struct PageCapture: Identifiable, Equatable {
    let id = UUID()
    let profileID: ProfileID
    let file: URL
    let savedAt: Date
    /// The page's title and address when it was captured, which its row is named after.
    var pageTitle = ""
    var pageURL: URL?

    /// Writes a capture into `folder` as `name`, or as `name` with the first number from 2 that no file there has,
    /// such as "Tide tables 2.png", and returns the file. No file already there is replaced.
    nonisolated static func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for number in 1...999 {
            let candidate = number == 1 ? name : "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            let file = folder.appending(path: candidate, directoryHint: .notDirectory)
            do {
                try data.write(to: file, options: .withoutOverwriting)
                return file
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

/// One file of the File Library, which lists them all together: a download of this session, a page capture, or a
/// screenshot macOS saved while Loon runs.
@MainActor
enum ShelfItem {
    case download(DownloadCenter.Item)
    case capture(PageCapture)
    case screenshot(Screenshot)

    var id: UUID {
        switch self {
        case .download(let item): item.id
        case .capture(let capture): capture.id
        case .screenshot(let screenshot): screenshot.id
        }
    }

    var name: String {
        switch self {
        case .download(let item): item.filename
        case .capture(let capture): capture.file.lastPathComponent
        case .screenshot(let screenshot): screenshot.file.lastPathComponent
        }
    }

    /// The site the file came from, without `www.`: a download's web source, else its page's, or the captured page's.
    /// A file a page built itself comes from a blob: or data: address, so its page names the site.
    var site: String? {
        let candidates: [URL?] = switch self {
        case .download(let item): [item.sourceURL, item.pageURL]
        case .capture(let capture): [capture.pageURL]
        case .screenshot: []
        }
        guard let url = candidates.lazy.compactMap({ $0 }).first(where: { $0.scheme == "https" || $0.scheme == "http" }),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The row's short name, or nil while it is worked out: a capture's page name, or a tidied file name. The
    /// original file name stays in the tooltip and in search.
    /// `exists` is `fileExists`, which the caller has already read from disk.
    func shortName(from names: DisplayNames, exists: Bool) -> String? {
        switch self {
        case .capture(let capture) where !capture.pageTitle.isEmpty:
            return names.page(title: capture.pageTitle, url: capture.pageURL)?.name
        default:
            return names.file(id: id, filename: name, file: exists ? file : nil)
        }
    }

    /// The saved file, when there is one: a finished download's, a capture's or a screenshot's.
    var file: URL? {
        switch self {
        case .download(let item): item.state == .finished ? item.destination : nil
        case .capture(let capture): capture.file
        case .screenshot(let screenshot): screenshot.file
        }
    }

    var date: Date {
        switch self {
        case .download(let item): item.endedAt ?? item.startedAt
        case .capture(let capture): capture.savedAt
        case .screenshot(let screenshot): screenshot.takenAt
        }
    }

    /// Whether the file is where Loon put it, so it can be opened or shown in Finder.
    var fileExists: Bool { file.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false }

    /// What the row's icon is drawn from: a capture or a screenshot is a finished file from the start.
    var rowKey: RowKey {
        switch self {
        case .download(let item): item.rowKey
        case .capture(let capture): RowKey(id: capture.id, phase: .finished(capture.file))
        case .screenshot(let screenshot): RowKey(id: screenshot.id, phase: .finished(screenshot.file))
        }
    }

    var isInProgress: Bool {
        if case .download(let item) = self { return item.state == .inProgress }
        return false
    }

    var isFailed: Bool {
        if case .download(let item) = self, case .failed = item.state { return true }
        return false
    }

    /// What the second line says: progress, a failure, or when it was saved. `seconds` counts a file under a minute
    /// old in seconds ("35 seconds ago"), as Arc's library hover does, rather than saying Just now. `exists` is
    /// `fileExists`, which the caller has already read from disk.
    func status(exists: Bool, now: Date = Date(), seconds: Bool = false) -> String {
        if case .download(let item) = self {
            switch item.state {
            case .inProgress: return "\(Int(item.progress * 100))%"
            case .failed(let reason): return "Failed: \(reason)"
            case .cancelled: return "Cancelled"
            case .finished: break
            }
        }
        guard exists else { return "Moved or deleted" }
        let age = now.timeIntervalSince(date)
        // Under a second the formatter says "in 0 seconds".
        if age < (seconds ? 1 : 60) { return "Just now" }
        return ShelfItem.relative.localizedString(for: date, relativeTo: now)
    }

    /// What VoiceOver calls it after its name.
    var kind: String {
        switch self {
        case .download: "download"
        case .capture: "page capture"
        case .screenshot: "screenshot"
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    /// The saved file's size and kind, as Finder names them, read from that one file; none while there is no
    /// file to read, as for a download under way or a file moved since.
    func fileFacts() -> [String] {
        guard var file else { return [] }
        // A URL keeps the values it read until the run loop turns: read the file as it is now, as `status` does.
        file.removeAllCachedResourceValues()
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .localizedTypeDescriptionKey]) else { return [] }
        return [values.fileSize.map { ShelfItem.byteCount.string(fromByteCount: Int64($0)) },
                values.localizedTypeDescription].compactMap { $0 }
    }

    /// The saved file's size, for a finished download only: the recent files name a download's size, as a page
    /// capture's matters little.
    func downloadSize() -> String? {
        guard case .download = self, var file else { return nil }
        file.removeAllCachedResourceValues()
        return (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { ShelfItem.byteCount.string(fromByteCount: Int64($0)) }
    }

    private static let byteCount: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        // An empty file reads "0 bytes", not "Zero KB".
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()
}

/// What owns a file row: the recent files list or the Library's Downloads. A row asks it to act on its file and what its text sits on.
@MainActor
protocol ShelfRowOwner: AnyObject {
    func reveal(_ item: ShelfItem)
    func cancel(_ item: ShelfItem)
    func menu(for item: ShelfItem) -> NSMenu
    /// The color behind the rows, which their text is kept readable on.
    var rowSurface: NSColor? { get }
    /// The short names a row shows in place of its file name, nil to show the file name.
    var displayNames: DisplayNames? { get }
}

extension ShelfController {
    /// What one file row shows, as `rowStates()` reads it from its view.
    struct RowState: Equatable {
        var id: UUID?
        var name: String
        /// The site before the status, nil while it is hidden.
        var site: String? = nil
        var status: String
        /// The size after the status, nil while it is hidden.
        var details: String?
        var progressHidden: Bool
        /// The bar's value while it shows, nil while it is hidden.
        var progress: Double?
        var revealHidden: Bool
        var cancelHidden: Bool
        var isSelected: Bool
    }
}

/// A menu item that runs a closure, for menus built for one row.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(runClosure), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func runClosure() { run() }
}

/// The Library's Capture Page button: a filled pill with its symbol and title.
@MainActor
final class ShelfFooterButton: PillButton {
    static let height: CGFloat = 32

    init(title: String, symbol: String, label: String, id: String) {
        super.init(height: Self.height, padding: 24)
        self.title = title
        image = Theme.symbol(symbol, label, pointSize: 14, weight: .medium)
        imagePosition = .imageLeading
        imageHugsTitle = true
        // A borderless button draws an enabled title in mid grey, which on the filled pill reads as disabled;
        // a label tint keeps it primary, and AppKit still dims it while the button is disabled.
        contentTintColor = .labelColor
        font = .systemFont(ofSize: 12, weight: .medium)
        setAccessibilityLabel(label)
        toolTip = label
        identifier = NSUserInterfaceItemIdentifier(id)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The File Library's search: a filled field with 10 pt corners and no border, its text and buttons centered in
/// the taller field, and the system focus ring (the accent color) drawn around the fill when it has the keyboard.
@MainActor
final class ShelfSearchField: NSSearchField {
    static let height: CGFloat = 36
    static let corner: CGFloat = 10
    /// Where the text's rect starts, and the magnifier's center. The text itself draws 2 pt further in, which lines it up
    /// with the rows' titles under it.
    static let textLeading: CGFloat = 42, magnifierCenter: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        cell = ShelfSearchFieldCell(textCell: "")
        isBordered = false
        isBezeled = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .default
        font = .systemFont(ofSize: 13)
        cell?.isScrollable = true
        cell?.wraps = false
        lineBreakMode = .byTruncatingTail
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Set only when it differs: changing the placeholder while editing makes AppKit end and restart the editing.
    var placeholder: String {
        get { placeholderAttributedString?.string ?? "" }
        set {
            guard newValue != placeholder else { return }
            placeholderAttributedString = NSAttributedString(string: newValue, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: font ?? NSFont.systemFont(ofSize: 13),
            ])
        }
    }

    /// The fill covers the whole bounds, so the frame AppKit lines up must be the bounds; the search field's
    /// default insets would push the pill past the heading's edges.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        Theme.controlFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner).fill()
        super.draw(dirtyRect)
    }
}

/// Centers the text, the magnifier and the clear button in the field's height; the borderless cell would
/// otherwise put the text line at the top.
final class ShelfSearchFieldCell: NSSearchFieldCell {
    private func centered(_ rect: NSRect, in bounds: NSRect) -> NSRect {
        var rect = rect
        rect.origin.y = bounds.minY + ((bounds.height - rect.height) / 2).rounded()
        return rect
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        var text = super.searchTextRect(forBounds: rect)
        text.size.width -= max(0, rect.minX + ShelfSearchField.textLeading - text.minX)
        text.origin.x = max(text.minX, rect.minX + ShelfSearchField.textLeading)
        text.size.height = min(rect.height, ceil((font ?? NSFont.systemFont(ofSize: 13)).boundingRectForFont.height))
        return centered(text, in: rect)
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        var button = centered(super.searchButtonRect(forBounds: rect), in: rect)
        button.origin.x = rect.minX + ShelfSearchField.magnifierCenter - (button.width / 2).rounded()
        return button
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        centered(super.cancelButtonRect(forBounds: rect), in: rect)
    }

    // The field editor goes where the text is drawn; given the whole frame, it and its placeholder would start
    // at the field's leading edge, over the magnifier, and at the top of the taller field.
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: searchTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                       event: NSEvent?) {
        super.edit(withFrame: searchTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                   event: event)
    }

    override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect { cellFrame }

    override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSBezierPath(roundedRect: cellFrame, xRadius: ShelfSearchField.corner, yRadius: ShelfSearchField.corner).fill()
    }
}

/// The date filter: a pop-up menu (All Dates, Today, Last 7 Days, the current one checked) drawn as a filled pill
/// with a filter glyph and the word Filter. Once it filters, the pill names the choice and takes the space's accent.
@MainActor
final class ShelfDateFilterButton: NSPopUpButton {
    // In the Library's Tab loop even with Keyboard Navigation off, as the rail and Back are.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    var accent: NSColor = .controlAccentColor { didSet { if accent != oldValue { needsDisplay = true } } }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let inset: CGFloat = 10, gap: CGFloat = 5

    init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        focusRingType = .default
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isFiltering: Bool { indexOfSelectedItem > 0 }

    /// The pill fills its bounds; the pop-up button's default insets would let it overhang the heading's edge
    /// and close the gap beside the search pill.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    /// Redraws and resizes for the current choice, which AppKit can change without asking for either.
    func choiceChanged() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var ink: NSColor { isFiltering ? accent : .labelColor }
    private var titleText: NSAttributedString {
        NSAttributedString(string: isFiltering ? titleOfSelectedItem ?? "" : "Filter", attributes: [.font: Self.font, .foregroundColor: ink])
    }
    private static let glyph = Theme.symbol("line.3.horizontal.decrease", "Filter", pointSize: 12, weight: .semibold)

    override var intrinsicContentSize: NSSize {
        let glyph = Self.glyph?.size.width ?? 0
        return NSSize(width: ceil(Self.inset + glyph + Self.gap + titleText.size().width + Self.inset), height: ShelfSearchField.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: ShelfSearchField.corner, yRadius: ShelfSearchField.corner)
        (isFiltering ? accent.withAlphaComponent(0.16) : Theme.controlFill).setFill()
        shape.fill()
        if isHighlighted {
            Theme.hoverFill.setFill()
            shape.fill()
        }
        var x = Self.inset
        if let glyph = Self.glyph.map({ Self.tinted($0, ink) }) {
            glyph.draw(in: NSRect(x: x, y: (bounds.midY - glyph.size.height / 2).rounded(), width: glyph.size.width, height: glyph.size.height))
            x += glyph.size.width + Self.gap
        }
        let text = titleText, size = text.size()
        text.draw(at: NSPoint(x: x, y: (bounds.midY - size.height / 2).rounded()))
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: ShelfSearchField.corner, yRadius: ShelfSearchField.corner).fill()
    }

    /// A template symbol in one color; drawing it directly would use black whatever the appearance.
    nonisolated static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            // Replaces the symbol's black, which would show through a translucent ink drawn over it.
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

/// A list of file rows, the recent files' and the Library's Downloads: Return opens the chosen file, and Escape puts the
/// list away.
@MainActor
final class ShelfTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// Moves the selection by one row, for a list whose headings the arrows pass over.
    var onMove: ((Int) -> Void)?
    /// Offered each key first (`ShelfController.performKey`); true for one it took.
    var onKey: ((NSEvent) -> Bool)?
    /// Calls of `reloadData`, for tests.
    private(set) var reloadDataCount = 0

    override func reloadData() {
        reloadDataCount += 1
        super.reloadData()
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        switch event.keyCode {
        case 36, 76: onReturn?()
        case 53: onDismiss?()
        case 125 where onMove != nil: onMove?(1)
        case 126 where onMove != nil: onMove?(-1)
        default: super.keyDown(with: event)
        }
    }

    // A key with Command is offered here, to every view in the window, before it reaches the one with the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    // A Tab stop even with Keyboard Navigation off, as the Library's other lists are.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView,
              let item = cell.item, let owner = cell.owner else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return owner.menu(for: item)
    }
}

/// Where a file row puts its picture and text, at Arc's sizes for each list.
@MainActor
struct ShelfRowMetrics {
    /// The picture's side and corner, and how far it and the title sit from the list's leading edge.
    var tileSide: CGFloat, tileCorner: CGFloat, tileLeading: CGFloat, titleLeading: CGFloat
    /// Whether the picture sits on a faint tile.
    var fillsTile: Bool
    /// How far the row's buttons stay from the list's trailing edge.
    var trailing: CGFloat
    /// How far the selection and hover sit in from each side of the list.
    var sideInset: CGFloat
    private var fileIcon: CGFloat, thumbnail: CGFloat

    static let recent = ShelfRowMetrics(tileSide: 40, tileCorner: 6, tileLeading: 8, titleLeading: 60, fillsTile: true,
                                        trailing: 8, sideInset: 4, fileIcon: 30, thumbnail: 34)
    static let library = ShelfRowMetrics(tileSide: 24, tileCorner: 3, tileLeading: 18, titleLeading: 52, fillsTile: false,
                                         trailing: 14, sideInset: LibraryView.fieldInset, fileIcon: 24, thumbnail: 24)

    func iconSide(_ fit: ShelfRowView.IconFit) -> CGFloat {
        switch fit {
        case .fileIcon: fileIcon
        case .thumbnail: thumbnail
        case .fill: tileSide
        }
    }
}

/// How a file row is drawn in the sidebar: its rounded selection and hover, and text kept readable on them.
@MainActor
enum ShelfRowStyle {
    static let rowHeight: CGFloat = 56
    static let corner: CGFloat = 10
    static let tileFill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.045), dark: NSColor.white.withAlphaComponent(0.045))

    /// The accent's strength behind a selected row: higher in Dark, where the same strength reads fainter, and
    /// higher again while the list has the keyboard.
    nonisolated static func selectionAlpha(dark: Bool, focused: Bool) -> CGFloat {
        switch (dark, focused) {
        case (false, false): 0.14
        case (false, true): 0.20
        case (true, false): 0.27
        case (true, true): 0.36
        }
    }

    /// What a row's text sits on: `background` (the sidebar's estimated color under the recent files), else the
    /// window background, with the selection over it when the row is selected.
    static func surface(accent: NSColor, appearance: NSAppearance, selected: Bool, focused: Bool,
                        background: NSColor? = nil) -> NSColor {
        var base = NSColor.gray, tint = accent
        appearance.performAsCurrentDrawingAppearance {
            base = (background ?? NSColor.windowBackgroundColor).usingColorSpace(.sRGB) ?? .gray
            tint = accent.usingColorSpace(.sRGB) ?? accent
        }
        guard selected else { return base }
        return SidebarChrome.composite(tint.withAlphaComponent(selectionAlpha(dark: Theme.isDark(appearance), focused: focused)),
                                       over: base)
    }

    struct Ink: Equatable {
        /// The status and size.
        var secondary: NSColor
        /// A failed download's status.
        var failure: NSColor
    }

    /// The secondary text and a failure's red over `surface`, each moved toward the label color only as far as
    /// 4.5:1 needs. systemRed alone reads about 3.6:1 on a light surface, so the failure's red darkens there.
    static func ink(over surface: NSColor, appearance: NSAppearance) -> Ink {
        var label = NSColor.black, red = NSColor.red
        appearance.performAsCurrentDrawingAppearance {
            label = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
            red = NSColor.systemRed.usingColorSpace(.sRGB) ?? .red
        }
        func readable(_ color: NSColor) -> Bool {
            SidebarChrome.contrast(SidebarChrome.composite(color, over: surface), surface) >= SidebarChrome.minimumContrast
        }
        var alpha: CGFloat = 0.55
        while alpha < 1, !readable(label.withAlphaComponent(alpha)) { alpha = min(1, alpha + 0.05) }
        // Stopping three quarters of the way to the label keeps a failure red: over the tinted sidebar with a
        // selection on it, Light needs most of the way, and all of it would be black.
        var failure = red, toward: CGFloat = 0
        while toward < 0.75, !readable(failure) {
            toward = min(1, toward + 0.05)
            failure = SidebarChrome.mix(red, label, toward)
        }
        return Ink(secondary: label.withAlphaComponent(alpha), failure: failure)
    }
}

/// A file row's background: the hover fill and the selection, rounded and inset from the list's sides.
/// It tells its cell what it shows, so the cell can show
/// Show in Finder and keep its text readable on the selection.
@MainActor
final class ShelfRowBackgroundView: NSTableRowView {
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true; restateCell() } }
    private(set) var isHovering = false
    var sideInset = ShelfRowMetrics.recent.sideInset

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        needsDisplay = true
        restateCell()
    }

    private var cell: ShelfRowView? { subviews.lazy.compactMap { $0 as? ShelfRowView }.first }

    /// AppKit can mark a new row selected before it adds the row's cell, and a reused cell remembers its last
    /// row, so a cell learns the row's state when it arrives.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview is ShelfRowView { restateCell() }
    }

    private func restateCell() {
        cell?.setRowState(selected: isSelected, focused: isSelected && isEmphasized, hovering: isHovering, accent: accent)
    }

    /// The row inset from the list's sides.
    var bodyRect: NSRect { bounds.insetBy(dx: sideInset, dy: 0) }

    private var bodyShape: NSBezierPath {
        NSBezierPath(roundedRect: bodyRect, xRadius: ShelfRowStyle.corner, yRadius: ShelfRowStyle.corner)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovering, !isSelected else { return }
        Theme.hoverFill.setFill()
        bodyShape.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Translucent, so the sidebar's material still shows through the selection.
        let alpha = ShelfRowStyle.selectionAlpha(dark: Theme.isDark(effectiveAppearance), focused: isEmphasized)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            (accent.usingColorSpace(.sRGB) ?? accent).withAlphaComponent(alpha).setFill()
        }
        bodyShape.fill()
    }

    /// AppKit emphasizes the selection while the list has the keyboard in the key window.
    override var isEmphasized: Bool { didSet { needsDisplay = true; restateCell() } }
    override var isSelected: Bool { didSet { restateCell() } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        restateCell()
    }
}

/// A row's round button, Show in Finder or Cancel Download: its glyph on a faint disc that darkens while pressed.
/// The pointer's only: Tab never stops on it. From the keyboard ⌘Return and Delete do the same for the chosen file
/// (`ShelfController.performKey`).
@MainActor
final class ShelfRowButton: NSButton {
    static let side: CGFloat = 26

    init(symbol: String, label: String, id: String, glyphSize: CGFloat) {
        super.init(frame: .zero)
        image = Theme.symbol(symbol, label, pointSize: glyphSize, weight: .medium)
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel(label)
        toolTip = label
        identifier = NSUserInterfaceItemIdentifier(id)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // A borderless button keeps its bezel's alignment insets, which made the 26 pt frame 26.5 by 30.5 and the
    // disc an oval.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        let disc = NSBezierPath(ovalIn: bounds)
        Theme.controlFill.setFill()
        disc.fill()
        if isHighlighted {
            Theme.hoverFill.setFill()
            disc.fill()
        }
        super.draw(dirtyRect)
    }
}

/// A download's progress: a 3 pt accent bar on a faint track.
@MainActor
final class ShelfProgressBar: NSView {
    static let height: CGFloat = 3
    var doubleValue: Double = 0 {
        didSet {
            guard doubleValue != oldValue else { return }
            needsDisplay = true
            setAccessibilityValue(NSNumber(value: doubleValue))
        }
    }
    var accent = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityMinValue(NSNumber(value: 0))
        setAccessibilityMaxValue(NSNumber(value: 1))
        setAccessibilityValue(NSNumber(value: 0))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        Theme.controlFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let filled = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width * min(1, max(0, doubleValue)), height: bounds.height)
        guard filled.width > 0 else { return }
        accent.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}

/// The square behind a file's picture: a faint rounded tile that also clips a page capture's corner to its shape.
@MainActor
final class ShelfIconTile: NSView {
    private let isFilled: Bool

    init(corner: CGFloat, isFilled: Bool = true) {
        self.isFilled = isFilled
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = corner
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isFilled ? ShelfRowStyle.tileFill.cgColor : nil
        }
    }
}

/// One file's row: the file's icon or a small picture of it, its name, and its state or age,
/// followed by a finished download's size; Show in Finder while the file is there and the row is pointed at or
/// selected, Cancel while it downloads.
@MainActor
final class ShelfRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ShelfRow")
    /// The side, in page points, of the square at a page capture's top-left corner its thumbnail shows. Fitting
    /// a whole 1280 pt page in the 40 pt tile shrinks it about 32 times, to a nearly blank sheet; this corner
    /// shrinks four times, so a heading or logo there stays legible.
    nonisolated static let captureCornerSide: CGFloat = 160
    /// How large the icon is drawn on its tile: a file type's icon with room around it, a Quick Look picture a
    /// little larger, and a page capture's corner filling the tile.
    enum IconFit { case fileIcon, thumbnail, fill }
    private let metrics: ShelfRowMetrics
    let tile: ShelfIconTile
    let icon = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    /// The site the file came from and its dot, before the status. Made for the first site a row shows: carrying
    /// them hidden in every row's line made opening the panel about 15 % slower.
    private var siteLabels: (label: NSTextField, separator: NSTextField)?
    /// The site and size `configure` gave the row. Each shows only where it fits whole (`fitLine`).
    private var wantedSite: String?
    private var wantedSize: String?
    /// The status line: site, status, then size and kind.
    private let line = NSStackView()
    private let detailsSeparator = NSTextField(labelWithString: "·")
    let detailsLabel = NSTextField(labelWithString: "")
    let progress = ShelfProgressBar()
    let revealButton = ShelfRowButton(symbol: "folder", label: "Show in Finder", id: "shelf.reveal", glyphSize: 12)
    private var textBeforeButtons: NSLayoutConstraint!
    /// In the same place as Show in Finder, which a download in progress does not have yet.
    let cancelButton = ShelfRowButton(symbol: "xmark", label: "Cancel Download", id: "shelf.cancel", glyphSize: 9)
    private(set) var item: ShelfItem?
    private(set) var iconFit = IconFit.fileIcon
    /// The item and phase the icon was drawn for.
    private var iconKey: RowKey?
    /// Whether the file was there when the row was last configured: read once per update, never on hover.
    private var fileIsThere = false
    weak var owner: ShelfRowOwner?
    private var thumbnailRequest: QLThumbnailGenerator.Request?
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!
    /// What the row's background shows, as it last said.
    private var isRowSelected = false
    private var isRowFocused = false
    private var isRowHovered = false
    private var accent = NSColor.controlAccentColor

    init(metrics: ShelfRowMetrics = .recent) {
        self.metrics = metrics
        tile = ShelfIconTile(corner: metrics.tileCorner, isFilled: metrics.fillsTile)
        super.init(frame: .zero)
        identifier = Self.reuseID
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        nameLabel.font = .systemFont(ofSize: 14)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // On a narrow sidebar the size gives way before the status it follows; a dot never does.
        for (label, resistance) in [(statusLabel, NSLayoutConstraint.Priority.defaultLow), (detailsSeparator, .defaultHigh),
                                    (detailsLabel, NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue - 1))] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(resistance, for: .horizontal)
        }
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        revealButton.target = self
        revealButton.action = #selector(reveal)
        revealButton.isHidden = true
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.isHidden = true
        for label in [statusLabel, detailsSeparator, detailsLabel] { line.addArrangedSubview(label) }
        line.orientation = .horizontal
        line.spacing = 3
        line.detachesHiddenViews = true
        let text = NSStackView(views: [nameLabel, line])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        // A stack hugs at 250, above the labels' compression resistance, so without this it squeezes them to a
        // sliver even when the row has room. It must hug below the weakest label, the site at 248: at a tie Auto
        // Layout may squeeze either, and the site went missing.
        for stack in [line, text] { stack.setHuggingPriority(NSLayoutConstraint.Priority(247), for: .horizontal) }
        text.translatesAutoresizingMaskIntoConstraints = false
        let body = NSView()
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        for view in [tile, text, progress, revealButton, cancelButton] { body.addSubview(view) }
        let edge = metrics.trailing
        textBeforeButtons = text.trailingAnchor.constraint(lessThanOrEqualTo: revealButton.leadingAnchor, constant: -6)
        iconWidth = icon.widthAnchor.constraint(equalToConstant: metrics.iconSide(iconFit))
        iconHeight = icon.heightAnchor.constraint(equalToConstant: metrics.iconSide(iconFit))
        NSLayoutConstraint.activate([
            body.heightAnchor.constraint(equalToConstant: ShelfRowStyle.rowHeight),
            body.leadingAnchor.constraint(equalTo: leadingAnchor), body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
            tile.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: metrics.tileLeading),
            tile.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: metrics.tileSide),
            tile.heightAnchor.constraint(equalToConstant: metrics.tileSide),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            iconWidth, iconHeight,
            text.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: metrics.titleLeading),
            text.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor, constant: -edge),
            textBeforeButtons,
            progress.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: revealButton.leadingAnchor, constant: -6),
            progress.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 4),
            progress.heightAnchor.constraint(equalToConstant: ShelfProgressBar.height),
            revealButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -edge),
            revealButton.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -edge),
            cancelButton.centerYAnchor.constraint(equalTo: body.centerYAnchor),
        ])
        textField = nameLabel
        imageView = icon
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The row's background says what it shows: the selection (with the keyboard or without) and the pointer.
    func setRowState(selected: Bool, focused: Bool, hovering: Bool, accent: NSColor) {
        isRowSelected = selected
        isRowFocused = focused
        isRowHovered = hovering
        self.accent = accent
        applyInk()
        updateButtons()
    }

    /// The site shown before the status, nil while it is hidden.
    var siteLine: String? { siteLabels.flatMap { $0.label.isHidden ? nil : $0.label.stringValue } }
    /// The label showing the site, nil until the row first shows one.
    var siteLabel: NSTextField? { siteLabels?.label }

    /// Sets only what changed: setting a label lays the row out again, even to the text it already shows.
    private func showSite(_ site: String?) {
        wantedSite = site
        guard let site else { return }
        let labels = siteLabels ?? makeSiteLabels()
        if labels.label.stringValue != site { labels.label.stringValue = site }
    }

    private func setShown(_ shown: Bool, _ views: [NSView]) {
        for view in views where view.isHidden == shown { view.isHidden = !shown }
    }

    /// Where the whole line does not fit, the size gives way first and then the site, each whole with its dot, so the
    /// age always shows whole: cut short, one row read "127.…" under a row that showed "127.0.0.1". Decided from the
    /// texts `configure` set last, so a row drawn again shows what a new row shows.
    private func fitLine() {
        let site: [NSView] = wantedSite == nil ? [] : siteLabels.map { [$0.label, $0.separator] } ?? []
        let size: [NSView] = wantedSize == nil ? [] : [detailsSeparator, detailsLabel]
        if site.isEmpty { setShown(false, siteLabels.map { [$0.label, $0.separator] } ?? []) }
        if size.isEmpty { setShown(false, [detailsSeparator, detailsLabel]) }
        let buttons = textBeforeButtons.isActive ? ShelfRowButton.side + 6 : 0
        let room = bounds.width - metrics.titleLeading - metrics.trailing - buttons
        // A row not yet given its width is fitted when it is laid out.
        guard room > 0 else { return }
        func fits(_ parts: [NSView]) -> Bool {
            parts.reduce(0) { $0 + $1.intrinsicContentSize.width } + line.spacing * CGFloat(parts.count - 1) <= room
        }
        let shown = [(site, size), (site, []), ([], size)].first { fits($0.0 + [statusLabel] + $0.1) } ?? ([], [])
        setShown(!shown.0.isEmpty, siteLabels.map { [$0.label, $0.separator] } ?? [])
        setShown(!shown.1.isEmpty, [detailsSeparator, detailsLabel])
    }

    override func layout() {
        fitLine()
        super.layout()
    }

    private func makeSiteLabels() -> (label: NSTextField, separator: NSTextField) {
        let labels = (label: NSTextField(labelWithString: ""), separator: NSTextField(labelWithString: "·"))
        for label in [labels.label, labels.separator] {
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
        }
        labels.label.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue - 2),
                                                             for: .horizontal)
        line.insertArrangedSubview(labels.label, at: 0)
        line.insertArrangedSubview(labels.separator, at: 1)
        siteLabels = labels
        applyInk()
        return labels
    }

    /// The text's colors, readable (4.5:1) on the sidebar or on the selection, in the current appearance.
    private func applyInk() {
        let appearance = effectiveAppearance
        let ink = ShelfRowStyle.ink(over: ShelfRowStyle.surface(accent: accent, appearance: appearance, selected: isRowSelected,
                                                                 focused: isRowFocused, background: owner?.rowSurface),
                                    appearance: appearance)
        statusLabel.textColor = item?.isFailed == true ? ink.failure : ink.secondary
        for label in [siteLabels?.label, siteLabels?.separator, detailsSeparator, detailsLabel] { label?.textColor = ink.secondary }
        revealButton.contentTintColor = ink.secondary
        cancelButton.contentTintColor = ink.secondary
        progress.accent = accent
    }

    /// Show in Finder while there is a file and the row is pointed at or selected (a selected row in the list
    /// with the keyboard is the focused one); Cancel for as long as the download runs.
    private func updateButtons() {
        guard let item else { return }
        revealButton.isHidden = !(fileIsThere && (isRowSelected || isRowHovered))
        cancelButton.isHidden = !item.isInProgress
        // The text runs to the row's edge while no button shows: in a 180 pt sidebar the button's room is
        // what a download's size needs.
        textBeforeButtons.isActive = !(revealButton.isHidden && cancelButton.isHidden)
        fitLine()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyInk()
    }

    func configure(_ item: ShelfItem) {
        // The icon follows the item and its phase: the file type while it downloads, then the file (D12).
        let changed = iconKey != item.rowKey
        self.item = item
        applyInk()
        let exists = item.fileExists
        fileIsThere = exists
        let shown = owner?.displayNames.flatMap { item.shortName(from: $0, exists: exists) } ?? item.name
        nameLabel.stringValue = shown
        let site = item.site
        // A failure's reason needs the whole line; VoiceOver still names the site.
        showSite(item.isFailed ? nil : site)
        let status = item.status(exists: exists, seconds: true)
        statusLabel.stringValue = status
        let size = item.downloadSize()
        detailsLabel.stringValue = size ?? ""
        wantedSize = size
        revealButton.setAccessibilityLabel("Show \(item.name) in Finder")
        if case .download(let download) = item, download.state == .inProgress {
            progress.isHidden = false
            progress.doubleValue = download.progress
        } else {
            progress.isHidden = true
        }
        updateButtons()
        fitLine()
        needsLayout = true
        setAccessibilityElement(true)
        setAccessibilityLabel([shown, item.kind, site, status, size].compactMap { $0 }.joined(separator: ", "))
        // The original file name stays readable here, whatever the row shows.
        toolTip = exists ? "\(item.name)\nDouble-click to open" : item.name
        if changed || icon.image == nil {
            iconKey = item.rowKey
            showIcon(for: item, exists: exists)
        }
    }

    private func show(_ image: NSImage, fit: IconFit) {
        icon.image = image
        iconFit = fit
        iconWidth.constant = metrics.iconSide(fit)
        iconHeight.constant = metrics.iconSide(fit)
    }

    /// The file type's icon at once, then a small picture of the file itself: a page capture's top-left corner,
    /// filling the tile, or what Quick Look makes of any other file.
    private func showIcon(for item: ShelfItem, exists: Bool) {
        if let request = thumbnailRequest { QLThumbnailGenerator.shared.cancel(request) }
        thumbnailRequest = nil
        let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        guard exists, let file = item.file else {
            show(NSWorkspace.shared.icon(for: type), fit: .fileIcon)
            return
        }
        show(NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)), fit: .fileIcon)
        let scale = window?.backingScaleFactor ?? 2
        let id = item.id
        if case .capture = item {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let corner = Self.pageCorner(of: file, pixels: Int(48 * scale)) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.item?.id == id else { return }
                        // The tile rounds its corners; a frame of its own would show inside them.
                        self.show(NSImage(cgImage: corner, size: NSSize(width: 48, height: 48)), fit: .fill)
                    }
                }
            }
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 48, height: 48), scale: scale,
                                                   representationTypes: .thumbnail)
        thumbnailRequest = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.nsImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.item?.id == id else { return }
                    self.show(Self.framedThumbnail(image), fit: .thumbnail)
                }
            }
        }
    }

    /// The top-left `side` by `side` points of a page capture (all of a smaller side), drawn into `pixels` square.
    /// A capture is saved at the screen's scale, which its PNG records as its resolution, so the corner covers
    /// the same part of the page on any screen. Drawn small here, off the main thread: the cropped image alone
    /// would keep the whole decoded page in memory for as long as the row shows it.
    nonisolated static func pageCorner(of file: URL, side: CGFloat = captureCornerSide, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let page = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelsPerPoint = max(1, ((properties?[kCGImagePropertyDPIWidth] as? Double) ?? 72) / 72)
        let edge = min(page.width, page.height, Int((side * pixelsPerPoint).rounded()))
        // CGImage counts rows from the top, so y 0 is the page's top edge.
        guard edge > 0, let corner = page.cropping(to: CGRect(x: 0, y: 0, width: edge, height: edge)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(corner, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        return context.makeImage()
    }

    /// A picture of the file aspect-fitted in the icon's box, with rounded corners and a hairline edge, so it
    /// reads as a small framed picture next to file icons, which carry their own padding. Nonisolated, so its
    /// drawing handler is too: AppKit may draw an image on any thread.
    nonisolated static func framedThumbnail(_ image: NSImage, box: CGFloat = 48) -> NSImage {
        let s = min(box / max(image.size.width, 1), box / max(image.size.height, 1))
        let size = NSSize(width: (image.size.width * s).rounded(), height: (image.size.height * s).rounded())
        return NSImage(size: size, flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.separatorColor.setStroke()
            shape.lineWidth = 0.5
            shape.stroke()
            return true
        }
    }

    @objc func reveal() { item.map { owner?.reveal($0) } }
    /// The same cancel as the row's menu.
    @objc func cancel() { item.map { owner?.cancel($0) } }
}

/// The space bar's File Library button: a click opens the File Library, and resting the pointer on it shows the
/// recent files. It fills a ring while files download and shows a dot for a file that finished, a capture saved
/// or a screenshot taken, while neither was showing.
@MainActor
final class TrayButton: BarButton {
    /// The pointer came onto the button (true) or left it (false).
    var onHover: ((Bool) -> Void)?
    /// Progress of the downloads under way, nil when none is.
    var progressValue: Double? { didSet { if progressValue != oldValue { needsDisplay = true; updateAccessibility() } } }
    var hasUnseen = false { didSet { if hasUnseen != oldValue { needsDisplay = true; updateAccessibility() } } }
    var tint: NSColor = .secondaryLabelColor { didSet { contentTintColor = tint } }
    var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }

    init() {
        super.init(side: BarButtonFill.buttonSide)
        trackPointer([.mouseEnteredAndExited, .activeInKeyWindow])
        image = Theme.symbol("tray.and.arrow.down", "File Library", pointSize: 14, weight: .medium)
        imagePosition = .imageOnly
        setButtonType(.pushOnPushOff)
        identifier = NSUserInterfaceItemIdentifier("spaces.downloads")
        // No tooltip: resting on the button shows the recent files, which a tooltip would cover.
        setAccessibilityHelp("Show screenshots, downloads and archived tabs")
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    private func updateAccessibility() {
        setAccessibilityLabel("File Library")
        var value: [String] = []
        if let progressValue { value.append("downloading, \(Int(progressValue * 100)) percent") }
        if hasUnseen { value.append("new") }
        setAccessibilityValue(value.isEmpty ? nil : value.joined(separator: ", "))
    }

    override func draw(_ dirtyRect: NSRect) {
        if state == .on || progressValue != nil {
            (progressValue == nil ? Theme.hoverFill : accent.withAlphaComponent(0.2)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: BarButtonFill.cornerRadius, yRadius: BarButtonFill.cornerRadius).fill()
        }
        super.draw(dirtyRect)
        if let progressValue {
            let ring = NSBezierPath()
            let center = NSPoint(x: bounds.midX, y: bounds.midY), radius = min(bounds.width, bounds.height) / 2 - 1.5
            ring.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * max(0.04, progressValue), clockwise: true)
            ring.lineWidth = 2
            accent.setStroke()
            ring.stroke()
        }
        if hasUnseen {
            accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 8, y: isFlipped ? 2 : bounds.maxY - 8, width: 6, height: 6)).fill()
        }
    }
}

// MARK: - Window

extension BrowserWindowController {
    /// The window's Library, made the first time it opens.
    var library: ShelfController {
        if let shelf { return shelf }
        let made = ShelfController(browser: self)
        shelf = made
        return made
    }

    /// Gives the tabs their place back for something that is about to use them, if the Library has it.
    func closeLibrary() { shelf?.close(restoringFocus: false) }

    /// View > Show File Library (⌥⌘L), a click on the strip's File Library button and the launcher: opens the Library on
    /// the section it showed last or a new file's, or returns to the tabs while it is open.
    @objc func toggleLibrary(_ sender: Any?) { library.toggle() }

    /// View > Show Downloads (⇧⌘J) and the launcher: opens the Library on Downloads, or returns to the tabs from there.
    @objc func showDownloads(_ sender: Any?) {
        if library.isOpen, library.section == .downloads { library.close(restoringFocus: true) } else { library.show(.downloads) }
    }

    /// The window's recent files, made the first time the pointer rests on the File Library button.
    var recentFilesList: RecentFilesController {
        if let recentFiles { return recentFiles }
        let made = RecentFilesController(browser: self)
        recentFiles = made
        return made
    }

    /// A download of this window's profile changed: the Library, the recent files and the button follow, and one that
    /// finished unseen hovers over the button.
    func downloadDidChange(_ item: DownloadCenter.Item) {
        guard item.profileID == profileID else { return }
        if item.state == .finished, shelf?.isShowing(.download(item)) != true, recentFiles?.isOpen != true,
           unseenDownloads.insert(item.id).inserted {
            hover(item)
        }
        updateTray() // Adoption updates the affordance before laying out rows or requesting thumbnails.
        shelf?.refresh(item)
        recentFiles?.refresh(item)
    }

    /// A capture or a screenshot joined this window's File Library: an open Library or recent list lists it again,
    /// the Library choosing it when `choosing`; otherwise the button's dot says there is something new.
    func fileJoinedLibrary(_ id: UUID, choosing: Bool) {
        recentFiles?.reload()
        if let shelf, shelf.isOpen {
            shelf.reload()
            if choosing, let path = shelf.indexPath(of: id) { shelf.select(path) }
        }
        // Captures and screenshots are both Media's.
        if shelf.map({ $0.isOpen && $0.section == .media }) != true, recentFiles?.isOpen != true {
            unseenDownloads.insert(id)
            updateTray()
        }
    }

    func markDownloadsSeen() {
        unseenDownloads.removeAll()
        updateTray()
    }

    /// The button's ring (downloads under way) and dot (something new to look at, once its picture has gone in).
    func updateTray() {
        let running = application.downloads.items(for: profileID).filter { $0.state == .inProgress }
        let bar = sidebar.spaceBar
        let button = bar.trayButton
        button.progressValue = running.isEmpty ? nil : running.map(\.progress).reduce(0, +) / Double(running.count)
        // A file seen meanwhile, in the recent files or the Library, needs its picture no longer.
        hoveringFiles.removeAll { hover in
            guard !unseenDownloads.contains(hover.id) else { return false }
            hover.dismiss()
            return true
        }
        button.hasUnseen = !unseenDownloads.subtracting(hoveringFiles.map(\.id)).isEmpty
        button.accent = sidebar.accent
    }

    /// Whether Capture Page has a page to capture: a live page on screen with the keyboard, which is an open Peek's
    /// page while one shows.
    var canCapturePage: Bool {
        guard let peek = linkPeek?.tab else { return focusedPane.canFind }
        return peek.pageView != nil && !peek.isCrashed && peek.pageError == nil
    }

    /// File > Capture Page, the Library's Capture Page and the launcher: saves a picture of the page with the keyboard
    /// as a PNG at once, named after the page, in the folder macOS saves screenshots in. The saved file joins the
    /// File Library.
    @objc func capturePage(_ sender: Any?) {
        guard canCapturePage, let tab = linkPeek?.tab ?? selectedTab, let page = tab.pageView else { return }
        let profile = profileID
        let name = Self.captureName(for: tab.displayTitle)
        let pageTitle = tab.title, pageURL = tab.url
        let afterScreenUpdates = window?.isVisible == true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let image = try await page.pagePicture(afterScreenUpdates: afterScreenUpdates)
                guard let data = Self.png(of: image) else { throw CocoaError(.fileWriteUnknown) }
                guard let folder = self.application.captureFolder else { return }
                // A network volume or a folder permission prompt must not block the browser's main thread.
                let destination = try await Task.detached(priority: .userInitiated) {
                    try PageCapture.write(data, named: name, in: folder)
                }.value
                let capture = PageCapture(profileID: profile, file: destination, savedAt: Date(),
                                          pageTitle: pageTitle, pageURL: pageURL)
                self.application.captures.append(capture)
                for window in self.application.windows where window.profileID == profile {
                    window.fileJoinedLibrary(capture.id, choosing: window === self)
                }
                // No sheet named the place, so the notice does.
                let folderName = FileManager.default.displayName(atPath: folder.path(percentEncoded: false))
                self.sidebar.showNotice("Saved “\(destination.lastPathComponent)” to \(folderName).", style: .info, duration: 4)
                NSAccessibility.post(element: self.sidebar.spaceBar.trayButton, notification: .announcementRequested,
                                     userInfo: [.announcement: "Page saved", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            } catch {
                self.sidebar.showNotice("The page could not be saved: \(error.localizedDescription)")
            }
        }
    }

    /// A file name from a page title: no path separators or leading dots, never empty.
    static func captureName(for title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Leave room in a 255-byte path component for the number and extension, even with a long emoji title.
        var stem = String(cleaned.prefix(80))
        while stem.utf8.count > 240 { stem.removeLast() }
        return (stem.isEmpty ? "Page" : stem) + ".png"
    }

    static func png(of image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

extension BrowserApplication {
    /// The folder Capture Page saves in: the one macOS saves screenshots in. A hidden browser has none unless a test
    /// names one, so it never writes into the person's own folders.
    var captureFolder: URL? { captureFolderOverride ?? (isHidden ? nil : ScreenshotLocation.folder()) }
}
