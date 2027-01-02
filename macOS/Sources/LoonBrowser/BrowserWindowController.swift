// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import LoonRuntime
import WebKit

/// One browser window. It shows one space at a time: the profile's favorites and kept
/// tree and the space's temporary tabs, all read from the store. Which space it shows and which
/// node it has selected are this window's own runtime state; everything durable goes through commands.
@MainActor
public final class BrowserWindowController: NSWindowController {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    /// A private window's browser exists only for this window, and its parent lets go of it when the window closes,
    /// while AppKit can still call this controller; holding it keeps `application` valid as long as the controller.
    private let privateApplication: BrowserApplication?
    /// The space this window shows.
    public private(set) var spaceID: SpaceID
    /// The tab, web app or easel this window shows, if any.
    public private(set) var selectedNodeID: NodeID? {
        // What this window last showed in each space, so coming back shows it again (D10b). A web app that
        // opens in its own window is never shown here, so it is never remembered.
        didSet {
            if let selectedNodeID { lastShown[spaceID] = selectedNodeID }
            if selectedNodeID != oldValue {
                // A Peek belongs to the page shown under it.
                linkPeek?.selectionDidChange()
                application.screenDidChange()
            }
            application.windowsDidChange()
        }
    }
    /// The node this window last showed in each space it showed.
    private var lastShown: [SpaceID: NodeID] = [:]
    /// The profile the window showed last, so a deleted space falls back within it.
    private var lastProfileID: ProfileID

    let splitController = LoonSplitViewController()
    let sidebar = SidebarViewController()
    let spaceMotion = SpaceSwitchMotion()
    /// The page area's left side: the page shown alone, or the left page of a split view.
    let content = ContentViewController()
    /// The page area: `content` alone, or both sides of the split view shown.
    private(set) var pageArea: PageAreaController!
    private(set) var sidebarItem: NSSplitViewItem!
    private(set) var pageAreaItem: NSSplitViewItem!
    /// The split view this window shows now: its space's split, while one of its pages is selected.
    var shownSplit: SplitView? {
        didSet { if shownSplit?.members != oldValue?.members { application.screenDidChange() } }
    }
    /// The shares the person dragged the dividers to, and the space whose split they belong to, until saved.
    var pendingSplitShare: (space: SpaceID, members: [NodeID], widths: [Double], topShare: Double)?
    var splitSaveTimer: Timer?
    /// Answers a page's file chooser instead of the open panel, which a hidden window cannot show (tests).
    var openPanelOverride: ((OpenPanelOptions) -> [URL]?)?
    /// The empty pane Open in Split View shows until a page is chosen for it. It lives only in this window and
    /// is never saved.
    var pendingPane: PendingPane?
    /// The frame autosave name, set aside while the window is sized for an empty pane (`holdFrameAutosave`).
    var heldFrameAutosaveName: String?
    /// Set from the start of a zoom or a full-screen change until the window settles: the frames on the way are
    /// AppKit's, neither the person's nor the empty pane's.
    var nativeTransition: NativeTransition?
    /// An empty pane that went while the window was zoomed or full screen: its growth is taken back once the window
    /// is at its windowed frame again (`takeBackGrowth`).
    var growthAwaitingWindowedFrame: PendingPane?
    /// The windowed frame the window had when it zoomed or went full screen, until it is windowed again. Coming back,
    /// AppKit may return it grown to the window's minimum size, which a waiting pane raised; that growth is the pane's.
    var lastWindowedFrame: NSRect?
    /// Whether the last zoom or full-screen change ended with the window zoomed (`isZoomedOrFullScreen`).
    var zoomedByTransition = false
    /// Set while a remembered split cannot fit this window, which then shows the focused page alone.
    var isSplitTooNarrow = false
    /// Set while the page area is being laid out, so widening the window from inside that pass does not
    /// start another one.
    var isShowingPages = false
    /// Notices clicks into either side of a split view before the page handles them.
    private var mouseDownMonitor: Any?
    /// The extension-visible windows, one per profile whose pages this window hosts.
    private(set) var extensionWindows: [ProfileID: ExtensionWindow] = [:]
    /// The open customization panel, if any.
    var customization: SpaceCustomizationController?
    /// The Boost whose panel Settings > Boosts > Edit asked for, until the tab it opened has a page to show it over.
    var awaitedBoost: (tab: NodeID, boost: UUID)?
    /// The site panel the address field's site button opened, while it is open (or, in hidden runs, until another opens).
    var sitePanel: SitePanelController?
    /// The open "New Web App" sheet, if any.
    var webAppSheet: WebAppSheetController?
    /// History > Clear Browsing Data…'s sheet, from when it opens until its clearing finishes.
    var clearBrowsingDataPrompt: ClearBrowsingDataPrompt?
    /// The canvas that shows the selected easel, kept while this window shows easels.
    var easel: EaselViewController?
    /// The window's command bar, created when first opened.
    var commandBar: CommandBarController?
    /// The library as the launcher and the address field search it, held from the first read while either is open
    /// until both have closed, with what it was read for.
    private var heldSearchList: (list: SearchList, revision: Int, profile: ProfileID, space: SpaceID)?
    /// Times the library was read into a search list, for tests.
    private(set) var searchListsRead = 0
    var holdsSearchList: Bool { heldSearchList != nil }
    /// The window's Library, created when first opened (`library`).
    var shelf: ShelfController?
    /// The recent files that rise from the strip while the pointer rests on its File Library button.
    var recentFiles: RecentFilesController?
    /// Downloads, captures and screenshots that arrived while the File Library was closed; its button shows a dot for them.
    var unseenDownloads: Set<UUID> = []
    /// New screenshots and downloads whose pictures are over the File Library button or on their way into it, oldest first.
    var hoveringFiles: [FileHover] = []
    /// How many times the window redrew from the store, for tests and benchmarks.
    private(set) var syncCount = 0
    /// The space the window last drew, at the store's revision of it then.
    private var drawn: (space: SpaceID, revision: Int)?
    /// Whether the library holds something else than the window shows. The launcher, the address suggestions and the
    /// File Library list more than the window's space, so with one of them open every commit counts.
    var isOutOfDate: Bool {
        drawn?.space != spaceID || drawn?.revision != application.store.revision(ofSpace: spaceID)
            || isSearching || shelf?.isOpen == true
    }
    /// Follows the sidebar hiding and showing (menu, ⌘S, ⌘L): the hidden sidebar's edge listens for the pointer,
    /// the window buttons hide with it, and docking puts a peek away.
    private var sidebarCollapse: NSKeyValueObservation?
    /// What `afterFullScreen` runs once the page is back in this window.
    private var waitingForFullScreen: ((BrowserWindowController) -> Void)?
    /// Where a Chromium page in full screen fills this window.
    private(set) lazy var fullScreenCover: FullScreenCover = {
        let cover = FullScreenCover(window: window!)
        cover.onChange = { [weak self] in self?.peek.followFullScreenPage() }
        return cover
    }()
    /// The hidden sidebar's peek over the page.
    private(set) lazy var peek = SidebarPeek(browser: self)
    /// The docked sidebar's slide in and out.
    private(set) lazy var sidebarSlide = SidebarSlide(browser: self)
    /// ⌃⇥'s switch to a recent tab, and the pictures of this window's pages its cards show.
    private(set) lazy var recentTabs = RecentTabsSwitcher(browser: self)
    let fullScreenBar = FullScreenBarView()
    /// The linked page shown over the page area, made when a link first opens in a Peek.
    private(set) var linkPeek: LinkPeek?
    /// Whether this window offered its launcher for the empty page it shows now. Cleared when it shows a tab,
    /// so the launcher is offered once each time the window becomes empty and not again after Escape.
    private(set) var offeredLauncherWhileEmpty = false
    /// Whether this window dropped, renamed or kept something since it last closed a tab.
    var changedSinceClose = false
    /// Whether a look at the window's emptiness is waiting for the next turn of the main queue.
    private var isEmptinessCheckScheduled = false
    /// Set once the window has closed. Work put off to a later turn checks it before anything else: the
    /// browser the window belonged to may be gone by then.
    private(set) var hasClosed = false

