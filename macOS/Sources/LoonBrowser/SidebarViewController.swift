// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

extension NSPasteboard.PasteboardType {
    /// Sidebar nodes being dragged within or between Loon windows. Carries the node ids,
    /// newline-separated.
    static let loonNode = NSPasteboard.PasteboardType("io.github.picturesuo.loon.node")
}

/// One row of the sidebar outline. Instances are cached per kind so the outline keeps its
/// expansion and selection across reloads.
@MainActor
final class SidebarItem: NSObject {
    /// Where an item lives. Favorites are tiles above the outline (`FavoritesGridView`); the outline's two
    /// top rows are the space heading and the New Tab boundary.
    enum Section: String, CaseIterable { case favorites, kept, temporary }
    enum Kind: Hashable {
        case section(Section)
        case node(NodeID)
    }

    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }

    var nodeID: NodeID? { if case .node(let id) = kind { id } else { nil } }
    var section: Section? {
        switch kind {
        case .section(let s): s
        case .node: nil
        }
    }
}

/// The sidebar: navigation buttons, the address field, the favorites' tiles, the outline of kept items and
/// temporary tabs (kept above, tabs below a thin line and a New Tab row), downloads, and
/// the space bar.
@MainActor
final class SidebarViewController: NSViewController {
    weak var browser: BrowserWindowController?

    private var toolbarTop: NSLayoutConstraint!
    /// The button at the sidebar's left edge, under the window buttons: it hides the docked sidebar, and pins the one
    /// floating over the page.
    let sidebarButton = BarButton(symbol: "sidebar.left", label: "Hide Sidebar", id: "nav.sidebar",
                                  side: SidebarViewController.toolbarButtonSize, pointSize: 15, plateCorner: Theme.sidebarCorner)
    let backButton = HistoryButton(.back, id: "nav.back", size: SidebarViewController.toolbarButtonSize, arrows: true,
                                   plateCorner: Theme.sidebarCorner)
    let forwardButton = HistoryButton(.forward, id: "nav.forward", size: SidebarViewController.toolbarButtonSize, arrows: true,
                                      plateCorner: Theme.sidebarCorner)
    let reloadButton = BarButton(symbol: "arrow.clockwise", label: "Reload", id: "nav.reload",
                                 side: SidebarViewController.toolbarButtonSize, pointSize: 15, plateCorner: Theme.sidebarCorner)
    let addressField = AddressField()
    private(set) lazy var suggestions = AddressSuggestionsController(sidebar: self)
    let noticeView = NoticeView()
    /// Why Loon opened in safe mode, above the other notices, for as long as it lasts.
    let safeModeNotice = SafeModeNoticeView()
    /// The New Tab row's button, under the line between kept items and tabs. It opens the launcher.
    let newTabButton = PressButton()
    /// Clear, at the line's right end while the pointer is over the New Tab row.
    let clearTabsButton = ClearTabsButton()
    let favoritesGrid = FavoritesGridView()
    /// A private window's sidebar is this one dark fill whatever the Mac's appearance, under its "Private" heading.
    static let privateFill = RGBAColor(red: 0.12, green: 0.11, blue: 0.15, alpha: 1)
    /// Whether the window is a private one (`BrowserApplication.isPrivate`).
    var isPrivate: Bool { browser?.application.isPrivate == true }

