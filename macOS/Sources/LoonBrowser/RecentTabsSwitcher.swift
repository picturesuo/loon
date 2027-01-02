// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

/// One card of the recent tabs switcher: a page, or every page of the space's split view, which come back together.
struct RecentTabCard: Equatable {
    /// The card's pages: the split's in reading order, or the one page.
    var members: [NodeID]
    /// The page selected when the card is chosen: for a split, the one used last, which gets the keyboard back.
    var target: NodeID
}

/// Which tabs ⌃⇥ walks, and in what order.
@MainActor
enum RecentTabs {
    /// Arc shows five; nine fits a wide window and is as many as ⌘1 to ⌘9 name.
    static let limit = 9

    /// The window's space's tabs and the kept tabs (in open or closed folders) and favorites it shows, as
    /// cards, newest `Node.lastActiveAt` first, with the card of `shown` first whatever its time. A web app that
    /// opens in its own window, a folder and an easel are not tabs here. A blank tab counts only while shown, as
    /// leaving it removes it. Cards active at the same moment are ordered by title, then identifier, so the order
    /// never depends on how the library is stored.
    static func cards(in state: BrowserState, space: SpaceID, profile: ProfileID, shown: NodeID?,
                      limit: Int = limit) -> [RecentTabCard] {
        let containers: Set<Container> = [.kept(profile), .temporary(space), .favorites(profile)]
        var pages: [NodeID: Node] = [:]
        for node in state.nodes.values where containers.contains(node.container) && state.onlySpace(of: node).map({ $0 == space }) ?? true {
            switch node.kind {
            case .tab: guard node.id == shown || !BrowserTab.isBlankURL(node.url) else { continue }
            case .webApp: guard node.displayMode != .window else { continue }
            case .folder, .easel: continue
            }
            pages[node.id] = node
        }
        let split = state.splitViews[space]?.members.filter { pages[$0] != nil } ?? []
        var cards: [(card: RecentTabCard, newest: Node)] = []
        if let newest = split.compactMap({ pages[$0] }).max(by: isOlder) {
            cards.append((RecentTabCard(members: split, target: newest.id), newest))
        }
        for node in pages.values where !split.contains(node.id) {
            cards.append((RecentTabCard(members: [node.id], target: node.id), node))
        }
        cards.sort { a, b in
            let aShown = shown.map(a.card.members.contains) ?? false, bShown = shown.map(b.card.members.contains) ?? false
            if aShown != bShown { return aShown }
            return isOlder(b.newest, a.newest)
        }
        return cards.prefix(limit).map(\.card)
    }

    private static func isOlder(_ a: Node, _ b: Node) -> Bool {
        if a.lastActiveAt != b.lastActiveAt { return a.lastActiveAt < b.lastActiveAt }
        let order = a.displayTitle.localizedStandardCompare(b.displayTitle)
        return order == .orderedSame ? a.id.description > b.id.description : order == .orderedDescending
    }
}

/// Pictures of a window's pages as they were last seen, for the switcher's cards. Taken when a page stops being
/// shown, held in memory only (never saved), at most `limit`, the oldest picture going first. A page that closes,
/// sleeps or leaves the window takes its picture with it, also one still being taken.
@MainActor
final class PagePictures {
    static let limit = RecentTabs.limit
    /// Wide enough for the widest card on a Retina display, small enough that nine cost a few megabytes.
    nonisolated static let width: CGFloat = 320

    private(set) var images: [NodeID: NSImage] = [:]
    /// Oldest first.
    private var order: [NodeID] = []
    /// The picture being taken of each page; one that arrives after its page was dropped is thrown away.
    private var pending: [NodeID: UUID] = [:]

    /// Told about each picture stored, which may arrive while the cards show.
    var onStore: ((NodeID) -> Void)?

    var count: Int { images.count }
    func image(for id: NodeID) -> NSImage? { images[id] }