    init(application: BrowserApplication, spaceID: SpaceID) {
        self.application = application
        privateApplication = application.isPrivate ? application : nil
        self.spaceID = spaceID
        self.lastProfileID = application.state.spaces[spaceID]?.profileID ?? application.state.selectedProfile.id
        let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumWindowSize
        window.title = "Loon"
        super.init(window: window)
        window.recentTabs = recentTabs

        sidebar.browser = self
        configurePane(content)
        // The window's extension toolbar acts on the page with the keyboard.
        content.extensionActionsTab = { [weak self] in self?.selectedTab }
        // An extension's popup hangs from the address field while the site controls, which hold its button, are closed.
        content.extensionActions.fallbackAnchor = { [weak self] in self?.sidebar.addressField }
        pageArea = PageAreaController(leading: content)
        pageArea.makePane = { [weak self] in
            let pane = ContentViewController()
            pane.extensionActionsTab = { nil }
            self?.configurePane(pane)
            if let self { pane.apply(self.space.settings) }
            return pane
        }
        pageArea.onUserResize = { [weak self] widths, top in self?.splitWasResized(widths: widths, topShare: top) }
        pageArea.answerDrop = { [weak self] items, index in self?.splitDropAnswer(items, at: index) ?? .unchanged }
        pageArea.makeDrop = { [weak self] items, index in
            guard let self, dropOnPage(items, at: index) else { return false }
            noteChangeWithoutUndo()
            return true
        }
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = SidebarViewController.minimumWidth
        sidebarItem.maximumThickness = CGFloat(SidebarWidth.maximum)
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        let contentItem = NSSplitViewItem(viewController: pageArea)
        contentItem.allowsFullHeightLayout = true
        contentItem.titlebarSeparatorStyle = .none
        pageAreaItem = contentItem
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(contentItem)
        splitController.splitView.autosaveName = nil
        splitController.onUserResize = { [weak self] in self?.sidebarWasResized() }
        splitController.onToggleSidebar = { [weak self] in
            guard let self else { return }
            let libraryHadKeyboard = sidebar.library?.hasKeyboard == true
            closeLibrary()
            if libraryHadKeyboard { focusShownPage() }
            if fullScreenPage == nil { sidebarSlide.toggle() } else { afterFullScreen { $0.sidebarSlide.open() } }
        }
        // The launcher is centered in the page area, so it follows the divider as it moves.
        splitController.onResize = { [weak self] in self?.commandBar?.updatePlacement() }
        pageArea.onPaneLayout = { [weak self] in self?.commandBar?.updatePlacement() }
        fullScreenBar.onMove = { [weak self] bar in
            guard let self, let window = self.window, bar !== window else { return }
            // macOS also rests the bar over the window's top unseen, as on the way back from another desktop.
            let isSeen = bar.occlusionState.contains(.visible)
            sidebar.setFullScreen(true, covered: isSeen ? max(0, window.frame.maxY - bar.frame.minY) : 0)
        }
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1280, height: 820))
        peek.install()
        updateSidebarLimits()
        sidebarCollapse = sidebarItem.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pageArea.setSidebarHidden(self.sidebarItem.isCollapsed)
                self.peek.sidebarVisibilityChanged()
                self.updateSidebarCollapsing()
                self.commandBar?.updatePlacement()
                if self.sidebarItem.isCollapsed {
                    self.recentFiles?.hide()
                    // The docked Library hides with its column, however that came to hide; one in the peek stays.
                    if !self.peek.isShown { self.closeLibrary() }
                }
                // Showing the sidebar takes width from a split; hiding it gives width back.
                if self.state.splitViews[self.spaceID] != nil || self.pendingPane != nil { self.showPages() }
            }
        }
        // Set after the content and its size: each of their resizes would lay out the divider of a sidebar with no rows
        // yet, about a quarter of a new window's time. The first draw places the divider once.
        window.delegate = self
        window.center()
        syncWithState()
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // NSEvent is not Sendable, so only the answer crosses out of the main actor.
            let taken = MainActor.assumeIsolated { self.map { $0.passMouseDown(event) == nil } ?? false }
            return taken ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(textDidChange(_:)), name: NSText.didChangeNotification, object: nil)
    }

    /// Text can change with no key to see, as by dictation or Edit › Paste, and ⌘Z then undoes that.
    @objc private func textDidChange(_ notification: Notification) {
        guard let window = window as? BrowserWindow, (notification.object as? NSText)?.window === window else { return }
        window.sidebarPressedLast = false
    }

    /// What the window's mouse-down monitor hands on to AppKit: the event, or nil for a click it took.
    func passMouseDown(_ event: NSEvent) -> NSEvent? {
        (window as? BrowserWindow)?.sidebarPressedLast = sidebar.isPressOutsideText(event)
        return noteMouseDown(event) ? nil : event
    }

    /// Wires one side of the page area to this window.
    private func configurePane(_ pane: ContentViewController) {
        pane.presenter = self
        pane.onReopen = { [weak self] in
            guard let self, let id = self.selectedNodeID else { return }
            self.select(node: id)
        }
        pane.onExtensionActionsReload = { [weak self] in self?.sitePanel?.extensionsDidReload() }
        pane.onFocusRequest = { [weak self] pane in self?.focus(pane) }
        pane.onPageWillLeave = { [weak self] tab in
            // A page being released gets no picture: it would be thrown away, and taking it keeps the page alive,
            // and playing, until it is done.
            guard let self, tab.host === self, self.application.liveTabs[tab.nodeID] === tab else { return }
            self.recentTabs.pictures.capture(tab, in: self.window)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The smallest a browser window's content may be with one page on screen.
    static let minimumWindowSize = NSSize(width: 720 + PageAreaController.sidebarGap + PageAreaController.islandInset,
                                          height: 420 + 2 * PageAreaController.islandInset)

    // MARK: Reading the store

    var state: BrowserState { application.state }
    /// The shown space. If a command just deleted it, the window falls back to another space
    /// of the same profile (or the selected space) right away.
    public var space: Space {
        if let space = state.spaces[spaceID] { return space }
        spaceMotion.cancel()
        spaceID = state.profiles[lastProfileID]?.lastSelectedSpaceID ?? state.selectedSpaceID
        selectedNodeID = nil
        return state.spaces[spaceID]!
    }
    public var profileID: ProfileID { space.profileID }
    public var context: BrowserContext { application.requireContext(for: profileID) }
    /// What the launcher and the address field's suggestions mark the chosen row with: the color chosen in
    /// Settings > Appearance, or the space's accent.
    var highlightColor: NSColor { application.launcherHighlight.map { NSColor($0) } ?? sidebar.accent }

    func hidesEasel(_ node: Node) -> Bool { node.kind == .easel && !application.showsEasels }

    /// The library as the launcher and the address field search it. Read again only when the library changed, or
    /// the window shows another space, since the last read; one typed letter after another searches the same list.
    var searchList: SearchList {
        let revision = application.store.stateRevision, profile = profileID
        if let held = heldSearchList, held.revision == revision, held.profile == profile, held.space == spaceID { return held.list }
        let list = CommandBarSearch.list(in: state, profile: profile, currentSpace: spaceID)
        searchListsRead += 1
        // A read for anything else, such as a test asking which commands the launcher offers, is not held.
        if isSearching { heldSearchList = (list, revision, profile, spaceID) } else { heldSearchList = nil }
        return list
    }

    private var isSearching: Bool { commandBar?.isOpen == true || sidebar.suggestions.isActive }

    /// Lets the search list go once neither the launcher nor the address field's suggestions are open.
    func dropSearchListIfUnused() {
        if !isSearching { heldSearchList = nil }
    }

    func isVisible(_ node: Node) -> Bool {
        !hidesEasel(node) && state.isVisible(node, in: space)
    }

    /// Tabs and apps in sidebar order: favorites, the kept tree (inside expanded folders), then
    /// temporary tabs. Keyboard tab commands walk this order. The kept tree is read in one pass over
    /// the library, not once per folder.
    public var leafOrder: [NodeID] { leaves(withHiddenEasels: false) }

    private func leaves(withHiddenEasels: Bool) -> [NodeID] {
        [.favorites(profileID), .kept(profileID), .temporary(spaceID)].flatMap { leaves(in: $0, withHiddenEasels: withHiddenEasels) }
    }

    private func leaves(in container: Container, withHiddenEasels: Bool) -> [NodeID] {
        let state = self.state
        guard case .kept = container else { return state.children(of: container).map(\.id) }
        var result: [NodeID] = []
        // Only the open folders' children are read, from the library's index of them.
        func children(_ parent: NodeID?) -> [(position: Int, id: NodeID)] {
            state.childIDs(of: container, parent: parent).compactMap { id in
                // What another space's folder holds goes with it: the walk never reaches it.
                guard let node = state.nodes[id], state.folderSpaces[id].map({ $0 == spaceID }) ?? true else { return nil }
                return (SidebarViewController.rowPosition(of: node, in: state), id)
            }
        }
        func walk(_ parent: NodeID?) {
            for node in SidebarViewController.inOrder(children(parent)).compactMap({ state.nodes[$0] }) {
                if node.kind == .folder {
                    if node.isExpanded { walk(node.id) }
                } else if withHiddenEasels || !hidesEasel(node) {
                    result.append(node.id)
                }
            }
        }
        walk(nil)
        return result
    }

    /// If an older build left a canvas selected, prefer the next visible tab, then the one above it.
    private func rowStandingIn(for id: NodeID) -> NodeID? {
        guard let node = state.nodes[id], hidesEasel(node) else { return id }
        let order = leaves(withHiddenEasels: true)
        guard let index = order.firstIndex(of: id) else { return nil }
        func hasRow(_ id: NodeID) -> Bool { state.nodes[id]?.kind.isPage == true }
        return order[index...].first(where: hasRow) ?? order[..<index].last(where: hasRow)
    }

    /// `leafOrder` without easels: the order ⌘1 to ⌘9 and next and previous tab walk, which name tabs.
    var tabOrder: [NodeID] { leafOrder.filter { state.nodes[$0]?.kind != .easel } }

    /// Whether `leafOrder` (`tabOrder` with `tabsOnly`) holds at least `count` items, without building it: the
    /// empty-page placeholder and menu validation ask this on every redraw and key press, and building the order
    /// sorts the whole kept tree. Stops as soon as it has counted enough.
    func hasLeaves(atLeast count: Int, tabsOnly: Bool = false) -> Bool {
        guard count > 0 else { return true }
        let state = self.state
        let favorites = Container.favorites(profileID), kept = Container.kept(profileID), temporary = Container.temporary(spaceID)
        var found = 0
        for node in state.nodes.values {
            switch node.container {
            case favorites, temporary:
                guard node.parentID == nil else { continue }
            case kept:
                guard node.kind != .folder else { continue }
                // A kept tab counts only when every folder above it is open.
                var parent = node.parentID
                var shown = true
                while let id = parent, shown {
                    guard let folder = state.nodes[id] else { shown = false; break }
                    shown = folder.isExpanded && state.folderSpaces[id].map { $0 == spaceID } ?? true
                    parent = folder.parentID
                }
                guard shown else { continue }
            default:
                continue
            }
            if hidesEasel(node) || (tabsOnly && node.kind == .easel) { continue }
            found += 1
            if found >= count { return true }
        }
        return false
    }

    /// The live pages this window shows rows for, in sidebar order.
    public var tabs: [BrowserTab] {
        leafOrder.compactMap { application.liveTabs[$0] }.filter { $0.host === self }
    }

    public var selectedTab: BrowserTab? {
        selectedNodeID.flatMap { application.liveTabs[$0] }.flatMap { $0.host === self ? $0 : nil }
    }

    /// Redraws from the store: falls back to another space if this one was deleted, drops a
    /// selection that left the space, and applies the space's customization.
    func syncWithState() {
        let windowSync = FlowTrace.begin("WindowSync")
        defer { FlowTrace.end(windowSync) }
        syncCount += 1
        lastProfileID = profileID
        // Noted before drawing, so a commit made while the window draws asks for another redraw.
        drawn = (spaceID, application.store.revision(ofSpace: spaceID))
        if let selected = selectedNodeID {
            let stillHere = state.nodes[selected].map(isVisible) ?? false
            let hostedElsewhere = application.liveTabs[selected].map { $0.host !== self } ?? false
            if !stillHere || hostedElsewhere {
                selectedNodeID = nil
                // A page of the split on screen that left the space (moved to another space or window, or
                // closed) hands the keyboard to the page taking its place, as closing it does.
                if !stillHere, let survivor = shownSplit?.successor(of: selected), let node = state.nodes[survivor], isVisible(node),
                   application.liveTabs[survivor]?.host === self {
                    selectedNodeID = survivor
                    application.perform([.activate(survivor)], in: self, refresh: false)
                }
            }
        }
        applyTheme()
        sidebar.updateFooter()
        customization?.reload()
        sidebar.reload()
        shelf?.reload()
        recentFiles?.reload()
        updateTray()
        showPages()
        sidebar.refreshNavigation()
        window?.title = selectedTab?.displayTitle ?? selectedEaselID.flatMap { state.nodes[$0]?.displayTitle } ?? space.name
        commandBar?.reload()
        sidebar.suggestions.reload()
    }

    // MARK: An empty window

    /// Called whenever the page area was shown again. A window that shows a tab forgets it offered the
    /// launcher; one that shows none looks again on the next turn of the main queue, once the command that
    /// emptied it has finished (closing a tab selects its neighbour only after the tab is gone, and a space
    /// switch or a new window restores its selection after a first redraw with none).
    func shownPagesDidChange() {
        guard selectedTab == nil, selectedEaselID == nil else {
            offeredLauncherWhileEmpty = false
            return
        }
        guard !offeredLauncherWhileEmpty, !isEmptinessCheckScheduled else { return }
        isEmptinessCheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasClosed else { return }
            self.isEmptinessCheckScheduled = false
            self.offerLauncherIfEmpty()
        }
    }

    /// A window with no tab to show (a new window with none, or one whose last tab was closed, archived or
    /// moved away) opens the launcher for a new tab, with the keyboard, exactly as ⌘T would. Once: after
    /// Escape the empty page stays until the window has shown a tab and is empty again. A hidden window gets
    /// it too; that takes no focus from any other app.
    func offerLauncherIfEmpty() {
        guard !hasClosed, window != nil, application.windows.contains(where: { $0 === self }) else { return }
        guard selectedTab == nil, selectedEaselID == nil else {
            offeredLauncherWhileEmpty = false
            return
        }
        guard !offeredLauncherWhileEmpty else { return }
        // A space being named keeps the keyboard; the heading asks again when its rename ends.
        guard !sidebar.spaceHeading.isRenaming else { return }
        offeredLauncherWhileEmpty = true
        if commandBar?.isOpen != true { showCommandBar(nil) }
    }

    /// What the page area says when no live page is shown.
    var placeholder: ContentViewController.Placeholder {
        guard let id = selectedNodeID, let node = state.nodes[id] else {
            return hasLeaves(atLeast: 1) ? .nothingSelected : .emptySpace(space.name)
        }
        let noun: String
        if node.kind == .webApp {
            noun = "web app"
        } else if case .favorites = node.container {
            noun = "favorite"
        } else {
            noun = "kept tab"
        }
        return .unloaded(node.displayTitle, noun: noun)
    }

    func applyTheme() {
        var settings = space.settings
        settings.tint = application.shownTint(for: settings)
        sidebar.apply(settings, space: space)
        for pane in [content] + pageArea.extraPanes { pane.apply(settings) }
        pageArea.apply(settings)
        applySidebarWidth()
    }

    /// The width of the window's content, which the sidebar's cap and the launcher's place depend on.
    var contentWidth: CGFloat {
        window.map { $0.contentRect(forFrameRect: $0.frame).width } ?? 0
    }

    /// The width this window shows a stored sidebar width at: inside the shell's limits for a window this wide.
    func shownSidebarWidth(_ stored: Double) -> Double {
        SidebarViewController.shownWidth(stored, inWindowOfWidth: contentWidth)
    }

    /// How wide the sidebar stands now: as wide as this window shows the stored width, or the Library's own width while
    /// that takes its place, which is never saved.
    var shownColumnWidth: CGFloat {
        shelf?.isDrawn == true ? LibraryView.width : CGFloat(shownSidebarWidth(state.sidebar.width))
    }

    /// Keeps the sidebar from being dragged wider than this window may show it (`SidebarWidth`), and the docked Library
    /// from being dragged at all.
    func updateSidebarLimits() {
        let isFixed = shelf?.isDrawn == true && !sidebarItem.isCollapsed
        let narrowest = isFixed ? LibraryView.width : SidebarViewController.minimumWidth
        let widest = isFixed ? LibraryView.width : CGFloat(SidebarWidth.maximum(inWindowOfWidth: contentWidth))
        // The lower limit is never above the upper one on the way.
        if narrowest < sidebarItem.minimumThickness { sidebarItem.minimumThickness = narrowest }
        if sidebarItem.maximumThickness != widest { sidebarItem.maximumThickness = widest }
        if sidebarItem.minimumThickness != narrowest { sidebarItem.minimumThickness = narrowest }
    }

    /// Puts the divider where the stored width is shown in this window (at least the shell's narrowest,
    /// at most its widest for a window this wide), or where the Library ends. Setting the divider is not a resize by the
    /// person, so it never writes that width back.
    func applySidebarWidth() {
        let placing = FlowTrace.begin("SidebarWidth")
        defer { FlowTrace.end(placing) }
        updateSidebarLimits()
        let shown = shownColumnWidth
        if !sidebarItem.isCollapsed, abs(sidebarWidth - shown) > 0.5, !splitController.isUserResizing {
            splitController.splitView.setPosition(shown, ofDividerAt: 0)
        }
        peek.updateWidth()
    }

    /// The sidebar column's width: where the divider sits.
    var sidebarWidth: CGFloat {
        splitController.splitView.arrangedSubviews.first?.frame.width ?? sidebar.view.frame.width
    }

    /// Docks the sidebar for something it is about to show or take the keyboard for: its column is open as this returns.
    func showSidebar() {
        closeLibrary()
        sidebarSlide.open()
        if sidebarItem.isCollapsed { sidebarSlide.finish() }
    }

    /// macOS brings out a hidden sidebar that can be collapsed by hand on its own: in full screen it opens the column
    /// after 0.5 s at the edge, and in a window it nudges it in after 0.75 s. The peek is Loon's answer to the edge, so
    /// a hidden sidebar says it cannot; Loon's own commands show it all the same.
    private func updateSidebarCollapsing() {
        // Not before a drag that hid the sidebar ends, so the same drag can bring it back.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sidebarItem.canCollapse == self.sidebarItem.isCollapsed else { return }
                self.sidebarItem.canCollapse = !self.sidebarItem.isCollapsed
            }
        }
    }

    private func sidebarWasResized() {
        // A hidden column has no width of the person's: what AppKit reports while it hides or opens is its own.
        // The Library's width is its own too.
        guard !sidebarItem.isCollapsed, shelf?.isDrawn != true else { return }
        if shownSplit != nil { updateWindowMinimumSize() }
        // AppKit reports layout's own frame changes of the split view as divider moves too, so the latest width
        // reported wins, as when the timer read the width it found. Never more than the widest this window shows.
        updateSidebarLimits()
        let width = min(sidebarWidth.rounded(), SidebarWidth.maximum(inWindowOfWidth: contentWidth))
        sidebar.widthDragged(SidebarLayout.widthRange.clamp(width))
    }

    /// Saves a dragged sidebar width, which every space shows, unless it is the width already shown.
    func saveSidebarWidth(_ width: Double) {
        // Compared with where the divider sits for the stored width, so a stored width narrower than the
        // narrowest, or wider than the widest, is rewritten only when the person moved the divider
        // somewhere else. Setting the divider reports itself as a move too (`sidebarWasResized`).
        guard abs(shownSidebarWidth(state.sidebar.width) - width) >= 1 else { return }
        application.perform([.setSidebarWidth(width)], in: self)
    }

    /// Where this window is, for the next launch to reopen it there (`BrowserApplication.restoreWindows`).
    var placement: WindowPlacement {
        let frame = restorableFrame
        return WindowPlacement(spaceID: space.id, selectedNodeID: selectedNodeID,
                               x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
    }

    // MARK: Spaces

    /// Shows another space (of any profile) in this window and makes it the selected space.
    public func show(space id: SpaceID) {
        show(space: id, step: nil)
    }

    func show(space id: SpaceID, step: Int?) {
        guard let destination = state.spaces[id] else { return }
        let transition = spaceMotion.prepare(in: self, to: destination, step: step)
        if id != spaceID { sidebar.addressField.abandonEditing() }
        defer { commandBar?.revalidateSiteCompletion() }
        // A width dragged moments ago is saved before the next space shows, which sets the divider to the saved one.
        sidebar.spaceWillChange(changing: id != spaceID)
        // A share dragged in this space is saved to this space's split before another one shows.
        saveSplitResize()
        discardUntouchedBlankTabs()
        let previousProfile = profileID
        let staysInProfile = destination.profileID == previousProfile
        spaceID = id
        selectedNodeID = nil
        // The panel lists one profile's files; another profile's new ones are not this window's news.
        if profileID != previousProfile { unseenDownloads.removeAll() }
        if profileID != previousProfile, let host = application.existingContext(for: previousProfile)?.profile.extensions,
           let previous = extensionWindows[previousProfile] {
            if previous.tabs.isEmpty {
                try? host.closeWindow(previous)
                extensionWindows[previousProfile] = nil
            } else if host.focusedWindow === previous {
                host.focusWindow(nil)
            }
        }
        sidebar.reloadingOnce(keepingScroll: staysInProfile) {
            application.perform([.selectSpace(id)], in: self)
            restoreSelection()
        }
        focusExtensionWindow()
        transition?()
    }

    /// Selects `preferred` (what a window reopened at launch showed), else what this window last showed in the
    /// space, else the space's remembered tab, loading it, or shows the space's empty state. A candidate another
    /// window shows is passed over. `staged` leaves the shown pages without web views for `createStagedPages()`.
    func restoreSelection(staged: Bool = false, preferring preferred: NodeID? = nil) {
        if let remembered = selectionToRestore(in: space, preferring: preferred) {
            // Safe mode (`LaunchRecovery`) restores the selection without its page.
            select(node: remembered, activate: false, staged: staged || application.holdsRestore)
        } else {
            // A window drawn at the library's revision of this space with nothing selected, as a new window is after
            // its first draw and a space switch after its commit, would only draw the same again.
            if isOutOfDate || selectedNodeID != nil { syncWithState() }
            if !hasLeaves(atLeast: 1) { focusAddressField(revealingSidebar: false) }
        }
    }

    /// What `restoreSelection` selects when the window shows `space`, without showing it: a space swipe pictures the
    /// next space with this row selected before the switch.
    func selectionToRestore(in space: Space, preferring preferred: NodeID? = nil) -> NodeID? {
        let candidates = [preferred, lastShown[space.id], space.selectedNodeID].compactMap { $0 }.compactMap(rowStandingIn)
        return candidates.first { id in
            guard let node = state.nodes[id], !hidesEasel(node), state.isVisible(node, in: space) else { return false }
            return !(node.kind == .webApp && node.displayMode == .window)
                && (application.liveTabs[id].map { $0.host === self || $0.host == nil } ?? true)
        }
    }

    // MARK: Selection

    /// Shows a tab or web app. A web app set to open in a window opens there instead.
    /// `staged` shows the page without creating it: for `restoreSelection(staged:)`, and in safe mode for a page
    /// selected in place of one that closed or left the split.
    public func select(node id: NodeID, activate: Bool = true, staged: Bool = false) {
        guard let node = state.nodes[id], node.kind != .folder, isVisible(node) else { return }
        let tabSwitch = FlowTrace.begin("TabSwitch")
        defer { FlowTrace.end(tabSwitch) }
        if node.kind == .webApp, node.displayMode == .window {
            application.openAppWindow(id)
            return
        }
        // Already on screen here as the store has it: nothing to show, commit or restate. Another window may have
        // moved the space's selection, and activating also needs the space to be the selected one.
        if isShowingSelection(id), space.selectedNodeID == id, !activate || state.selectedSpaceID == spaceID {
            if selectedTab?.isBlank == true { focusAddressField(revealingSidebar: false) }
            // A click on the row of a page safe mode held back creates it.
            if !staged { createHeldPage() }
            return
        }
        let previousSelection = selectedNodeID
        let nodeCountBefore = state.nodes.count
        if id != selectedNodeID {
            sidebar.addressField.abandonEditing()
            // Moving the keyboard between the pages of the space's split view keeps them; leaving it removes
            // a blank page left untouched, in any pane. The store's split, not the one on screen, says which pages
            // stay: a page just taken out of the split is still on screen beside them.
            let staying = state.splitViews[spaceID].flatMap { $0.contains(id) ? $0.members : nil } ?? [id]
            discardUntouchedBlankTabs(keeping: Set(staying))
        }
        guard state.nodes[id] != nil else { return }
        let discarded = state.nodes.count != nodeCountBefore
        selectedNodeID = id
        if activate { application.perform([.activate(id)], in: self, refresh: false) }
        if node.kind == .easel {
            showSelectedEasel(previousSelection: previousSelection, discarded: discarded)
            return
        }
        let wasLive = application.liveTabs[id] != nil
        guard let tab = application.liveTab(for: id, host: self) else { return }
        take(tab)
        // The other windows drew a new tab's row when the store got it, before it had a page.
        if !wasLive {
            for other in application.windows where other !== self && other.profileID == profileID { other.sidebar.refresh(tab) }
        }
        let members = takeSplitMembers(of: id)
        // Another window that still shows this page as closed no longer tells the truth.
        for other in application.windows where other !== self && (other.selectedNodeID == id || other.selectedNodeID.map(members.contains) == true) {
            other.syncWithState()
        }
        // The launcher this window offered while it was empty is not left over a page that arrives from
        // elsewhere (a link from another app, the Library): with nothing typed in it, it closes.
        if offeredLauncherWhileEmpty, let bar = commandBar, bar.isOpen, CommandBarController.isBlank(bar.query) {
            bar.close(restoringFocus: false)
        }
        showPages(staged: staged)
        // Between the pages of the split on screen the keyboard follows the selection. A page left holding it would
        // take the selection back the next time it became first responder, as when the window becomes key again.
        if let previousSelection, previousSelection != id, members.contains(previousSelection),
           let keyboard = window?.firstResponder as? NSView, let previousView = application.liveTabs[previousSelection]?.pageView,
           keyboard === previousView || keyboard.isDescendant(of: previousView) {
            focusShownPage()
        }
        // The other side of a split stays shown, so a full screen page there is not asked to leave as a page that goes is.
        if let page = fullScreenPage, page !== tab.pageView {
            let hadKeyboard = (page.window?.firstResponder as? NSView)?.isDescendant(of: page) == true
            // A page that brings the keyboard back with it takes the selection back too.
            if hadKeyboard { page.window?.makeFirstResponder(nil) }
            page.leaveFullScreen()
            if hadKeyboard { focusShownPage() }
        }
        // In safe mode only the page selected is created, not the other pages of its split.
        if !staged { createHeldPage() }
        if let extensionTab = tab.extensionTab, extensionTab.window != nil {
            try? tab.context.profile.extensions?.activateTab(extensionTab)
        }
        tab.context.profile.chromiumExtensionCoordinator?.tabActivated(tab)
        // A removed blank tab takes its row away; otherwise only these rows' state changed.
        if discarded {
            sidebar.reload()
            // The removed blank tab's row goes from the other windows on the space too.
            for other in application.windows where other !== self && other.spaceID == spaceID { other.syncWithState() }
        } else {
            sidebar.updateRows([previousSelection, id].compactMap { $0 } + members)
        }
        sidebar.refreshNavigation()
        window?.title = tab.displayTitle
        if tab.isBlank { focusAddressField(revealingSidebar: false) }
    }

    /// The selected node when it is an easel, which has no live page: the page area shows its canvas.
    var selectedEaselID: NodeID? {
        selectedNodeID.flatMap { state.nodes[$0]?.kind == .easel ? $0 : nil }
    }

    /// The rest of `select(node:)` for an easel: shows its canvas where a page would be.
    private func showSelectedEasel(previousSelection: NodeID?, discarded: Bool) {
        if offeredLauncherWhileEmpty, let bar = commandBar, bar.isOpen, CommandBarController.isBlank(bar.query) {
            bar.close(restoringFocus: false)
        }
        showPages()
        if discarded {
            sidebar.reload()
            for other in application.windows where other !== self && other.spaceID == spaceID { other.syncWithState() }
        } else {
            sidebar.updateRows([previousSelection, selectedNodeID].compactMap { $0 })
        }
        sidebar.refreshNavigation()
        window?.title = selectedEaselID.flatMap { state.nodes[$0]?.displayTitle } ?? space.name
        // The canvas takes the keyboard, so ⌘V and Delete reach it at once. A note being typed in keeps it, and so
        // does the sidebar while arrow keys move through its rows.
        let responder = window?.firstResponder as? NSView
        let arrowing = responder === sidebar.outlineView && NSApp.currentEvent.map { $0.type == .keyDown && (123...126).contains($0.keyCode) } == true
        if let easel, let window, !arrowing, !(responder?.isDescendant(of: easel.view) ?? false) {
            window.makeFirstResponder(easel.canvas)
        }
    }

    /// The canvas for `id`, made on first use and reused for every easel this window shows after it.
    func easelController(showing id: NodeID) -> EaselViewController {
        if let easel {
            easel.show(easel: id)
            return easel
        }
        let made = EaselViewController(easel: id, browser: self)
        easel = made
        made.loadViewIfNeeded()
        made.reload()
        return made
    }

    /// After a staged restore: creates the pages the panes show, the focused pane's on the next turn of the main
    /// queue and one more pane per turn after it, in pane order. A turn skips a pane that no longer shows the
    /// same tab, and stops when the window has closed. `then` runs once this window has no more to create, closed
    /// or not, so the windows reopened behind it create theirs after it (`BrowserApplication.restoreWindows`).
    func createStagedPages(then next: (() -> Void)? = nil) {
        let panes = pageArea.isSplit ? pageArea.panes : [content]
        let ordered = panes.filter(\.isFocusedPane) + panes.filter { !$0.isFocusedPane }
        let work = ordered.compactMap { pane in pane.shownTab.map { (pane: pane, tab: $0) } }
        func create(from index: Int) {
            guard index < work.count else {
                next?()
                return
            }
            DispatchQueue.main.async { [weak self] in
                // `hasClosed` comes before `application`: the app can be gone by this turn. A hidden check that
                // discards its profile shuts the app down, closing this window, and releases it at once.
                guard let self, !self.hasClosed, self.window != nil, self.application.windows.contains(where: { $0 === self })
                else {
                    next?()
                    return
                }
                let (pane, tab) = work[index]
                if pane.shownTab === tab { pane.createPageIfNeeded() }
                create(from: index + 1)
            }
        }
        create(from: 0)
    }

    /// Gives the address field keyboard focus. An explicit request (⌘L, ⌘T) brings a hidden sidebar out as
    /// a peek, which the edit holds and which slides away after it, so the sidebar stays hidden as the person
    /// chose; otherwise a hidden field is left alone, so nothing is typed out of sight.
    func focusAddressField(revealingSidebar: Bool) {
        // An open Library hides the field, as a hidden sidebar does.
        if shelf?.isOpen == true {
            guard revealingSidebar else { return }
            closeLibrary()
        }
        if !sidebarSlide.isDocked {
            guard revealingSidebar else { return }
            peek.reveal()
            window?.contentView?.layoutSubtreeIfNeeded()
        }
        sidebar.addressField.focus()
    }

    /// Gives the shown page keyboard focus, if a page is shown in this window, or its dialog while the
    /// page waits on one. In a split view that is the page of the side with the focus.
    func focusShownPage() {
        guard let window, let webView = selectedTab?.pageView, !webView.isHidden else { return }
        if webView === fullScreenPage {
            webView.window?.makeFirstResponder(webView.keyView)
            return
        }
        guard webView.window === window else { return }
        if focusedPane.focusShownDialog() { return }
        window.makeFirstResponder(webView.keyView)
    }

    public func select(_ tab: BrowserTab) { select(node: tab.nodeID) }

    /// Shows a tab, web app or folder found by the command bar or the address field's suggestions, switching
    /// to its space first when it is in another. A page is made its space's remembered page
    /// before the switch so the switch loads it and not some other page.
    func showFound(node id: NodeID) {
        guard let node = state.nodes[id], !hidesEasel(node) else { return }
        if !isVisible(node), let space = state.onlySpace(of: node)
            ?? state.profileID(of: node.container).flatMap({ state.profiles[$0]?.lastSelectedSpaceID }) {
            if node.kind != .folder {
                application.perform([.activate(id)], in: self)
                // The space opens on the found item, not on the page this window last showed there.
                lastShown[space] = id
            }
            show(space: space)
        }
        reveal(id)
        select(node: id)
    }

    /// Opens the closed folders holding the item, and the item itself when it is a folder, shows the kept items
    /// when they are hidden, and scrolls its sidebar row into view.
    func reveal(_ id: NodeID) {
        var commands: [Command] = []
        var current: NodeID? = id
        while let node = current.flatMap({ state.nodes[$0] }) {
            if node.kind == .folder, !node.isExpanded { commands.insert(.setFolderExpanded(node.id, true), at: 0) }
            current = node.parentID
        }
        if case .kept = state.nodes[id]?.container, state.sidebar.hidesKeptItems {
            commands.insert(.setHidesKeptItems(false), at: 0)
        }
        if !commands.isEmpty {
            application.perform(commands, in: self)
        }
        let row = sidebar.row(of: id)
        if row >= 0 { sidebar.outlineView.scrollRowToVisible(row) }
    }

    /// Makes this window the host of a live page shown elsewhere. The same web view moves, so
    /// the page keeps its scripts, form input and history, and extensions see a tab move.
    func take(_ tab: BrowserTab) {
        guard tab.host !== self else { return }
        let previous = tab.host as? TabPresenting
        tab.host = self
        // In a browser window a web app navigates freely, like any tab.
        tab.navigationScope = nil
        // Move the extension tab before the previous window lets go, so a closing app window
        // does not close it: extensions see one tab moving, not a close and an open.
        if let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions {
            let target = extensionWindow(for: tab.context.profile.id)
            if extensionTab.window == nil {
                try? host.openTab(extensionTab, in: target, activate: false)
            } else if extensionTab.window !== target {
                try? host.moveTab(extensionTab, to: target, at: target.tabs.count)
            }
        }
        previous?.liveTabWillClose(tab)
        (previous as? PageWindowController)?.releaseTab()
        (previous as? BrowserWindowController)?.syncWithState()
    }

    /// A blank tab the person opened and left without typing anything is removed, not archived: the
    /// selected one, and the other pages of the split view on screen, except those `staying`.
    private func discardUntouchedBlankTabs(keeping staying: Set<NodeID> = []) {
        let others = selectedNodeID.flatMap { selected in shownSplit.map { $0.members.filter { $0 != selected } } } ?? []
        let candidates = [selectedNodeID].compactMap { $0 } + others
        let blank = candidates.filter { !staying.contains($0) && isUntouchedBlankTab($0) }
        guard !blank.isEmpty else { return }
        if let selected = selectedNodeID, blank.contains(selected) { selectedNodeID = nil }
        application.perform(blank.map { .deleteNode($0) }, in: self, refresh: false)
    }

    /// Whether `id` is a temporary tab the person opened and never typed an address into.
    func isUntouchedBlankTab(_ id: NodeID) -> Bool {
        guard let node = state.nodes[id], node.kind == .tab, !node.isKept, BrowserTab.isBlankURL(node.url) else { return false }
        return application.liveTabs[id]?.hasPageView != true
    }

    // MARK: Opening and closing

    /// Opens a temporary tab in this window's space: at `index`, below `anchor` if that is a
    /// temporary tab here, or at the top of the list.
    @discardableResult
    public func newTab(url: URL? = nil, activate: Bool = true, after anchor: BrowserTab? = nil,
                       index: Int? = nil, focusAddress: Bool = false, typed: Bool = false) -> BrowserTab? {
        let temporary = state.children(of: .temporary(spaceID))
        let position = index.map { min($0, temporary.count) }
            ?? anchor.flatMap { anchor in temporary.firstIndex { $0.id == anchor.nodeID }.map { $0 + 1 } }
            ?? 0
        let id = NodeID()
        let target = url ?? URL(string: "about:blank")!
        application.noteRequestedURL(target, for: id)
        if typed, let url { application.noteTypedLoad(url, for: id) }
        guard application.perform([.openTab(id: id, url: target, title: "", at: Location(.temporary(spaceID), index: position))],
                                   in: self) != nil else {
            application.discardTypedLoad(for: id)
            return nil
        }
        if activate {
            select(node: id)
        } else {
            let tab = application.liveTab(for: id, host: self)
            // Loads now, to be ready when it is picked. Sized in the same turn, or it would lay out at no width.
            if let tab, !tab.isBlank, !application.holdsRestore { tab.ensurePage()?.frame = pageArea.grid.bounds }
            sidebar.reload()
        }
        if focusAddress { focusAddressField(revealingSidebar: true) }
        return application.liveTabs[id]
    }

    /// Shows a page in the pane of the split on screen that holds `member`: `existing` (a tab or web app this
    /// space shows that is not in the split), or else a new temporary tab at `url` (blank without one) at the
    /// top of the Tabs list. The page takes `member`'s place in the split, at its size, and gets the keyboard;
    /// `member` leaves the split and stays in the sidebar as an ordinary tab, its page still live (a blank tab
    /// nobody typed in is removed, as when it is left any other way). The other panes keep their pages, and
    /// nothing reloads. One commit: `.setSplitView` with `SplitView.replacing`. Returns the page now in the
    /// pane, or nil when nothing was changed.
    @discardableResult
    func showInSplitPane(replacing member: NodeID, existing: NodeID? = nil, url: URL? = nil, typed: Bool = false) -> BrowserTab? {
        guard let shown = shownSplit, shown.contains(member) else { return nil }
        // Shares dragged moments ago are saved first, so the pane keeps the size it has on screen.
        saveSplitResize()
        let id = existing ?? NodeID()
        guard let split = state.splitViews[spaceID], split.members == shown.members, id != member,
              let replaced = split.replacing(member, with: id) else { return nil }
        var commands: [Command] = []
        if existing == nil {
            let target = url ?? URL(string: "about:blank")!
            application.noteRequestedURL(target, for: id)
            if typed, let url { application.noteTypedLoad(url, for: id) }
            commands.append(.openTab(id: id, url: target, title: "", at: Location(.temporary(spaceID), index: 0)))
        } else if state.splitViewMemberProblem(id, in: spaceID) != nil {
            return nil
        }
        commands += [.setSplitView(spaceID, replaced), .activate(id)]
        if isUntouchedBlankTab(member) { commands.append(.deleteNode(member)) }
        sidebar.addressField.abandonEditing()
        guard application.perform(commands, in: self, refresh: false) != nil else {
            application.discardTypedLoad(for: id)
            return nil
        }
        selectedNodeID = id
        let tab = application.liveTab(for: id, host: self)
        if let tab { take(tab) }
        // One redraw of every window, with the new page already selected here: the split never leaves the screen.
        application.refreshWindows()
        if let extensionTab = tab?.extensionTab, extensionTab.window != nil {
            try? tab?.context.profile.extensions?.activateTab(extensionTab)
        }
        return tab
    }

    public func close(_ tab: BrowserTab) { closeNode(tab.nodeID) }

    /// Closes a tab or app: a temporary tab goes to the archive, a kept one only unloads and keeps
    /// its row, and a kept tab or favorite goes back to its home page (`homeReset`). The selection moves to a
    /// neighbour.
    public func closeNode(_ id: NodeID) {
        guard let node = state.nodes[id], node.kind != .folder else { return }
        if node.kind == .easel {
            // An easel has no page to close; closing it only moves the selection on.
            guard id == selectedNodeID else { return }
            if let next = neighbour(of: id) {
                select(node: next, staged: application.holdsRestore)
            } else {
                selectedNodeID = nil
                syncWithState()
            }
            return
        }
        // Closing a page of the split on screen hands the keyboard to the page taking its place.
        let next = id == selectedNodeID ? (shownSplit?.successor(of: id) ?? neighbour(of: id)) : nil
        // Read before the page closes: the home page's title may be in its history.
        let reset = homeReset(of: id)
        application.prepareToClose([id])
        if node.kind == .tab, !node.isKept, BrowserTab.isBlankURL(node.url) {
            application.perform([.deleteNode(id)], in: self)
        } else {
            application.perform((reset.map { [$0] } ?? []) + [.closeTab(id)], in: self)
        }
        // In safe mode the page taking its place waits for its own click, like every page the launch restored.
        if let next, state.nodes[next] != nil { select(node: next, staged: application.holdsRestore) }
    }

    /// The tab to show after `id` closes: the next one in its section, else the previous one,
    /// else any other loaded one.
    private func neighbour(of id: NodeID) -> NodeID? {
        guard let container = state.nodes[id]?.container else { return nil }
        // A close click waits for this, so the other sections, thousands of rows in a large library, are read only when
        // nothing is left in this one.
        let section = leaves(in: container, withHiddenEasels: false)
        guard let i = section.firstIndex(of: id) else { return nil }
        if i + 1 < section.count { return section[i + 1] }
        if i > 0 { return section[i - 1] }
        let order = leafOrder
        guard let index = order.firstIndex(of: id) else { return nil }
        let live = order.filter { $0 != id && application.liveTabs[$0] != nil }
        return live.first { order.firstIndex(of: $0)! > index } ?? live.last
    }

    // MARK: Navigation

    /// Opens what was entered in the address field. `typed` marks text a person typed there, so the site
    /// it opens counts as typed in the profile's site memory.
    public func navigate(addressText: String, typed: Bool = false) {
        guard let destination = context.addressInput.resolve(addressText) else { return }
        // A search is not a visit the person typed: only an address they typed counts.
        let typedAddress = if typed, case .url = destination { true } else { false }
        navigate(to: destination.url, typed: typedAddress)
    }

    /// Opens `url` in the selected tab, or in a new one when none is selected; `typed` when a person typed
    /// or completed its address.
    func navigate(to url: URL, typed: Bool = false) {
        if let tab = selectedTab {
            tab.load(url, typed: typed)
            showPages()
        } else if let id = selectedNodeID, application.liveTabs[id] == nil, state.nodes[id]?.kind.isPage == true {
            select(node: id)
            selectedTab?.load(url, typed: typed)
        } else {
            newTab(url: url, typed: typed)
        }
        sidebar.refreshNavigation()
    }

    /// The profile's often visited pages changed: what the address field and the launcher list follows them.
    func oftenPagesChanged() {
        sidebar.suggestions.reload()
        commandBar?.reload()
    }

    /// Drops a visited-site completion on screen whose site the window's profile no longer remembers (it
    /// was cleared, or the window now shows another profile), putting back what was typed.
    func revalidateSiteCompletions() {
        sidebar.addressField.revalidateSiteCompletion()
        commandBar?.revalidateSiteCompletion()
    }

    /// Shows `url` in this window's Peek, over the page `source` shows.
    func openPeek(_ url: URL, from source: BrowserTab) {
        afterFullScreen { browser in
            if browser.linkPeek == nil { browser.linkPeek = LinkPeek(browser: browser) }
            browser.linkPeek?.open(url, from: source)
        }
    }

    // MARK: Extensions

    /// The extension-visible window for this window's pages in `profile`, opened on first use.
    func extensionWindow(for profile: ProfileID) -> ExtensionWindow {
        if let window = extensionWindows[profile] { return window }
        let window = ExtensionWindow(isPrivate: application.isPrivate, actions: application.extensionCoordinators[profile])
        extensionWindows[profile] = window
        try? application.context(for: profile)?.profile.extensions?.openWindow(window, focus: profile == profileID)
        updateExtensionFrames()
        return window
    }

    func focusExtensionWindow() {
        guard let host = application.existingContext(for: profileID)?.profile.extensions else { return }
        host.focusWindow(extensionWindow(for: profileID))
    }

    private func updateExtensionFrames() {
        guard let window else { return }
        for extensionWindow in extensionWindows.values {
            extensionWindow.frame = window.frame
            extensionWindow.screenFrame = window.screen?.frame ?? .zero
        }
    }

    /// Closes this window's extension windows, telling each profile's extensions.
    private func closeExtensionWindows() {
        for (profile, window) in extensionWindows {
            try? application.existingContext(for: profile)?.profile.extensions?.closeWindow(window)
        }
        extensionWindows.removeAll()
    }
}

