// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import UniformTypeIdentifiers
import WebKit

/// An easel shown in the page area: a toolbar to add a note, a picture or a snapshot of an open tab, over a
/// scrolling canvas where items are dragged to move, dragged by their corner to resize, and clicked to bring
/// them to the front. ⌘V pastes a picture and image files or images can be dropped on the canvas. Every change
/// is a LoonCore command; the view redraws from the store.
@MainActor
final class EaselViewController: NSViewController {
    weak var browser: BrowserWindowController?
    private(set) var easelID: NodeID
    let toolbar = NSStackView()
    let noteButton = NSButton()
    let pictureButton = NSButton()
    let snapshotButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let scrollView = NSScrollView()
    let canvas = EaselCanvasView()
    /// Item views by id, kept across redraws so a note being typed in is never replaced.
    private(set) var itemViews: [EaselItemID: EaselItemView] = [:]
    /// Pictures read from disk, once per item.
    private var images: [EaselItemID: NSImage] = [:]
    /// Text typed into a note and not saved yet, by note.
    private var pendingText: [EaselItemID: String] = [:]
    private var textSaveTimer: Timer?
    /// Takes a page's picture. Tests replace it to hold the engine's answer while the page changes.
    var takePicture: @MainActor (any PageView) async throws -> NSImage = {
        try await $0.pagePicture(afterScreenUpdates: false)
    }

    /// How long typing pauses before a note's text is saved; leaving the note saves it at once.
    static let textSaveDelay: TimeInterval = 0.6

    init(easel: NodeID, browser: BrowserWindowController) {
        self.easelID = easel
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)

