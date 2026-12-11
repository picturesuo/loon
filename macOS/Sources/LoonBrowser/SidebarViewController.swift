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

    let toggleButton = SidebarViewController.iconButton("sidebar.left", "Hide Sidebar", id: "nav.sidebar")
    private var toolbarTop: NSLayoutConstraint!
    private var toggleLeading: NSLayoutConstraint!
    private var browserFullscreen = false
    let backButton = HistoryButton(.back, id: "nav.back", arrows: true)
    let forwardButton = HistoryButton(.forward, id: "nav.forward", arrows: true)
    let reloadButton = SidebarViewController.iconButton("arrow.clockwise", "Reload", id: "nav.reload", pointSize: 15)
    let addressField = AddressField()
    private(set) lazy var suggestions = AddressSuggestionsController(sidebar: self)
    let noticeView = NoticeView()
    /// Why Loon opened in safe mode, above the other notices, for as long as it lasts.
    let safeModeNotice = SafeModeNoticeView()
    /// The New Tab row's button, under the line between kept items and tabs. It opens the launcher.
    let newTabButton = NSButton()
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
    let spaceBar = SpaceBar()
    /// A page out of view that plays, with Play/Pause and Show, above the space bar while there is one.
    let nowPlaying = NowPlayingStrip()
    private var nowPlayingTop: NSLayoutConstraint!
    private var nowPlayingHeight: NSLayoutConstraint!
    let newsButton = NSButton(title: "What’s New", target: nil, action: nil)
    let dismissNews = SidebarViewController.iconButton("xmark", "Dismiss What’s New", id: "news.dismiss", size: 24)
    private let newsRow = NSStackView()
    /// The offer to make Loon the default browser, above What's New (`BrowserApplication.offersDefaultBrowser`).
    let defaultBrowserButton = NSButton(title: SidebarViewController.defaultBrowserTitles.long, target: nil, action: nil)
    let dismissDefaultBrowser = SidebarViewController.iconButton("xmark", "Dismiss Default Browser Offer",
                                                                 id: "defaultBrowser.dismiss", size: 24)
    private let defaultBrowserRow = NSStackView()
    private var newsTop: NSLayoutConstraint!
    private var footerGap: NSLayoutConstraint!
    // NSSplitViewItem.sidebar supplies the glass (on 26+) or visual-effect material. Do not nest another.
    let background = TintedView()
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
    private(set) var compact = false
    private(set) var accent = NSColor.controlAccentColor
    /// Chrome colors that stay readable over the current space's tint.
    private(set) var chrome = SidebarChrome(background: .windowBackgroundColor, secondary: .secondaryLabelColor,
                                            tertiary: .tertiaryLabelColor, field: Theme.sidebarFill,
                                            fieldHint: .tertiaryLabelColor)
    /// Whether the sidebar is drawn as its solid estimate rather than the space's tint over the material: with
    /// Reduce Transparency, Increase Contrast or a high-contrast appearance. The File Library follows it.
    private(set) var drawsSolidBackground = false
    /// The tint the chrome was worked out for, so a change of appearance can work it out again.
    private var tint: RGBAColor?
    /// The node whose title is being edited inline.
    var renamingNodeID: NodeID? { editing.renamingNode }
    /// How many times the outline was rebuilt from the store, for tests and benchmarks.
    private(set) var reloadCount = 0
    /// The rows chosen together with ⌘-click and ⇧-click, in the order they were chosen, the shown page's row last;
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

    static func iconButton(_ symbol: String, _ label: String, id: String, size: CGFloat = 28,
                           pointSize: CGFloat = 14) -> NSButton {
        let button = NSButton(image: Theme.symbol(symbol, label, pointSize: pointSize, weight: .medium)!,
                              target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        return button
    }

    /// Everything the sidebar shows. It lives in `view`, the sidebar column's view, and moves into the floating
    /// panel while the hidden sidebar peeks over the page (`SidebarPeek`), so one set of controls serves both.
    private(set) var contentView: SidebarRootView!
    private var contentPins: [NSLayoutConstraint] = []
    /// Whether the content is away in the peek's panel rather than in the sidebar column.
    var isContentAway: Bool { isViewLoaded && contentView.superview !== view }

    /// Moves the sidebar's content into `host`, filling it.
    func lendContent(to host: NSView) {
        loadViewIfNeeded()
        guard contentView.superview !== host else { return }
        place(contentView, in: host)
    }

    /// Puts the sidebar's content back in the sidebar column.
    func takeContentBack() {
        guard isViewLoaded, contentView.superview !== view else { return }
        place(contentView, in: view)
    }

    private func place(_ content: NSView, in host: NSView) {
        NSLayoutConstraint.deactivate(contentPins)
        content.removeFromSuperview()
        host.addSubview(content)
        contentPins = [
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ]
        NSLayoutConstraint.activate(contentPins)
    }

    override func loadView() {
        let root = SidebarRootView()
        root.onAppearanceChange = { [weak self] in self?.appearanceChanged() }
        root.translatesAutoresizingMaskIntoConstraints = false
        background.wantsLayer = true
        background.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(background)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

        backButton.target = self; backButton.action = #selector(goBack)
        forwardButton.target = self; forwardButton.action = #selector(goForward)
        for button in [backButton, forwardButton] { button.tab = { [weak self] in self?.browser?.selectedTab } }
        reloadButton.target = self; reloadButton.action = #selector(reloadOrStop)

        toggleButton.target = browser?.splitController
        toggleButton.action = #selector(NSSplitViewController.toggleSidebar(_:))
        toggleButton.toolTip = "Hide Sidebar  ⌘S"
        root.onLayoutWidth = { [weak self] in self?.arrangeToolbar(width: $0) }
        let navRow = NSStackView(views: [backButton, forwardButton, reloadButton])
        // Arc's arrows and reload sit 34 pt apart, center to center.
        navRow.spacing = Self.toolbarButtonPitch - Self.toolbarButtonSize
        navRow.translatesAutoresizingMaskIntoConstraints = false

        addressField.target = self
        addressField.action = #selector(addressCommitted)
        addressField.onFinishEditing = { [weak self] in self?.browser?.focusShownPage() }
        addressField.onSiteButton = { [weak self] anchor in self?.browser?.presentSitePanel(from: anchor) }
        addressField.translatesAutoresizingMaskIntoConstraints = false
        addressField.onTextChange = { [weak self] in self?.suggestions.update() }
        addressField.siteCompletion.profile = { [weak self] in self?.browser?.profileID }
        addressField.siteCompletion.lookup = { [weak self] typed, profile in
            self?.browser?.application.store.siteCompletion(for: typed, in: profile)
        }
        addressField.siteCompletion.remembers = { [weak self] site, profile in
            self?.browser?.application.store.siteVisits[profile]?[site] != nil
        }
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
        spaceHeading.sidebar = self
        spaceHeading.onClick = { [weak self] in
            guard self?.isPrivate == false else { return }
            self?.browser?.showSidebarLook(nil)
        }

        configureOutline()
        let scroll = OverlayScrollView()
        scroll.sidebar = self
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
        defaultBrowserButton.bezelStyle = .accessoryBarAction
        defaultBrowserButton.isBordered = false
        defaultBrowserButton.font = newsButton.font
        defaultBrowserButton.identifier = NSUserInterfaceItemIdentifier("defaultBrowser.offer")
        defaultBrowserButton.setAccessibilityLabel("Make Loon your default browser")
        defaultBrowserButton.toolTip = "Open links from other apps in Loon"
        defaultBrowserButton.target = self; defaultBrowserButton.action = #selector(acceptDefaultBrowserOffer)
        dismissDefaultBrowser.target = self; dismissDefaultBrowser.action = #selector(dismissDefaultBrowserOffer)
        defaultBrowserRow.addArrangedSubview(defaultBrowserButton)
        defaultBrowserRow.addArrangedSubview(dismissDefaultBrowser)
        defaultBrowserRow.translatesAutoresizingMaskIntoConstraints = false
        defaultBrowserRow.isHidden = true
        nowPlaying.sidebar = self
        nowPlaying.translatesAutoresizingMaskIntoConstraints = false
        nowPlaying.isHidden = true
        nowPlayingTop = nowPlaying.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 0)
        nowPlayingHeight = nowPlaying.heightAnchor.constraint(equalToConstant: 0)
        footerGap = spaceBar.topAnchor.constraint(equalTo: nowPlaying.bottomAnchor, constant: 8)
        spaceBar.sidebar = self
        spaceBar.translatesAutoresizingMaskIntoConstraints = false

        for view in [toggleButton, navRow, addressField, suggestionsView, safeModeNotice, noticeView, favoritesGrid,
                     spaceHeading, scroll, nowPlaying, defaultBrowserRow, newsRow, spaceBar] {
            root.addSubview(view)
        }
        toolbarTop = navRow.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.toolbarTop)
        toggleLeading = toggleButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 78)
        newsTop = newsRow.topAnchor.constraint(equalTo: nowPlaying.bottomAnchor)
        safeModeNotice.spacingBelow = noticeView.topAnchor.constraint(equalTo: safeModeNotice.bottomAnchor)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            toolbarTop, toggleLeading,
            toggleButton.centerYAnchor.constraint(equalTo: navRow.centerYAnchor),
            navRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            navRow.heightAnchor.constraint(equalToConstant: Self.toolbarButtonSize),

            // Arc's address field starts 46 pt below the window's top.
            addressField.topAnchor.constraint(equalTo: navRow.bottomAnchor,
                                              constant: 46 - Self.toolbarTop - Self.toolbarButtonSize),
            addressField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            addressField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),

            suggestionsView.topAnchor.constraint(equalTo: addressField.bottomAnchor),
            suggestionsView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            suggestionsView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),

            // Arc's tiles start 9 pt under the address field; the safe mode notice and other notices show in that room.
            safeModeNotice.topAnchor.constraint(equalTo: suggestionsView.bottomAnchor, constant: 4),
            safeModeNotice.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            safeModeNotice.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),
            safeModeNotice.spacingBelow!,

            noticeView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            noticeView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.sidebarInset),

            favoritesGrid.topAnchor.constraint(equalTo: noticeView.bottomAnchor, constant: 5),
            favoritesGrid.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            favoritesGrid.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            // The heading's center 26 pt below the tiles, whose grid ends `bottomInset` below them.
            spaceHeading.topAnchor.constraint(equalTo: favoritesGrid.bottomAnchor,
                                              constant: 26 - FavoritesGridView.bottomInset - SpaceHeadingView.height / 2),
            spaceHeading.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            spaceHeading.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: spaceHeading.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            nowPlayingTop, nowPlayingHeight,
            nowPlaying.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            nowPlaying.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            defaultBrowserRow.topAnchor.constraint(equalTo: nowPlaying.bottomAnchor),
            defaultBrowserRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            defaultBrowserRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            defaultBrowserRow.heightAnchor.constraint(equalToConstant: Self.footerRowHeight),
            newsTop,
            newsRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            newsRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            newsRow.heightAnchor.constraint(equalToConstant: Self.footerRowHeight),
            footerGap,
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

    /// While the content floats in the peek, its sidebar button docks the sidebar rather than hiding it.
    func setPeeking(_ peeking: Bool) {
        let label = peeking ? "Show Sidebar" : "Hide Sidebar"
        toggleButton.setAccessibilityLabel(label)
        toggleButton.toolTip = label + "  ⌘S"
    }

    func setBrowserFullscreen(_ fullscreen: Bool) {
        browserFullscreen = fullscreen
        if isViewLoaded { arrangeToolbar(width: contentView.bounds.width) }
    }

    /// Lays the toolbar out again around the window buttons after they move or hide.
    func windowButtonsMoved() {
        if isViewLoaded { arrangeToolbar(width: contentView.bounds.width) }
    }

    private func arrangeToolbar(width: CGFloat) {
        // Narrow windows put the four actions together BELOW the native buttons, not over the page.
        // In full screen the toggle stands 15 pt in, as Arc's does; under the window buttons, the sidebar's inset.
        var top = Self.toolbarTop, left: CGFloat = browserFullscreen ? 15 : Theme.sidebarInset
        if !browserFullscreen, let zoom = contentView.window?.standardWindowButton(.zoomButton), !zoom.isHidden {
            let lights = zoom.convert(zoom.bounds, to: contentView)
            let lightsBottom = contentView.isFlipped ? lights.maxY : contentView.bounds.maxY - lights.minY
            if lightsBottom + 4 > top {
                let clearance = max(10, lights.maxX + 8)
                // The toggle, the three buttons, the right inset and 12 pt between the toggle and Back.
                let toolbar = 4 * Self.toolbarButtonSize + 2 * (Self.toolbarButtonPitch - Self.toolbarButtonSize)
                    + Theme.sidebarInset + 12
                if width < clearance + toolbar { top = max(top, lightsBottom + 4) } else { left = clearance }
            }
        }
        if toolbarTop.constant != top { toolbarTop.constant = top }
        if toggleLeading.constant != left { toggleLeading.constant = left }
        // The whole sentence where it fits beside the dismiss button, the short one in a narrow sidebar.
        let font = defaultBrowserButton.font ?? .systemFont(ofSize: 12, weight: .medium)
        // The row's margins, the 24 pt dismiss button, the gap and the button's own padding.
        let room = width - 20 - 24 - defaultBrowserRow.spacing - 12
        let long = Self.defaultBrowserTitles.long
        let title = (long as NSString).size(withAttributes: [.font: font]).width <= room ? long : Self.defaultBrowserTitles.short
        if defaultBrowserButton.title != title { defaultBrowserButton.title = title }
    }

    /// Arc's toolbar: 28 pt buttons centered 23.5 pt below the top, reload's center 22 pt from the right edge and the
    /// arrows 34 pt apart to its left.
    static let toolbarButtonSize: CGFloat = 28
    static let toolbarTop: CGFloat = 23.5 - 14
    static let toolbarButtonPitch: CGFloat = 34

    static let defaultBrowserTitles = (long: "Make Loon Your Default Browser", short: "Make Loon Default")
    static let footerRowHeight: CGFloat = 28

    /// Shows the rows above the space bar that are due: the default browser offer, then What's New.
    func updateFooter() {
        let offers = browser?.application.offersDefaultBrowser == true
        let news = browser?.application.news.announces == true
        defaultBrowserRow.isHidden = !offers
        newsRow.isHidden = !news
        newsTop.constant = offers ? Self.footerRowHeight : 0
        footerGap.constant = 8 + Self.footerRowHeight * CGFloat((offers ? 1 : 0) + (news ? 1 : 0))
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
        outlineView.target = self
        outlineView.action = #selector(outlineClicked)
        outlineView.onModifierClick = { [weak self] point, modifiers in self?.modifierClicked(at: point, modifiers: modifiers) ?? false }
        outlineView.onOptionClick = { [weak self] row, point in self?.optionClicked(row: row, at: point) ?? false }
        outlineView.registerForDraggedTypes([.loonNode, .URL])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        outlineView.autoresizesOutlineColumn = false
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
    }

    // MARK: Customization

    func apply(_ settings: SpaceSettings, space: Space) {
        compact = settings.compactMode
        accent = NSColor(settings.accent)
        outlineView.accent = accent
        // Older/imported settings may exceed the look editor's range. Preserve the stored hue and strength,
        // but never let the ordinary tint obscure the material completely.
        var wash = settings.tint
        wash.alpha = min(wash.alpha, SpaceSettings.tintStrengthRange.upperBound)
        let recolor = tint != nil && tint != wash
        tint = wash
        // A new tint recolors the rows, favorites and extension controls already on screen, as an appearance change
        // does, without reloading them.
        if recolor { appearanceChanged() } else { applyChrome() }
    }

    /// Works out the chrome for the tint and the sidebar's current appearance, and gives it to the
    /// buttons, the address field and the space bar. Rows take it when they are made.
    private func applyChrome() {
        guard let tint else { return }
        chrome = SidebarChrome.make(tint: isPrivate ? Self.privateFill : tint, appearance: contentView.effectiveAppearance)
        // The glass child can be vibrant even when the window explicitly requests higher contrast.
        let appearance = (view.window?.appearance ?? view.window?.effectiveAppearance ?? view.effectiveAppearance).name
        let highContrast: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                                                  .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark]
        let options = accessibilityDisplayOptions()
        chrome.increaseContrast = options.increaseContrast || highContrast.contains(appearance)
        let solid = isPrivate || options.reduceTransparency || chrome.increaseContrast
        drawsSolidBackground = solid
        background.tint = solid ? chrome.background : (tint.alpha == 0 ? .clear : NSColor(tint))
        for button in [toggleButton, backButton, forwardButton, reloadButton, newTabButton, clearTabsButton] {
            button.contentTintColor = chrome.secondary
        }
        addressField.applyHintColor(chrome.fieldHint)
        // The suggestions' card is the address field's fill over the same tint, so the same color reads on it.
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
    }

    func reloadSpaceHeading() {
        guard let browser, let space = browser.state.spaces[browser.spaceID] else { return }
        spaceHeading.configure(space, color: chrome.secondary)
    }

    /// The chrome's colors are fixed for one appearance, so switching between Light and Dark works
    /// them out again and recolors the rows on screen in place. Nothing is reloaded: rows, selection,
    /// editing and hint heights stay as they are.
    @objc nonisolated private func accessibilityOptionsChanged() {
        Task { @MainActor [weak self] in self?.appearanceChanged() }
    }

    private func appearanceChanged() {
        guard tint != nil else { return }
        applyChrome()
        for row in 0..<outlineView.numberOfRows {
            (outlineView.rowView(atRow: row, makeIfNecessary: false) as? TabRowView)?.chrome = chrome
            switch outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) {
            case let cell as NewTabRowView:
                cell.chrome = chrome
            case let cell as NodeCellView:
                guard let id = cell.nodeID, let browser, let node = browser.state.nodes[id] else { continue }
                configure(cell, node: node, in: browser)
            default:
                break
            }
        }
        favoritesGrid.reload()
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
        case .kept: return .kept(browser.spaceID)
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

    /// The space's split as one row when every page of it is a tab or web app in the same list of the space (the
    /// same folder, the kept tree's top or the tabs). A page that is a favorite or sits in another list leaves each
    /// page its own row with a split badge.
    static func splitRow(_ state: BrowserState, space: SpaceID) -> SplitRow? {
        guard let split = state.splitViews[space] else { return nil }
        let nodes = split.members.compactMap { state.nodes[$0] }
        guard nodes.count == split.members.count, let first = nodes.first,
              first.container == .kept(space) || first.container == .temporary(space),
              nodes.allSatisfy({ $0.kind.isPage && $0.container == first.container && $0.parentID == first.parentID }),
              let lead = nodes.min(by: { $0.position < $1.position }) else { return nil }
        return SplitRow(lead: lead.id, members: split.members)
    }

    /// The node whose outline row shows `id`: the split row's for one of its pages, its own otherwise.
    func rowNode(of id: NodeID) -> NodeID {
        guard let splitRow, splitRow.members.contains(id) else { return id }
        return splitRow.lead
    }

    private static func place(of node: Node, in section: SidebarItem.Section) -> RowPlace {
        RowPlace(parent: node.parentID.map { .node($0) } ?? .section(section), position: node.position,
                 expanded: node.kind == .folder ? node.isExpanded : nil)
    }

    private func shownSections(for browser: BrowserWindowController) -> [Container: SidebarItem.Section] {
        [.kept(browser.spaceID): .kept, .temporary(browser.spaceID): .temporary]
    }

    /// The window's kept tree and temporary tabs, each under its section or folder in order, from one pass
    /// over the library, and each node's place. Sorts (position, id) pairs: sorting whole `Node` values copies
    /// every title and address, which at thousands of rows cost more than the outline's own work.
    private func makeStructure(_ state: BrowserState, for browser: BrowserWindowController)
        -> (structure: [SidebarItem.Kind: [SidebarItem]], places: [NodeID: RowPlace]) {
        let shown = shownSections(for: browser)
        var siblings: [SidebarItem.Kind: [(position: Int, id: NodeID)]] = [:]
        var places: [NodeID: RowPlace] = [:]
        let split = Self.splitRow(state, space: browser.spaceID)
        for node in state.nodes.values {
            guard let section = shown[node.container] else { continue }
            let place = Self.place(of: node, in: section)
            places[node.id] = place
            // A split's other pages are halves of its row.
            if let split, split.lead != node.id, split.members.contains(node.id) { continue }
            siblings[place.parent, default: []].append((node.position, node.id))
        }
        let structure = siblings.mapValues { $0.sorted { $0.position < $1.position }.map { item(.node($0.id)) } }
        return (structure, places)
    }

    func children(of item: SidebarItem?) -> [SidebarItem] {
        guard let kind = item?.kind else { return Self.outlineSections.map { self.item(.section($0)) } }
        return structure[kind] ?? []
    }

    /// Whether the space has kept items: the line between them and the tabs shows only then.
    var hasKeptItems: Bool { !(structure[.section(.kept)] ?? []).isEmpty }

    /// Rebuilds the outline from the store, keeping folder expansion from the model and selecting the window's
    /// node: now, a turn later while the outline reports an expansion, or once an inline rename ends.
    func reload() {
        guard isViewLoaded, browser != nil else { return }
        if let id = editing.renamingNode, browser?.state.nodes[id] == nil { send(.nodeRemoved(id)) }
        send(.reloadRequested)
    }

    private func rebuildOutline() {
        let sidebarReload = FlowTrace.begin("SidebarReload")
        defer { FlowTrace.end(sidebarReload) }
        guard isViewLoaded, let browser else { return }
        reloadCount += 1
        let wasSyncing = beginSyncing()
        defer { endSyncing(wasSyncing) }
        let state = browser.state
        (structure, places) = makeStructure(state, for: browser)
        splitRow = Self.splitRow(state, space: browser.spaceID)
        outlineView.rowSizeStyle = .custom
        outlineView.reloadData()
        // Each expand or collapse otherwise ends its own row update and lays out the visible rows again: with
        // hundreds of open folders that was half of a reload. One update lays them out once. The outline keeps
        // an item's expansion across reloadData, so folders already as the model has them are left alone.
        // Inside an update an expansion slides its rows in; a reload shows the rows where they are, at once.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        outlineView.beginUpdates()
        for section in Self.outlineSections where !outlineView.isItemExpanded(item(.section(section))) {
            outlineView.expandItem(item(.section(section)))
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
        expand(item(.section(.kept)))
        outlineView.endUpdates()
        NSAnimationContext.endGrouping()
        favoritesGrid.reload()
        selectCurrentRow()
        spaceBar.reload()
        reloadSpaceHeading()
        refreshClear()
    }

    /// Restates only these nodes' rows and tiles and moves the row selection; for changes that do not
    /// alter which rows exist or their order. Falls back to `reload()` whenever a full reload would be deferred.
    func updateRows(_ ids: [NodeID]) {
        guard isViewLoaded, let browser else { return }
        // A change that skipped its redraw may have moved rows, so this restates rows only while the outline
        // and the tiles still match the store.
        if editing.reload != .idle || !showsCurrentStructure(browser.state, for: browser) {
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

    /// Whether the outline has the store's rows in its order with its folders open or closed, and the
    /// tiles are the store's favorites in order.
    private func showsCurrentStructure(_ state: BrowserState, for browser: BrowserWindowController) -> Bool {
        let shown = shownSections(for: browser)
        let favoritesContainer = Container.favorites(browser.profileID)
        var rows = 0
        var favorites: [(position: Int, id: NodeID)] = []
        for node in state.nodes.values {
            if node.container == favoritesContainer {
                if node.parentID == nil, node.kind != .folder { favorites.append((node.position, node.id)) }
                continue
            }
            guard let section = shown[node.container] else { continue }
            guard places[node.id] == Self.place(of: node, in: section) else { return false }
            rows += 1
        }
        guard rows == places.count, Self.splitRow(state, space: browser.spaceID) == splitRow else { return false }
        guard favoritesGrid.tiles.map(\.nodeID) == favorites.sorted(by: { $0.position < $1.position }).map(\.id) else { return false }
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
                       icons: browser.context.favoriteIcons, name: name, awaitingName: awaiting)
    }

    /// The short name of a node's row from this profile's names, nil while it is worked out or when the row shows
    /// a folder's or a name you set.
    private func shortName(of node: Node, tab: BrowserTab?, in browser: BrowserWindowController)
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
    private func splitMember(chosenIn split: SplitRow, at point: NSPoint?) -> NodeID {
        if let point, let member = splitMember(at: point) { return member }
        if let selected = browser?.selectedNodeID, split.members.contains(selected) { return selected }
        return split.members[0]
    }

    /// A favorite just contributed new art. Only visible outline rows from the same origin
    /// also need repainting; reading a row never starts a site request.
    func favoriteIconArrived(origin: String) {
        favoritesGrid.reload()
        guard let browser else { return }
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

    /// Selects the shown page's row, and every chosen row with it, and scrolls the shown one into view.
    func selectCurrentRow() {
        guard let browser else { return }
        let wasSyncing = beginSyncing()
        defer { endSyncing(wasSyncing) }
        pruneChosenRows()
        let row = browser.selectedNodeID.map(row(of:)) ?? -1
        var rows = IndexSet(chosenRows.map { outlineView.row(forItem: item(.node($0))) }.filter { $0 >= 0 })
        if row >= 0 { rows.insert(row) }
        if rows.isEmpty {
            outlineView.deselectAll(nil)
        } else {
            if outlineView.selectedRowIndexes != rows { outlineView.selectRowIndexes(rows, byExtendingSelection: false) }
            if row >= 0 { reveal(row: row) }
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

    /// What every row the outline has a view for shows, top to bottom, for tests.
    /// The split row gives one state for each half, selected for the half whose page has the keyboard.
    func rowStates() -> [SidebarRowState] {
        (0..<outlineView.numberOfRows).flatMap { row -> [SidebarRowState] in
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

    /// The outline row of a node, or -1 when it is not visible (for example in a collapsed folder).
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
        browser?.sitePanel?.refresh()
    }

    /// A short message under the address field: an error, why a drop is not possible, or where moved
    /// items went.
    func showNotice(_ text: String, style: NoticeView.Style = .error, duration: TimeInterval? = 6,
                    action: NoticeView.Action? = nil) {
        noticeView.show(text, style: style, duration: duration, action: action)
    }

    // MARK: Inline rename

    /// Starts editing a folder's name or a tab's title in its row.
    func beginRename(_ id: NodeID) {
        // Another rename in progress ends first, as a click elsewhere ends it, so its draft goes to its own node.
        if let current = renamingNodeID, current != id { view.window?.makeFirstResponder(outlineView) }
        guard let cell = nodeCell(of: id), let node = browser?.state.nodes[id] else { return }
        send(.renameBegan(id, title: node.displayTitle))
        cell.beginEditing(text: node.displayTitle, delegate: self, edge: addressField.focusColor)
        view.window?.makeFirstResponder(cell.titleLabel)
        (cell.titleLabel.currentEditor() as? NSTextView)?.drawsBackground = false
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

    // Both the outline scroll view and favorites feed this one gesture. No window event monitor:
    // the chip strip, page history, settings controls and split divider keep their own input.
    private var swipeDistance: CGFloat = 0, verticalDistance: CGFloat = 0
    private enum Swipe { case idle, tracking, horizontal, consumed }
    private var swipe = Swipe.idle

    func handleSpaceSwipe(_ event: NSEvent) -> Bool {
        guard event.momentumPhase.isEmpty else { return swipe == .consumed }
        if event.phase == .began { swipe = .tracking; swipeDistance = 0; verticalDistance = 0 }
        guard event.hasPreciseScrollingDeltas, !favoritesGrid.isDragging,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            swipe = .idle; return false
        }
        if event.phase == .cancelled { swipe = .idle; return false }
        if event.phase == .ended {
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
            swipe = .horizontal
        }
        if abs(swipeDistance) >= 56 {
            swipe = .consumed
            browser?.selectSpace(offset: swipeDistance < 0 ? 1 : -1)
        }
        return true
    }

    // MARK: Drags

    /// A drag of this sidebar's rows or tiles began: the favorites offer a place to drop one even when empty.
    func sidebarDragDidBegin() { favoritesGrid.isDragging = true }

    /// A drag that began here ended: every window's sidebar hears it, so none keeps a hint (D13).
    func sidebarDragDidEnd() {
        guard let application = browser?.application else { return dragEnded() }
        application.sidebarDragDidEnd()
    }

    /// The drag session is over, wherever it began.
    func dragEnded() {
        favoritesGrid.isDragging = false
        send(.dragEnded)
    }

    /// Why a drop here would or would not work, while the drag hovers; nil clears it.
    func showDropHint(_ text: String?, style: NoticeView.Style = .info) {
        hintStyle = style
        send(.dropValidated(hint: text))
    }

    /// The person moved the divider: its width is saved to this space after a pause, or before another
    /// space shows (D08).
    func widthDragged(_ width: Double, in space: SpaceID) { send(.widthDragged(space, width)) }

    /// A space is about to show in this window: a pending width is saved to its own space and, when the space
    /// changes, a rename in progress ends as a click elsewhere ends it (its rows are about to go).
    func spaceWillChange(changing: Bool) {
        if changing, renamingNodeID != nil { view.window?.makeFirstResponder(outlineView) }
        // So does a space's name being typed, before another space shows (`SpaceHeadingView.renamingSpaceID`).
        if changing { spaceHeading.endRename() }
        send(.spaceWillChange)
    }

    /// Saves a pending width now instead of after its pause, for tests.
    func fireWidthTimer() { send(.widthTimerFired) }

    /// The window is closing: a width dragged moments ago is saved now, to its own space, and no timer is left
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
        case .saveWidth(let space, let width):
            widthTimer?.invalidate()
            widthTimer = nil
            browser?.saveSidebarWidth(width, for: space)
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

    /// Return in the address field: a completed visited site opens its home page; anything else opens or
    /// searches what the field reads. A completion whose site was forgotten meanwhile gives way to what was
    /// typed first, so its generated text is never opened as an address.
    @objc func addressCommitted() {
        addressField.revalidateSiteCompletion()
        if let site = addressField.completedSite {
            browser?.navigate(to: site.homeURL, typed: true)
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
        guard let browser, let id = (sender.superview as? NodeCellView)?.nodeID else { return }
        browser.closeNode(id)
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

    // MARK: Choosing several rows

    /// Whether a row can be chosen: a tab, an app or an easel of this window's space whose row the outline shows.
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
        let from = outlineView.row(forItem: item(.node(anchor))), to = outlineView.row(forItem: item(.node(id)))
        let step = from <= to ? 1 : -1
        let rows = stride(from: from, through: to, by: step).compactMap { row -> NodeID? in
            guard let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID, isChoosable(id) else { return nil }
            return id
        }
        rangeAnchor = anchor
        setChosenRows(rows)
    }

    /// The keyboard chose several rows (⇧-arrows, Select All): they are the chosen rows, and the page of the row it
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
        guard !chosenRows.isEmpty else { return }
        chosenRows = []
        selectCurrentRow()
        announceChosen(0)
    }

    /// Drops chosen rows that are gone or hidden in a closed folder, and every chosen row once the shown page's row
    /// is not among them: another window, the keyboard or a command showed a page of its own.
    private func pruneChosenRows() {
        guard !chosenRows.isEmpty else { return }
        let rows = chosenRows.filter(isChoosable)
        let shown = browser?.selectedNodeID.map(rowNode(of:))
        let kept = rows.count > 1 && shown.map(rows.contains) == true ? rows : []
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
            cell.showsLine = hasKeptItems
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
            let cell = (outlineView.makeView(withIdentifier: NodeCellView.reuseID, owner: nil) as? NodeCellView) ?? {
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
        let row = TabRowView()
        row.accent = accent
        row.chrome = chrome
        row.plateCorner = Theme.sidebarCorner
        row.plateHeight = Theme.rowPlateHeight
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let item = item as? SidebarItem else { return Theme.rowHeight }
        let row = compact ? Theme.compactRowHeight : Theme.rowHeight
        switch item.kind {
        case .section(.kept): return 10
        case .section: return row + (hasKeptItems ? NewTabRowView.lineHeight : 0)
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
    /// rows that hold a tab, an app or an easel, as a click does.
    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.filteredIndexSet { row in
            guard let id = (outlineView.item(atRow: row) as? SidebarItem)?.nodeID else { return false }
            return isChoosable(id)
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing, let browser else { return }
        if outlineView.selectedRowIndexes.count > 1 { return choose(rowsSelectedByAppKit: outlineView.selectedRowIndexes) }
        // A click without a modifier, or an arrow key, goes back to one row: the one AppKit selected.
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

    /// The core location for a proposed outline drop, retargeting drops onto a tab to just above it.
    func dropLocation(item: Any?, childIndex: Int, retarget: Bool) -> Location? {
        guard let item = item as? SidebarItem, let browser else { return nil }
        let state = browser.state
        // The outline's rows leave out the split row's other pages, so a place among its rows is the place of the
        // node in the row at that index, or the end.
        func position(_ childIndex: Int, of parent: SidebarItem, count: Int) -> Int? {
            guard childIndex >= 0 else { return nil }
            let rows = children(of: parent)
            guard childIndex < rows.count, let id = rows[childIndex].nodeID, let node = state.nodes[id] else { return count }
            return min(node.position, count)
        }
        switch item.kind {
        case .section(let section):
            guard let container = container(for: section) else { return nil }
            let count = state.children(of: container).count
            if count == 0, retarget, childIndex > 0 { outlineView.setDropItem(item, dropChildIndex: 0) }
            return Location(container, index: position(childIndex, of: item, count: count))
        case .node(let id):
            guard let node = state.nodes[id] else { return nil }
            if node.kind == .folder {
                let count = state.children(ofFolder: id).count
                return Location(node.container, parent: id, index: position(childIndex, of: item, count: count))
            }
            // Dropping on a tab places the dragged items just above it.
            let parentItem: SidebarItem = node.parentID.map { self.item(.node($0)) } ?? self.item(.section(section(of: node.container)))
            if retarget, let index = children(of: parentItem).firstIndex(of: self.item(.node(rowNode(of: id)))) {
                outlineView.setDropItem(parentItem, dropChildIndex: index)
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
        guard let browser, let location = dropLocation(item: item, childIndex: index, retarget: true),
              takesDrop(at: location) else {
            return []
        }
        let ids = Self.draggedNodeIDs(info.draggingPasteboard)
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
        guard let browser, let location = dropLocation(item: item, childIndex: index, retarget: false),
              takesDrop(at: location) else { return false }
        let ids = Self.draggedNodeIDs(info.draggingPasteboard)
        if ids.isEmpty {
            guard let url = Self.draggedURL(info.draggingPasteboard) else { return false }
            return browser.openDroppedURL(url, at: location)
        }
        let fromOtherWindow = (info.draggingSource as? NSView)?.window !== outlineView.window
        return browser.moveNodes(ids, to: location, takeSelection: fromOtherWindow)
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
        switch item.kind {
        case .node(let id) where chosenRows.contains(id):
            // A chosen row's menu acts on every chosen row.
            browser.contextMenuItems(forChosen: chosenNodes).forEach(menu.addItem)
        case .node(let id):
            // The split row's menu is the menu of the half under the pointer.
            let target = splitRow.flatMap { $0.lead == id ? splitMember(chosenIn: $0, at: outlineView.clickedPoint) : nil } ?? id
            browser.contextMenuItems(for: target).forEach(menu.addItem)
        case .section(let section): browser.contextMenuItems(for: section).forEach(menu.addItem)
        }
    }
}

// MARK: - Inline rename

extension SidebarViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard let id = renamingNodeID, let field = notification.object as? NSTextField,
              (field.superview as? NodeCellView)?.nodeID == id else { return }
        send(.draftChanged(field.stringValue))
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Only the editor of the node being renamed ends its rename.
        guard let field = notification.object as? NSTextField, let id = renamingNodeID,
              (field.superview as? NodeCellView)?.nodeID == id else { return }
        let cancelled = cancellingRename || (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
        cancellingRename = false
        if !cancelled { send(.draftChanged(field.stringValue)) }
        (field.superview as? NodeCellView)?.endEditing()
        send(.renameEnded(commit: !cancelled))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renamingNodeID != nil, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if let field = control as? NSTextField, let id = renamingNodeID, let node = browser?.state.nodes[id] {
            field.stringValue = node.displayTitle
        }
        // Escape: the rename ends without saving, and the row shows the title it has.
        cancellingRename = true
        view.window?.makeFirstResponder(outlineView)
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
    /// The badge image's description, nil while the badge is hidden.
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
    /// Calls of `reloadData`, for tests.
    private(set) var reloadDataCount = 0

    override func reloadData() {
        reloadDataCount += 1
        super.reloadData()
    }

    var accent = NSColor.controlAccentColor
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
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
        if modifiers == .command || modifiers == .shift, let mouseDownPoint, onModifierClick?(mouseDownPoint, modifiers) == true { return }
        if modifiers == .option, let mouseDownPoint, onOptionClick?(row(at: mouseDownPoint), mouseDownPoint) == true { return }
        super.mouseDown(with: event)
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

/// The sidebar list's scroll view. Its scroller always overlays the rows, so a legacy scroller never takes
/// width from them. AppKit applies the scroller preference through `scrollerStyle`, so the override covers
/// the first style and every later change.
@MainActor
final class OverlayScrollView: NSScrollView {
    weak var sidebar: SidebarViewController?
    override func scrollWheel(with event: NSEvent) {
        if sidebar?.handleSpaceSwipe(event) != true { super.scrollWheel(with: event) }
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}

/// The sidebar's root view. It reports changes of its effective appearance (Light or Dark, from the
/// window or from the system), which the sidebar's chrome colors have to follow.
@MainActor
final class SidebarRootView: NSView {
    var onAppearanceChange: (() -> Void)?
    var onLayoutWidth: ((CGFloat) -> Void)?

    override func layout() {
        super.layout()
        onLayoutWidth?(bounds.width)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