// MARK: - TabHost

extension BrowserWindowController: TabHost, TabPresenting {
    func tabDidChange(_ tab: BrowserTab) {
        let tabDidChange = FlowTrace.begin("TabDidChange")
        defer { FlowTrace.end(tabDidChange) }
        application.scheduleSessionSaveIfIdle(of: tab)
        tab.context.profile.chromiumExtensionCoordinator?.tabChanged(tab)
        commandBar?.reload()
        sidebar.suggestions.reload()
        sidebar.refresh(tab)
        // Another window on the space, or any window of the profile for a favorite, lists the same page.
        for other in application.windows where other !== self && other.profileID == profileID { other.sidebar.refresh(tab) }
        pane(showing: tab)?.refresh(tab)
        // The question shows in the page's place, under the cover.
        if !tab.prompts.isEmpty, tab.pageView === fullScreenCover.page { fullScreenCover.leave() }
        if tab === selectedTab {
            window?.title = tab.displayTitle
        }
    }

    func tabFullScreenDidChange(_ tab: BrowserTab) {
        // Under the peek, which comes out over the page.
        if let page = tab.chromiumView { fullScreenCover.follow(page, isFullScreen: page.isShowingFullScreen, below: peek.hover) }
        // The person chose another tab between the press for full screen and now.
        if let page = tab.pageView, page.isShowingFullScreen, tab !== selectedTab, tab !== linkPeek?.tab { page.leaveFullScreen() }
        peek.followFullScreenPage()
        guard let page = tab.pageView, !page.isFullScreen(outside: window), page.window === window || page.window == nil else { return }
        // The turn after WebKit has given this window the keyboard.
        DispatchQueue.main.async { [weak self, weak page, weak tab] in
            guard let self, !self.hasClosed else { return }
            // WebKit is done with a busy page only once that answers.
            if let page, let tab, !page.isShowingFullScreen {
                if let pane = self.pane(showing: tab) {
                    // The tab was left and chosen again meanwhile, so WebKit had no place to put the page back in.
                    if page.superview !== pane.webContainer { pane.show(tab) }
                } else if self.pageArea.panes.contains(where: { page.superview === $0.webContainer }) {
                    // Another page was shown meanwhile, and WebKit put this one back beside it.
                    page.removeFromSuperview()
                }
            }
            let action = self.waitingForFullScreen
            self.waitingForFullScreen = nil
            action?(self)
        }
    }