    /// The current space's icon and name, above its kept items.
    let spaceHeading = SpaceHeadingView()
    let outlineView = SidebarOutlineView()
    var keyboard = SidebarKeyboard()
    var presentKeyboardMenu: (NSMenu, NSView) -> Void = { menu, anchor in
        menu.popUp(positioning: nil, at: NSPoint(x: Theme.sidebarInset, y: anchor.bounds.midY), in: anchor)
    }
    let spaceBar = SpaceBar()
    /// A page out of view that plays, with Play/Pause and Show, above the space bar while there is one.
    let nowPlaying = NowPlayingStrip()
    private var nowPlayingTop: NSLayoutConstraint!
    private var nowPlayingHeight: NSLayoutConstraint!
    let newsButton = NSButton(title: "What’s New", target: nil, action: nil)
    let dismissNews = BarButton(symbol: "xmark", label: "Dismiss What’s New", id: "news.dismiss", side: 24)
    private let newsRow = NSStackView()
    /// Below What's New while a downloaded version of Loon waits (`AppUpdates.waiting`): its Restart button installs
    /// that version and opens Loon again.
    let updateCard = UpdateCard()
    var updateButton: CapsuleButton { updateCard.button }
    /// The offer to make Loon the default browser, above What's New (`BrowserApplication.offersDefaultBrowser`): a card
    /// with Loon's icon, a title and a full-width button.
    let defaultBrowserCard = DefaultBrowserCard()
    var defaultBrowserButton: CapsuleButton { defaultBrowserCard.button }
    var dismissDefaultBrowser: BarButton { defaultBrowserCard.dismiss }
    /// The default browser card, What's New and the update card, above the space bar; a hidden one takes no room.
    private let footer = NSStackView()
    // NSSplitViewItem.sidebar supplies the glass (on 26+) or visual-effect material. Do not nest another.
    let background = TintedView()
    /// Under the tint in Light: the near-white surface over most of the glass, as Arc's sidebar, since macOS's light
    /// glass alone reads as grey. Clear in Dark, where the glass shows with only the tint over it.
    let lightWash = TintedView()
    var accessibilityDisplayOptions: () -> (reduceTransparency: Bool, increaseContrast: Bool) = {
        (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }
    private var items: [SidebarItem.Kind: SidebarItem] = [:]
    /// The reload gate, the inline rename, the pending width and the drop hint (LoonRuntime's
    /// `SidebarEditingCore`, machine 5 of docs/state-machines.md). Changed only through `send`.
    private(set) var editing = SidebarEditing.initial
    /// While the shell itself changes rows, expansion or selection, outline callbacks are not the person's actions.
    private var isSyncing: Bool { editing.syncing }
    /// The style of the hint the core shows next; the core decides only whether one shows.
    private var hintStyle: NoticeView.Style = .info
    private var widthTimer: Timer?
    /// Set while Escape ends a rename, so its end is not read as a commit.
    private var cancellingRename = false
    private var renameFromRing = false
    private(set) var compact = false
    private(set) var accent = NSColor.controlAccentColor
    /// Chrome colors that stay readable over the current space's tint.
    private(set) var chrome = SidebarChrome(background: .windowBackgroundColor, secondary: .secondaryLabelColor,
                                            tertiary: .tertiaryLabelColor, field: Theme.sidebarFill,
                                            fieldFill: Theme.sidebarFill, fieldHint: .tertiaryLabelColor)
    /// Whether the sidebar is drawn as its solid estimate rather than the space's tint over the material: with
    /// Reduce Transparency, Increase Contrast or a high-contrast appearance. The File Library follows it.
    private(set) var drawsSolidBackground = false
    /// The tint the chrome was worked out for, so a change of appearance can work it out again.
    private var tint: RGBAColor?
    /// Everything `applyChrome` reads, as it last worked the chrome out: the same inputs make the same chrome.
    private struct ChromeInputs: Equatable {
        var tint: RGBAColor
        var isPrivate: Bool
        var appearance: NSAppearance.Name
        var windowAppearance: NSAppearance.Name
        var reduceTransparency: Bool
        var increaseContrast: Bool
        var accent: NSColor
    }
    private var chromeInputs: ChromeInputs?
    /// The node whose title is being edited inline.
    var renamingNodeID: NodeID? { editing.renamingNode }
    /// How many times the outline was rebuilt from the store, for tests and benchmarks.
    private(set) var reloadCount = 0
    /// Chosen rows in selection order, ending on the page clicked or the row reached by ⇧-arrow;
    /// empty while one row is selected. The split row is chosen under its lead page and stands for all its pages.
    private(set) var chosenRows: [NodeID] = []
    /// Where a ⇧-click's range starts: the row last clicked without Shift, or last added with ⌘-click.
    private var rangeAnchor: NodeID?
    /// Says what VoiceOver should read when the chosen rows change. Tests replace it.
    var announce: (String) -> Void = { text in
        guard let element = NSApp.mainWindow ?? NSApp.keyWindow else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The narrowest the sidebar is shown. The library allows 160 pt (older builds saved that), but below
    /// 180 the navigation buttons meet the window buttons and too little of a title shows, so a narrower
    /// stored width is shown at 180 and kept as it is until the person resizes the sidebar.
    static let minimumWidth = CGFloat(SidebarWidth.minimum)

    /// The width a space's stored sidebar width is shown at in a window whose content is `windowWidth` wide:
    /// at least the narrowest, at most 320 pt and two fifths of the window. A stored width outside those is
    /// kept as it is until the person resizes the sidebar.
    static func shownWidth(_ stored: Double, inWindowOfWidth windowWidth: CGFloat) -> Double {
        SidebarWidth.shown(stored, inWindowOfWidth: Double(windowWidth))
    }

    /// Everything the sidebar shows. It lives in `view`, the sidebar column's view, and moves into the floating
    /// panel while the hidden sidebar peeks over the page (`SidebarPeek`), so one set of controls serves both.
    private(set) var contentView: SidebarRootView!
    private var contentPins: [NSLayoutConstraint] = []

    /// Moves the sidebar's content into `host`, filling it.
    func lendContent(to host: NSView) {
        loadViewIfNeeded()
        guard contentView.superview !== host else { return }
        place(contentView, in: host)
        nameSidebarButton("Pin Sidebar")
    }

    /// Puts the sidebar's content back in the sidebar column.
    func takeContentBack() {
        guard isViewLoaded, contentView.superview !== view else { return }
        place(contentView, in: view)
        nameSidebarButton("Hide Sidebar")
    }

    private func nameSidebarButton(_ label: String) {
        sidebarButton.setAccessibilityLabel(label)
        sidebarButton.toolTip = label + "  ⌘S"
    }

    private func place(_ content: NSView, in host: NSView) {
        NSLayoutConstraint.deactivate(contentPins)
        content.removeFromSuperview()
        host.addSubview(content)
        if let library {
            library.removeFromSuperview()
            host.addSubview(library)
        }
        pinContent()
    }

    /// The window's Library while it stands in place of the tabs, in the column or the floating panel.
    private(set) var library: LibraryView?

    /// How much of the top full screen's title bar lies over.
    private var coveredTop: CGFloat = 0

    /// Puts the Library where the tabs are. They stay under it, hidden and as wide as they were, so opening and closing it
    /// lays none of their rows out again.
    func showLibrary(_ library: LibraryView) {
        loadViewIfNeeded()
        guard self.library !== library, let host = contentView.superview else { return }
        self.library = library
        library.translatesAutoresizingMaskIntoConstraints = false
        library.noticeView.accent = accent
        library.coveredTop = coveredTop
        contentView.isHidden = true
        host.addSubview(library)
        pinContent()
    }

    /// Takes the Library away and gives the tabs their place back, as wide as they were until the column is too.
    func hideLibrary() {
        library?.noticeView.hide()
        library?.removeFromSuperview()
        library = nil
        contentView.isHidden = false
        pinContent()
    }

    private func pinContent() {
        guard let content = contentView, let host = content.superview else { return }
        NSLayoutConstraint.deactivate(contentPins)
        contentPins = [
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ]
        if browser?.shelf?.isDrawn == true {
            let tabs = browser.map { CGFloat($0.shownSidebarWidth($0.state.sidebar.width)) } ?? content.frame.width
            contentPins.append(content.widthAnchor.constraint(equalToConstant: tabs))
        } else {
            contentPins.append(content.trailingAnchor.constraint(equalTo: host.trailingAnchor))
        }
        if let library {
            contentPins += [
                library.topAnchor.constraint(equalTo: host.topAnchor),
                library.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                library.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                library.widthAnchor.constraint(equalToConstant: LibraryView.width),
            ]
        }
        NSLayoutConstraint.activate(contentPins)
    }

    override func loadView() {
        let root = SidebarRootView()
        root.sidebar = self
        root.clipsToBounds = true
        root.onAppearanceChange = { [weak self] in self?.appearanceChanged() }
        root.translatesAutoresizingMaskIntoConstraints = false
        for fill in [lightWash, background] {
            fill.wantsLayer = true
            fill.translatesAutoresizingMaskIntoConstraints = false
            // AppKit moves layers that are not views', such as a space switch's pictured rows, behind every view's.
            fill.layer?.zPosition = -1
            root.addSubview(fill)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

        sidebarButton.target = self; sidebarButton.action = #selector(toggleSidebar)
        nameSidebarButton("Hide Sidebar")
        backButton.target = self; backButton.action = #selector(goBack)
        forwardButton.target = self; forwardButton.action = #selector(goForward)
        for button in [backButton, forwardButton] { button.tab = { [weak self] in self?.browser?.selectedTab } }
        reloadButton.target = self; reloadButton.action = #selector(reloadOrStop)

        let navRow = NSStackView(views: [backButton, forwardButton, reloadButton])
        // Arc's arrows and reload sit 34 pt apart, center to center.
        navRow.spacing = Self.toolbarButtonPitch - Self.toolbarButtonSize
        navRow.translatesAutoresizingMaskIntoConstraints = false

        addressField.target = self
        addressField.action = #selector(addressCommitted)
        addressField.onFinishEditing = { [weak self] in self?.browser?.focusShownPage() }
        addressField.onSiteButton = { [weak self] anchor in self?.browser?.presentSitePanel(from: anchor) }
        addressField.onBoostButton = { [weak self] in self?.browser?.toggleBoostPanel() }
        addressField.translatesAutoresizingMaskIntoConstraints = false
        addressField.onTextChange = { [weak self] in self?.suggestions.update() }
        addressField.artwork = { [weak self] url in
            guard let self, let image = browser?.context.favoriteIcons.artwork(for: url) else { return nil }
            return SiteIconPlate.image(image, on: chrome.field)
        }
        addressField.siteCompletion.complete(from: { [weak self] in self?.browser?.application },
                                             profile: { [weak self] in self?.browser?.profileID })
        addressField.onSearchTyped = { [weak self] typed in
            guard let browser = self?.browser else { return }
            browser.navigate(to: browser.context.addressInput.search(typed).url)
        }
        addressField.onEndEditing = { [weak self] in self?.suggestions.dismiss() }
        addressField.commandHandler = { [weak self] selector, textView in
            self?.suggestions.handle(selector, in: textView) ?? false
        }
        let suggestionsView = suggestions.view
        suggestionsView.translatesAutoresizingMaskIntoConstraints = false
        noticeView.translatesAutoresizingMaskIntoConstraints = false
        safeModeNotice.translatesAutoresizingMaskIntoConstraints = false

        newTabButton.title = "New Tab"
        newTabButton.image = Theme.symbol("plus", "New Tab", pointSize: 12, weight: .medium)
        newTabButton.imagePosition = .imageLeading
        newTabButton.imageHugsTitle = true
        newTabButton.alignment = .left
        newTabButton.isBordered = false
        newTabButton.contentTintColor = .secondaryLabelColor
        newTabButton.font = .systemFont(ofSize: 13)
        newTabButton.identifier = NSUserInterfaceItemIdentifier("tabs.new")
        newTabButton.setAccessibilityLabel("New Tab")
        newTabButton.toolTip = "New Tab  ⌘T"
        newTabButton.translatesAutoresizingMaskIntoConstraints = false
        newTabButton.target = self
        newTabButton.action = #selector(newTab)
        clearTabsButton.title = "Clear"
        clearTabsButton.isBordered = false
        clearTabsButton.font = .systemFont(ofSize: 12, weight: .medium)
        clearTabsButton.contentTintColor = .secondaryLabelColor
        clearTabsButton.identifier = NSUserInterfaceItemIdentifier("tabs.clear")
        clearTabsButton.toolTip = "Archive the tabs no window shows"
        clearTabsButton.target = self
        clearTabsButton.action = #selector(clearTabsClicked)
        clearTabsButton.clearableCount = { [weak self] in self?.browser?.clearableTabs.count ?? 0 }
        favoritesGrid.sidebar = self
        favoritesGrid.translatesAutoresizingMaskIntoConstraints = false
        let favoritesScroll = OverlayScrollView()
        favoritesScroll.translatesAutoresizingMaskIntoConstraints = false
        favoritesScroll.drawsBackground = false
        favoritesScroll.hasVerticalScroller = true
        favoritesScroll.autohidesScrollers = true
        favoritesScroll.documentView = favoritesGrid
        spaceHeading.sidebar = self
        spaceHeading.onCollapse = { [weak self] hides in self?.setHidesKeptItems(hides) }

        configureOutline()
        let scroll = OverlayScrollView()
        for part in [favoritesScroll, spaceHeading, scroll] as [NSView] { part.wantsLayer = true }
        scroll.sidebar = self
        scroll.fadingEdges = (top: true, bottom: true)
        scroll.scrollerStyle = .overlay
        scroll.documentView = outlineView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        newsButton.bezelStyle = .accessoryBarAction
        newsButton.isBordered = false
        newsButton.font = .systemFont(ofSize: 12, weight: .medium)
        newsButton.target = self; newsButton.action = #selector(openNews)
        dismissNews.target = self; dismissNews.action = #selector(hideNews)
        newsRow.addArrangedSubview(newsButton)
        newsRow.addArrangedSubview(dismissNews)
        newsRow.translatesAutoresizingMaskIntoConstraints = false
        newsRow.isHidden = true
        updateButton.target = self; updateButton.action = #selector(restartToUpdate)
        updateCard.isHidden = true
        defaultBrowserButton.target = self; defaultBrowserButton.action = #selector(acceptDefaultBrowserOffer)
        dismissDefaultBrowser.target = self; dismissDefaultBrowser.action = #selector(dismissDefaultBrowserOffer)
        defaultBrowserCard.isHidden = true
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        footer.detachesHiddenViews = true
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(defaultBrowserCard)
        footer.addArrangedSubview(newsRow)
        footer.addArrangedSubview(updateCard)
        nowPlaying.sidebar = self
        nowPlaying.translatesAutoresizingMaskIntoConstraints = false
        nowPlaying.isHidden = true
        nowPlayingTop = nowPlaying.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 0)
        nowPlayingHeight = nowPlaying.heightAnchor.constraint(equalToConstant: 0)
        spaceBar.sidebar = self
        spaceBar.translatesAutoresizingMaskIntoConstraints = false

        for view in [sidebarButton, navRow, addressField, suggestionsView, safeModeNotice, noticeView, favoritesScroll,
                     spaceHeading, scroll, nowPlaying, footer, spaceBar] {
            root.addSubview(view)
        }
        toolbarTop = navRow.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.toolbarTop)
        // A zero-height outline can expand to its entire document on a divider move. Let the
        // favorites viewport shrink instead, without shrinking the tiles or growing the window.
        let fitFavorites = favoritesScroll.heightAnchor.constraint(equalTo: favoritesGrid.heightAnchor)
        fitFavorites.priority = .defaultLow
        let tabRoom = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 3 * (Theme.rowHeight + outlineView.intercellSpacing.height))
        tabRoom.priority = NSLayoutConstraint.Priority(998)
        let tileRoom = favoritesScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: FavoritesGridView.tileHeight(compact: false))
        tileRoom.priority = NSLayoutConstraint.Priority(999)
        safeModeNotice.spacingBelow = noticeView.topAnchor.constraint(equalTo: safeModeNotice.bottomAnchor)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            lightWash.topAnchor.constraint(equalTo: root.topAnchor),
            lightWash.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            lightWash.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            lightWash.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            toolbarTop,
            sidebarButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            sidebarButton.topAnchor.constraint(equalTo: navRow.topAnchor),
            navRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.toolbarTrailing),
            navRow.heightAnchor.constraint(equalToConstant: Self.toolbarButtonSize),

            // As far under the toolbar as Arc's.
            addressField.topAnchor.constraint(equalTo: navRow.bottomAnchor, constant: 6),
            addressField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            addressField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            addressField.heightAnchor.constraint(equalToConstant: 36),

            suggestionsView.topAnchor.constraint(equalTo: addressField.bottomAnchor),
            suggestionsView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            suggestionsView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),

            // Arc's tiles start 8 pt under the address field; the safe mode notice and other notices show in that room.
            safeModeNotice.topAnchor.constraint(equalTo: suggestionsView.bottomAnchor, constant: 4),
            safeModeNotice.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            safeModeNotice.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            safeModeNotice.spacingBelow!,

            noticeView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            noticeView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),

            favoritesScroll.topAnchor.constraint(equalTo: noticeView.bottomAnchor, constant: 4),
            favoritesScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            favoritesScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            favoritesScroll.heightAnchor.constraint(lessThanOrEqualTo: favoritesGrid.heightAnchor),
            fitFavorites, tabRoom, tileRoom,
            favoritesGrid.topAnchor.constraint(equalTo: favoritesScroll.contentView.topAnchor),
            favoritesGrid.leadingAnchor.constraint(equalTo: favoritesScroll.contentView.leadingAnchor),
            favoritesGrid.widthAnchor.constraint(equalTo: favoritesScroll.contentView.widthAnchor),

            // The heading's center 26 pt below the tiles, whose grid ends `bottomInset` below them.
            spaceHeading.topAnchor.constraint(equalTo: favoritesScroll.bottomAnchor,
                                              constant: 26 - FavoritesGridView.bottomInset - SpaceHeadingView.height / 2),
            spaceHeading.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            spaceHeading.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: spaceHeading.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            nowPlayingTop, nowPlayingHeight,
            nowPlaying.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            nowPlaying.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            footer.topAnchor.constraint(equalTo: nowPlaying.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            defaultBrowserCard.widthAnchor.constraint(equalTo: footer.widthAnchor),
            newsRow.heightAnchor.constraint(equalToConstant: Self.footerRowHeight),
            newsRow.trailingAnchor.constraint(lessThanOrEqualTo: footer.trailingAnchor),
            updateCard.widthAnchor.constraint(equalTo: footer.widthAnchor),
            spaceBar.topAnchor.constraint(equalTo: footer.bottomAnchor, constant: 8),
            spaceBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            spaceBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            // A second row of spaces grows the bar upward; the first row stays centered where Arc's strip is.
            spaceBar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -(SpaceBar.centerAboveBottom - SpaceBar.oneRowHeight / 2)),
        ])
        if isPrivate {
            // Dark whatever the Mac's appearance; only the sidebar, so pages keep the color scheme they are asked for.
            root.appearance = NSAppearance(named: .darkAqua)
            favoritesGrid.isHidden = true
        }
        contentView = root
        view = NSView()
        place(root, in: view)
        // Tab goes from the address field to the favorites, on to the list and then to the space bar.
        addressField.textField.nextKeyView = favoritesGrid
        favoritesGrid.nextKeyView = outlineView
        outlineView.nextKeyView = spaceBar
    }

    @objc private func toggleSidebar() { browser?.splitController.toggleSidebar(nil) }

    /// In a window the toolbar sits under the window buttons' row. Full screen keeps those buttons in macOS's own title
    /// bar, so the toolbar takes their row, below the `covered` points that bar lies over while it is out.
    func setFullScreen(_ fullScreen: Bool, covered: CGFloat = 0) {
        toolbarTop.constant = fullScreen ? covered + Self.topRowTop : Self.toolbarTop
        coveredTop = fullScreen ? covered : 0
        library?.coveredTop = coveredTop
    }

    /// The center line of the sidebar's top row, below the window's top: Arc's window buttons are drawn centered on it.
    static let topRowCenter: CGFloat = 24

    /// Arc's toolbar buttons: 32 pt, reload's center 22 pt from the right edge and the arrows 34 pt apart to its left.
    static let toolbarButtonSize: CGFloat = 32
    static let topRowTop = topRowCenter - toolbarButtonSize / 2
    static let toolbarTop = topRowTop + toolbarButtonPitch
    static let toolbarButtonPitch: CGFloat = 34
    static let toolbarTrailing = 22 - toolbarButtonSize / 2

    static let footerRowHeight: CGFloat = 28

    /// Shows the rows above the space bar that are due: the default browser offer, What's New, then the update card.
    func updateFooter() {
        let offers = browser?.application.offersDefaultBrowser == true
        let news = browser?.application.news.announces == true
        defaultBrowserCard.isHidden = !offers
        newsRow.isHidden = !news
        updateCard.isHidden = browser?.application.updates.waiting != true
    }
    /// Shows the page out of view that started playing most recently, or hides the strip.
    func refreshNowPlaying() {
        guard isViewLoaded, let browser else { return }
        let shows = nowPlaying.reload(in: browser)
        guard shows == nowPlaying.isHidden else { return }
        nowPlaying.isHidden = !shows
        nowPlayingTop.constant = shows ? 6 : 0
        nowPlayingHeight.constant = shows ? NowPlayingStrip.height : 0
    }

    @objc private func openNews() { browser?.application.presentNews(in: view.window) }
    @objc private func hideNews() { browser?.application.dismissNews() }
    @objc private func restartToUpdate() { browser?.application.updates.installAndRelaunch() }
    @objc private func acceptDefaultBrowserOffer() { browser.map { $0.application.makeDefaultBrowser(from: $0) } }
    @objc private func dismissDefaultBrowserOffer() { browser?.application.endDefaultBrowserOffer() }

    private func configureOutline() {
        let column = SidebarColumn(identifier: NSUserInterfaceItemIdentifier("node"))
        // Measured on the scroll view, which a legacy scroller showing or hiding does not narrow, so rows do
        // not shift when one appears.
        column.willChangeWidth = { [weak outlineView] width in
            guard let outlineView else { return }
            outlineView.indentationPerLevel = SidebarOutlineView.indentation(forWidth: outlineView.enclosingScrollView?.frame.width ?? width)
        }
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.indentationPerLevel = 14
        outlineView.indentationMarkerFollowsCell = false
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.backgroundColor = .clear
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .regular
        outlineView.focusRingType = .none
        outlineView.allowsEmptySelection = true
        // Several rows show selected while ⌘-click and ⇧-click choose them (`chosenRows`); the sidebar decides which.
        outlineView.allowsMultipleSelection = true
        outlineView.floatsGroupRows = false
        outlineView.identifier = NSUserInterfaceItemIdentifier("sidebar.outline")
        outlineView.setAccessibilityLabel("Tabs and folders")
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.sidebar = self
        outlineView.target = self
        outlineView.action = #selector(outlineClicked)
        outlineView.doubleAction = #selector(outlineDoubleClicked)
        outlineView.onModifierClick = { [weak self] point, modifiers in self?.modifierClicked(at: point, modifiers: modifiers) ?? false }
        outlineView.onOptionClick = { [weak self] row, point in self?.optionClicked(row: row, at: point) ?? false }
        outlineView.registerForDraggedTypes([.loonNode, .URL])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        // AppKit's own insertion mark is a bright blue line with a ring, whatever the space's colors: the outline
        // draws its own (`SidebarOutlineView.showDropMark`).
        outlineView.draggingDestinationFeedbackStyle = .none
        outlineView.autoresizesOutlineColumn = false
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
    }

    // MARK: Customization

    func apply(_ settings: SpaceSettings, space: Space) {
        compact = browser?.state.sidebar.isCompact == true
        accent = NSColor(settings.accent)
        outlineView.accent = accent
        noticeView.accent = accent
        defaultBrowserCard.button.accent = accent
        updateCard.accent = accent
        let wash = Self.wash(of: settings)
        let recolor = tint != nil && tint != wash
        tint = wash
        // A new tint recolors the rows, favorites and extension controls already on screen, as an appearance change
        // does, without reloading them.
        if recolor {
            appearanceChanged()
        } else if !applyChrome() {
            // The chrome stands, but what it frames follows the store. The outline's rebuild reloads the space bar and
            // heading, except while a rename or a reported expansion holds that rebuild back.
            refreshNowPlaying()
            if editing.reload != .idle {
                spaceBar.reload()
                reloadSpaceHeading()
            }
        }
    }

    /// Works out the chrome for the tint and the sidebar's current appearance, and gives it to the
    /// buttons, the address field and the space bar. Rows take it when they are made. Returns false, having
    /// changed nothing, when nothing it reads changed since it last ran: every command redraws the window.
    @discardableResult
    private func applyChrome() -> Bool {
        guard let tint else { return false }
        // The glass child can be vibrant even when the window explicitly requests higher contrast.
        let appearance = (view.window?.appearance ?? view.window?.effectiveAppearance ?? view.effectiveAppearance).name
        let options = accessibilityDisplayOptions()
        let inputs = ChromeInputs(tint: tint, isPrivate: isPrivate, appearance: contentView.effectiveAppearance.name,
                                  windowAppearance: appearance, reduceTransparency: options.reduceTransparency,
                                  increaseContrast: options.increaseContrast, accent: accent)
        guard inputs != chromeInputs else { return false }
        chromeInputs = inputs
        let sidebarChrome = FlowTrace.begin("SidebarChrome")
        defer { FlowTrace.end(sidebarChrome) }
        let solid: Bool
        (chrome, solid) = makeChrome(over: tint, options: options, windowAppearance: appearance)
        drawsSolidBackground = solid
        background.tint = chrome.glassTint(tint, solid: solid)
        lightWash.tint = SidebarChrome.glassWash(in: contentView.effectiveAppearance)
        for button in [sidebarButton, backButton, forwardButton, reloadButton, newTabButton, clearTabsButton] {
            button.contentTintColor = chrome.secondary
        }
        addressField.fill = chrome.fieldFill
        addressField.applyHintColor(chrome.fieldHint)
        addressField.glyphColor = chrome.fieldGlyph
        // The suggestions' card is the address field's fill over the same tint, so the same color reads on it.
        suggestions.view.fill = chrome.fieldFill
        suggestions.view.detailColor = chrome.fieldHint
        addressField.focusColor = SelectionStyle.focusEdge(accent: accent, background: chrome.background,
                                                           ink: chrome.secondary.withAlphaComponent(1))
        spaceBar.chrome = chrome
        spaceBar.reload()
        nowPlaying.chrome = chrome
        refreshNowPlaying()
        reloadSpaceHeading()
        browser?.shelf?.sidebarChromeChanged()
        browser?.recentFiles?.sidebarChromeChanged()
        browser?.fullScreenBar.tint = chrome.background
        return true
    }

    /// The tint the sidebar takes for `settings`. Older/imported settings may exceed the look editor's range. Preserve
    /// the stored strength, but never let the ordinary tint obscure the material completely.
    private static func wash(of settings: SpaceSettings) -> RGBAColor {
        var wash = settings.tint
        wash.alpha = min(wash.alpha, SpaceSettings.tintStrengthRange.upperBound)
        return wash
    }

    /// The chrome over `tint` in the sidebar's appearance, and whether the sidebar is then drawn solid.
    private func makeChrome(over tint: RGBAColor, options: (reduceTransparency: Bool, increaseContrast: Bool),
                            windowAppearance: NSAppearance.Name) -> (chrome: SidebarChrome, solid: Bool) {
        var chrome = SidebarChrome.make(tint: isPrivate ? Self.privateFill : tint, appearance: contentView.effectiveAppearance)
        chrome.increaseContrast = options.increaseContrast || SidebarChrome.isHighContrast(windowAppearance)
        return (chrome, isPrivate || options.reduceTransparency || chrome.increaseContrast)
    }

    /// The chrome, the accent and the background's tint this sidebar shows a space with `settings` in, without showing
    /// it: a space swipe draws its neighbor in them before the window switches.
    func look(of settings: SpaceSettings) -> (chrome: SidebarChrome, accent: NSColor, background: NSColor) {
        let tint = Self.wash(of: settings)
        let appearance = (view.window?.appearance ?? view.window?.effectiveAppearance ?? view.effectiveAppearance).name
        let (chrome, solid) = makeChrome(over: tint, options: accessibilityDisplayOptions(), windowAppearance: appearance)
        return (chrome, NSColor(settings.accent), chrome.glassTint(tint, solid: solid))
    }

    func reloadSpaceHeading() {
        guard let browser, let space = browser.state.spaces[browser.spaceID] else { return }
        spaceHeading.configure(space, color: chrome.secondary, hasKeptItems: hasKeptItems,
                               keptHidden: browser.state.sidebar.hidesKeptItems)
    }

    /// The chrome's colors are fixed for one appearance, so switching between Light and Dark works
    /// them out again and recolors the rows on screen in place. Nothing is reloaded: rows, selection,
    /// editing and hint heights stay as they are.
    @objc nonisolated private func accessibilityOptionsChanged() {
        Task { @MainActor [weak self] in self?.appearanceChanged() }
    }

    private func appearanceChanged() {
        guard tint != nil else { return }
        chromeInputs = nil
        applyChrome()
        // The reload a space switch ends with makes every row and tile again in the new chrome.
        guard !holdsReloads else { heldReload = true; return }
        repaintRows()
        rowPaint = RowPaint(accent: accent, chrome: chrome)
        favoritesGrid.reload()
    }

    /// Paints the rows the outline has made in the sidebar's accent and chrome, as they stand.
    private func repaintRows() {
        outlineView.enumerateAvailableRowViews { view, row in
            if let view = view as? TabRowView {
                view.accent = accent
                view.chrome = chrome
            }
            switch outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) {
            case let cell as NewTabRowView:
                cell.chrome = chrome
            case let cell as NodeCellView:
                guard let id = cell.nodeID, let browser, let node = browser.state.nodes[id] else { return }
                configure(cell, node: node, in: browser)
            case let cell as SplitRowCellView:
                guard let browser, let splitRow else { return }
                configure(cell, split: splitRow, in: browser)
            default:
                break
            }
        }
    }

    // MARK: Sync from the store

    func item(_ kind: SidebarItem.Kind) -> SidebarItem {
        if let item = items[kind] { return item }
        let item = SidebarItem(kind)
        items[kind] = item
        return item
    }

    func container(for section: SidebarItem.Section) -> Container? {
        guard let browser else { return nil }
        switch section {
        case .favorites: return .favorites(browser.profileID)
        case .kept: return .kept(browser.profileID)
        case .temporary: return .temporary(browser.spaceID)
        }
    }

    /// The children of each section, and of every folder of the shown space whether open or closed, as
    /// of the last reload. The outline's data source answers from this, never from the store directly,
    /// so the outline always sees the rows it was last told about, and a reload reads the library once
    /// instead of once for every row.
    private var structure: [SidebarItem.Kind: [SidebarItem]] = [:]

    /// The sections the outline shows: favorites are tiles above it.
    static let outlineSections: [SidebarItem.Section] = [.kept, .temporary]

    /// Where each node with a row sat at the last reload: its parent row, its place among its siblings and, for
    /// a folder, whether it was open. Equal places for the same nodes mean the same rows in the same order, so
    /// `updateRows` can confirm the outline is current without rebuilding and sorting the whole structure.
    private struct RowPlace: Equatable {
        var parent: SidebarItem.Kind
        var position: Int
        var expanded: Bool?
    }
    private var places: [NodeID: RowPlace] = [:]
    /// Whether each folder's row last showed it open. A row that shows it otherwise is drawn as it changes.
    private var shownFolders: [NodeID: Bool] = [:]
    /// When folders last opened or shut under the eye, while their fronts still move; kept here, not in the row,
    /// since a reload may draw the folder in another row.
    private var folderMoves: [NodeID: CFTimeInterval] = [:]

    /// A split shown as one row: the page whose place the row takes (the first of them in their list) and the
    /// pages in the split's reading order.
    struct SplitRow: Equatable {
        var lead: NodeID
        var members: [NodeID]
    }

    /// The split of the shown space as one row, as of the last reload.
    private(set) var splitRow: SplitRow?
    /// The page whose half is being dragged out of the split row.
    private(set) var draggedHalf: NodeID?

    /// The space's split as one row when every page of it is one of the space's own tabs. A kept page or a favorite has
    /// its place among rows of its own, so a split with one leaves each page its own row with a split badge.
    static func splitRow(_ state: BrowserState, space: SpaceID) -> SplitRow? {
        guard let split = state.splitViews[space] else { return nil }
        let nodes = split.members.compactMap { state.nodes[$0] }
        guard nodes.count == split.members.count,
              nodes.allSatisfy({ $0.kind.isPage && $0.container == .temporary(space) }),
              let lead = nodes.min(by: { $0.position < $1.position }) else { return nil }
        return SplitRow(lead: lead.id, members: split.members)
    }

    /// The node whose outline row shows `id`: the split row's for one of its pages, its own otherwise.
    func rowNode(of id: NodeID) -> NodeID {
        guard let splitRow, splitRow.members.contains(id) else { return id }
        return splitRow.lead
    }

    /// A node's place among its siblings' rows. A one-space folder's comes after every shared row's: shared rows keep
    /// their places from space to space only with nothing above them that some spaces lack.
    nonisolated static func rowPosition(of node: Node, in state: BrowserState) -> Int {
        state.folderSpaces[node.id] == nil ? node.position : node.position + 1 << 32
    }

    private static func place(of node: Node, in section: SidebarItem.Section, _ state: BrowserState) -> RowPlace {
        RowPlace(parent: node.parentID.map { .node($0) } ?? .section(section), position: rowPosition(of: node, in: state),
                 expanded: node.kind == .folder ? node.isExpanded : nil)
    }

    /// The window's kept tree and temporary tabs, each under its section or folder in order, and each node's place.
    /// Reads only the sibling groups the window shows, from the library's index of them, never every node of the
    /// library: at ten thousand items that read was most of each reload. A one-space folder of another space is left
    /// out with everything in it, as `BrowserState.onlySpace(of:)` says. Sorts (position, id) pairs: sorting whole
    /// `Node` values copies every title and address.
    /// Whether the space has kept items to show. A kept node inside a folder has that folder above it at the top, so the
    /// top level says whether any shows.
    private static func hasKept(_ state: BrowserState, for browser: BrowserWindowController) -> Bool {
        state.childIDs(of: .kept(browser.profileID)).contains { id in
            (state.folderSpaces[id].map { $0 == browser.spaceID } ?? true) && state.nodes[id].map { !browser.hidesEasel($0) } == true
        }
    }

    private func makeStructure(_ state: BrowserState, for browser: BrowserWindowController)
        -> (structure: [SidebarItem.Kind: [SidebarItem]], places: [NodeID: RowPlace], keptHidden: Bool, hasKept: Bool) {
        let hidden = state.sidebar.hidesKeptItems
        let keptContainer = Container.kept(browser.profileID)
        let space = browser.spaceID
        func isShown(_ id: NodeID) -> Bool { state.folderSpaces[id].map { $0 == space } ?? true }
        let hasKept = Self.hasKept(state, for: browser)
        var structure: [SidebarItem.Kind: [SidebarItem]] = [:]
        var places: [NodeID: RowPlace] = [:]
        let split = Self.splitRow(state, space: space)
        func add(_ container: Container, parent: NodeID?, section: SidebarItem.Section) {
            var siblings: [(position: Int, id: NodeID)] = []
            for id in state.childIDs(of: container, parent: parent) {
                guard let node = state.nodes[id], parent != nil || isShown(id) else { continue }
                let place = Self.place(of: node, in: section, state)
                places[id] = place
                if node.kind == .folder { add(container, parent: id, section: section) }
                if browser.hidesEasel(node) { continue }
                // A split's other pages are halves of its row.
                if let split, split.lead != id, split.members.contains(id) { continue }
                siblings.append((place.position, id))
            }
            if !siblings.isEmpty {
                structure[parent.map { .node($0) } ?? .section(section)] = Self.inOrder(siblings).map { item(.node($0)) }
            }
        }
        if !hidden { add(keptContainer, parent: nil, section: .kept) }
        add(.temporary(space), parent: nil, section: .temporary)
        return (structure, places, hidden, hasKept)
    }

    /// What `structure` and `places` were last made from, for the next rebuild to make again only what changed since.
    private struct StructureSource {
        /// The library they were made from, which says what was under a folder that no longer shows.
        var state: BrowserState
        /// The store and its `structureRevision` then.
        var store: ObjectIdentifier
        var revision: Int
        var profile: ProfileID
        var space: SpaceID
        var showsEasels: Bool
        var split: SplitRow?
    }
    private var structureSource: StructureSource?
    /// Rebuilds that made only what changed, and those whose result differed from `makeStructure`'s while
    /// `checksStructure` was on, for tests.
    private(set) var structureUpdates = 0, structureMismatches: [String] = []
    /// Makes every rebuild that makes only what changed compare its result with `makeStructure`'s, for tests.
    static var checksStructure = false

    /// The nodes whose rows to place again since `structure` was made, or nil when every row must be made again: in
    /// another profile, with easels shown otherwise, or after a commit that changed what places every row.
    private func placedOtherwise(for browser: BrowserWindowController) -> Set<NodeID>? {
        guard let source = structureSource, source.store == ObjectIdentifier(browser.application.store),
              source.profile == browser.profileID,
              source.showsEasels == browser.application.showsEasels,
              var nodes = browser.application.store.nodesPlacedOtherwise(sinceStructure: source.revision) else { return nil }
        if source.space != browser.spaceID {
            // Another space of the profile: its own tabs and the folders kept to one space show instead.
            nodes.formUnion(source.state.childIDs(of: .temporary(source.space)))
            nodes.formUnion(browser.state.childIDs(of: .temporary(browser.spaceID)))
            nodes.formUnion(browser.state.folderSpaces.keys)
        }
        // Past a quarter of the rows, making them all is quicker than finding each one's place.
        return nodes.count <= max(places.count / 4, 64) ? nodes : nil
    }

    /// `makeStructure`'s result made from the last one, reading only the groups of `changed` nodes, which hold every
    /// node placed otherwise since: their old and new parents, and what is under a folder that starts or stops
    /// showing. Returns the groups whose rows it made again.
    private func updateStructure(_ state: BrowserState, for browser: BrowserWindowController, changed: Set<NodeID>,
                                 since source: StructureSource) -> Set<SidebarItem.Kind> {
        let hidden = state.sidebar.hidesKeptItems
        let keptContainer = Container.kept(browser.profileID)
        let space = browser.spaceID
        var groups = Set<SidebarItem.Kind>()
        func section(of container: Container) -> SidebarItem.Section? {
            if container == .temporary(space) { return .temporary }
            return container == keptContainer && !hidden ? .kept : nil
        }
        // A node placed otherwise has its own turn below; the rest under a folder that stops showing go with it.
        func unplace(_ id: NodeID) {
            guard let old = places.removeValue(forKey: id) else { return }
            groups.insert(old.parent)
            guard let node = source.state.nodes[id], node.kind == .folder else { return }
            structure[.node(id)] = nil
            for child in source.state.childIDs(of: node.container, parent: id) where !changed.contains(child) { unplace(child) }
        }
        func put(_ node: Node, in section: SidebarItem.Section) {
            let old = places[node.id]
            let placed = Self.place(of: node, in: section, state)
            places[node.id] = placed
            groups.formUnion([old?.parent, placed.parent].compactMap { $0 })
            // A folder that showed keeps what is under it; one that starts showing brings it.
            guard old == nil, node.kind == .folder else { return }
            for id in state.childIDs(of: node.container, parent: node.id) {
                if let child = state.nodes[id] { put(child, in: section) }
            }
        }
        // Parents before what they hold, so each node finds its parent placed or not as it now stands.
        func depth(_ node: Node) -> Int {
            var depth = 0, parent = node.parentID
            while let id = parent { depth += 1; parent = state.nodes[id]?.parentID }
            return depth
        }
        var order: [(depth: Int, id: NodeID)] = []
        for id in changed {
            let nodeDepth: Int = if let node = state.nodes[id] { depth(node) } else { -1 }
            order.append((nodeDepth, id))
        }
        order.sort { $0.depth != $1.depth ? $0.depth < $1.depth : $0.id.description < $1.id.description }
        func shows(_ node: Node) -> Bool {
            if let parent = node.parentID { return places[parent] != nil }
            guard let only = state.folderSpaces[node.id] else { return true }
            return only == space
        }
        for (_, id) in order {
            guard let node = state.nodes[id], let section = section(of: node.container), shows(node) else {
                unplace(id)
                continue
            }
            put(node, in: section)
        }
        let split = Self.splitRow(state, space: space)
        if split != source.split {
            for id in (source.split?.members ?? []) + (split?.members ?? []) { if let place = places[id] { groups.insert(place.parent) } }
        }
        for group in groups {
            let container: Container, parent: NodeID?
            switch group {
            case .section(.temporary): (container, parent) = (.temporary(space), nil)
            case .section(.kept) where !hidden: (container, parent) = (keptContainer, nil)
            case .node(let id) where places[id] != nil: (container, parent) = (state.nodes[id]!.container, id)
            default:
                structure[group] = nil
                continue
            }
            var siblings: [(position: Int, id: NodeID)] = []
            for id in state.childIDs(of: container, parent: parent) {
                guard let place = places[id], let node = state.nodes[id], !browser.hidesEasel(node) else { continue }
                if let split, split.lead != id, split.members.contains(id) { continue }
                siblings.append((place.position, id))
            }
            structure[group] = siblings.isEmpty ? nil : Self.inOrder(siblings).map { item(.node($0)) }
        }
        return groups
    }

    /// The ids by position. Off the main actor, whose isolation a sort's closure would otherwise check at every
    /// comparison.
    nonisolated static func inOrder(_ siblings: [(position: Int, id: NodeID)]) -> [NodeID] {
        siblings.sorted { $0.position < $1.position }.map(\.id)
    }

    func children(of item: SidebarItem?) -> [SidebarItem] {
        guard let kind = item?.kind else { return Self.outlineSections.map { self.item(.section($0)) } }
        return structure[kind] ?? []
    }

    /// Whether the space has kept items, shown or hidden, as of the last reload.
    private(set) var hasKeptItems = false
    /// Whether the kept items were hidden at the last reload, which then gave them no rows.
    private var keptHidden = false
    /// The line and its room are there only to set the tabs apart from kept rows above them.
    private var showsLine: Bool { hasKeptItems && !keptHidden }

    /// Hides or shows the kept items under the heading, in every space and window.
    func setHidesKeptItems(_ hides: Bool) {
        guard let browser else { return }
        // A row's rename ends, its draft kept, before its row can be hidden: the field it types into goes with the row.
        if hides, renamingNodeID != nil { view.window?.makeFirstResponder(outlineView) }
        browser.application.perform([.setHidesKeptItems(hides)], in: browser)
    }

    /// Rebuilds the outline from the store, keeping folder expansion from the model and selecting the window's
    /// node: now, a turn later while the outline reports an expansion, or once an inline rename ends.
    func reload() {
        guard isViewLoaded, browser != nil else { return }
        guard !holdsReloads else { heldReload = true; return }
        if let id = editing.renamingNode, browser?.state.nodes[id] == nil { send(.nodeRemoved(id)) }
        send(.reloadRequested)
    }

    /// Row views made so far, for tests.
    private(set) var rowsMade = 0
    private var holdsReloads = false, heldReload = false
    /// While the window switches between spaces of one profile, whose kept items stay where they are: the list stays
    /// at its place too, even when the new space's selected row is out of view.
    private var keepsScroll = false

    /// Runs `body` with its reloads held, then reloads once if it asked for any: a space switch changes the store and
    /// then the selection, and rows made between the two are only made again.
    func reloadingOnce(keepingScroll: Bool = false, _ body: () -> Void) {
        guard !holdsReloads else { return body() }
        holdsReloads = true
        keepsScroll = keepingScroll
        defer { keepsScroll = false }
        body()
        holdsReloads = false
        guard heldReload else { return }
        heldReload = false
        reload()
    }

    private func rebuildOutline() {
        let sidebarReload = FlowTrace.begin("SidebarReload")
        defer { FlowTrace.end(sidebarReload) }
        guard isViewLoaded, let browser else { return }
        reloadCount += 1
        let wasSyncing = beginSyncing()
        defer { endSyncing(wasSyncing) }
        let state = browser.state
        let successors = ringSuccessors(in: state)
        let earlier = structure
        // Rows made for the same library rows drawn the same way are the rows already confirmed; any others are not.
        if confirmedStructure != structureStamp(for: browser) { confirmedStructure = nil }
        let changedGroups: Set<SidebarItem.Kind>?
        let changedNodes = structureSource == nil ? nil : placedOtherwise(for: browser)
        if let source = structureSource, let changed = changedNodes {
            changedGroups = updateStructure(state, for: browser, changed: changed, since: source)
            keptHidden = state.sidebar.hidesKeptItems
            hasKeptItems = Self.hasKept(state, for: browser)
            structureUpdates += 1
            if Self.checksStructure {
                let made = makeStructure(state, for: browser)
                if made.structure != structure || made.places != places || made.hasKept != hasKeptItems {
                    structureMismatches.append("changed \(changed.sorted { $0.description < $1.description })")
                }
            }
        } else {
            changedGroups = nil
            (structure, places, keptHidden, hasKeptItems) = makeStructure(state, for: browser)
        }
        let earlierSplitRow = splitRow
        splitRow = Self.splitRow(state, space: browser.spaceID)
        structureSource = StructureSource(state: state, store: ObjectIdentifier(browser.application.store),
                                          revision: browser.application.store.structureRevision,
                                          profile: browser.profileID, space: browser.spaceID,
                                          showsEasels: browser.application.showsEasels, split: splitRow)
        let look = RowLook(profile: browser.profileID, compact: compact, hasKeptItems: hasKeptItems, keptHidden: keptHidden)
        // Making every row on screen again is most of a reload's time, and what a folder or close click used to wait for.
        // A list made shorter still holds the rows that no longer show; making the rows again lets them go. The spaces of
        // one profile share its kept rows, thousands in a large library, so a switch between them keeps those too, and
        // the rows that stay are painted and restated for the space shown.
        let height = outlineView.visibleRect.height
        let keepsRows = look == rowLook && outlineView.numberOfRows > 0 && height >= listHeight
        let passed = SidebarListMotion.endPassing(in: self)
        // A switch to another space has its own motion (`SpaceSwitchMotion`).
        let motion = outlineView.numberOfRows > 0 && rowSpace == browser.spaceID ? SidebarListMotion(
            of: self, passing: passed, dropped: drop, staysRow: { self.showsRow(of: $0, in: state) },
            staysTile: { state.nodes[$0]?.container == .favorites(browser.profileID) }) : nil
        defer { motion?.play() }
        // The split's row is another kind of row than a page's: a page that leads it, or led it, gets a new one.
        let splitChanged = keepsRows && earlierSplitRow != splitRow
        let repaints = keepsRows && rowPaint != RowPaint(accent: accent, chrome: chrome)
        rowLook = look
        rowSpace = browser.spaceID
        rowPaint = RowPaint(accent: accent, chrome: chrome)
        listHeight = height
        // Every row is about to be made: with no room to show any, none is made before the list is where it will stay.
        let clip = keepsRows ? nil : outlineView.enclosingScrollView?.contentView
        let room = clip?.frame.size ?? .zero, scrolled = clip?.bounds.origin ?? .zero
        clip?.setFrameSize(NSSize(width: room.width, height: 0))
        if !keepsRows {
            outlineView.enumerateAvailableRowViews { _, row in
                if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView { spareCells.append(cell) }
            }
            outlineView.rowSizeStyle = .custom
            outlineView.reloadData()
        }
        defer { spareCells = [] }
        // Each expand or collapse otherwise ends its own row update and lays out the visible rows again: with
        // hundreds of open folders that was half of a reload. One update lays them out once. The outline keeps
        // an item's expansion across reloadData, so folders already as the model has them are left alone.
        // Inside an update an expansion slides its rows in; a reload shows the rows where they are, at once.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        isChangingRows = true
        outlineView.beginUpdates()
        let replacing = splitChanged ? Set([earlierSplitRow?.lead, splitRow?.lead].compactMap { $0 }) : []
        // The groups whose folders to open or close as the library has them: every group after a full reload.
        var expanding: (groups: [SidebarItem], inserted: Set<SidebarItem>)?
        if keepsRows {
            if let changedGroups {
                expanding = updateOutline(from: earlier, groups: changedGroups, replacing: replacing)
            } else {
                updateOutline(from: earlier, replacing: replacing)
            }
            if repaints { repaintRows() }
        }
        for section in Self.outlineSections where !outlineView.isItemExpanded(item(.section(section))) {
            outlineView.expandItem(item(.section(section)))
            expanding = nil
        }
        func expand(_ item: SidebarItem) {
            for child in children(of: item) {
                guard let id = child.nodeID, let node = state.nodes[id], node.kind == .folder else { continue }
                if node.isExpanded {
                    if !outlineView.isItemExpanded(child) { outlineView.expandItem(child) }
                    expand(child)
                } else if outlineView.isItemExpanded(child) {
                    outlineView.collapseItem(child)
                }
            }
        }
        if let expanding {
            // Only folders placed otherwise, which are in the groups made again, can have opened or closed. The outline
            // opens a folder it opened itself without what was open inside, and a row put in brings what is under it.
            for parent in expanding.groups {
                for child in children(of: parent) {
                    guard let id = child.nodeID, let node = state.nodes[id], node.kind == .folder else { continue }
                    if changedNodes?.contains(id) == true || expanding.inserted.contains(child) {
                        if node.isExpanded {
                            if !outlineView.isItemExpanded(child) { outlineView.expandItem(child) }
                            expand(child)
                        } else {
                            outlineView.collapseItem(child)
                        }
                    }
                }
            }
        } else {
            expand(item(.section(.kept)))
        }
        outlineView.endUpdates()
        isChangingRows = false
        NSAnimationContext.endGrouping()
        if let clip {
            if !keepsScroll, revealedNow != revealed, let row = browser.selectedNodeID.map(row(of:)), row >= 0 {
                let place = outlineView.rect(ofRow: row), y = clip.bounds.minY
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(y, place.maxY - room.height), place.minY)))
            }
            clip.setFrameSize(room)
            if keepsScroll {
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: scrolled, size: clip.bounds.size)).origin)
            }
        } else {
            outlineView.enumerateAvailableRowViews { view, row in
                self.restate(row: row, in: browser)
                (view as? TabRowView)?.dropStaleHover()
            }
        }
        let tile = favoritesGrid.hasKeyboard ? ring : nil
        favoritesGrid.reload()
        selectCurrentRow()
        if let tile, let id = tile.nodeID, state.nodes[id] != nil {
            focus(item: tile)
        } else {
            reconcileRing(successors: successors)
        }
        spaceBar.reload()
        reloadSpaceHeading()
        refreshClear()
    }

    /// The rows whose pictures are on their way past the list's edge.
    var passing: [SidebarItem.Kind: SidebarListMotion.Passing] = [:]

    /// Whether the outline is putting rows in and taking rows out, which deselects row views it then uses for others.
    private(set) var isChangingRows = false

    /// Rows or tiles let go over the sidebar: the first one's frame then, in the outline, the others following below it.
    struct Drop {
        var ids: [NodeID]
        var frame: NSRect
    }
    /// The drop being carried out: what it moves starts from where it was let go.
    private var drop: Drop?
    /// Where in the dragged row or tile the pointer took it, from its top left corner.
    private var dragGrab: NSPoint?

    /// Carries out `move`, the drop of `ids` at `point` in the window, with what it moves drawn from there.
    func dropping(_ ids: [NodeID], at point: NSPoint, _ move: () -> Bool) -> Bool {
        let size = NSSize(width: outlineView.bounds.width, height: (compact ? Theme.compactRowHeight : Theme.rowHeight) + outlineView.intercellSpacing.height)
        let grab = dragGrab ?? NSPoint(x: size.width / 2, y: size.height / 2), pointer = outlineView.convert(point, from: nil)
        drop = Drop(ids: ids, frame: NSRect(origin: NSPoint(x: pointer.x - grab.x, y: pointer.y - grab.y), size: size))
        defer { drop = nil }
        return move()
    }

    /// A drag of `view` began with the pointer at `point` on the screen.
    func noteGrab(of frame: NSRect, in view: NSView, at point: NSPoint) {
        guard let window = view.window else { return }
        let pointer = outlineView.convert(window.convertPoint(fromScreen: point), from: nil), frame = outlineView.convert(frame, from: view)
        dragGrab = NSPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
    }

    /// Whether the rows as they are about to be show one for this node: in the list, with every folder around it open.
    private func showsRow(of id: NodeID, in state: BrowserState) -> Bool {
        guard let place = places[id], structure[place.parent]?.contains(where: { $0.nodeID == id }) == true else { return false }
        guard case .node(let folder) = place.parent else { return true }
        return state.nodes[folder]?.isExpanded == true && showsRow(of: folder, in: state)
    }

    /// What every row is placed by, beside its own node: while it is unchanged, a rebuild keeps the rows that stay.
    private struct RowLook: Equatable {
        var profile: ProfileID
        var compact: Bool
        var hasKeptItems: Bool
        var keptHidden: Bool
    }
    private var rowLook: RowLook?
    /// The space the rows were last drawn for.
    private var rowSpace: SpaceID?
    /// What the rows are painted with, which rows kept from another space or look are painted again in.
    private struct RowPaint: Equatable {
        var accent: NSColor
        var chrome: SidebarChrome
    }
    private var rowPaint: RowPaint?
    private var listHeight: CGFloat = 0
    /// The cells of the rows a full reload took away, for the rows it makes: `reloadData` empties the outline's own
    /// queue of them, and making and laying out new ones was half of what a space switch waited for.
    private var spareCells: [NodeCellView] = []

    /// Takes out the rows that are gone from `earlier` and puts in the new ones, inside the outline's update. A row
    /// that moved, among its siblings or to another parent, is taken out and put in, as is the row of each node of
    /// `replacing` that stays, so the outline makes it again.
    private func updateOutline(from earlier: [SidebarItem.Kind: [SidebarItem]], replacing: Set<NodeID> = []) {
        func sameBelow(_ item: SidebarItem) -> Bool {
            let now = children(of: item)
            return now == earlier[item.kind] ?? [] && now.allSatisfy(sameBelow)
        }
        var changes: [(parent: SidebarItem, removed: IndexSet, inserted: IndexSet)] = []
        func compare(_ parent: SidebarItem) {
            // The outline takes no single rows in or out of a closed item, but remembers what was in it.
            guard outlineView.isItemExpanded(parent) else {
                if !sameBelow(parent) { outlineView.reloadItem(parent, reloadChildren: true) }
                return
            }
            let before = earlier[parent.kind] ?? [], now = children(of: parent)
            var inserted = IndexSet(), removed = IndexSet()
            if before != now {
                for change in now.difference(from: before) {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(offset)
                    case .insert(let offset, _, _): inserted.insert(offset)
                    }
                }
            }
            for id in replacing {
                let row = item(.node(id))
                guard let old = before.firstIndex(of: row), let new = now.firstIndex(of: row) else { continue }
                removed.insert(old)
                inserted.insert(new)
            }
            if !removed.isEmpty || !inserted.isEmpty { changes.append((parent, removed, inserted)) }
            // What is put in brings its own rows, so only the rows that stay are compared further down.
            for (index, child) in now.enumerated() where !inserted.contains(index) { compare(child) }
        }
        for section in Self.outlineSections { compare(item(.section(section))) }
        // Every row leaves before any comes in: the outline holds an item in one place at a time.
        for change in changes { outlineView.removeItems(at: change.removed, inParent: change.parent, withAnimation: []) }
        for change in changes { outlineView.insertItems(at: change.inserted, inParent: change.parent, withAnimation: []) }
    }

    /// Restates only these nodes' rows and tiles and moves the row selection; for changes that do not
    /// alter which rows exist or their order. Falls back to `reload()` whenever a full reload would be deferred.
    func updateRows(_ ids: [NodeID]) {
        guard isViewLoaded, let browser else { return }
        // A change that skipped its redraw may have moved rows, so this restates rows only while the outline
        // and the tiles still match the store.
        if holdsReloads || editing.reload != .idle || !showsCurrentStructure(browser.state, for: browser) {
            reload()
            return
        }
        let wasSyncing = beginSyncing()
        defer { endSyncing(wasSyncing) }
        // The row being renamed keeps its editor and the draft in it.
        for id in Set(ids) where id != editing.renamingNode {
            favoritesGrid.refresh(id)
        }
        for id in Set(ids.map(rowNode(of:))) where id != editing.renamingNode {
            restate(row: row(of: id), in: browser)
        }
        selectCurrentRow()
        refreshClear()
    }

    /// A shown page leaves or joins what Clear would archive, so Clear under the pointer shows or goes with it.
    private func refreshClear() { (clearTabsButton.superview as? NewTabRowView)?.refreshClear() }

    /// `updateOutline(from:replacing:)` for only the rows of `groups`, the groups `updateStructure` made again: no
    /// other group has other rows. Returns the groups it compared, whose folders may have opened or closed, only those
    /// of the kept tree, as a full reload opens them, and the rows it put in, which bring what is under them.
    private func updateOutline(from earlier: [SidebarItem.Kind: [SidebarItem]], groups: Set<SidebarItem.Kind>,
                               replacing: Set<NodeID>) -> (groups: [SidebarItem], inserted: Set<SidebarItem>) {
        // The parents of a group's row up to its section; nil for a group whose row is gone.
        func ancestry(_ kind: SidebarItem.Kind) -> [SidebarItem.Kind]? {
            var chain = [kind], current = kind
            while case .node(let id) = current {
                guard let place = places[id] else { return nil }
                current = place.parent
                chain.append(current)
            }
            return chain
        }
        let ordered = groups.compactMap { kind in ancestry(kind).map { (kind: kind, ancestry: $0) } }
            .sorted { $0.ancestry.count < $1.ancestry.count }
        var inserted = Set<SidebarItem>(), compared: [SidebarItem] = []
        var changes: [(parent: SidebarItem, removed: IndexSet, inserted: IndexSet)] = []
        for (kind, ancestry) in ordered {
            // A row put in, or made again with all under it, brings its own rows.
            guard !ancestry.contains(where: { inserted.contains(item($0)) }) else { continue }
            // Under a closed folder the outline holds no single rows: the outermost closed one is made again whole.
            if let closed = ancestry.dropFirst().reversed().first(where: { !outlineView.isItemExpanded(item($0)) }) {
                if inserted.insert(item(closed)).inserted { outlineView.reloadItem(item(closed), reloadChildren: true) }
                continue
            }
            let parent = item(kind)
            let before = earlier[kind] ?? [], now = children(of: parent)
            guard outlineView.isItemExpanded(parent) else {
                if before != now {
                    outlineView.reloadItem(parent, reloadChildren: true)
                    inserted.insert(parent)
                }
                continue
            }
            var added = IndexSet(), removed = IndexSet()
            if before != now {
                for change in now.difference(from: before) {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(offset)
                    case .insert(let offset, _, _): added.insert(offset)
                    }
                }
            }
            for id in replacing {
                let row = item(.node(id))
                guard let old = before.firstIndex(of: row), let new = now.firstIndex(of: row) else { continue }
                removed.insert(old)
                added.insert(new)
            }
            for index in added { inserted.insert(now[index]) }
            if !removed.isEmpty || !added.isEmpty { changes.append((parent, removed, added)) }
            if ancestry.last == .section(.kept) { compared.append(parent) }
        }
        for change in changes { outlineView.removeItems(at: change.removed, inParent: change.parent, withAnimation: []) }
        for change in changes { outlineView.insertItems(at: change.inserted, inParent: change.parent, withAnimation: []) }
        return (compared, inserted)
    }

    /// What the outline and the tiles were last found to match: the library's rows as of a `structureRevision`, as
    /// this window draws them.
    private struct StructureStamp: Equatable {
        var revision: Int
        var profile: ProfileID
        var space: SpaceID
        var showsEasels: Bool
    }
    private var confirmedStructure: StructureStamp?
    /// Nodes of the library `showsCurrentStructure` has read so far, for tests.
    private(set) var nodesChecked = 0

    private func structureStamp(for browser: BrowserWindowController) -> StructureStamp {
        StructureStamp(revision: browser.application.store.structureRevision, profile: browser.profileID,
                       space: browser.spaceID, showsEasels: browser.application.showsEasels)
    }

    /// Whether the outline has the store's rows in its order with its folders open or closed, and the
    /// tiles are the store's favorites in order. Reads the library only when it has other rows than at the last
    /// match, or this window draws them another way: choosing a tab changes neither.
    private func showsCurrentStructure(_ state: BrowserState, for browser: BrowserWindowController) -> Bool {
        let stamp = structureStamp(for: browser)
        if stamp == confirmedStructure { return true }
        // Rows made at a revision since which no commit placed a node otherwise are the library's rows, with the same
        // split row; after one that did, a rebuild makes only the groups it changed, which costs less than reading
        // every node to find out.
        let matches = if let placed = placedOtherwise(for: browser), structureSource?.space == browser.spaceID {
            placed.isEmpty && Self.splitRow(state, space: browser.spaceID) == splitRow
        } else {
            matchesStructure(state, for: browser)
        }
        confirmedStructure = matches ? stamp : nil
        return confirmedStructure != nil
    }

    private func matchesStructure(_ state: BrowserState, for browser: BrowserWindowController) -> Bool {
        let space = browser.spaceID
        func isShown(_ id: NodeID) -> Bool { state.folderSpaces[id].map { $0 == space } ?? true }
        let keptContainer = Container.kept(browser.profileID)
        let hasKept = state.childIDs(of: keptContainer).contains { id in
            isShown(id) && state.nodes[id].map { !browser.hidesEasel($0) } == true
        }
        let favorites = state.children(of: .favorites(browser.profileID)).filter { $0.kind != .folder }.map(\.id)
        var rows = 0
        // The same groups `makeStructure` reads, each node compared with its place there.
        func matches(_ container: Container, parent: NodeID?, section: SidebarItem.Section) -> Bool {
            for id in state.childIDs(of: container, parent: parent) {
                guard let node = state.nodes[id], parent != nil || isShown(id) else { continue }
                nodesChecked += 1
                guard places[id] == Self.place(of: node, in: section, state) else { return false }
                rows += 1
                if node.kind == .folder, !matches(container, parent: id, section: section) { return false }
            }
            return true
        }
        if !state.sidebar.hidesKeptItems, !matches(keptContainer, parent: nil, section: .kept) { return false }
        guard matches(.temporary(space), parent: nil, section: .temporary) else { return false }
        guard rows == places.count, Self.splitRow(state, space: browser.spaceID) == splitRow else { return false }
        guard favoritesGrid.tiles.map(\.nodeID) == favorites else { return false }
        // Hidden kept items have no rows, so their coming and going is seen only here, in the caret.
        guard keptHidden == state.sidebar.hidesKeptItems, hasKept == hasKeptItems else { return false }
        for (id, place) in places {
            guard let expanded = place.expanded else { continue }
            let item = item(.node(id))
            if outlineView.row(forItem: item) >= 0, outlineView.isItemExpanded(item) != expanded { return false }
        }
        return true
    }

    /// What a node's row shows: the outline's delegate and `updateRows` both configure cells here.
    private func configure(_ cell: NodeCellView, node: Node, in browser: BrowserWindowController) {
        cell.chrome = chrome
        let tab = browser.application.liveTabs[node.id]
        let (name, awaiting) = shortName(of: node, tab: tab, in: browser)
        cell.configure(node: node, tab: tab, compact: compact, split: browser.splitPosition(of: node.id),
                       icons: browser.context.favoriteIcons, name: name, awaitingName: awaiting,
                       folderMoved: node.kind == .folder ? folderMoved(node) : nil,
                       closeDeletes: browser.closeButtonDeletes(node))
    }

    /// When `node`, a folder, opened or shut since its row last showed it, if its front still moves. With Reduce
    /// Motion it is simply drawn as it is now.
    private func folderMoved(_ node: Node) -> CFTimeInterval? {
        let now = CACurrentMediaTime()
        // Every row is configured on each reload, thousands in a large library; most find nothing to drop.
        if !folderMoves.isEmpty { folderMoves = folderMoves.filter { now - $0.value < IconMotion.folderDuration } }
        if let shown = shownFolders[node.id], shown != node.isExpanded, !Motion.reduced {
            folderMoves[node.id] = now
        }
        shownFolders[node.id] = node.isExpanded
        return folderMoves[node.id]
    }

    /// The short name of a node's row from this profile's names, nil while it is worked out or when the row shows
    /// a folder's or a name you set.
    func shortName(of node: Node, tab: BrowserTab?, in browser: BrowserWindowController)
        -> (name: NodeCellView.ShortName?, awaiting: Bool) {
        let title = NodeCellView.title(of: node, tab: tab)
        guard title.isPageTitle else { return (nil, false) }
        guard let page = browser.context.displayNames.page(title: title.text, url: NodeCellView.pageURL(of: node, tab: tab)) else {
            return (nil, true)
        }
        return (NodeCellView.ShortName(forms: page.forms, droppedSite: page.droppedSite), false)
    }

    /// How long one turn of the run loop may spend giving rows their names before it leaves the rest for the next.
    /// Measuring the named rows again follows and takes about as long, so a turn stays well inside 4 ms.
    static let namingSlice: Duration = .milliseconds(1)

    /// Names arrived: rows in view still showing today's text take theirs. Rows out of view take their names when
    /// they are next drawn. Returns true when it ran out of time with rows left, so the main thread never spends
    /// long on names in one go.
    @discardableResult
    func displayNamesArrived() -> Bool {
        guard isViewLoaded, let browser, editing.reload == .idle else { return false }
        let deadline = ContinuousClock.now + Self.namingSlice
        var more = false
        let visible = outlineView.rows(in: outlineView.visibleRect)
        for row in visible.location..<NSMaxRange(visible) {
            guard let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView,
                  cell.awaitsName, let id = cell.nodeID, id != editing.renamingNode, let node = browser.state.nodes[id],
                  browser.context.displayNames.hasPage(title: NodeCellView.title(of: node, tab: browser.application.liveTabs[id]).text,
                                                       url: NodeCellView.pageURL(of: node, tab: browser.application.liveTabs[id]))
            else { continue }
            if ContinuousClock.now > deadline {
                more = true
                break
            }
            configure(cell, node: node, in: browser)
        }
        return more
    }

    /// What the split row shows: each page's half, in reading order, the page with the keyboard outlined.
    private func configure(_ cell: SplitRowCellView, split: SplitRow, in browser: BrowserWindowController) {
        cell.setHalfCount(split.members.count)
        let focused = browser.selectedNodeID.flatMap { split.members.contains($0) ? $0 : nil }
        var names: [String] = []
        for (index, (half, id)) in zip(cell.halves, split.members).enumerated() {
            guard let node = browser.state.nodes[id] else { continue }
            // A half kept for another page drops the hover of the page it showed: its close button would show for a
            // page the pointer never reached. The pointer's next move over it hovers it again.
            if half.nodeID != id { half.setHover(false) }
            half.chrome = chrome
            half.accent = accent
            half.configure(node: node, tab: browser.application.liveTabs[id], compact: compact,
                           split: SplitPosition(index: index, count: split.members.count), icons: browser.context.favoriteIcons)
            half.isFocusedHalf = id == focused
            half.setSelected(id == focused)
            names.append(half.titleLabel.stringValue)
        }
        cell.setAccessibilityLabel("Split view: " + names.joined(separator: ", "))
        cell.needsLayout = true
    }

    /// Restates the cell of an outline row, a node's or the split's, if the outline has made it.
    private func restate(row: Int, in browser: BrowserWindowController) {
        guard row >= 0 else { return }
        switch outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) {
        case let cell as NodeCellView:
            if let id = cell.nodeID, let node = browser.state.nodes[id] { configure(cell, node: node, in: browser) }
        case let cell as SplitRowCellView:
            if let splitRow { configure(cell, split: splitRow, in: browser) }
        default: break
        }
    }

    /// The view that shows a node's title and icon: its row's cell, or its half of the split row.
    func nodeCell(of id: NodeID) -> NodeCellView? {
        let row = row(of: id)
        guard row >= 0 else { return nil }
        switch outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) {
        case let cell as NodeCellView: return cell.nodeID == id ? cell : nil
        case let cell as SplitRowCellView: return cell.half(for: id)
        default: return nil
        }
    }

    /// The page of the split row's half at `point` in the outline's coordinates, if the point is on the split row.
    func splitMember(at point: NSPoint) -> NodeID? {
        let row = outlineView.row(at: point)
        guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SplitRowCellView else {
            return nil
        }
        return cell.member(at: cell.convert(point, from: outlineView))
    }

    /// The page the split row stands for when it is chosen without a point on one half (the keyboard): the one
    /// with the keyboard, else the first in reading order.
    func splitMember(chosenIn split: SplitRow, at point: NSPoint?) -> NodeID {
        if let point, let member = splitMember(at: point) { return member }
        if let selected = browser?.selectedNodeID, split.members.contains(selected) { return selected }
        return split.members[0]
    }

    /// A page can contribute art while the launcher or suggestions are open. Repaint from the profile cache;
    /// reading a row never starts a site request.
    func favoriteIconArrived(origin: String) {
        favoritesGrid.reload()
        guard let browser else { return }
        addressField.refreshSiteIcon()
        browser.commandBar?.siteIconsArrived()
        suggestions.reload(iconsChanged: true)
        let visible = outlineView.rows(in: outlineView.visibleRect)
        for row in visible.location..<NSMaxRange(visible) {
            if outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) is SplitRowCellView {
                restate(row: row, in: browser)
                continue
            }
            guard let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView,
                  let id = cell.nodeID, id != editing.renamingNode, let node = browser.state.nodes[id] else { continue }
            let url = node.kind == .webApp ? node.homeURL ?? node.url : browser.application.liveTabs[id]?.iconURL ?? node.url
            if FavoriteIcons.shows(origin, for: url) { configure(cell, node: node, in: browser) }
        }
    }

    /// Where the shown page's row was when the list last scrolled to it.
    private struct Revealed: Equatable {
        var node: NodeID
        var space: SpaceID?
        var container: Container?
        var parent: NodeID?
    }
    private var revealed: Revealed?
    private var revealedNow: Revealed? {
        browser?.selectedNodeID.map { id in
            let node = browser?.state.nodes[id]
            return Revealed(node: id, space: browser?.spaceID, container: node?.container, parent: node?.parentID)
        }
    }

    /// Selects the shown page's row, and scrolls to it when another page is shown or its row went to another list or
    /// folder, or when `revealing`. Otherwise the list stays where the pointer is: a folder's click must not move it.
    /// A keyboard range need not include the shown page. Keep the ring in view instead of scrolling back to it.
    func selectCurrentRow(revealing: Bool = false) {
        guard browser != nil else { return }
        let wasSyncing = beginSyncing()
        defer { endSyncing(wasSyncing) }
        pruneChosenRows()
        let row = browser?.selectedNodeID.map(row(of:)) ?? -1
        let shown = revealedNow
        let reveals = !keepsScroll && (revealing || shown != revealed)
        revealed = shown
        var rows = IndexSet(chosenRows.map { outlineView.row(forItem: item(.node($0))) }.filter { $0 >= 0 })
        if row >= 0, keyboard.anchor == nil || rows.isEmpty { rows.insert(row) }
        if rows.isEmpty {
            outlineView.deselectAll(nil)
        } else {
            if outlineView.selectedRowIndexes != rows { outlineView.selectRowIndexes(rows, byExtendingSelection: false) }
            if reveals, row >= 0, keyboard.row == nil {
                // The favorites above may have grown or shrunk the list, which scrolls to the row this once.
                contentView.layoutSubtreeIfNeeded()
                reveal(row: row)
            }
        }
        favoritesGrid.refreshSelection()
    }

    /// Scrolls a row into view. A section's first row brings the rows above it that belong to no node, such as the
    /// New Tab row, which would otherwise be scrolled out of sight above it.
    private func reveal(row: Int) {
        guard row >= 0, let item = outlineView.item(atRow: row) as? SidebarItem else { return }
        if let parent = outlineView.parent(forItem: item) as? SidebarItem, parent.nodeID == nil,
           outlineView.childIndex(forItem: item) == 0 {
            var top = outlineView.row(forItem: parent)
            while top > 0, (outlineView.item(atRow: top - 1) as? SidebarItem)?.nodeID == nil { top -= 1 }
            outlineView.scrollRowToVisible(top)
        }
        outlineView.scrollRowToVisible(row)
    }

    /// What each visible row shows, top to bottom, for receipts and tests: the favorites' tiles (as rows of
    /// the favorites section, as they were listed before they became tiles), then the outline's rows.
    func rowSummaries() -> [[String: Any]] {
        let favorites = favoritesGrid.tiles.compactMap { tile -> [String: Any]? in
            guard let browser, let node = browser.state.nodes[tile.nodeID] else { return nil }
            return ["row": node.kind.rawValue, "title": FavoriteTile.title(of: node, tab: browser.application.liveTabs[node.id]),
                    "depth": 0, "section": SidebarItem.Section.favorites.rawValue, "selected": tile.isSelected,
                    "loaded": browser.application.liveTabs[node.id]?.hasPageView == true, "expanded": NSNull(), "id": node.id.description]
        }
        return favorites + (0..<outlineView.numberOfRows).compactMap { row -> [String: Any]? in
            guard let item = outlineView.item(atRow: row) as? SidebarItem else { return nil }
            let level = outlineView.level(forRow: row)
            switch item.kind {
            case .section(let section): return ["row": "section", "section": section.rawValue]
            case .node(let id):
                guard let node = browser?.state.nodes[id] else { return nil }
                if let splitRow, splitRow.lead == id {
                    return ["row": "split", "depth": level - 1, "section": section(of: node.container).rawValue,
                            "selected": outlineView.selectedRow == row, "id": id.description,
                            "members": splitRow.members.map { member -> [String: Any] in
                                ["id": member.description, "title": nodeCell(of: member)?.titleLabel.stringValue ?? "",
                                 "focused": nodeCell(of: member)?.isFocusedHalf ?? false]
                            }]
                }
                let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeCellView
                return ["row": node.kind.rawValue, "title": cell?.titleLabel.stringValue ?? node.displayTitle,
                        "depth": level - 1, "section": section(of: node.container).rawValue,
                        "selected": outlineView.selectedRow == row, "loaded": browser?.application.liveTabs[id]?.hasPageView == true,
                        "expanded": node.kind == .folder ? outlineView.isItemExpanded(item) : NSNull(), "id": id.description]
            }
        }
    }

    /// What every row in sight shows, top to bottom, for tests. A row scrolled out of sight is left out even while
    /// the outline still has its view: AppKit keeps the view of a row a scroll has put just above the list (0.5 pt
    /// was seen) and makes none for it after `reloadData`, so counting views would differ across a reload.
    /// The split row gives one state for each half, selected for the half whose page has the keyboard.
    func rowStates() -> [SidebarRowState] {
        let inSight = outlineView.rows(in: outlineView.visibleRect)
        return (inSight.location..<NSMaxRange(inSight)).flatMap { row -> [SidebarRowState] in
            guard let view = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) else { return [] }
            let selected = outlineView.rowView(atRow: row, makeIfNecessary: false)?.isSelected ?? false
            switch view {
            case let cell as NodeCellView:
                var state = Self.state(of: cell, selected: selected)
                state.height = outlineView.rect(ofRow: row).height - outlineView.intercellSpacing.height
                return [state]
            case let cell as SplitRowCellView:
                return cell.halves.map { Self.state(of: $0, selected: selected && $0.isFocusedHalf) }
            case let cell as NewTabRowView:
                return [SidebarRowState(id: nil, title: cell.label.stringValue, isSelected: selected, titleColor: nil,
                                        titleWeight: nil, iconAlpha: 1, badge: nil, showsSpinner: false, closeHidden: true,
                                        accessibilityLabel: cell.accessibilityLabel())]
            default:
                return [SidebarRowState(id: nil, title: view.accessibilityLabel() ?? "", isSelected: selected, titleColor: nil,
                                        titleWeight: nil, iconAlpha: 1, badge: nil, showsSpinner: false, closeHidden: true,
                                        accessibilityLabel: view.accessibilityLabel())]
            }
        }
    }

    private static func state(of cell: NodeCellView, selected: Bool) -> SidebarRowState {
        var color: RGBAColor?
        cell.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = cell.titleLabel.textColor.map(RGBAColor.init)
        }
        let traits = cell.titleLabel.font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return SidebarRowState(
            id: cell.nodeID, title: cell.titleLabel.stringValue, isSelected: selected, titleColor: color,
            titleWeight: traits?[.weight] as? CGFloat, iconAlpha: cell.icon.alphaValue,
            badge: cell.badge.isHidden ? nil : cell.badge.image?.accessibilityDescription ?? cell.badge.image?.name() ?? "",
            showsSpinner: cell.icon.isHidden, closeHidden: cell.closeButton.isHidden,
            accessibilityLabel: cell.accessibilityLabel(),
            media: cell.mediaStack.isHidden ? [] : [cell.cameraGlyph, cell.microphoneGlyph, cell.speakerButton]
                .filter { !$0.isHidden }
                .compactMap { ($0 as? NSImageView)?.image?.accessibilityDescription ?? ($0 as? NSButton)?.image?.accessibilityDescription })
    }

    /// Where the shown space's own rows are, in the outline, to the end: its tabs, from below the New Tab row, or, from
    /// `folders` on, its one-space folders with the line and the New Tab row, which stand lower or higher in a space with
    /// more or fewer of them.
    func ownRowsRect(from folders: Bool) -> NSRect {
        let section = outlineView.row(forItem: item(.section(.temporary)))
        guard section >= 0 else { return outlineView.bounds }
        let top = folders ? outlineView.rect(ofRow: firstOwnFolderRow ?? section).minY : outlineView.rect(ofRow: section).maxY
        return NSRect(x: outlineView.bounds.minX, y: top, width: outlineView.bounds.width,
                      height: max(0, outlineView.bounds.maxY - top))
    }

    /// The row of the first folder only the shown space has, if any shows.
    private var firstOwnFolderRow: Int? {
        guard let folders = browser?.state.folderSpaces, !folders.isEmpty,
              let first = children(of: item(.section(.kept))).first(where: { $0.nodeID.map { folders[$0] != nil } ?? false }) else { return nil }
        let row = outlineView.row(forItem: first)
        return row < 0 ? nil : row
    }

    /// The rows on screen in `ownRowsRect`.
    func visibleOwnRows(from folders: Bool) -> [NSView] {
        let rect = ownRowsRect(from: folders).intersection(outlineView.visibleRect)
        guard !rect.isEmpty, let rows = Range(outlineView.rows(in: rect)) else { return [] }
        let section = outlineView.row(forItem: item(.section(.temporary)))
        let first = folders ? firstOwnFolderRow ?? section : section + 1
        return rows.filter { $0 >= first }.compactMap { index in
            // Just after a switch the outline has not made its new rows yet, and AppKit gives a new row its layer only
            // when it next draws, too late for the slide that starts now.
            let row = outlineView.rowView(atRow: index, makeIfNecessary: true)
            row?.wantsLayer = true
            return row
        }
    }

    /// The outline row of a node (the split row for one of its pages), or -1 when it is not visible (for example
    /// in a collapsed folder).
    func row(of id: NodeID) -> Int { outlineView.row(forItem: item(.node(rowNode(of: id)))) }

    func refresh(_ tab: BrowserTab) {
        favoritesGrid.refresh(tab.nodeID)
        if let browser { restate(row: row(of: tab.nodeID), in: browser) }
        if tab === browser?.selectedTab { refreshNavigation() }
        refreshNowPlaying()
    }

    func refreshNavigation() {
        let tab = browser?.selectedTab
        backButton.isEnabled = tab?.canGoBack ?? false
        forwardButton.isEnabled = tab?.canGoForward ?? false
        let loading = tab?.isLoading ?? false
        reloadButton.isEnabled = tab.map { !$0.isBlank } ?? false
        reloadButton.image = Theme.symbol(loading ? "xmark" : "arrow.clockwise", loading ? "Stop" : "Reload",
                                          pointSize: 14, weight: .medium)
        reloadButton.setAccessibilityLabel(loading ? "Stop" : "Reload")
        reloadButton.toolTip = loading ? "Stop" : "Reload"
        addressField.offersSitePanel = PageZoom.site(of: tab?.committedURL) != nil
        addressField.show(tab?.addressDisplay ?? AddressDisplay(text: "", security: .local))
        refreshBoostButton()
        browser?.sitePanel?.refresh()
    }

    func refreshBoostButton() { addressField.boost = browser?.addressBoost }

    /// A short message under the address field: an error, why a drop is not possible, or where moved
    /// items went.
    func showNotice(_ text: String, style: NoticeView.Style = .error, duration: TimeInterval? = 6,
                    action: NoticeView.Action? = nil) {
        (library?.noticeView ?? noticeView).show(text, style: style, duration: duration, action: action)
    }

    // MARK: Inline rename

    /// Starts editing a folder's name or a tab's title in its row.
    func beginRename(_ id: NodeID) {
        browser?.closeLibrary()
        // Another rename in progress ends first, as a click elsewhere ends it, so its draft goes to its own node.
        if let current = renamingNodeID, current != id { view.window?.makeFirstResponder(outlineView) }
        guard let node = browser?.state.nodes[id] else { return }
        let field: NSTextField
        if let cell = nodeCell(of: id) {
            cell.beginEditing(text: node.displayTitle, delegate: self, edge: addressField.focusColor)
            field = cell.titleLabel
        } else if let tile = favoritesGrid.tiles.first(where: { $0.nodeID == id }) {
            field = tile.beginRename(node.displayTitle, delegate: self)
        } else { return }
        renameFromRing = ring != nil
        send(.renameBegan(id, title: node.displayTitle))
        view.window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.drawsBackground = false
    }

    // MARK: Actions

    @objc func goBack() { browser?.selectedTab?.goBack() }
    @objc func goForward() { browser?.selectedTab?.goForward() }
    @objc func reloadOrStop() {
        guard let tab = browser?.selectedTab else { return }
        if tab.isLoading { tab.stopLoading() } else { tab.reload() }
    }
    @objc func newTab() { browser?.newTab(nil) }
    @objc func clearTabsClicked() {
        browser?.clearTabs()
        refreshClear()
    }

    // MARK: Space swipes

    // The list and favorites feed this one gesture before they scroll, and the sidebar's root view whatever the rest
    // of the sidebar leaves. No window event monitor: page history, settings controls and the split divider keep
    // their own input.
    private var swipeDistance: CGFloat = 0, verticalDistance: CGFloat = 0
    private enum Swipe { case idle, tracking, horizontal, following, consumed }
    private var swipe = Swipe.idle
    /// Where a followed swipe was at each event of its last tenth of a second, for its speed when the fingers lift.
    private var swipeSamples: [(time: TimeInterval, distance: CGFloat)] = []

    /// The last event judged and its answer: a scroll view hands on what it does not scroll, so one event can come
    /// here again from the root view.
    private var judged: (event: NSEvent, taken: Bool)?

    /// Whether a scroll event over the sidebar was one for switching spaces, and so not for scrolling.
    func handleSpaceSwipe(_ event: NSEvent) -> Bool {
        if let judged, judged.event === event { return judged.taken }
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        let taken = isWheel ? followWheel(event) : followFingers(event)
        judged = (event, taken)
        return taken
    }

    /// How far a smooth wheel turned sideways in the current push, and when the push last sent an event.
    private var wheelDistance: CGFloat = 0, wheelTime = -TimeInterval.infinity
    private var wheelSwitched = false
    /// A wheel never says that a push ended; this long without an event, in seconds, does.
    private static let wheelPause: TimeInterval = 0.15

    /// A mouse's wheel, which sends no gesture phases: pushed sideways, or up or down with Shift, it switches one space,
    /// however many events the push sends. What lies to the right, or below with Shift, is the next space.
    private func followWheel(_ event: NSEvent) -> Bool {
        guard !favoritesGrid.isDragging, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        // AppKit turns some wheels sideways itself while Shift is down, and leaves others upright.
        let turned = event.modifierFlags.contains(.shift) && event.scrollingDeltaX == 0
        let sideways = turned ? event.scrollingDeltaY : event.scrollingDeltaX
        guard abs(sideways) > (turned ? 0 : abs(event.scrollingDeltaY)) else { return false }
        if event.timestamp - wheelTime > Self.wheelPause { wheelDistance = 0; wheelSwitched = false }
        wheelTime = event.timestamp
        wheelDistance += sideways
        // One notch is a push; a smooth wheel has to turn as far as fingers do before they count as a swipe.
        if !wheelSwitched, !event.hasPreciseScrollingDeltas || abs(wheelDistance) >= 10 {
            wheelSwitched = true
            browser?.selectSpace(offset: wheelDistance < 0 ? 1 : -1)
        }
        return true
    }

    private func followFingers(_ event: NSEvent) -> Bool {
        guard event.momentumPhase.isEmpty else { return swipe == .consumed }
        if event.phase == .began { stopFollowing(); swipe = .tracking; swipeDistance = 0; verticalDistance = 0 }
        guard event.hasPreciseScrollingDeltas, !favoritesGrid.isDragging,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            stopFollowing(); swipe = .idle; return false
        }
        if event.phase == .cancelled { stopFollowing(); swipe = .idle; return false }
        // A switch from elsewhere (a key, a click, another window) took the rows over mid-swipe.
        if swipe == .following, browser?.spaceMotion.isFollowingSwipe != true { swipe = .consumed }
        if event.phase == .ended {
            if swipe == .following {
                browser?.spaceMotion.letGoOfSwipe(velocity: swipeVelocity(at: event.timestamp))
                swipe = .consumed
            }
            if swipe == .horizontal { swipe = .consumed }
            if swipe != .consumed { swipe = .idle }
            return swipe == .consumed
        }
        guard event.phase == .began || event.phase == .changed else { return false }
        if swipe == .consumed { return true }
        guard swipe != .idle else { return false }
        // Under natural scrolling a leftward finger movement has a negative AppKit X delta.
        swipeDistance += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        verticalDistance += abs(event.scrollingDeltaY)
        if swipe == .tracking {
            if verticalDistance >= 8, verticalDistance >= abs(swipeDistance) { swipe = .idle; return false }
            guard abs(swipeDistance) >= 10, abs(swipeDistance) > 1.6 * verticalDistance else { return false }
            swipe = browser.map { $0.spaceMotion.beginSwipe(in: $0) } == true ? .following : .horizontal
            swipeSamples = []
        }
        if swipe == .following {
            swipeSamples.removeAll { event.timestamp - $0.time > Self.flickWindow }
            swipeSamples.append((event.timestamp, swipeDistance))
            browser?.spaceMotion.followSwipe(to: swipeDistance)
            return true
        }
        if abs(swipeDistance) >= 56 {
            swipe = .consumed
            browser?.selectSpace(offset: swipeDistance < 0 ? 1 : -1)
        }
        return true
    }

    /// How far back a swipe's speed is measured when the fingers lift, in seconds.
    private static let flickWindow: TimeInterval = 0.1

    /// The fingers' speed over the swipe's last tenth of a second before `time`, in points per second, negative to the
    /// left. Fingers that rested before lifting have none.
    private func swipeVelocity(at time: TimeInterval) -> CGFloat {
        let recent = swipeSamples.filter { time - $0.time <= Self.flickWindow }
        guard let first = recent.first, let last = recent.last, last.time > first.time else { return 0 }
        return (last.distance - first.distance) / CGFloat(last.time - first.time)
    }

    private func stopFollowing() {
        if swipe == .following { browser?.spaceMotion.letGoOfSwipe(velocity: nil) }
    }

    // MARK: Drags

    /// A drag of this sidebar's rows or tiles began: the favorites offer a place to drop one even when empty.
    func sidebarDragDidBegin() {
        favoritesGrid.isDragging = true
        dragGrab = nil
    }

    /// A drag that began here ended: every window's sidebar hears it, so none keeps a hint (D13).
    func sidebarDragDidEnd() {
        guard let application = browser?.application else { return dragEnded() }
        application.sidebarDragDidEnd()
    }

    /// The drag session is over, wherever it began.
    func dragEnded() {
        outlineView.showDropMark(nil, ink: chrome.secondary)
        favoritesGrid.isDragging = false
        send(.dragEnded)
    }

    /// Why a drop here would or would not work, while the drag hovers; nil clears it.
    func showDropHint(_ text: String?, style: NoticeView.Style = .info) {
        hintStyle = style
        send(.dropValidated(hint: text))
    }

    /// The person dragged the sidebar's edge, docked or floating: its width is saved after a pause, or before another space shows.
    func widthDragged(_ width: Double) { send(.widthDragged(width)) }

    /// A space is about to show in this window: a pending width is saved and, when the space changes, a rename in progress ends as a click elsewhere ends it (its rows are about to go).
    func spaceWillChange(changing: Bool) {
        if changing, renamingNodeID != nil { view.window?.makeFirstResponder(outlineView) }
        // So does a space's name being typed, before another space shows (`SpaceHeadingView.rename`).
        if changing { spaceHeading.endRename() }
        send(.spaceWillChange)
    }

    /// Saves a pending width now instead of after its pause.
    func fireWidthTimer() { send(.widthTimerFired) }

    /// The window is closing: a width dragged moments ago is saved now, and no timer is left
    /// to fire after the window (and perhaps the browser) is gone.
    func windowWillClose() {
        send(.widthTimerFired)
        widthTimer?.invalidate()
        widthTimer = nil
    }

    // MARK: Editing core

    private func send(_ event: SidebarEditingEvent) {
        let (next, effects) = SidebarEditingCore.reduce(editing, event)
        editing = next
        for effect in effects { perform(effect) }
    }

    private func perform(_ effect: SidebarEditingEffect) {
        switch effect {
        case .rebuildOutline:
            rebuildOutline()
        case .deferRebuild:
            DispatchQueue.main.async { [weak self] in self?.reload() }
        case .commitRename(let id, let text):
            browser?.rename(id, to: text)
        case .startWidthTimer:
            widthTimer?.invalidate()
            widthTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.widthTimerFired) }
            }
        case .saveWidth(let width):
            widthTimer?.invalidate()
            widthTimer = nil
            browser?.saveSidebarWidth(width)
        case .showHint(let text):
            noticeView.showHint(text, style: hintStyle)
        case .clearHint:
            noticeView.clearHint()
        }
    }

    /// Marks the shell's own changes to the outline; nested calls keep the outermost mark.
    private func beginSyncing() -> Bool {
        let was = editing.syncing
        if !was { send(.syncBegan) }
        return was
    }

    private func endSyncing(_ was: Bool) {
        if !was { send(.syncEnded) }
    }

    /// Return in the address field: a completed visited site opens its home page, or the often visited page it was
    /// completed to (`SiteCompletion.url`), the page's address, as it was or
    /// edited on the same host, opens in full, and anything else opens or searches what the field reads. A completion
    /// whose site was forgotten meanwhile gives way to what was typed first, so its generated text is never opened as
    /// an address.
    @objc func addressCommitted() {
        addressField.revalidateSiteCompletion()
        if let site = addressField.completedSite {
            browser?.navigate(to: site.url, typed: true)
        } else if let url = addressField.pageAddress {
            browser?.navigate(to: url, typed: true)
        } else {
            browser?.navigate(addressText: addressField.stringValue, typed: true)
        }
    }

    /// ⌘-click on a kept tab's or favorite's icon opens the page it shows as a new tab and sends it back to its
    /// home page (`openAwayPageAndSendHome`). `point` is in the outline's coordinates. Returns whether it acted;
    /// anywhere else, or on a tab with nowhere to go back to, the click goes on as an ordinary one.
    func commandClicked(at point: NSPoint) -> Bool {
        let row = outlineView.row(at: point)
        guard row >= 0, let browser, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView,
              let id = cell.nodeID, cell.isOnIcon(cell.convert(point, from: outlineView)) else { return false }
        return browser.openAwayPageAndSendHome(id)
    }

    /// The speaker on a row whose page makes sound mutes or unmutes it.
    @objc func speakerClicked(_ sender: NSButton) {
        var view: NSView? = sender
        while let current = view, !(current is NodeCellView) { view = current.superview }
        guard let id = (view as? NodeCellView)?.nodeID, let tab = browser?.application.liveTabs[id] else { return }
        tab.setMuted(!tab.isMuted)
    }

    @objc func closeButtonClicked(_ sender: NSButton) {
        guard let browser, let id = (sender.superview as? NodeCellView)?.nodeID, let node = browser.state.nodes[id] else { return }
        if browser.closeButtonDeletes(node) { browser.deleteNode(id) } else { browser.closeNode(id) }
    }

    /// ⌥-click on a page's row or a half of the split row, as in Arc: the page opens in a split beside the one on
    /// screen and the row keeps its place. Folders and the sections take the click as usual.
    func optionClicked(row: Int, at point: NSPoint) -> Bool {
        guard row >= 0, let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID, let browser,
              let kind = browser.state.nodes[id]?.kind, kind.isPage else { return false }
        let page = splitRow.flatMap { $0.lead == id ? splitMember(chosenIn: $0, at: point) : nil } ?? id
        browser.openBesideShownPage(page)
        return true
    }

    /// A click on a folder row opens or closes it. A click on a tab or web app row that is
    /// already selected but whose page this window does not show, because it is closed, live in
    /// another window or held back by safe mode, shows it here: AppKit sends no selection change for
    /// that row, so this is the only signal.
    @objc func outlineClicked() {
        clearRing()
        let row = outlineView.clickedRow
        guard row >= 0, let item = outlineView.item(atRow: row) as? SidebarItem else { return }
        if item.kind == .section(.temporary) {
            newTab()
            return
        }
        guard let id = item.nodeID, let browser, let node = browser.state.nodes[id] else { return }
        if let splitRow, splitRow.lead == id {
            // A click on a half shows the split with that half's page taking the keyboard.
            let member = splitMember(chosenIn: splitRow, at: outlineView.clickedPoint)
            if member != browser.selectedNodeID || browser.selectedTab == nil || browser.holdsSelectedPage {
                browser.select(node: member)
            }
            return
        }
        if node.kind == .folder {
            browser.setFolder(id, expanded: !node.isExpanded)
        } else if id == browser.selectedNodeID, browser.selectedTab == nil || browser.holdsSelectedPage {
            browser.select(node: id)
        }
    }

    /// A double-click on a tab's, web app's or folder's row renames it in place, as one on the space's name does. The
    /// first click has already done what a click does: shown the page, or opened or closed the folder.
    @objc func outlineDoubleClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID, splitRow?.lead != id,
              browser?.state.nodes[id] != nil else { return }
        beginRename(id)
    }

    // MARK: Choosing several rows

    /// Whether a row can be chosen: a tab or an app of this window's space whose row the outline shows.
    /// Folders are opened and closed by a click, so they are never chosen.
    func isChoosable(_ id: NodeID) -> Bool {
        guard let node = browser?.state.nodes[id], node.kind != .folder else { return false }
        return outlineView.row(forItem: item(.node(id))) >= 0
    }

    /// The pages of the chosen rows, top to bottom as the sidebar lists them, a split row's pages in their list
    /// order; empty while fewer than two rows are chosen. What the commands for several rows act on.
    var chosenNodes: [NodeID] {
        guard chosenRows.count > 1, let state = browser?.state else { return [] }
        let rows = chosenRows.map { (row: outlineView.row(forItem: item(.node($0))), id: $0) }.filter { $0.row >= 0 }
        return rows.sorted { $0.row < $1.row }.flatMap { row -> [NodeID] in
            guard let splitRow, splitRow.lead == row.id else { return [row.id] }
            return splitRow.members.sorted { (state.nodes[$0]?.position ?? 0) < (state.nodes[$1]?.position ?? 0) }
        }
    }

    /// The row the shown page has, if it can be chosen.
    private var shownRow: NodeID? {
        guard let id = browser?.selectedNodeID.map(rowNode(of:)), isChoosable(id) else { return nil }
        return id
    }

    /// ⌘-click adds a row to the chosen ones or takes it out; ⇧-click chooses the rows from the anchor to this one,
    /// across folders and between the kept items and the tabs. ⌘-click on a kept tab's icon still opens its page
    /// as a new tab (`commandClicked`). True when the click was one of these; a click on a folder or a row of no
    /// node with a modifier does nothing.
    func modifierClicked(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        let row = outlineView.row(at: point)
        guard row >= 0, let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID else { return false }
        guard isChoosable(id) else { return true }
        if modifiers == .command {
            if commandClicked(at: point) { return true }
            toggleChosen(id)
        } else if modifiers == .shift {
            chooseRange(to: id)
        }
        return true
    }

    /// ⌘-click on a row.
    func toggleChosen(_ id: NodeID) {
        guard isChoosable(id) else { return }
        var rows = chosenRows.isEmpty ? (shownRow.map { [$0] } ?? []) : chosenRows
        if let index = rows.firstIndex(of: id) {
            // The last chosen row stays: a page is always shown.
            guard rows.count > 1 else { return }
            rows.remove(at: index)
        } else {
            rows.append(id)
            rangeAnchor = id
        }
        setChosenRows(rows)
    }

    /// ⇧-click on a row: the rows from the anchor to it that can be chosen, in place of those chosen before.
    func chooseRange(to id: NodeID) {
        guard isChoosable(id) else { return }
        let anchor = rangeAnchor.flatMap { isChoosable($0) ? $0 : nil } ?? shownRow ?? id
        rangeAnchor = anchor
        setChosenRows(rows(from: anchor, to: id))
    }

    /// A keyboard range can exclude the shown page. Only activation may show another page.
    func extendRange(from start: NodeID, to id: NodeID) {
        let anchor = keyboard.anchor ?? start
        let range = rows(from: anchor, to: id)
        keyboard.anchor = anchor
        chosenRows = range.count > 1 ? range : []
        selectCurrentRow()
        announceChosen(chosenNodes.count)
    }

    private func rows(from anchor: NodeID, to id: NodeID) -> [NodeID] {
        let from = outlineView.row(forItem: item(.node(anchor))), to = outlineView.row(forItem: item(.node(id)))
        let step = from <= to ? 1 : -1
        return stride(from: from, through: to, by: step).compactMap { row -> NodeID? in
            guard let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID, isChoosable(id) else { return nil }
            return id
        }
    }

    /// AppKit chose several rows (Select All): they are the chosen rows, and the page of the row it
    /// reached is shown.
    private func choose(rowsSelectedByAppKit indexes: IndexSet) {
        let reached = outlineView.selectedRow
        var rows = indexes.compactMap { row -> NodeID? in (outlineView.item(atRow: row) as? SidebarItem)?.nodeID }
        if let last = (outlineView.item(atRow: reached) as? SidebarItem)?.nodeID, let index = rows.firstIndex(of: last) {
            rows.append(rows.remove(at: index))
        }
        setChosenRows(rows)
    }

    /// Chooses `rows` (fewer than two goes back to one row) and shows the last one's page: the page shown is the
    /// one last clicked. A web app that opens in its own window opens there and leaves the shown page as it is.
    func setChosenRows(_ rows: [NodeID]) {
        guard let browser else { return }
        let before = chosenNodes.count
        chosenRows = rows.count > 1 ? rows : []
        if rows.count < 2 { rangeAnchor = rows.first ?? rangeAnchor }
        if let last = rows.last, let node = browser.state.nodes[last], !(node.kind == .webApp && node.displayMode == .window) {
            let page = splitRow.flatMap { $0.lead == last ? splitMember(chosenIn: $0, at: nil) : nil } ?? last
            if page != browser.selectedNodeID || browser.selectedTab == nil { browser.select(node: page) }
        }
        selectCurrentRow()
        let count = chosenNodes.count
        if count != before { announceChosen(count) }
    }

    /// Goes back to the shown page's row alone.
    func endChoosing() {
        keyboard.anchor = nil
        guard !chosenRows.isEmpty else { return }
        chosenRows = []
        selectCurrentRow()
        announceChosen(0)
    }

    /// Drop missing or hidden rows. Only a keyboard range can exclude the page on screen.
    private func pruneChosenRows() {
        guard !chosenRows.isEmpty else { return }
        let rows = chosenRows.filter(isChoosable)
        let shown = browser?.selectedNodeID.map(rowNode(of:))
        let kept = rows.count > 1 && (keyboard.anchor != nil || shown.map(rows.contains) == true) ? rows : []
        guard kept != chosenRows else { return }
        chosenRows = kept
        updateOutlineLabel()
    }

    /// VoiceOver reads how many tabs are chosen, and the list's name carries the count while several are.
    private func announceChosen(_ count: Int) {
        updateOutlineLabel()
        if count > 1 { announce("\(count) tabs selected") }
    }

    private func updateOutlineLabel() {
        let count = chosenNodes.count
        outlineView.setAccessibilityLabel(count > 1 ? "Tabs and folders, \(count) selected" : "Tabs and folders")
    }
}