    /// Takes a picture of `tab`'s page while it is still in `window`, unless it shows nothing worth a picture.
    func capture(_ tab: BrowserTab, in window: NSWindow?) {
        guard let window, let page = tab.pageView, page.window === window, !page.isHidden, !tab.isBlank,
              !tab.isClosed, tab.committedNavigationCount > 0, tab.pageError == nil, !tab.isCrashed else { return }
        let id = tab.nodeID, token = UUID()
        pending[id] = token
        let webView = tab.webView
        Task { @MainActor [weak self, weak page] in
            let image: NSImage?
            if let webView {
                let configuration = WKSnapshotConfiguration()
                configuration.snapshotWidth = NSNumber(value: Double(Self.width))
                // A window that is never drawn gets no screen update to wait for; the last painted frame is the page as seen.
                configuration.afterScreenUpdates = false
                image = try? await webView.takeSnapshot(configuration: configuration)
            } else if let page {
                image = (try? await page.pagePicture(afterScreenUpdates: false)).map(Self.scaled)
            } else {
                image = nil
            }
            guard let self, self.pending[id] == token else { return }
            self.pending[id] = nil
            guard let image, image.size.width > 0, image.size.height > 0 else { return }
            self.store(image, for: id)
        }
    }

    func store(_ image: NSImage, for id: NodeID) {
        images[id] = image
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > Self.limit { images[order.removeFirst()] = nil }
        onStore?(id)
    }

    func drop(_ id: NodeID) {
        pending[id] = nil
        images[id] = nil
        order.removeAll { $0 == id }
    }

    func removeAll() {
        pending = [:]
        images = [:]
        order = []
    }

    private nonisolated static func scaled(_ image: NSImage) -> NSImage {
        guard image.size.width > width else { return image }
        let size = NSSize(width: width, height: (image.size.height * width / image.size.width).rounded())
        return NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
    }
}

/// ⌃⇥ as in Arc. A tap shows the tab shown before; holding ⌃ for `holdDelay` shows the recent tabs as cards over
/// the page, ⌃⇥ and ⌃⇧⇥ (or ⌃`) move through them, wrapping, and releasing ⌃ shows the chosen one the way a
/// sidebar click does: the same live page, without a reload. Escape cancels, and W closes the highlighted tab.
///
/// The window offers it every key press before its views (`BrowserWindow`), so a page never keeps ⌃⇥ and the
/// release of ⌃ is never missed while a page has the keyboard. Nothing changes until the release: a tap is a
/// press and a release with no cards drawn in between.
@MainActor
final class RecentTabsSwitcher {
    unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    let pictures = PagePictures()
    /// How long ⌃ stays down after ⌃⇥ before the cards show.
    var holdDelay: TimeInterval = 0.2
    /// Whether ⌃ is down now. Read only when the hold delay ends, in case its release went to another window.
    var isControlDown: () -> Bool = { NSEvent.modifierFlags.contains(.control) }

    /// The cards of the switch under way, empty when none is.
    private(set) var cards: [RecentTabCard] = []
    private(set) var highlighted = 0
    private var holdTimer: Timer?
    private(set) var view: RecentTabsView?

    var isActive: Bool { !cards.isEmpty }
    var isShowingCards: Bool { view?.superview != nil }

    init(browser: BrowserWindowController) {
        self.browser = browser
        pictures.onStore = { [weak self] id in
            guard let self, self.isShowingCards, self.cards.contains(where: { $0.members.contains(id) }) else { return }
            self.view?.show(cards: self.cardContents(), highlighted: self.highlighted)
        }
    }

    // MARK: Keys

    static let tabKey: UInt16 = 48, graveKey: UInt16 = 50, escapeKey: UInt16 = 53, returnKey: UInt16 = 36, enterKey: UInt16 = 76
    static let leftKey: UInt16 = 123, rightKey: UInt16 = 124