    /// The page this window shows that is in full screen, over this window or in WebKit's own.
    var fullScreenPage: (any PageView)? {
        (pageArea.panes.map(\.shownTab) + [linkPeek?.tab]).lazy.compactMap { $0?.pageView }.first { $0.isFullScreen(outside: self.window) }
    }

    /// Runs `action`, which shows something in this window, once no full screen page covers it: at once, or when the
    /// page has left full screen.
    func afterFullScreen(_ action: @escaping (BrowserWindowController) -> Void) {
        guard let fullScreenPage else { return action(self) }
        fullScreenPage.leaveFullScreen()
        if self.fullScreenPage == nil { action(self) } else { waitingForFullScreen = action }
    }

    func tabProgressDidChange(_ tab: BrowserTab) { pane(showing: tab)?.refreshProgress(tab) }

    func tabDidCreateWebView(_ tab: BrowserTab) {
        tab.context.profile.chromiumExtensionCoordinator?.tabOpened(tab)
        guard let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions else { return }
        extensionTab.actions = application.extensionCoordinators[tab.context.profile.id]
        let window = extensionWindow(for: tab.context.profile.id)
        do {
            try host.openTab(extensionTab, in: window, activate: tab.nodeID == selectedNodeID)
        } catch {
            application.report(error, in: self)
        }
    }