        func configure(_ button: NSButton, _ title: String, _ symbol: String, _ action: Selector) {
            button.title = title
            button.image = Theme.symbol(symbol, title, pointSize: 13)
            button.imagePosition = .imageLeading
            button.bezelStyle = .accessoryBarAction
            button.target = self
            button.action = action
        }
        configure(noteButton, "Note", "note.text", #selector(addNote(_:)))
        configure(pictureButton, "Picture…", "photo", #selector(choosePicture(_:)))
        snapshotButton.bezelStyle = .accessoryBarAction
        snapshotButton.target = self
        snapshotButton.setAccessibilityLabel("Snapshot of a Tab")
        snapshotButton.toolTip = "Add a picture of an open tab"
        let menu = NSMenu()
        menu.delegate = self
        snapshotButton.menu = menu
        fillSnapshotMenu(menu)
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        toolbar.setViews([noteButton, pictureButton, snapshotButton], in: .leading)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        canvas.controller = self
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EaselCanvasView.background
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        root.addSubview(scrollView)
        root.addSubview(toolbar)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        canvas.fitContent()
    }

    // MARK: Reading the store

    var state: BrowserState? { browser?.state }
    var profileID: ProfileID? { state?.profileID(ofNode: easelID) }
    var storage: EaselStorage? { browser?.application.easelStorage }

    /// Shows another easel in this view.
    func show(easel id: NodeID) {
        guard id != easelID else { return reload() }
        saveTextNow()
        easelID = id
        for view in itemViews.values { view.removeFromSuperview() }
        itemViews = [:]
        images = [:]
        canvas.selectedItem = nil
        reload()
    }

    /// Redraws the items from the store: adds new ones, drops removed ones, and puts each at its saved frame
    /// and stacking place. A note's text being typed is left as typed.
    func reload() {
        guard isViewLoaded, let state, let node = state.nodes[easelID] else { return }
        view.setAccessibilityLabel("Easel “\(node.displayTitle)”")
        let items = state.items(onEasel: easelID)
        let present = Set(items.map(\.id))
        for (id, view) in itemViews where !present.contains(id) {
            view.removeFromSuperview()
            itemViews[id] = nil
            images[id] = nil
            pendingText[id] = nil
            if canvas.selectedItem == id { canvas.selectedItem = nil }
        }
        if let browser { canvas.accent = NSColor(browser.space.settings.accent) }
        for item in items {
            let itemView = itemViews[item.id] ?? makeView(for: item)
            itemView.apply(item, image: item.kind.hasFile ? image(for: item) : nil, text: pendingText[item.id] ?? item.text)
            if !itemView.isTracking { itemView.frame = NSRect(item.frame) }
        }
        // Back to front, as the store orders them; an item being dragged stays on top.
        let ordered = items.compactMap { itemViews[$0.id] }
        let tracking = ordered.filter(\.isTracking)
        canvas.subviews = ordered.filter { !$0.isTracking } + tracking
        canvas.updateSelection()
        canvas.fitContent()
    }

    private func makeView(for item: EaselItem) -> EaselItemView {
        let view = EaselItemView(id: item.id, kind: item.kind)
        view.canvas = canvas
        view.onTextChange = { [weak self] id, text in self?.textDidChange(id, text) }
        view.onTextEnd = { [weak self] _ in self?.saveTextNow() }
        itemViews[item.id] = view
        return view
    }

    private func image(for item: EaselItem) -> NSImage? {
        if let cached = images[item.id] { return cached }
        guard let profileID, let image = storage?.image(profile: profileID, easel: easelID, item: item.id) else { return nil }
        images[item.id] = image
        return image
    }

    // MARK: Changes

    @discardableResult
    private func perform(_ commands: [Command]) -> Bool {
        guard let browser else { return false }
        return browser.application.perform(commands, in: browser) != nil
    }

    /// Where a new item goes: centered on `point` (a drop), else the first place in the visible area, read in
    /// rows from the top left, that no item covers; when every place is covered, a step below and right of the
    /// visible top left for each item already there.
    private func placement(for size: NSSize, at point: NSPoint? = nil, on easel: NodeID) -> EaselFrame {
        if let point {
            return EaselFrame(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height).clamped
        }
        let visible = scrollView.contentView.bounds
        let taken = (state?.items(onEasel: easel) ?? []).map { NSRect($0.frame).insetBy(dx: -16, dy: -16) }
        let margin = NSPoint(x: visible.minX + 40, y: visible.minY + 32)
        var y = margin.y
        while y + size.height <= max(visible.maxY, margin.y + size.height) {
            var x = margin.x
            while x + size.width <= max(visible.maxX - 24, margin.x + size.width) {
                let spot = NSRect(x: x, y: y, width: size.width, height: size.height)
                if !taken.contains(where: { $0.intersects(spot) }) {
                    return EaselFrame(x: x, y: y, width: size.width, height: size.height).clamped
                }
                x += 40
            }
            y += 40
        }
        let step = 28 * Double(taken.count % 8)
        return EaselFrame(x: margin.x + step, y: margin.y + step, width: size.width, height: size.height).clamped
    }

    @objc func addNote(_ sender: Any?) {
        let id = EaselItemID()
        guard perform([.addEaselItem(id: id, easel: easelID, content: .note(text: ""),
                                     frame: placement(for: NSSize(width: 220, height: 160), on: easelID))])
        else { return }
        canvas.selectedItem = id
        itemViews[id]?.beginEditing()
    }

    /// The easel this view shows now, as the destination of an item added from here.
    var destination: EaselDestination? { profileID.map { EaselDestination(easelID: easelID, profileID: $0) } }

    /// Adds `image` as a picture, or (with `source`) as a snapshot of that page, to `destination`. Its PNG is
    /// written first and removed again if the library refuses the item. Returns the new item's id.
    @discardableResult
    func add(image: NSImage, snapshotOf source: (url: URL?, title: String)? = nil, at point: NSPoint? = nil,
             to destination: EaselDestination) -> EaselItemID? {
        guard state?.nodes[destination.easelID]?.kind == .easel,
              state?.profileID(ofNode: destination.easelID) == destination.profileID
        else {
            browser?.sidebar.showNotice("The easel was closed before the picture was added.")
            return nil
        }
        let easelID = destination.easelID, profileID = destination.profileID
        guard let png = EaselStorage.png(of: image), let storage,
              let pixels = NSBitmapImageRep(data: png).map({ NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) })
        else {
            browser?.sidebar.showNotice("That picture couldn’t be added.")
            return nil
        }
        let id = EaselItemID()
        guard storage.write(png, profile: profileID, easel: easelID, item: id) else {
            browser?.sidebar.showNotice("The picture couldn’t be saved.")
            return nil
        }
        // Shown at most 360 points on its longer side (420 wide for a page), at its own size when smaller.
        let longest = source == nil ? 360.0 : 420.0
        let scale = min(1, longest / max(pixels.width, pixels.height))
        let size = NSSize(width: pixels.width * scale, height: pixels.height * scale + (source == nil ? 0 : EaselItemView.captionHeight))
        let content: EaselItemContent = source.map { .snapshot(url: $0.url, title: $0.title) } ?? .picture
        guard perform([.addEaselItem(id: id, easel: easelID, content: content,
                                     frame: placement(for: size, at: point, on: easelID))]) else {
            storage.remove([EaselFiles(profileID: profileID, easelID: easelID, itemID: id)])
            return nil
        }
        if destination.easelID == self.easelID {
            canvas.selectedItem = id
            canvas.updateSelection()
        }
        return id
    }