    /// The step `event` asks for when it is ⌃⇥, ⌃⇧⇥ or ⌃` (with Shift, ⌃` steps forward), nil for any other key.
    static func step(of event: NSEvent) -> Int? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.subtracting(.shift) == .control else { return nil }
        let shift = modifiers.contains(.shift)
        switch event.keyCode {
        case tabKey: return shift ? -1 : 1
        case graveKey: return shift ? 1 : -1
        default: return nil
        }
    }

    /// Handles a key press the window got; true when it was the switcher's. While a switch is under way every
    /// key press is, so none reaches the page behind the cards.
    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if let step = Self.step(of: event) {
            if isActive { move(by: step) } else { begin(step: step, holding: event.modifierFlags.contains(.control)) }
            return true
        }
        guard isActive else { return false }
        switch event.keyCode {
        case Self.escapeKey: cancel()
        case Self.returnKey, Self.enterKey: commit()
        case Self.leftKey: move(by: -1)
        case Self.rightKey: move(by: 1)
        default:
            // On any layout W is the key that types w with Command, as the menu bar matches it.
            if event.characters(byApplyingModifiers: .command)?.lowercased() == "w" { closeHighlighted() }
        }
        return true
    }

    /// A change of the modifier keys the window got: letting go of ⌃ ends the switch on the highlighted card.
    func flagsChanged(_ event: NSEvent) {
        guard isActive, !event.modifierFlags.contains(.control) else { return }
        commit()
    }

    // MARK: A switch

    /// Starts a switch one card forward (`step` 1) or back (-1). Without ⌃ held (a menu click) it ends at once.
    func begin(step: Int, holding: Bool) {
        guard !isActive else { return move(by: step) }
        // Only as many cards as the window has room for, so the row never runs past its edges.
        let fitting = RecentTabsView.fittingCount(in: browser.splitController.splitView.bounds.width)
        let found = RecentTabs.cards(in: browser.state, space: browser.spaceID, profile: browser.profileID,
                                     shown: browser.selectedNodeID, limit: min(RecentTabs.limit, fitting))
        let shownFirst = browser.selectedNodeID.map { found.first?.members.contains($0) == true } ?? false
        // With nothing shown (an empty window, an easel), the newest card is one step forward.
        guard found.count > (shownFirst ? 1 : 0) else { return }
        cards = found
        highlighted = step > 0 ? (shownFirst ? 1 : 0) : found.count - 1
        if shownFirst { for tab in shownTabs { pictures.capture(tab, in: browser.window) } }
        guard holding else { return commit() }
        holdTimer = Timer.scheduledTimer(withTimeInterval: holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.holdEnded() }
        }
    }

    private func holdEnded() {
        holdTimer = nil
        guard isActive else { return }
        if isControlDown() { showCards() } else { commit() }
    }

    func move(by step: Int) {
        guard isActive else { return }
        highlighted = ((highlighted + step) % cards.count + cards.count) % cards.count
        view?.highlight(highlighted)
    }

    /// Ends the switch on the highlighted card, showing its page as a sidebar click would and giving it the keyboard.
    func commit() {
        guard isActive else { return }
        let target = cards[highlighted].target
        end()
        guard let node = browser.state.nodes[target], browser.isVisible(node) else { return }
        if target != browser.selectedNodeID || browser.selectedTab == nil { browser.select(node: target) }
        browser.focusShownPage()
    }

    /// Ends the switch where it started.
    func cancel() { end() }

    /// Closes the highlighted card's pages, as ⌘W closes a tab, and keeps the switch going on the cards left.
    func closeHighlighted() {
        guard isActive else { return }
        let card = cards.remove(at: highlighted)
        for id in card.members where browser.state.nodes[id] != nil { browser.closeNode(id) }
        guard !cards.isEmpty else { return end() }
        highlighted = min(highlighted, cards.count - 1)
        view?.show(cards: cardContents(), highlighted: highlighted)
    }

    /// Clicking a card chooses it.
    func choose(_ index: Int) {
        guard cards.indices.contains(index) else { return }
        highlighted = index
        commit()
    }

    func end() {
        holdTimer?.invalidate()
        holdTimer = nil
        cards = []
        highlighted = 0
        view?.removeFromSuperview()
    }

    /// The pages on screen now: the shown page, or every page of the split shown.
    private var shownTabs: [BrowserTab] {
        browser.pageArea.panes.compactMap(\.shownTab).filter { $0.host === browser }
    }

    // MARK: Cards

    private func showCards() {
        // Over the whole window, as the launcher is: the window's split view lays out only its sidebar and page area.
        let host = browser.splitController.splitView
        guard isActive, host.window != nil else { return }
        let view = self.view ?? RecentTabsView()
        self.view = view
        view.onChoose = { [weak self] index in self?.choose(index) }
        view.pageArea = { [weak self, weak view] in
            guard let self, let view, let area = self.browser.pageArea?.view, area.window === view.window else { return nil }
            return view.convert(area.bounds, from: area)
        }
        if view.superview !== host {
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: host.topAnchor),
                view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
            // The cards' width follows the window's, so the overlay takes its size before they are made.
            host.layoutSubtreeIfNeeded()
        }
        view.show(cards: cardContents(), highlighted: highlighted)
    }

    /// What each card draws: its pages' pictures (or icons), its icon and its short name.
    func cardContents() -> [RecentTabsView.Card] {
        let state = browser.state, context = browser.context
        let accent = NSColor(browser.space.settings.accent)
        // A pane without a picture draws its icon on the accent, and each card's own icon sits on the row's fill
        // (`CommandBarCard`), which follows Light and Dark.
        let appearance = browser.splitController.splitView.effectiveAppearance
        return cards.map { card in
            let panes = card.members.compactMap { id -> RecentTabsView.Pane? in
                guard let node = state.nodes[id] else { return nil }
                return RecentTabsView.Pane(picture: pictures.image(for: id),
                                           icon: icon(of: node, in: context, on: accent, appearance), accent: accent)
            }
            let names = card.members.compactMap { state.nodes[$0].map { name(of: $0, in: context) } }
            let target = state.nodes[card.target]
            return RecentTabsView.Card(panes: panes,
                                       icon: target.flatMap { icon(of: $0, in: context, on: .windowBackgroundColor, appearance) },
                                       name: names.joined(separator: " · "), accent: accent)
        }
    }

    /// The page's icon as drawn over `surface`: one lost on it takes `SiteIconPlate`'s plate.
    private func icon(of node: Node, in context: BrowserContext, on surface: NSColor, _ appearance: NSAppearance) -> NSImage? {
        let tab = browser.application.liveTabs[node.id]
        if node.kind == .tab, BrowserTab.isBlankURL(node.url), tab?.hasPageView != true {
            return Theme.symbol("circle.dashed", "New Tab", pointSize: 12)
        }
        let url = node.kind == .webApp ? node.homeURL ?? node.url : tab?.iconURL ?? node.url
        if let artwork = context.favoriteIcons.artwork(for: url) { return SiteIconPlate.image(artwork, on: surface, in: appearance) }
        return Theme.monogram(for: url?.host(), size: Theme.siteIconSize, rounded: node.kind == .webApp)
    }

    /// The row's short name, the shortest form the sidebar would use, else its title.
    private func name(of node: Node, in context: BrowserContext) -> String {
        let tab = browser.application.liveTabs[node.id]
        let title = NodeCellView.title(of: node, tab: tab)
        guard title.isPageTitle,
              let page = context.displayNames.page(title: title.text, url: NodeCellView.pageURL(of: node, tab: tab)),
              let short = page.forms.last, !short.isEmpty else { return title.text }
        return short
    }
}