    func liveTabWillClose(_ tab: BrowserTab) {
        for pane in pageArea.panes where pane.shownTab === tab { pane.show(nil, placeholder: placeholder) }
        // A closed page no longer tells when it leaves full screen.
        peek.followFullScreenPage()
        // A page that closes, sleeps or moves to another window takes its picture with it.
        recentTabs.pictures.drop(tab.nodeID)
    }

    func tab(_ tab: BrowserTab, openPopup source: BrowserTab.PopupSource, requestedURL: URL?) -> BrowserTab? {
        let temporary = state.children(of: .temporary(spaceID))
        let index = temporary.firstIndex { $0.id == tab.nodeID }.map { $0 + 1 } ?? 0
        let id = NodeID()
        guard application.perform([.openTab(id: id, url: URL(string: "about:blank")!, title: "",
                                            at: Location(.temporary(spaceID), index: index))], in: self) != nil,
              let popup = application.adoptPopup(nodeID: id, source: source, requestedURL: requestedURL, host: self) else { return nil }
        select(node: id)
        return popup
    }

    func tab(_ tab: BrowserTab, openInNewTab url: URL, activate: Bool) {
        newTab(url: url, activate: activate, after: tab)
    }

    /// A private window opens the link as its own tab: a little window belongs to the profile's library.
    func tab(_ tab: BrowserTab, openInLittleWindow url: URL) {
        if application.isPrivate {
            newTab(url: url, after: tab)
        } else {
            application.openLittleWindow(url: url)
        }
    }
    func tab(_ tab: BrowserTab, openInSplit url: URL) { openLinkBeside(tab, url: url) }