    /// Adds the picture a pasteboard holds (⌘V or a drop), at `point` when given. Returns false, adding
    /// nothing, when it holds no picture.
    @discardableResult
    func addPicture(from pasteboard: NSPasteboard, at point: NSPoint? = nil) -> Bool {
        guard let destination, let image = EaselStorage.image(from: pasteboard) else { return false }
        return add(image: image, at: point, to: destination) != nil
    }

    @objc func choosePicture(_ sender: Any?) {
        guard let window = view.window, let destination else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            for url in panel.urls {
                if let image = NSImage(contentsOf: url), image.isValid { self.add(image: image, to: destination) }
            }
        }
    }

    /// The pages this easel could snapshot: every open tab of its profile, in any window, space or folder, that
    /// shows a committed page.
    var snapshotCandidates: [BrowserTab] {
        guard let profileID, let live = browser?.application.liveTabs.values else { return [] }
        return live.filter { $0.canBeSnapshot(in: profileID) }
            .sorted { ($0.displayTitle, $0.nodeID.description) < ($1.displayTitle, $1.nodeID.description) }
    }

    /// Fills `menu` with the pages to snapshot as they are now, in place: AppKit shows the menu it asked to update.
    func fillSnapshotMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let title = NSMenuItem(title: "Snapshot of a Tab", action: nil, keyEquivalent: "")
        title.image = Theme.symbol("camera", "Snapshot", pointSize: 13)
        menu.addItem(title)
        let candidates = snapshotCandidates
        if candidates.isEmpty {
            let none = NSMenuItem(title: "No open tab has a page loaded", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for tab in candidates {
            let entry = NSMenuItem(title: tab.displayTitle.isEmpty ? (tab.url?.host() ?? "Page") : tab.displayTitle,
                                   action: #selector(snapshotChosen(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = tab.nodeID
            entry.toolTip = tab.url?.host()
            menu.addItem(entry)
        }
    }

    @objc private func snapshotChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? NodeID, let destination else { return }
        Task { await snapshot(of: id, to: destination) }
    }

    /// Adds a picture of the tab `id`'s page as it is now, with its address and title, to `destination`.
    @discardableResult
    func snapshot(of id: NodeID, to destination: EaselDestination) async -> EaselItemID? {
        guard let tab = browser?.application.liveTabs[id], tab.canBeSnapshot(in: destination.profileID),
              let webView = tab.pageView else { return nil }
        let source = (url: tab.url, title: tab.displayTitle)
        // The document pictured: the caption describes it only if the tab still shows it once the picture arrives.
        let document = (count: tab.committedNavigationCount, url: tab.committedURL)
        // While the easel shows, no page is in the window. An engine pictures only a view in a window, so a page
        // out of the window is lent a borderless one, never shown, the size of the page area, and given back.
        var stage: NSWindow?
        if webView.window == nil {
            let size = view.bounds.size.width >= 100 ? view.bounds.size : NSSize(width: 1024, height: 768)
            let lent = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                backing: .buffered, defer: false)
            lent.isReleasedWhenClosed = false
            webView.translatesAutoresizingMaskIntoConstraints = true
            webView.frame = NSRect(origin: .zero, size: size)
            lent.contentView?.addSubview(webView)
            stage = lent
        }
        let image = try? await takePicture(webView)
        if let stage, webView.window === stage {
            webView.removeFromSuperview()
            stage.close()
        }
        guard let image else {
            browser?.sidebar.showNotice("That tab couldn’t be pictured.")
            return nil
        }
        guard tab.pageView === webView, tab.canBeSnapshot(in: destination.profileID),
              tab.committedNavigationCount == document.count, tab.committedURL == document.url else {
            browser?.sidebar.showNotice("That tab went to another page while it was pictured. Try again.")
            return nil
        }
        return add(image: image, snapshotOf: source, to: destination)
    }

    func moved(_ id: EaselItemID, to frame: NSRect, raise: Bool) {
        var commands: [Command] = []
        if raise { commands.append(.raiseEaselItem(id)) }
        let target = EaselFrame(frame).clamped
        if state?.easelItems[id]?.frame != target { commands.append(.setEaselItemFrame(id, target)) }
        if commands.isEmpty || !perform(commands) { reload() }
    }

    func remove(_ ids: [EaselItemID]) {
        guard !ids.isEmpty else { return }
        saveTextNow()
        perform([.removeEaselItems(ids)])
    }

    private func textDidChange(_ id: EaselItemID, _ text: String) {
        pendingText[id] = text
        textSaveTimer?.invalidate()
        textSaveTimer = Timer.scheduledTimer(withTimeInterval: Self.textSaveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveTextNow() }
        }
    }

    /// Saves every note's typed text that is not saved yet. Text whose save fails stays pending, shown as typed,
    /// and is saved by the next pause, the note's end of editing, or the window closing.
    func saveTextNow() {
        textSaveTimer?.invalidate()
        textSaveTimer = nil
        var saving: [EaselItemID: String] = [:]
        for (id, text) in pendingText {
            if let item = state?.easelItems[id], item.text != text { saving[id] = text } else { pendingText[id] = nil }
        }
        guard !saving.isEmpty, perform(saving.map { .setEaselNoteText($0.key, $0.value) }) else { return }
        for (id, text) in saving where pendingText[id] == text { pendingText[id] = nil }
    }

    /// Before the window closes or Loon quits: saves typed note text, and when that fails asks whether to close
    /// without it. Returns true when nothing is left unsaved or the person chose to lose it. The text is kept
    /// either way; `discardUnsavedText` drops it once the close or quit is certain.
    func saveTextOrAskToDiscard() -> Bool {
        saveTextNow()
        guard !pendingText.isEmpty else { return true }
        guard let browser else { return false }
        return browser.application.confirm(.unsavedNoteText, in: browser)
    }

    func discardUnsavedText() { pendingText = [:] }
}