/// The window, which offers each key press and modifier change to its recent tabs switcher before its views see it.
@MainActor
final class BrowserWindow: NSWindow {
    weak var recentTabs: RecentTabsSwitcher?
    /// Whether the person's latest press or change was in the sidebar, outside its text, with no typing since. The
    /// keyboard's place cannot tell: most of the sidebar, a row's × included, leaves it in the page, and Loon itself
    /// moves it to the launcher or the address field after the last tab's ×.
    var sidebarPressedLast = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recentTabs?.handle(event) == true { return true }
        // Before the views, as a page would take ⌘Z for itself.
        if event.isUndo {
            let sidebar = (windowController as? BrowserWindowController)?.sidebar
            if sidebar?.takeUndo(pressedLast: sidebarPressedLast) == true { return true }
        } else if !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            // `sendEvent` sees the plain keys. A text field ended by Return offers that same press here once more, after
            // the rename it saved.
            sidebarPressedLast = false
        }
        // Before the views: a page with the keyboard would take the press for itself, as Chrome's extension
        // shortcuts come before the page's.
        if (windowController as? BrowserWindowController)?.performExtensionShortcut(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Dims Edit › Undo while a page has the keyboard but ⌘Z is the sidebar's and does nothing (`takeUndo`).
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(SidebarViewController.undo(_:)), sidebarPressedLast,
              (windowController as? BrowserWindowController)?.changedSinceClose == true else { return super.validateMenuItem(item) }
        item.title = "Undo"
        return false
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if recentTabs?.handle(event) == true { return }
            if !event.isUndo { sidebarPressedLast = false }
            // A press AppKit offers no view as a key equivalent, such as one with Option and no Command.
            if (windowController as? BrowserWindowController)?.performExtensionShortcut(event) == true { return }
        case .flagsChanged:
            recentTabs?.flagsChanged(event)
        default:
            break
        }
        super.sendEvent(event)
    }

    private var fieldEditorKeepsTyping = false

    /// The address field, launcher and other fields keep what is typed as typed, as a page's fields do
    /// (`BrowserApplication.registerPageTypingDefaults`): the shared field editor starts without automatic spelling
    /// correction, which would also capitalize a field's first word. Set once, so a person who turns it back on in the
    /// editor's right-click Spelling and Grammar menu keeps it in this window.
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        if !fieldEditorKeepsTyping, let editor = editor as? NSTextView {
            editor.isAutomaticSpellingCorrectionEnabled = false
            fieldEditorKeepsTyping = true
        }
        return editor
    }
}