    /// A split and a Peek open beside or over the page on screen, so a page this window does not show offers a tab only.
    func linkMenuPlaces(for tab: BrowserTab) -> [PageContextMenu.Place] {
        pane(showing: tab) != nil ? [.newTab, .splitView, .peek] : [.newTab]
    }

    func tab(_ tab: BrowserTab, openInPeek url: URL) { openPeek(url, from: tab) }

    func tabRequestsClose(_ tab: BrowserTab) { close(tab) }

    /// A link clicked in a page shown here opens in a Peek when Settings > General says so.
    func tab(_ tab: BrowserTab, peeks url: URL, shift: Bool) -> Bool {
        guard let node = state.nodes[tab.nodeID], pane(showing: tab) != nil else { return false }
        let fromKeptPage = node.container == .favorites(profileID) || node.container == .kept(profileID)
        guard LinkPeekPolicy.opensPeek(link: url, from: tab.committedURL, fromKeptPage: fromKeptPage, shift: shift,
                                       settings: application.linkSettings) else { return false }
        openPeek(url, from: tab)
        return true
    }

    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) { application.settleDownloadOnlyTab(tab, in: self) }

    func tab(_ tab: BrowserTab, runOpenPanel parameters: OpenPanelOptions,
             completion: @escaping @MainActor ([URL]?) -> Void) {
        if let override = openPanelOverride {
            completion(override(parameters))
            return
        }
        parameters.runSheet(on: window, completion: completion)
    }
}