// MARK: - Outline data source and delegate

extension SidebarViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item as? SidebarItem).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item as? SidebarItem)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? SidebarItem else { return false }
        switch item.kind {
        case .section: return true
        case .node(let id): return browser?.state.nodes[id]?.kind == .folder
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? SidebarItem, let browser else { return nil }
        switch item.kind {
        case .section(.temporary):
            let cell = (outlineView.makeView(withIdentifier: NewTabRowView.reuseID, owner: nil) as? NewTabRowView) ?? NewTabRowView()
            cell.host(newTabButton)
            cell.hostClear(clearTabsButton)
            cell.showsLine = showsLine
            cell.chrome = chrome
            cell.refreshClear()
            return cell
        case .section:
            // Keep a small accessible drop target for the kept tree without printing a heading.
            let key = NSUserInterfaceItemIdentifier("kept.drop")
            let cell = outlineView.makeView(withIdentifier: key, owner: nil) ?? NSView()
            cell.identifier = key
            cell.setAccessibilityLabel("Kept tabs")
            return cell
        case .node(let id):
            if let splitRow, splitRow.lead == id {
                let cell = (outlineView.makeView(withIdentifier: SplitRowCellView.reuseID, owner: nil) as? SplitRowCellView) ?? {
                    let cell = SplitRowCellView()
                    cell.preparesHalf = { [weak self] half in
                        half.closeButton.target = self
                        half.closeButton.action = #selector(SidebarViewController.closeButtonClicked(_:))
                        half.onPress = { [weak self, weak half] in
                            if let id = half?.nodeID { self?.browser?.select(node: id) }
                        }
                    }
                    return cell
                }()
                cell.folderIndent = CGFloat(max(outlineView.level(forItem: item) - 1, 0)) * outlineView.indentationPerLevel
                configure(cell, split: splitRow, in: browser)
                return cell
            }
            guard let node = browser.state.nodes[id] else { return nil }
            let cell = (outlineView.makeView(withIdentifier: NodeCellView.reuseID, owner: nil) as? NodeCellView)
                ?? spareCells.popLast() ?? {
                let cell = NodeCellView()
                cell.closeButton.target = self
                cell.closeButton.action = #selector(closeButtonClicked(_:))
                cell.speakerButton.target = self
                cell.speakerButton.action = #selector(speakerClicked(_:))
                return cell
            }()
            configure(cell, node: node, in: browser)
            return cell
        }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        rowsMade += 1
        let row = TabRowView()
        row.accent = accent
        row.chrome = chrome
        row.plateCorner = Theme.sidebarCorner
        row.plateHeight = Theme.rowPlateHeight
        row.sidebar = self
        row.hasKeyboardFocus = (item as? SidebarItem) === keyboard.row
        return row
    }

    /// The kept section's own row, a sliver above the first row, where a drop can keep a tab while no kept row shows.
    /// It and the outline's 2 pt between rows put the first row's center, a kept row's or New Tab's, 41 pt below the
    /// space heading's, one row's pitch, as in Arc.
    static let keptPlaceHeight: CGFloat = 5.5

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let item = item as? SidebarItem else { return Theme.rowHeight }
        let row = compact ? Theme.compactRowHeight : Theme.rowHeight
        switch item.kind {
        case .section(.kept): return Self.keptPlaceHeight
        case .section: return row + (showsLine ? NewTabRowView.lineHeight : 0)
        case .node: return row
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let id = (item as? SidebarItem)?.nodeID, let node = browser?.state.nodes[id] else { return false }
        return node.kind != .folder
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        (item as? SidebarItem)?.nodeID != nil
    }

    /// Only the shell chooses several rows, from ⌘-click and ⇧-click; the keyboard's ⇧-arrows and Select All choose
    /// rows that hold a tab or an app, as a click does. A press on no such row, as below the last one or on a folder,
    /// proposes nothing to select: the shown page's row stays selected, as the list always says which page is shown.
    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        let rows = proposed.filteredIndexSet { row in
            guard let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID else { return false }
            return isChoosable(id)
        }
        guard rows.isEmpty, let shown = browser?.selectedNodeID.map(row(of:)), shown >= 0 else { return rows }
        return [shown]
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing, let browser else { return }
        if outlineView.selectedRowIndexes.count > 1 { return choose(rowsSelectedByAppKit: outlineView.selectedRowIndexes) }
        // A pointer selection ends keyboard navigation, so leaving a peek after a click can tuck it away.
        clearRing()
        if !chosenRows.isEmpty {
            chosenRows = []
            updateOutlineLabel()
        }
        guard outlineView.selectedRow >= 0,
              var id = (outlineView.item(atRow: outlineView.selectedRow) as? SidebarItem)?.nodeID else { return }
        // The split row: the half clicked, or by the keyboard the page that has (or last had) the keyboard.
        if let splitRow, splitRow.lead == id { id = splitMember(chosenIn: splitRow, at: outlineView.clickedPoint) }
        if id != browser.selectedNodeID || browser.selectedTab == nil { browser.select(node: id) }
        // A web app that opens in its own window leaves the browser's selection where it was.
        if browser.selectedNodeID != id { selectCurrentRow() }
    }

    func outlineViewItemDidExpand(_ notification: Notification) { expansionChanged(notification, expanded: true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { expansionChanged(notification, expanded: false) }

    private func expansionChanged(_ notification: Notification, expanded: Bool) {
        // The outline opened or shut a row itself, which no revision of the library records.
        confirmedStructure = nil
        guard !isSyncing, let item = notification.userInfo?["NSObject"] as? SidebarItem else { return }
        if case .section = item.kind {
            // Sections always stay open.
            if !expanded { DispatchQueue.main.async { [weak self] in self?.reload() } }
            return
        }
        guard let id = item.nodeID, browser?.state.nodes[id]?.isExpanded != expanded else { return }
        // Closing a folder closes the open folders inside it too, and the outline reports those first,
        // once their parent is already shut. Only the folder the person closed changes; the ones inside
        // keep their state for when it opens again.
        if let parent = outlineView.parent(forItem: item), !outlineView.isItemExpanded(parent) { return }
        send(.expansionReport(began: true))
        defer { send(.expansionReport(began: false)) }
        browser?.setFolder(id, expanded: expanded)
    }

    // MARK: Drag source

    /// Dragging the split row carries all its pages, in their list order, so they move together. A drag that
    /// starts sideways on a half pulls that page out of the row alone (`draggedHalf`).
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let id = (item as? SidebarItem)?.nodeID, let browser, let node = browser.state.nodes[id] else { return nil }
        draggedHalf = nil
        var ids = [id]
        if let splitRow, splitRow.lead == id {
            if let half = self.outlineView.sidewaysDragStart.flatMap(splitMember(at:)) {
                return halfPasteboardWriter(half)
            }
            ids = splitRow.members.sorted { (browser.state.nodes[$0]?.position ?? 0) < (browser.state.nodes[$1]?.position ?? 0) }
        }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(ids.map(\.rawValue.uuidString).joined(separator: "\n"), forType: .loonNode)
        if node.kind != .folder, let url = node.url, AddressInput.isWebAddress(url) {
            pasteboardItem.setString(url.absoluteString, forType: .URL)
        }
        return pasteboardItem
    }

    /// The drag of one half out of the split row: it carries that page alone, which leaves the split once the drag
    /// drops it anywhere or ends off the row.
    func halfPasteboardWriter(_ id: NodeID) -> NSPasteboardItem? {
        guard let node = browser?.state.nodes[id], splitRow?.members.contains(id) == true else { return nil }
        draggedHalf = id
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(id.rawValue.uuidString, forType: .loonNode)
        if let url = node.url, AddressInput.isWebAddress(url) { pasteboardItem.setString(url.absoluteString, forType: .URL) }
        return pasteboardItem
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        sidebarDragDidBegin()
        self.outlineView.endPress()
        if let first = draggedItems.first, case let row = outlineView.row(forItem: first), row >= 0 {
            noteGrab(of: outlineView.rect(ofRow: row), in: outlineView, at: screenPoint)
        }
        // The picture under the pointer is the half, not the whole row.
        guard let id = draggedHalf, let half = nodeCell(of: id), let rep = half.bitmapImageRepForCachingDisplay(in: half.bounds) else { return }
        half.cacheDisplay(in: half.bounds, to: rep)
        let image = NSImage(size: half.bounds.size)
        image.addRepresentation(rep)
        let frame = outlineView.convert(half.bounds, from: half)
        session.enumerateDraggingItems(options: [], for: outlineView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(frame, contents: image)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        halfDragEnded(at: screenPoint, operation: operation)
        sidebarDragDidEnd()
    }

    /// A half dragged out of the split row leaves the split: dropped anywhere, or let go off its row. Let go back on
    /// the row, nothing changes.
    func halfDragEnded(at screenPoint: NSPoint, operation: NSDragOperation) {
        guard let id = draggedHalf else { return }
        draggedHalf = nil
        guard let browser, browser.state.splitViews[browser.spaceID]?.contains(id) == true else { return }
        // Over the page area the drop moved the page within the split, or was refused and changes nothing.
        if browser.pageArea.contains(screenPoint: screenPoint) { return }
        let row = row(of: id)
        var onRow = false
        if operation.isEmpty, row >= 0, let window = outlineView.window {
            let rect = window.convertToScreen(outlineView.convert(outlineView.rect(ofRow: row), to: nil))
            onRow = rect.contains(screenPoint)
        }
        if !onRow { browser.removeFromSplitView(id) }
    }

    // MARK: Drop target

    /// The core location for a proposed outline drop of `ids`, retargeting drops onto a tab to just above it. Among the
    /// kept rows, shared items stay above this space's one-space folders: anything shared goes at most to the end of the
    /// shared rows, and one-space folders alone at least to the top of their own.
    func dropLocation(item: Any?, childIndex: Int, retarget: Bool, of ids: [NodeID] = []) -> Location? {
        guard let item = item as? SidebarItem, let browser else { return nil }
        let state = browser.state
        // The outline's rows leave out the split row's other pages and easels, so a place among its rows is the place
        // of the node in the row at that index, or the end.
        func position(_ childIndex: Int, of parent: SidebarItem, count: Int) -> Int? {
            guard childIndex >= 0 else { return nil }
            let rows = children(of: parent)
            guard childIndex < rows.count, let id = rows[childIndex].nodeID, let node = state.nodes[id] else { return count }
            // The end of the shared rows, above the first one-space folder, wherever that folder is stored.
            if state.folderSpaces[id] != nil, !(ids.first.map { state.folderSpaces[$0] != nil } ?? false) { return count }
            return min(node.position, count)
        }
        /// The place nearest `index` among the rows of its section that takes `ids`.
        func groupIndex(_ index: Int, in section: SidebarItem) -> Int {
            guard index >= 0, section.kind == .section(.kept) else { return index }
            let rows = children(of: section)
            let ownStart = rows.firstIndex { $0.nodeID.map { state.folderSpaces[$0] != nil } ?? false } ?? rows.count
            let isOwn = !ids.isEmpty && ids.allSatisfy { state.folderSpaces[$0] != nil }
            return isOwn ? max(index, ownStart) : min(index, ownStart)
        }
        switch item.kind {
        case .section(let section):
            guard let container = container(for: section) else { return nil }
            let count = state.children(of: container).count
            if count == 0, retarget, childIndex > 0 { outlineView.setDropItem(item, dropChildIndex: 0) }
            let index = groupIndex(childIndex, in: item)
            if index != childIndex, retarget { outlineView.setDropItem(item, dropChildIndex: index) }
            return Location(container, index: position(index, of: item, count: count))
        case .node(let id):
            guard let node = state.nodes[id] else { return nil }
            if node.kind == .folder {
                let count = state.children(ofFolder: id).count
                return Location(node.container, parent: id, index: position(childIndex, of: item, count: count))
            }
            // Dropping on a tab places the dragged items just above it.
            let parentItem: SidebarItem = node.parentID.map { self.item(.node($0)) } ?? self.item(.section(section(of: node.container)))
            if let index = children(of: parentItem).firstIndex(of: self.item(.node(rowNode(of: id)))) {
                let place = groupIndex(index, in: parentItem)
                if retarget { outlineView.setDropItem(parentItem, dropChildIndex: place) }
                if place != index { return dropLocation(item: parentItem, childIndex: place, retarget: false, of: ids) }
            }
            return Location(node.container, parent: node.parentID, index: node.position)
        }
    }

    func section(of container: Container) -> SidebarItem.Section {
        switch container {
        case .favorites: .favorites
        case .kept: .kept
        case .temporary: .temporary
        }
    }

    static func draggedNodeIDs(_ pasteboard: NSPasteboard) -> [NodeID] {
        (pasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .loonNode) }
            .flatMap { $0.split(separator: "\n") }.compactMap { UUID(uuidString: String($0)).map(NodeID.init) }
    }

    static func draggedURL(_ pasteboard: NSPasteboard) -> URL? {
        guard let text = pasteboard.string(forType: .URL), let url = URL(string: text), AddressInput.isWebAddress(url) else {
            return nil
        }
        return url
    }

    /// A private window's sidebar takes drops only among its tabs: it keeps nothing.
    private func takesDrop(at location: Location) -> Bool {
        guard isPrivate else { return true }
        if case .temporary = location.container { return true }
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        // Validation may move the drop elsewhere (`setDropItem`), which the outline notes in place of this.
        self.outlineView.dropTarget = SidebarOutlineView.DropTarget(item: item, index: index)
        let operation = dropOperation(info, item: item, index: index)
        self.outlineView.showDropMark(operation.isEmpty ? nil : self.outlineView.dropTarget, ink: chrome.secondary)
        return operation
    }

    private func dropOperation(_ info: any NSDraggingInfo, item: Any?, index: Int) -> NSDragOperation {
        let ids = Self.draggedNodeIDs(info.draggingPasteboard)
        guard let browser, let location = dropLocation(item: item, childIndex: index, retarget: true, of: ids),
              takesDrop(at: location) else {
            return []
        }
        if ids.isEmpty {
            // A link or URL from elsewhere opens as a tab where it is dropped.
            return Self.draggedURL(info.draggingPasteboard) == nil ? [] : .copy
        }
        switch browser.validateMove(ids, to: location) {
        case .success(let notice):
            if let notice {
                let name = browser.state.profiles[notice.targetProfileID]?.name ?? "another profile"
                showDropHint("Moves to the “\(name)” profile and reloads there.", style: .info)
            } else {
                showDropHint(nil)
            }
            return .move
        case .failure(let error):
            showDropHint(BrowserApplication.describe(error), style: .refusal)
            return []
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        showDropHint(nil)
        self.outlineView.showDropMark(nil, ink: chrome.secondary)
        let ids = Self.draggedNodeIDs(info.draggingPasteboard)
        guard let browser, let location = dropLocation(item: item, childIndex: index, retarget: false, of: ids),
              takesDrop(at: location) else { return false }
        if ids.isEmpty {
            guard let url = Self.draggedURL(info.draggingPasteboard) else { return false }
            return browser.openDroppedURL(url, at: location)
        }
        let fromOtherWindow = (info.draggingSource as? NSView)?.window !== outlineView.window
        return dropping(ids, at: info.draggingLocation) { browser.moveNodes(ids, to: location, takeSelection: fromOtherWindow) }
    }
}

// MARK: - Context menu

extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard let browser else { return }
        // Below the rows: what the section headings' buttons used to offer.
        guard row >= 0, let item = outlineView.item(atRow: row) as? SidebarItem else {
            browser.contextMenuItems(for: nil).forEach(menu.addItem)
            return
        }
        populate(menu, for: item, at: outlineView.clickedPoint)
    }

    func populate(_ menu: NSMenu, for item: SidebarItem, at point: NSPoint?) {
        guard let browser else { return }
        switch item.kind {
        case .node(let id) where chosenRows.contains(id):
            // A chosen row's menu acts on every chosen row.
            browser.contextMenuItems(forChosen: chosenNodes).forEach(menu.addItem)
        case .node(let id):
            // The split row's menu is the menu of the half under the pointer.
            let target = splitRow.flatMap { $0.lead == id ? splitMember(chosenIn: $0, at: point) : nil } ?? id
            browser.contextMenuItems(for: target).forEach(menu.addItem)
        case .section(let section): browser.contextMenuItems(for: section).forEach(menu.addItem)
        }
    }
}