/// The switcher's cards in a row, centered over the window. Only the row takes clicks; the rest lets them through.
@MainActor
final class RecentTabsView: NSView {
    struct Pane {
        var picture: NSImage?
        var icon: NSImage?
        var accent: NSColor
    }

    struct Card {
        var panes: [Pane]
        var icon: NSImage?
        var name: String
        /// The space's accent, which outlines the highlighted card.
        var accent: NSColor
    }

    static let margin: CGFloat = 40, padding: CGFloat = 12, gap: CGFloat = 10
    static let widestCard: CGFloat = 176, narrowestCard: CGFloat = 96
    /// The pictures' shape, a page's usual landscape.
    static let pictureRatio: CGFloat = 0.625

    let row = CommandBarCard(shadow: Theme.cardShadow(alpha: 0.28, blur: 22, y: -8), cornerRadius: 16)
    private(set) var cardViews: [RecentTabCardView] = []
    var onChoose: ((Int) -> Void)?
    /// The page area in this view's coordinates, which the row is centered over; the whole view without it.
    var pageArea: (() -> NSRect?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(row)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.list)
        row.setAccessibilityLabel("Recent tabs")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inside = super.hitTest(point)
        return inside === self ? nil : inside
    }

    func show(cards: [Card], highlighted: Int) {
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = cards.enumerated().map { index, card in
            let view = RecentTabCardView(card: card)
            view.onClick = { [weak self] in self?.onChoose?(index) }
            row.addSubview(view)
            return view
        }
        highlight(highlighted)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func highlight(_ index: Int) {
        for (i, view) in cardViews.enumerated() { view.isHighlighted = i == index }
        if cardViews.indices.contains(index) { NSAccessibility.post(element: cardViews[index], notification: .focusedUIElementChanged) }
    }

    /// How many cards of the narrowest width fit side by side, within the margins, in a window `width` wide;
    /// never fewer than two, the shown tab and the one a tap goes back to.
    static func fittingCount(in width: CGFloat) -> Int {
        let room = width - 2 * margin - 2 * padding
        return max(2, Int(((room + gap) / (narrowestCard + gap)).rounded(.down)))
    }

    /// The width of each card when `count` share a window `width` wide.
    static func cardWidth(count: Int, in width: CGFloat) -> CGFloat {
        guard count > 0 else { return widestCard }
        let room = width - 2 * margin - 2 * padding - CGFloat(count - 1) * gap
        return max(narrowestCard, min(widestCard, (room / CGFloat(count)).rounded(.down)))
    }

    override func layout() {
        super.layout()
        let count = cardViews.count
        let area = pageArea?().map { $0.intersection(bounds) }.flatMap { $0.isEmpty ? nil : $0 } ?? bounds
        let width = Self.cardWidth(count: count, in: area.width)
        let height = RecentTabCardView.height(forWidth: width)
        let rowSize = NSSize(width: CGFloat(count) * width + CGFloat(max(0, count - 1)) * Self.gap + 2 * Self.padding,
                             height: height + 2 * Self.padding)
        // A narrow page area lets a full row reach over the sidebar rather than off the window, keeping the
        // window's margin on both sides (`RecentTabsSwitcher.begin` takes only the cards that fit within it).
        let x = min(max(area.midX - rowSize.width / 2, Self.margin), max(Self.margin, bounds.width - Self.margin - rowSize.width))
        row.frame = NSRect(x: x.rounded(), y: (area.midY - rowSize.height / 2).rounded(),
                           width: rowSize.width, height: rowSize.height)
        for (i, view) in cardViews.enumerated() {
            view.frame = NSRect(x: Self.padding + CGFloat(i) * (width + Self.gap), y: Self.padding, width: width, height: height)
        }
    }
}