// MARK: - Window

extension BrowserWindowController: NSWindowDelegate {
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let easel else { return true }
        guard easel.saveTextOrAskToDiscard() else { return false }
        easel.discardUnsavedText()
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        sidebarSlide.finish()
        peek.dock()
        linkPeek?.close(remembering: false)
        // Its window holds the page's tab, and with it the profile's data store.
        sitePanel?.close()
        easel?.saveTextNow()
        // The empty pane was never saved; nor is the size the window grew for it, which the frame autosave would keep.
        cancelPendingPane()
        settleAwaitingGrowth(closing: true)
        hasClosed = true
        recentTabs.end()
        saveSplitResize()
        sidebar.windowWillClose()
        if let mouseDownMonitor { NSEvent.removeMonitor(mouseDownMonitor) }
        mouseDownMonitor = nil
        // Closing a window keeps its spaces and tabs; their pages unload with saved history.
        let unloaded = application.liveTabs.filter { $0.value.host === self }.map(\.key)
        for id in unloaded {
            application.saveSessionNow(id)
            application.unload(id)
        }
        // No commit says those pages closed, so nothing else would tell the windows that list them too.
        for other in application.windows where other !== self { other.sidebar.updateRows(unloaded) }
        recentTabs.pictures.removeAll()
        closeExtensionWindows()
        application.windowDidClose(self)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        focusExtensionWindow()
        application.existingContext(for: profileID)?.profile.chromiumExtensionCoordinator?.windowFocused(self)
        if state.selectedSpaceID != spaceID { application.perform([.selectSpace(spaceID)], in: self, refresh: false) }
        // The front window changed: the next launch reopens them in this order.
        application.windowsDidChange()
    }

    public func windowDidResignKey(_ notification: Notification) {
        application.existingContext(for: profileID)?.profile.chromiumExtensionCoordinator?.windowFocused(nil)
        // A switch whose ⌃ is let go in another window ends where it started.
        recentTabs.cancel()
        guard let host = application.existingContext(for: profileID)?.profile.extensions,
              host.focusedWindow === extensionWindows[profileID] else { return }
        host.focusWindow(nil)
    }

    public func windowDidMove(_ notification: Notification) {
        updateExtensionFrames()
        windowWasMoved()
        application.windowsDidChange()
    }
    public func windowWillEnterFullScreen(_ notification: Notification) {
        if window?.isZoomed == false { lastWindowedFrame = window?.frame }
        nativeTransition = .fullScreen
        peek.isEnteringFullScreen = true
    }
    public func windowWillExitFullScreen(_ notification: Notification) {
        nativeTransition = .fullScreen
        // Before the title bar goes back over the page.
        fullScreenBar.removeFromSuperview()
    }
    public func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        peek.isEnteringFullScreen = false
        nativeTransitionDidEnd()
        fullScreenCover.changeFailed()
    }
    public func windowDidFailToExitFullScreen(_ window: NSWindow) {
        coverFullScreenBar()
        nativeTransitionDidEnd()
        fullScreenCover.changeFailed()
    }
    public func windowDidEnterFullScreen(_ notification: Notification) {
        pageArea.setFullScreen(true)
        sidebar.setFullScreen(true)
        peek.isEnteringFullScreen = false
        peek.updateWindowButtons()
        coverFullScreenBar()
        updateWindowMinimumSize()
        nativeTransitionDidEnd()
    }
    private func coverFullScreenBar() {
        guard let bar = window?.standardWindowButton(.closeButton)?.superview else { return }
        fullScreenBar.frame = bar.bounds
        fullScreenBar.autoresizingMask = [.width, .height]
        // Over what AppKit paints there and under the window buttons.
        bar.addSubview(fullScreenBar, positioned: .below, relativeTo: bar.subviews.first { $0 is NSButton })
    }
    public func windowDidExitFullScreen(_ notification: Notification) {
        pageArea.setFullScreen(false)
        sidebar.setFullScreen(false)
        peek.updateWindowButtons()
        updateWindowMinimumSize()
        nativeTransitionDidEnd()
    }
    public func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        if !window.isZoomed { lastWindowedFrame = window.frame }
        nativeTransition = .zoom
        // AppKit has no call for the end of a zoom. Its animation is either a live resize, which ends it
        // (`windowDidEndLiveResize`), or over by the next turn of the main queue.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.nativeTransition == .zoom, self.window?.inLiveResize != true else { return }
            self.nativeTransitionDidEnd()
        }
        return true
    }
    public func windowDidEndLiveResize(_ notification: Notification) {
        switch nativeTransition {
        case .zoom: nativeTransitionDidEnd()
        case .fullScreen: break
        case nil: windowWasResizedByPerson()
        }
    }
    public func windowDidResize(_ notification: Notification) {
        updateExtensionFrames()
        // A slide's distances are the old size's.
        sidebarSlide.finish()
        // The sidebar's cap follows the window's width: a narrower window shows it narrower, a wider one
        // shows the space's stored width again.
        applySidebarWidth()
        splitDidResize()
        commandBar?.updatePlacement()
        application.windowsDidChange()
    }
}