extension EaselViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        // The open tabs, their titles and their sites change while the easel shows; the list is read as it opens.
        guard menu === snapshotButton.menu else { return }
        fillSnapshotMenu(menu)
    }
}

/// Where an action that waits (a snapshot, the picture sheet) adds its item: the easel it began on, while that easel
/// is still in the profile it was in then. It is captured before the first wait, and the add reads the easel and
/// profile only from it, never from the easel the view shows when the wait ends.
struct EaselDestination: Hashable, Sendable {
    let easelID: NodeID
    let profileID: ProfileID
}

extension BrowserTab {
    /// Open in `profile` with a document to picture: not closed or crashed, past its first commit, and not
    /// emptied by its content process ending (the crash view can be dismissed before anything commits again).
    func canBeSnapshot(in profile: ProfileID) -> Bool {
        context.profile.id == profile && hasPageView && !isClosed && !isCrashed && committedURL != nil && !page.documentLost
    }
}

extension EaselFrame {
    init(_ rect: NSRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }
}

extension NSRect {
    init(_ frame: EaselFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}

/// The easel's document view: flipped, so frames read from the top left as stored. It takes the keyboard
/// for Delete and ⌘V, and accepts dropped pictures.
@MainActor
final class EaselCanvasView: NSView, NSMenuItemValidation {
    weak var controller: EaselViewController?
    var selectedItem: EaselItemID? {
        didSet { if selectedItem != oldValue { updateSelection() } }
    }
    var accent: NSColor = .controlAccentColor {
        didSet { updateSelection() }
    }
    /// The pasteboard ⌘V reads. Tests give it one of their own, so a person's clipboard is never read.
    var pasteboard: NSPasteboard = .general

    static let background = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.965, alpha: 1)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        setAccessibilityLabel("Easel canvas")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func updateSelection() {
        for view in subviews.compactMap({ $0 as? EaselItemView }) {
            view.isSelected = view.itemID == selectedItem
            view.accent = accent
        }
    }