// MARK: - Inline rename

extension SidebarViewController: NSTextFieldDelegate {
    private func renameOwner(_ field: NSTextField) -> NodeID? {
        (field.superview as? NodeCellView)?.nodeID ?? (field.superview as? FavoriteTile)?.nodeID
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let id = renamingNodeID, let field = notification.object as? NSTextField,
              renameOwner(field) == id else { return }
        send(.draftChanged(field.stringValue))
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Only the editor of the node being renamed ends its rename.
        guard let field = notification.object as? NSTextField, let id = renamingNodeID,
              renameOwner(field) == id else { return }
        let cancelled = cancellingRename || (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
        cancellingRename = false
        if !cancelled { send(.draftChanged(field.stringValue)) }
        (field.superview as? NodeCellView)?.endEditing()
        if field.superview is FavoriteTile { field.removeFromSuperview() }
        send(.renameEnded(commit: !cancelled))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let id = renamingNodeID, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if let field = control as? NSTextField, let node = browser?.state.nodes[id] {
            field.stringValue = node.displayTitle
        }
        // Escape: the rename ends without saving, and the row shows the title it has.
        cancellingRename = true
        if renameFromRing {
            focus(item: item(.node(rowNode(of: id))))
        } else {
            // A pointer rename must not start a keyboard hold on a peek.
            view.window?.makeFirstResponder(outlineView)
            clearRing()
        }
        cancellingRename = false
        return true
    }
}

/// The outline's one column, as wide as the sidebar. A change of its width is what places the rows' cells at
/// their level's indentation, whichever of the column and the outline AppKit resizes first, so the indentation
/// for the new width is set just before it.
@MainActor
final class SidebarColumn: NSTableColumn {
    var willChangeWidth: ((CGFloat) -> Void)?

