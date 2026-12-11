// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import LoonRuntime
import WebKit

/// One browser window. It shows one space at a time: the profile's favorites, the space's kept
/// tree and its temporary tabs, all read from the store. Which space it shows and which node it
/// has selected are this window's own runtime state; everything durable goes through commands.
@MainActor
public final class BrowserWindowController: NSWindowController {
    unowned let application: BrowserApplication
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
            // A Peek belongs to the page shown under it.
            if selectedNodeID != oldValue { linkPeek?.selectionDidChange() }
            application.screenDidChange()
            application.windowsDidChange()
        }
    }
    /// The node this window last showed in each space it showed.
    private var lastShown: [SpaceID: NodeID] = [:]
    /// The profile the window showed last, so a deleted space falls back within it.
    private var lastProfileID: ProfileID

    let splitController = LoonSplitViewController()
    let sidebar = SidebarViewController()
    /// The page area's left side: the page shown alone, or the left page of a split view.
    let content = ContentViewController()
    /// The page area: `content` alone, or both sides of the split view shown.
    private(set) var pageArea: PageAreaController!
    private(set) var sidebarItem: NSSplitViewItem!
    private(set) var pageAreaItem: NSSplitViewItem!
    /// The split view this window shows now: its space's split, while one of its pages is selected.
    var shownSplit: SplitView? {
        didSet { application.screenDidChange() }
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
    /// The open sidebar look editor, if any.
    var sidebarLook: SidebarLookController?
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
    /// The window's downloads panel, created when first opened.
    var shelf: ShelfController?
    /// The recent files that rise from the strip while the pointer rests on its File Library button.
    var recentFiles: RecentFilesController?
    /// Downloads, captures and screenshots that arrived while the File Library was closed; its button shows a dot for them.
    var unseenDownloads: Set<UUID> = []
    /// How many times the window redrew from the store, for tests and benchmarks.
    private(set) var syncCount = 0
    /// Follows the sidebar hiding and showing (menu, ⌘S, ⌘L): the hidden sidebar's edge listens for the pointer,
    /// the window buttons hide with it, and docking puts a peek away.
    private var sidebarCollapse: NSKeyValueObservation?
    /// The hidden sidebar's peek over the page.
    private(set) lazy var peek = SidebarPeek(browser: self)
    /// ⌃⇥'s switch to a recent tab, and the pictures of this window's pages its cards show.
    private(set) lazy var recentTabs = RecentTabsSwitcher(browser: self)
    /// The linked page shown over the page area, made when a link first opens in a Peek.
    private(set) var linkPeek: LinkPeek?
    /// Whether this window offered its launcher for the empty page it shows now. Cleared when it shows a tab,
    /// so the launcher is offered once each time the window becomes empty and not again after Escape.
    private var offeredLauncherWhileEmpty = false
    /// Whether a look at the window's emptiness is waiting for the next turn of the main queue.
    private var isEmptinessCheckScheduled = false
    /// Set once the window has closed. Work put off to a later turn checks it before anything else: the
    /// browser the window belonged to may be gone by then.
    private(set) var hasClosed = false
    /// How much wider the sidebar's column is than the sidebar's own view: the margin the system keeps around
    /// a sidebar (8 pt on macOS 26, none before), measured whenever the sidebar is laid out.
    private var sidebarMargin: CGFloat = 0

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
        window.delegate = self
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
        pageArea.makeDrop = { [weak self] items, index in self?.dropOnPage(items, at: index) ?? false }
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
        // A peek gives the sidebar's content back before AppKit starts sliding the docked sidebar open.
        splitController.willToggleSidebar = { [weak self] in self?.peek.dock() }
        // The launcher is centered in the page area, so it follows the divider as it moves.
        splitController.onResize = { [weak self] in
            self?.commandBar?.updatePlacement()
            self?.shelf?.place()
        }
        pageArea.onPaneLayout = { [weak self] in self?.commandBar?.updatePlacement() }
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1280, height: 820))
        peek.install()
        updateSidebarLimits()
        sidebarCollapse = sidebarItem.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pageArea.setSidebarHidden(self.sidebarItem.isCollapsed)
                self.peek.sidebarVisibilityChanged()
                self.commandBar?.updatePlacement()
                if self.sidebarItem.isCollapsed { self.recentFiles?.hide() }
                self.shelf?.place()
                // Showing the sidebar takes width from a split; hiding it gives width back.
                if self.state.splitViews[self.spaceID] != nil || self.pendingPane != nil { self.showPages() }
            }
        }
        window.center()
        syncWithState()
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // NSEvent is not Sendable, so only the answer crosses out of the main actor.
            let taken = MainActor.assumeIsolated { self.map { $0.passMouseDown(event) == nil } ?? false }
            return taken ? nil : event
        }
    }

    /// What the window's mouse-down monitor hands on to AppKit: the event, or nil for a click it took.
    func passMouseDown(_ event: NSEvent) -> NSEvent? { noteMouseDown(event) ? nil : event }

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
            guard let self, tab.host === self else { return }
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
        spaceID = state.profiles[lastProfileID]?.lastSelectedSpaceID ?? state.selectedSpaceID
        selectedNodeID = nil
        return state.spaces[spaceID]!
    }
    public var profileID: ProfileID { space.profileID }
    public var context: BrowserContext { application.requireContext(for: profileID) }

    func isVisible(_ node: Node) -> Bool {
        node.container == .kept(spaceID) || node.container == .temporary(spaceID) || node.container == .favorites(profileID)
    }

    /// Tabs and apps in sidebar order: favorites, the kept tree (inside expanded folders), then
    /// temporary tabs. Keyboard tab commands walk this order. The kept tree is read in one pass over
    /// the library, not once per folder.
    public var leafOrder: [NodeID] {
        let state = self.state
        var result = state.children(of: .favorites(profileID)).map(\.id)
        let kept = Container.kept(spaceID)
        var children: [NodeID?: [Node]] = [:]
        for node in state.nodes.values where node.container == kept { children[node.parentID, default: []].append(node) }
        func walk(_ parent: NodeID?) {
            for node in (children[parent] ?? []).sorted(by: { $0.position < $1.position }) {
                if node.kind == .folder {
                    if node.isExpanded { walk(node.id) }
                } else {
                    result.append(node.id)
                }
            }
        }
        walk(nil)
        result += state.children(of: .temporary(spaceID)).map(\.id)
        return result
    }

    /// `leafOrder` without easels: the order ⌘1 to ⌘9 and next and previous tab walk, which name tabs.
    var tabOrder: [NodeID] { leafOrder.filter { state.nodes[$0]?.kind != .easel } }

    /// Whether `leafOrder` (`tabOrder` with `tabsOnly`) holds at least `count` items, without building it: the
    /// empty-page placeholder and menu validation ask this on every redraw and key press, and building the order
    /// sorts the whole kept tree. Stops as soon as it has counted enough.
    func hasLeaves(atLeast count: Int, tabsOnly: Bool = false) -> Bool {
        guard count > 0 else { return true }
        let state = self.state
        let favorites = Container.favorites(profileID), kept = Container.kept(spaceID), temporary = Container.temporary(spaceID)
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
                    shown = folder.isExpanded
                    parent = folder.parentID
                }
                guard shown else { continue }
            default:
                continue
            }
            if tabsOnly && node.kind == .easel { continue }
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
        sidebarLook?.reload()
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

    /// Keeps the sidebar from being dragged wider than this window may show it (`SidebarWidth`). The limit is
    /// set on the sidebar's own view, which is narrower than its column by the margin the system keeps around
    /// a sidebar, so the column itself stops at the cap.
    func updateSidebarLimits() {
        if !sidebarItem.isCollapsed, sidebar.isViewLoaded, sidebar.view.frame.width >= SidebarViewController.minimumWidth - 0.5 {
            let margin = sidebarWidth - sidebar.view.frame.width
            if (0...32).contains(margin) { sidebarMargin = margin }
        }
        let cap = CGFloat(SidebarWidth.maximum(inWindowOfWidth: contentWidth))
        let thickness = max(SidebarViewController.minimumWidth, cap - sidebarMargin)
        if sidebarItem.maximumThickness != thickness { sidebarItem.maximumThickness = thickness }
    }

    /// Puts the divider where the space's stored width is shown in this window (at least the shell's narrowest,
    /// at most its widest for a window this wide). Setting the divider is not a resize by the person, so it
    /// never writes that width back.
    func applySidebarWidth() {
        updateSidebarLimits()
        let shown = shownSidebarWidth(space.settings.sidebarWidth)
        if !sidebarItem.isCollapsed, abs(sidebarWidth - shown) > 0.5, !splitController.isUserResizing {
            splitController.splitView.setPosition(shown, ofDividerAt: 0)
        }
        peek.updateWidth()
    }

    /// The sidebar column's width: where the divider sits.
    var sidebarWidth: CGFloat {
        splitController.splitView.arrangedSubviews.first?.frame.width ?? sidebar.view.frame.width
    }

    private func sidebarWasResized() {
        if shownSplit != nil { updateWindowMinimumSize() }
        // The width and its space as they are now: a space switch before the save must not change either (D08).
        // AppKit reports layout's own frame changes of the split view as divider moves too, so the latest width
        // reported wins, as when the timer read the width it found. Never more than the widest this window shows.
        updateSidebarLimits()
        let width = min(sidebarWidth.rounded(), SidebarWidth.maximum(inWindowOfWidth: contentWidth))
        sidebar.widthDragged(SpaceSettings.sidebarWidthRange.clamp(width), in: spaceID)
    }

    /// Saves a dragged sidebar width to `space`, unless it is the width already shown there.
    func saveSidebarWidth(_ width: Double, for space: SpaceID) {
        guard var settings = state.spaces[space]?.settings else { return }
        // Compared with the width as shown, so a stored width narrower than the narrowest shown one, or wider
        // than the widest, is rewritten only when the person moved the divider somewhere else.
        guard abs(shownSidebarWidth(settings.sidebarWidth) - width) >= 1 else { return }
        settings.sidebarWidth = width
        application.perform([.updateSpaceSettings(space, settings)], in: self)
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
        guard state.spaces[id] != nil else { return }
        if id != spaceID { sidebar.addressField.abandonEditing() }
        defer { commandBar?.revalidateSiteCompletion() }
        // A width dragged in this space is saved to it before another one shows.
        sidebar.spaceWillChange(changing: id != spaceID)
        // A share dragged in this space is saved to this space's split before another one shows.
        saveSplitResize()
        discardUntouchedBlankTabs()
        let previousProfile = profileID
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
        application.perform([.selectSpace(id)], in: self)
        restoreSelection()
        focusExtensionWindow()
    }

    /// Selects `preferred` (what a window reopened at launch showed), else what this window last showed in the
    /// space, else the space's remembered tab, loading it, or shows the space's empty state. A candidate another
    /// window shows is passed over. `staged` leaves the shown pages without web views for `createStagedPages()`.
    func restoreSelection(staged: Bool = false, preferring preferred: NodeID? = nil) {
        let candidates = [preferred, lastShown[spaceID], space.selectedNodeID].compactMap { $0 }
        if let remembered = candidates.first(where: { id in
            guard let node = state.nodes[id], isVisible(node) else { return false }
            return !(node.kind == .webApp && node.displayMode == .window)
                && (application.liveTabs[id].map { $0.host === self || $0.host == nil } ?? true)
        }) {
            // Safe mode (`LaunchRecovery`) restores the selection without its page.
            select(node: remembered, activate: false, staged: staged || application.holdsRestore)
        } else {
            syncWithState()
            if !hasLeaves(atLeast: 1) { focusAddressField(revealingSidebar: false) }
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
            // a blank page left untouched, in any pane.
            let split = state.splitViews[spaceID]
            let staysInSplit = split.map { split in split.contains(id) && selectedNodeID.map(split.contains) == true } ?? false
            if !staysInSplit { discardUntouchedBlankTabs() }
        }
        guard state.nodes[id] != nil else { return }
        let discarded = state.nodes.count != nodeCountBefore
        selectedNodeID = id
        if activate { application.perform([.activate(id)], in: self, refresh: false) }
        if node.kind == .easel {
            showSelectedEasel(previousSelection: previousSelection, discarded: discarded)
            return
        }
        guard let tab = application.liveTab(for: id, host: self) else { return }
        take(tab)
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

    /// Gives the address field keyboard focus. An explicit request (⌘L, ⌘T) shows a collapsed
    /// sidebar first; otherwise a hidden field is left alone, so nothing is typed out of sight.
    func focusAddressField(revealingSidebar: Bool) {
        if sidebarItem.isCollapsed {
            guard revealingSidebar else { return }
            sidebarItem.isCollapsed = false
            window?.contentView?.layoutSubtreeIfNeeded()
        }
        sidebar.addressField.focus()
    }

    /// Gives the shown page keyboard focus, if a page is shown in this window, or its dialog while the
    /// page waits on one. In a split view that is the page of the side with the focus.
    func focusShownPage() {
        guard let window, let webView = selectedTab?.pageView, webView.window === window, !webView.isHidden else { return }
        if focusedPane.focusShownDialog() { return }
        window.makeFirstResponder(webView.keyView)
    }

    public func select(_ tab: BrowserTab) { select(node: tab.nodeID) }

    /// Shows a tab or web app found by the command bar or the address field's suggestions, switching
    /// to its space first when it is in another. The target is made its space's remembered page
    /// before the switch so the switch loads it and not some other page.
    func showFound(node id: NodeID) {
        guard let node = state.nodes[id] else { return }
        if let space = node.container.spaceID, space != spaceID {
            application.perform([.activate(id)], in: self)
            // The space opens on the found item, not on the page this window last showed there.
            lastShown[space] = id
            show(space: space)
        }
        reveal(id)
        select(node: id)
    }

    /// Opens the closed folders holding the item, and the item itself when it is a folder, and
    /// scrolls its sidebar row into view.
    func reveal(_ id: NodeID) {
        var chain: [NodeID] = []
        var current: NodeID? = id
        while let node = current.flatMap({ state.nodes[$0] }) {
            if node.kind == .folder, !node.isExpanded { chain.insert(node.id, at: 0) }
            current = node.parentID
        }
        if !chain.isEmpty {
            application.perform(chain.map { .setFolderExpanded($0, true) }, in: self)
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
        (previous as? WebAppWindowController)?.releaseTab()
        (previous as? LittleWindowController)?.releaseTab()
        (previous as? BrowserWindowController)?.syncWithState()
    }

    /// A blank tab the person opened and left without typing anything is removed, not archived: the
    /// selected one, and the other pages of the split view on screen.
    private func discardUntouchedBlankTabs() {
        let others = selectedNodeID.flatMap { selected in shownSplit.map { $0.members.filter { $0 != selected } } } ?? []
        let candidates = [selectedNodeID].compactMap { $0 } + others
        let blank = candidates.filter(isUntouchedBlankTab)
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
            _ = application.liveTab(for: id, host: self)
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
        application.saveSessionNow(id)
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
        let order = leafOrder
        guard let index = order.firstIndex(of: id) else { return nil }
        let sameSection = order.filter { state.nodes[$0]?.container == state.nodes[id]?.container }
        if let i = sameSection.firstIndex(of: id) {
            if i + 1 < sameSection.count { return sameSection[i + 1] }
            if i > 0 { return sameSection[i - 1] }
        }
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

    /// Drops a visited-site completion on screen whose site the window's profile no longer remembers (it
    /// was cleared, or the window now shows another profile), putting back what was typed.
    func revalidateSiteCompletions() {
        sidebar.addressField.revalidateSiteCompletion()
        commandBar?.revalidateSiteCompletion()
    }

    /// Restores the newest archived tab of this profile, with its saved history.
    public func reopenClosedTab() {
        if linkPeek?.reopen() == true { return }
        guard let entry = state.archiveEntries(in: profileID).first else { return }
        let destination = entry.spaceID == spaceID ? nil : Location(.temporary(spaceID), index: 0)
        guard application.perform([.restoreArchived(entry.id, at: destination)], in: self) != nil else { return }
        select(node: entry.id)
    }

    var hasClosedTabs: Bool { linkPeek?.canReopen == true || !state.archiveEntries(in: profileID).isEmpty }

    /// Shows `url` in this window's Peek, over the page `source` shows.
    func openPeek(_ url: URL, from source: BrowserTab) {
        if linkPeek == nil { linkPeek = LinkPeek(browser: self) }
        linkPeek?.open(url, from: source)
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
        if tab === selectedTab {
            window?.title = tab.displayTitle
        }
    }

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

    /// A split and a Peek open beside or over the page on screen, so a page this window does not show offers tabs only.
    func linkMenuPlaces(for tab: BrowserTab) -> [PageContextMenu.Place] {
        pane(showing: tab) != nil ? [.newTab, .backgroundTab, .splitView, .peek] : [.newTab, .backgroundTab]
    }

    func tab(_ tab: BrowserTab, openInPeek url: URL) { openPeek(url, from: tab) }

    func tabRequestsClose(_ tab: BrowserTab) { close(tab) }

    /// A link clicked in a page shown here opens in a Peek when Loon > Links says so.
    func tab(_ tab: BrowserTab, peeks url: URL, shift: Bool) -> Bool {
        guard let node = state.nodes[tab.nodeID], pane(showing: tab) != nil else { return false }
        let fromKeptPage = node.container == .favorites(profileID) || node.container == .kept(spaceID)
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
        guard let window, window.isVisible else {
            completion(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                completion(response == .OK ? panel.urls : nil)
            }
        }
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
        for (id, tab) in application.liveTabs where tab.host === self {
            application.saveSessionNow(id)
            application.unload(id)
        }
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
    }
    public func windowWillExitFullScreen(_ notification: Notification) { nativeTransition = .fullScreen }
    public func windowDidFailToEnterFullScreen(_ window: NSWindow) { nativeTransitionDidEnd() }
    public func windowDidFailToExitFullScreen(_ window: NSWindow) { nativeTransitionDidEnd() }
    public func windowDidEnterFullScreen(_ notification: Notification) {
        sidebar.setBrowserFullscreen(true)
        pageArea.setFullScreen(true)
        peek.updateWindowButtons()
        updateWindowMinimumSize()
        nativeTransitionDidEnd()
    }
    public func windowDidExitFullScreen(_ notification: Notification) {
        sidebar.setBrowserFullscreen(false)
        pageArea.setFullScreen(false)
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
    /// Called before the sidebar is shown or hidden from the menu, ⌘S or a sidebar button.
    var willToggleSidebar: (() -> Void)?
    private(set) var isUserResizing = false

    override func viewDidLoad() {
        super.viewDidLoad()
        // Selector observers are removed automatically when the controller goes away.
        NotificationCenter.default.addObserver(self, selector: #selector(subviewsResized(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: splitView)
    }

    /// A window that is not on screen (a hidden run) shows nothing of the sidebar's animation, and AppKit's
    /// animated show there can leave the page area arranged as if the sidebar were still hidden, under it.
    /// So it toggles at once; a window on screen animates as always.
    override func toggleSidebar(_ sender: Any?) {
        willToggleSidebar?()
        guard view.window?.isVisible != true, let item = splitViewItems.first(where: { $0.behavior == .sidebar }) else {
            super.toggleSidebar(sender)
            return
        }
        item.isCollapsed.toggle()
    }

    @objc private func subviewsResized(_ notification: Notification) {
        onResize?()
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        isUserResizing = true
        onUserResize?()
        isUserResizing = false
    }
}

extension ClosedRange where Bound == Double {
    func clamp(_ value: Double) -> Double { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