    /// At least the visible area, and room past the farthest item to drag it further.
    func fitContent() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let extent = subviews.reduce(NSRect.zero) { $0.union($1.frame) }
        let size = NSSize(width: max(clip.bounds.width, extent.maxX + 240), height: max(clip.bounds.height, extent.maxY + 240))
        if frame.size != size { setFrameSize(size) }
    }

    override func mouseDown(with event: NSEvent) {
        selectedItem = nil
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        let delete = event.keyCode == 51 || event.keyCode == 117
        if delete, let id = selectedItem {
            controller?.remove([id])
        } else if event.keyCode == 53, selectedItem != nil {
            selectedItem = nil
        } else {
            super.keyDown(with: event)
        }
    }

    @objc func paste(_ sender: Any?) {
        if controller?.addPicture(from: pasteboard) != true { NSSound.beep() }
    }

    @objc func delete(_ sender: Any?) {
        if let id = selectedItem { controller?.remove([id]) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)): EaselStorage.offersImage(pasteboard)
        case #selector(delete(_:)): selectedItem != nil
        default: true
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        EaselStorage.offersImage(sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.addPicture(from: sender.draggingPasteboard, at: convert(sender.draggingLocation, from: nil)) ?? false
    }
}

/// One item on the canvas. A picture or snapshot moves when dragged anywhere on it; a note moves by its top
/// strip, since a click in its text edits the text. Every item resizes by its bottom right corner.
@MainActor
final class EaselItemView: NSView, NSTextViewDelegate {
    let itemID: EaselItemID
    let kind: EaselItemKind
    weak var canvas: EaselCanvasView?
    var onTextChange: ((EaselItemID, String) -> Void)?
    var onTextEnd: ((EaselItemID) -> Void)?
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true; updateColors() } } }
    var accent: NSColor = .controlAccentColor { didSet { updateColors() } }
    /// Set while the pointer moves or resizes the item, so a redraw leaves its frame alone.
    private(set) var isTracking = false
    private var dragStart: NSPoint = .zero
    private var startFrame: NSRect = .zero
    private var isResizing = false
    private var wasOnTop = true

    let imageView = NSImageView()
    let caption = NSTextField(labelWithString: "")
    private(set) var textView: NSTextView?

    static let captionHeight: CGFloat = 26
    static let noteStripHeight: CGFloat = 20
    static let handleSize: CGFloat = 16
    static let noteBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.27, green: 0.25, blue: 0.16, alpha: 1) : NSColor(srgbRed: 1, green: 0.96, blue: 0.76, alpha: 1)
    }

    init(id: EaselItemID, kind: EaselItemKind) {
        self.itemID = id
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        if kind == .note {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            let text = EaselNoteTextView(frame: .zero)
            text.minSize = .zero
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.onMouseDown = { [weak self] in self?.selectFromText() }
            scroll.documentView = text
            text.font = .systemFont(ofSize: 14)
            text.textColor = .labelColor
            text.drawsBackground = false
            text.isRichText = false
            text.allowsUndo = true
            text.textContainerInset = NSSize(width: 6, height: 4)
            text.delegate = self
            text.setAccessibilityLabel("Note")
            addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: topAnchor, constant: Self.noteStripHeight),
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            ])
            textView = text
        } else {
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            let captionRoom: CGFloat = kind == .snapshot ? Self.captionHeight : 0
            caption.font = .systemFont(ofSize: 12)
            caption.textColor = .secondaryLabelColor
            caption.lineBreakMode = .byTruncatingTail
            caption.translatesAutoresizingMaskIntoConstraints = false
            caption.isHidden = kind != .snapshot
            if kind != .snapshot { caption.alignment = .center }
            addSubview(caption)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -captionRoom),
                caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                // A snapshot's caption sits in the strip under its picture; a plain picture shows one only when its
                // file is missing, in the middle of the card.
                kind == .snapshot ? caption.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -captionRoom / 2)
                    : caption.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// `text` is a note's text as typed: the stored text, or text typed since that is not saved yet.
    func apply(_ item: EaselItem, image: NSImage?, text: String) {
        switch item.kind {
        case .note:
            if let textView, textView.string != text { textView.string = text }
            setAccessibilityLabel(text.isEmpty ? "Empty note" : "Note: \(text)")
        case .picture, .snapshot:
            imageView.image = image
            let site = item.sourceURL?.host() ?? ""
            caption.stringValue = [item.text, site].filter { !$0.isEmpty }.joined(separator: " — ")
            if image == nil { caption.stringValue = "Picture missing"; caption.isHidden = false }
            setAccessibilityLabel(item.kind == .snapshot ? "Snapshot of \(item.text.isEmpty ? site : item.text)" : "Picture")
        }
        updateColors()
    }

    /// Layer colors are fixed values, so they are read in this view's own appearance (a window drawn in Light
    /// while the Mac is in Dark would otherwise get Dark's), and again whenever it changes.
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (kind == .note ? Self.noteBackground : NSColor.textBackgroundColor).cgColor
            layer?.borderWidth = isSelected ? 2 : 1
            layer?.borderColor = (isSelected ? accent : NSColor.separatorColor).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// A click in a note's text selects the note and brings it to the front, as a click elsewhere on it does,
    /// before the text view places the caret. Bringing it forward redraws the canvas, so the text is given the
    /// keyboard again after it.
    private func selectFromText() {
        canvas?.selectedItem = itemID
        if superview?.subviews.last !== self { canvas?.controller?.moved(itemID, to: frame, raise: true) }
        beginEditing()
    }

    func beginEditing() {
        guard let textView else { return }
        window?.makeFirstResponder(textView)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The corner handle that resizes the item, and a note's strip that moves it.
        NSColor.tertiaryLabelColor.setStroke()
        let path = NSBezierPath()
        for offset in [4.0, 8.0, 12.0] {
            path.move(to: NSPoint(x: bounds.maxX - offset, y: bounds.maxY - 3))
            path.line(to: NSPoint(x: bounds.maxX - 3, y: bounds.maxY - offset))
        }
        path.lineWidth = 1
        path.stroke()
        if kind == .note {
            NSColor.tertiaryLabelColor.setFill()
            for i in 0..<3 {
                NSBezierPath(ovalIn: NSRect(x: bounds.midX - 10 + CGFloat(i) * 8, y: 8, width: 3.5, height: 3.5)).fill()
            }
        }
    }

    /// A note's text takes clicks anywhere in its area, below the last line too (where the text view itself may
    /// not reach); everything else on the item moves or resizes it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let local = superview.map({ convert(point, from: $0) }), bounds.contains(local) else { return nil }
        if isInHandle(local) { return self }
        if let textView, let scroll = textView.enclosingScrollView, scroll.frame.contains(local) { return textView }
        return self
    }

    private func isInHandle(_ point: NSPoint) -> Bool {
        point.x >= bounds.maxX - Self.handleSize && point.y >= bounds.maxY - Self.handleSize
    }

    override func resetCursorRects() {
        addCursorRect(NSRect(x: bounds.maxX - Self.handleSize, y: bounds.maxY - Self.handleSize,
                             width: Self.handleSize, height: Self.handleSize), cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        canvas?.selectedItem = itemID
        if let canvas { window?.makeFirstResponder(canvas) }
        let point = convert(event.locationInWindow, from: nil)
        isResizing = isInHandle(point)
        isTracking = true
        dragStart = event.locationInWindow
        startFrame = frame
        wasOnTop = superview?.subviews.last === self
        if !wasOnTop, let superview { superview.addSubview(self, positioned: .above, relativeTo: nil) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTracking else { return }
        let dx = event.locationInWindow.x - dragStart.x
        let dy = dragStart.y - event.locationInWindow.y
        var next = startFrame
        if isResizing {
            next.size.width = max(EaselFrame.minimumSide, min(EaselFrame.maximumSide, startFrame.width + dx))
            next.size.height = max(EaselFrame.minimumSide, min(EaselFrame.maximumSide, startFrame.height + dy))
        } else {
            next.origin.x = max(0, startFrame.minX + dx)
            next.origin.y = max(0, startFrame.minY + dy)
        }
        frame = next
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isTracking else { return }
        isTracking = false
        canvas?.controller?.moved(itemID, to: frame, raise: !wasOnTop)
        window?.invalidateCursorRects(for: self)
        canvas?.fitContent()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        canvas?.selectedItem = itemID
        let menu = NSMenu()
        let remove = NSMenuItem(title: "Remove from Easel", action: #selector(removeAction(_:)), keyEquivalent: "")
        remove.target = self
        menu.addItem(remove)
        return menu
    }

    @objc private func removeAction(_ sender: Any?) { canvas?.controller?.remove([itemID]) }

    func textDidChange(_ notification: Notification) {
        guard let textView else { return }
        onTextChange?(itemID, textView.string)
    }

    func textDidEndEditing(_ notification: Notification) { onTextEnd?(itemID) }
}

/// A note's text view, which tells its item of a click before handling it.
@MainActor
final class EaselNoteTextView: NSTextView {
    var onMouseDown: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}