    override var width: CGFloat {
        get { super.width }
        set {
            willChangeWidth?(newValue)
            super.width = newValue
        }
    }
}

/// What one sidebar row shows, as `SidebarViewController.rowStates()` reads it from its views.
struct SidebarRowState: Equatable {
    /// Nil for the New Tab row and the sections' rows.
    var id: NodeID?
    var title: String
    /// The row view's selected state.
    var isSelected: Bool
    /// The title's color, resolved in sRGB under the row's appearance.
    var titleColor: RGBAColor?
    var titleWeight: CGFloat?
    var iconAlpha: CGFloat
    /// The badge image's description, nil while the row shows none.
    var badge: String?
    var showsSpinner: Bool
    var closeHidden: Bool
    var accessibilityLabel: String?
    var height: CGFloat = 0
    /// The descriptions of the camera, microphone and speaker glyphs the row shows, in order.
    var media: [String] = []
}

/// The sidebar outline: rows highlight with the space's accent.
@MainActor
final class SidebarOutlineView: NSOutlineView {
    weak var sidebar: SidebarViewController?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if mouseDownPoint == nil { sidebar?.beginListFocus() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        sidebar?.clearRing()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if sidebar?.handleListKey(event) != true { super.keyDown(with: event) }
    }

    /// Calls of `reloadData`, for tests.
    private(set) var reloadDataCount = 0