/// Reports divider drags by the person, as opposed to programmatic layout: only a drag puts
/// the divider index in the resize notification.
@MainActor
final class LoonSplitViewController: NSSplitViewController {
    var onUserResize: (() -> Void)?
    /// Called after the sidebar and page area were resized, by the person or by layout.
    var onResize: (() -> Void)?
    /// Shows or hides the sidebar, asked from the menu, ⌘S, the sidebar button or the launcher.
    var onToggleSidebar: (() -> Void)?
    private(set) var isUserResizing = false

    override init(nibName: NSNib.Name?, bundle: Bundle?) {
        super.init(nibName: nibName, bundle: bundle)
        // AppKit takes a split view of Loon's own only before the view loads.
        splitView = LinelessSplitView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Selector observers are removed automatically when the controller goes away.
        NotificationCenter.default.addObserver(self, selector: #selector(subviewsResized(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: splitView)
    }

    /// Never AppKit's own toggle, which slides the column for 0.25 s and lays the page out again at every step.
    override func toggleSidebar(_ sender: Any?) { onToggleSidebar?() }

    // While `canCollapse` is off, AppKit answers no here and names the menu item "Hide Sidebar", which would leave
    // the menu and ⌘S unable to show a hidden sidebar.
    override func responds(to selector: Selector!) -> Bool {
        selector == #selector(toggleSidebar(_:)) || super.responds(to: selector)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard item.action == #selector(toggleSidebar(_:)) else { return super.validateUserInterfaceItem(item) }
        (item as? NSMenuItem)?.title = splitViewItems.first?.isCollapsed == true ? "Show Sidebar" : "Hide Sidebar"
        return true
    }

    /// The whole resize area takes the drag and shows the resize pointer. The drawn rect's left is the sidebar's edge:
    /// AppKit calls that rect 1 pt wide even where the line has no width. A hidden sidebar has no such area: the page
    /// reaches the window's edge. Nor has the Library, whose width is its own.
    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                            forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        let edge = super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
        guard let column = splitViewItems.first, !column.isCollapsed else { return edge }
        guard column.minimumThickness < column.maximumThickness else { return .zero }
        return NSRect(x: drawnRect.minX - SidebarResizeArea.inside, y: drawnRect.minY, width: SidebarResizeArea.width, height: drawnRect.height)
    }

    @objc private func subviewsResized(_ notification: Notification) {
        onResize?()
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        isUserResizing = true
        onUserResize?()
        isUserResizing = false
    }
}

/// The window's two columns side by side. AppKit parts them with a line, black in Dark; the gap beside the page does
/// that here, so the line has no width.
private final class LinelessSplitView: NSSplitView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isVertical = true
        dividerStyle = .thin
        // The launcher and the sidebar button are added to this view without becoming columns of it.
        arrangesAllSubviews = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var dividerThickness: CGFloat { 0 }
    /// AppKit keeps to that width only in a split view that draws its own line; in any other it adds a 1 pt line of its own.
    override func drawDivider(in rect: NSRect) {}

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, let sidebar = arrangedSubviews.first else { return hit }
        return SidebarResizeArea.scroller(of: sidebar, at: point, in: superview) ?? hit
    }
}

extension ClosedRange where Bound == Double {
    func clamp(_ value: Double) -> Double { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