/// One card: the page's picture, or its icon on the space's accent, over its icon and short name.
@MainActor
final class RecentTabCardView: NSView {
    static let inset: CGFloat = 6, labelHeight: CGFloat = 26, iconSize: CGFloat = 14

    static func height(forWidth width: CGFloat) -> CGFloat {
        ((width - 2 * inset) * RecentTabsView.pictureRatio).rounded() + 2 * inset + labelHeight
    }

    private let picture = NSView()
    private var paneViews: [NSView] = []
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let accent: NSColor
    var onClick: (() -> Void)?
    var isHighlighted = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isHighlighted)
        }
    }

    init(card: RecentTabsView.Card) {
        accent = card.accent
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        addSubview(picture)
        for pane in card.panes {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.masksToBounds = true
            if let image = pane.picture {
                view.layer?.contents = image
                view.layer?.contentsGravity = .resizeAspectFill
            } else {
                view.layer?.backgroundColor = pane.accent.cgColor
                let mark = NSImageView(image: pane.icon ?? NSImage())
                mark.imageScaling = .scaleProportionallyUpOrDown
                mark.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(mark)
                NSLayoutConstraint.activate([
                    mark.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                    mark.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    mark.widthAnchor.constraint(equalToConstant: 32),
                    mark.heightAnchor.constraint(equalToConstant: 32),
                ])
            }
            picture.addSubview(view)
            paneViews.append(view)
        }
        icon.image = card.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)
        label.stringValue = card.name
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.maximumNumberOfLines = 1
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(card.name)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var name: String { label.stringValue }
    /// Whether each pane shows a picture of its page (true) or its icon on the accent (false).
    var panesShowPictures: [Bool] { paneViews.map { $0.layer?.contents != nil } }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHighlighted ? accent.withAlphaComponent(SelectionStyle.accentAlpha).cgColor : nil
            layer?.borderWidth = isHighlighted ? 2 : 0
            layer?.borderColor = accent.cgColor
            picture.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        let inset = Self.inset
        let pictureHeight = ((bounds.width - 2 * inset) * RecentTabsView.pictureRatio).rounded()
        picture.frame = NSRect(x: inset, y: bounds.height - inset - pictureHeight, width: bounds.width - 2 * inset, height: pictureHeight)
        let gap: CGFloat = 2, count = CGFloat(paneViews.count)
        let paneWidth = count > 0 ? (picture.bounds.width - gap * (count - 1)) / count : 0
        for (i, view) in paneViews.enumerated() {
            view.frame = NSRect(x: CGFloat(i) * (paneWidth + gap), y: 0, width: paneWidth, height: picture.bounds.height)
        }
        let lineY = ((Self.labelHeight - Self.iconSize) / 2).rounded()
        icon.frame = NSRect(x: inset, y: lineY, width: Self.iconSize, height: Self.iconSize)
        let labelX = inset + Self.iconSize + 5
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: labelX, y: ((Self.labelHeight - labelHeight) / 2).rounded(), width: bounds.width - labelX - inset,
                             height: labelHeight)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}