    override func reloadData() {
        reloadDataCount += 1
        super.reloadData()
    }

    var accent = NSColor.controlAccentColor

    /// Where a drag would land: among `item`'s rows at `index`, or into `item` itself with
    /// `NSOutlineViewDropOnItemIndex`.
    struct DropTarget {
        var item: Any?
        var index: Int
    }

    /// The drop being validated, as proposed or as validation moved it.
    var dropTarget: DropTarget?
    /// The mark of where a drag would land; hidden while nothing is dragged over a place that takes it.
    let dropMark = DropMarkView()

    override func setDropItem(_ item: Any?, dropChildIndex index: Int) {
        super.setDropItem(item, dropChildIndex: index)
        dropTarget = DropTarget(item: item, index: index)
    }

    /// Shows where the dragged rows would land, in the sidebar's own `ink`: a slim bar between two rows, starting
    /// where the rows of that level put their icons, or a soft plate over the folder that would take them. Nil, or
    /// a place with no row on screen, hides the mark.
    func showDropMark(_ target: DropTarget?, ink: NSColor) {
        guard let target, let item = target.item, let frame = dropMarkFrame(item: item, index: target.index) else {
            dropMark.isHidden = true
            return
        }
        if dropMark.superview !== self { addSubview(dropMark) }
        dropMark.ink = ink
        dropMark.style = target.index == NSOutlineViewDropOnItemIndex ? .plate : .bar
        dropMark.frame = frame
        dropMark.isHidden = false
    }

    private func dropMarkFrame(item: Any, index: Int) -> NSRect? {
        let itemRow = row(forItem: item)
        if index == NSOutlineViewDropOnItemIndex {
            guard itemRow >= 0 else { return nil }
            let row = rect(ofRow: itemRow)
            return row.insetBy(dx: Theme.sidebarInset, dy: max(0, (row.height - Theme.rowPlateHeight) / 2))
        }
        let count = numberOfChildren(ofItem: item)
        // The row the bar lies along the top or the bottom of, and where that row's icon starts.
        let edge: CGFloat, iconX: CGFloat
        if index < count, let below = child(index, ofItem: item), case let row = row(forItem: below), row >= 0 {
            edge = rect(ofRow: row).minY
            iconX = frameOfCell(atColumn: 0, row: row).minX + NodeCellView.iconInset
        } else if count > 0, let last = child(count - 1, ofItem: item), case let row = row(forItem: last), row >= 0 {
            // Past the last row means below everything open inside it.
            var end = row
            while end + 1 < numberOfRows, level(forRow: end + 1) > level(forRow: row) { end += 1 }
            edge = rect(ofRow: end).maxY
            iconX = frameOfCell(atColumn: 0, row: row).minX + NodeCellView.iconInset
        } else {
            guard itemRow >= 0 else { return nil }
            edge = rect(ofRow: itemRow).maxY
            // An empty folder's first row would sit one level in; an empty section's sits where its heading does.
            let inFolder = level(forRow: itemRow) > 0
            iconX = frameOfCell(atColumn: 0, row: itemRow).minX + NodeCellView.iconInset + (inFolder ? indentationPerLevel : 0)
        }
        let thickness = DropMarkView.barThickness
        let y = min(max(edge - thickness / 2, 0), max(bounds.height - thickness, 0))
        return NSRect(x: iconX, y: y, width: max(0, bounds.width - Theme.sidebarInset - iconX), height: thickness)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        dropMark.isHidden = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        // NSTableView and NSOutlineView do not implement draggingEnded: (an optional NSDraggingDestination method),
        // so an unguarded super call raises "unrecognized selector" when AppKit ends any drag the list took part in.
        if NSOutlineView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            super.draggingEnded(sender)
        }
        dropMark.isHidden = true
    }

    /// How deeply row-height notes have nested at most, for tests. AppKit warns about a note made while
    /// another is being applied, and plans to make it an assert.
    private(set) var deepestHeightNote = 0
    private var heightNoteDepth = 0

    override func noteHeightOfRows(withIndexesChanged indexSet: IndexSet) {
        heightNoteDepth += 1
        deepestHeightNote = max(deepestHeightNote, heightNoteDepth)
        defer { heightNoteDepth -= 1 }
        super.noteHeightOfRows(withIndexesChanged: indexSet)
    }

    /// Points per level: 14 from the width a 250 pt sidebar (a new space's) gives its outline, easing to 6 at the
    /// narrowest, so titles deep in a tree (an Arc import is often five levels deep) keep room in a narrow sidebar.
    static func indentation(forWidth width: CGFloat) -> CGFloat {
        let narrowest: CGFloat = 160, full: CGFloat = 242
        let fraction = min(max((width - narrowest) / (full - narrowest), 0), 1)
        return (6 + 8 * fraction).rounded()
    }

    /// Lets a test run the click action for a chosen row without a physical mouse event.
    var clickedRowForTesting: Int?
    override var clickedRow: Int { clickedRowForTesting ?? super.clickedRow }
    /// Where a test's click lands, in the outline's coordinates.
    var clickedPointForTesting: NSPoint?
    /// Where the mouse event being handled (a click, or the right click opening a row's menu) is, in the outline's
    /// coordinates; nil while the keyboard acts.
    var clickedPoint: NSPoint? {
        if let clickedPointForTesting { return clickedPointForTesting }
        guard let event = NSApp.currentEvent, event.window === window,
              [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown].contains(event.type) else { return nil }
        return convert(event.locationInWindow, from: nil)
    }

    private var mouseDownPoint: NSPoint?
    /// Lets a test start a drag sideways from a point, without physical mouse events.
    var sidewaysDragStartForTesting: NSPoint?
    /// Where the drag starting now was pressed, when its first movement went more sideways than up or down.
    var sidewaysDragStart: NSPoint? {
        if let sidewaysDragStartForTesting { return sidewaysDragStartForTesting }
        guard let start = mouseDownPoint, let event = NSApp.currentEvent, event.type == .leftMouseDragged, event.window === window else {
            return nil
        }
        let now = convert(event.locationInWindow, from: nil)
        return abs(now.x - start.x) > abs(now.y - start.y) ? start : nil
    }

    /// A ⌘-click or ⇧-click, with its modifiers; true when it was handled and the outline should not treat it as a
    /// click of its own. AppKit's own would choose rows the sidebar does not offer, such as folders, and send no
    /// click action.
    var onModifierClick: ((NSPoint, NSEvent.ModifierFlags) -> Bool)?
    /// ⌥-click on a page's row (`SidebarViewController.optionClicked`); true when it took the click.
    var onOptionClick: ((_ row: Int, _ point: NSPoint) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        sidebar?.clearRing()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        defer { mouseDownPoint = nil }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
        if modifiers == .command || modifiers == .shift, let mouseDownPoint, onModifierClick?(mouseDownPoint, modifiers) == true { return }
        if modifiers == .option, let mouseDownPoint, onOptionClick?(row(at: mouseDownPoint), mouseDownPoint) == true { return }
        showPress(at: mouseDownPoint)
        defer { endPress() }
        // AppKit follows the press in here and returns once it is let go or becomes a drag.
        super.mouseDown(with: event)
    }

    private weak var pressedRow: TabRowView?
    private weak var pressedHalf: NodeCellView?

    /// The row under the pointer, or the half of the split row, looks pressed until `endPress`.
    private func showPress(at point: NSPoint?) {
        guard let point, case let row = row(at: point), row >= 0 else { return }
        if let split = view(atColumn: 0, row: row, makeIfNecessary: false) as? SplitRowCellView {
            pressedHalf = split.member(at: split.convert(point, from: self)).flatMap(split.half(for:))
            pressedHalf?.isPressed = true
        } else {
            pressedRow = rowView(atRow: row, makeIfNecessary: false) as? TabRowView
            pressedRow?.isPressed = true
        }
    }

    func endPress() {
        pressedRow?.isPressed = false
        pressedHalf?.isPressed = false
    }

    /// No row has a disclosure triangle: a folder's own glyph, in the icon column, shows whether it is open, and a click
    /// on its row opens or closes it, as in Arc.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    /// Where a row's cell starts: top-level rows put their icon `Theme.rowIconX` from the sidebar's edge (a node cell's
    /// icon starts `NodeCellView.iconInset` into it) and each folder level moves it `indentationPerLevel` further in.
    /// The sections' rows start where the top-level ones do. AppKit would otherwise leave room for the triangle.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let frame = super.frameOfCell(atColumn: column, row: row)
        let x = Theme.rowIconX - NodeCellView.iconInset + CGFloat(max(level(forRow: row) - 1, 0)) * indentationPerLevel
        return NSRect(x: x, y: frame.minY, width: max(0, frame.maxX - x), height: frame.height)
    }
}

/// The sidebar's mark of where dragged rows would land, drawn in the sidebar's ink so it sits in every tint: a
/// rounded bar between rows, or a faint plate the shape of a row's selection plate over a folder.
@MainActor
final class DropMarkView: NSView {
    enum Style { case bar, plate }

    static let barThickness: CGFloat = 2
    /// How strongly the plate is filled with the ink; the bar is drawn at the ink's full strength.
    static let plateStrength: CGFloat = 0.16

    var style = Style.bar { didSet { needsDisplay = true } }
    var ink = NSColor.secondaryLabelColor { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Rows under the mark keep taking the drag.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        switch style {
        case .bar:
            layer.backgroundColor = ink.cgColor
            layer.cornerRadius = bounds.height / 2
        case .plate:
            layer.backgroundColor = ink.withAlphaComponent(ink.alphaComponent * Self.plateStrength).cgColor
            layer.cornerRadius = Theme.corner
        }
        layer.cornerCurve = .continuous
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}

/// The sidebar list's scroll view. Its scroller always overlays the rows, so a legacy scroller never takes
/// width from them. AppKit applies the scroller preference through `scrollerStyle`, so the override covers
/// the first style and every later change.
@MainActor
final class OverlayScrollView: NSScrollView {
    weak var sidebar: SidebarViewController?
    /// Whether AppKit has heard a gesture begin here and not end.
    private var isInGesture = false
    /// The edges where the rows fade out over `edgeFade` points while more of them lie past it, instead of being cut
    /// by a hard line: a scrolled list's top, under the space heading, and its bottom, above the space bar and what
    /// shows over it (now playing, the update card).
    var fadingEdges: (top: Bool, bottom: Bool) = (false, false) { didSet { updateEdgeFade() } }
    static let edgeFade: CGFloat = 16
    private var edgeMask: CAGradientLayer?
    /// How opaque the rows are at the very top and bottom of the viewport: 0 where an edge fades, 1 otherwise.
    private(set) var edgeOpacity: (top: CGFloat, bottom: CGFloat) = (1, 1)

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateEdgeFade()
    }

    override func tile() {
        super.tile()
        updateEdgeFade()
    }

    private func updateEdgeFade() {
        let clip = contentView, height = clip.bounds.height
        let before = clip.bounds.minY, after = (documentView?.frame.height ?? 0) - clip.bounds.maxY
        let fadeTop = fadingEdges.top && before > 0.5, fadeBottom = fadingEdges.bottom && after > 0.5
        edgeOpacity = (fadeTop ? 0 : 1, fadeBottom ? 0 : 1)
        guard (fadeTop || fadeBottom) && height > 2 * Self.edgeFade else {
            if edgeMask != nil { clip.layer?.mask = nil; edgeMask = nil }
            return
        }
        // AppKit gives an offscreen window's clip view its layer only when it first draws.
        if clip.layer == nil { clip.wantsLayer = true }
        guard let layer = clip.layer else { return }
        let mask = edgeMask ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.shape(mask, over: layer.bounds, opacity: edgeOpacity, down: layer.contentsAreFlipped())
        if layer.mask !== mask { layer.mask = mask }
        CATransaction.commit()
        edgeMask = mask
    }

    /// Makes `mask` fade the list's edges over `edgeFade` points of `rect`, the visible list in the masked layer's
    /// coordinates, to `opacity` at its top and bottom. The space switch's drawing of a list is masked the same way, so
    /// the list does not change as the drawing gives way to it. `down` says whether the layer's y runs down the screen:
    /// the gradient's unit square follows the layer tree's geometry.
    static func shape(_ mask: CAGradientLayer, over rect: CGRect, opacity: (top: CGFloat, bottom: CGFloat), down: Bool) {
        let fade = rect.height > 0 ? edgeFade / rect.height : 0
        mask.frame = rect
        mask.colors = [CGColor(gray: 0, alpha: opacity.top), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1),
                       CGColor(gray: 0, alpha: opacity.bottom)]
        mask.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
        mask.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
        mask.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
    }

    override func scrollWheel(with event: NSEvent) {
        if sidebar?.handleSpaceSwipe(event) != true {
            if event.phase == .began { isInGesture = true }
            if event.phase == .ended || event.phase == .cancelled { isInGesture = false }
            super.scrollWheel(with: event)
        } else if isInGesture {
            // A swipe became one for switching spaces only after its first points came here. AppKit scrolls by them
            // later, and never puts them back unless it hears the gesture end.
            isInGesture = false
            if let end = event.ending { super.scrollWheel(with: end) }
        }
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}

private extension NSEvent {
    /// This scroll event as the end of its gesture, moving nothing.
    var ending: NSEvent? {
        guard let copy = cgEvent?.copy() else { return nil }
        for field in [CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis1,
                      .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
            copy.setIntegerValueField(field, value: 0)
        }
        copy.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.ended.rawValue))
        return NSEvent(cgEvent: copy)
    }
}

/// The sidebar's root view. It reports changes of its effective appearance (Light or Dark, from the
/// window or from the system), which the sidebar's chrome colors have to follow.
@MainActor
final class SidebarRootView: NSView {
    weak var sidebar: SidebarViewController?

    override func scrollWheel(with event: NSEvent) {
        if sidebar?.handleSpaceSwipe(event) != true { super.scrollWheel(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Keep Command-Delete local to the list and grid. In a text editor it deletes to the line start.
        if event.keyCode == 51, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let sidebar, sidebar.hasListKeyboard, sidebar.chosenRows.isEmpty,
           let browser = sidebar.browser, !browser.application.isPrivate,
           let id = sidebar.ringTarget, let node = browser.state.nodes[id], node.isKept || node.kind == .folder {
            if !event.isARepeat { browser.deleteNode(id) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
