// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A direction to move the keyboard between the panes of a split.
enum SplitDirection: Equatable {
    case left, right, up, down
}

/// A change of the window's frame AppKit makes on its own: zooming or a full-screen change, in either direction.
enum NativeTransition { case zoom, fullScreen }

/// A proposed layout, not a tab or a store mutation. The last identity is reserved for typed input.
struct SplitPlacement {
    let space: SpaceID
    let previousMembers: [NodeID]?
    let layout: SplitView
}

/// The empty pane Open in Split View adds at once, before anything is chosen for it. The window shows its
/// placement's layout with the last pane empty; the store hears of it only when a choice fills it.
struct PendingPane {
    let placement: SplitPlacement
    /// The window's frame as last accounted for: when the pane was added, or after the pane grew it, or the person
    /// moved or resized it.
    var frame: NSRect
    /// How far the pane's own growth moved the window's left and top edges and widened and heightened it. Cancelling
    /// takes back exactly this, so a move or resize the person made, before or after, stays.
    var growth = (left: CGFloat(0), top: CGFloat(0), width: CGFloat(0), height: CGFloat(0))
    /// The placement's layout with any shares the person dragged while the pane waited; saved only with the choice.
    var layout: SplitView

    init(placement: SplitPlacement, frame: NSRect) {
        self.placement = placement
        self.frame = frame
        layout = placement.layout
    }

    /// The window grew to `new` to keep the panes' room: that growth is the pane's.
    mutating func grew(to new: NSRect) {
        growth.left += new.minX - frame.minX
        growth.top += new.maxY - frame.maxY
        growth.width += new.width - frame.width
        growth.height += new.height - frame.height
        frame = new
    }

    /// The person resized the window: cancelling keeps this size.
    mutating func resizedByPerson(to new: NSRect) {
        frame = new
        growth = (0, 0, 0, 0)
    }

    /// The window's `current` frame with the pane's growth taken back, or nil when it has none or `current` is not at
    /// the size accounted for (a size the person gave it since is theirs).
    func frameWithoutGrowth(of current: NSRect) -> NSRect? {
        guard growth != (0, 0, 0, 0), current.size == frame.size else { return nil }
        let size = NSSize(width: current.width - growth.width, height: current.height - growth.height)
        let top = current.maxY - growth.top
        return NSRect(x: current.minX - growth.left, y: top - size.height, width: size.width, height: size.height)
    }
}

/// Split view: two to four pages of the window's space together, two or three side by side or four in two
/// rows of two. The space's split (in the library) says which pages, in what order and how big; the window
/// shows it while one of them is selected, and the selected page is the pane with the keyboard. Every pane
/// shows the very same live page as its tab, so joining, leaving or reordering a split never reloads one.
extension BrowserWindowController {
    // MARK: Reading

    /// The pane whose page has the keyboard: the page shown alone, or one pane of the split.
    var focusedPane: ContentViewController {
        guard shownSplit != nil, let selected = selectedTab else { return content }
        return pageArea.panes.first { $0.shownTab === selected } ?? content
    }

    /// The pane showing `tab`, if it is on screen in this window.
    func pane(showing tab: BrowserTab) -> ContentViewController? {
        pageArea.panes.first { $0.shownTab === tab }
    }

    /// Where a page sits in this space's split view, shown or remembered, for its sidebar row.
    func splitPosition(of id: NodeID, in space: SpaceID? = nil) -> SplitPosition? {
        guard let split = state.splitViews[space ?? spaceID], let index = split.position(of: id) else { return nil }
        return SplitPosition(index: index, count: split.members.count)
    }

    /// The live page this window hosts for a node, if any.
    private func hostedTab(_ id: NodeID) -> BrowserTab? {
        application.liveTabs[id].flatMap { $0.host === self && !$0.isClosed ? $0 : nil }
    }

    /// The space's split view when its selected page is one of its pages and all of them are live here.
    private var splitToShow: SplitView? {
        guard let selected = selectedNodeID, let split = state.splitViews[spaceID], split.contains(selected),
              selectedTab != nil, split.members.allSatisfy({ hostedTab($0) != nil }) else { return nil }
        return split
    }

    /// Whether the selected page, and the split it belongs to, are on screen here exactly as the store says,
    /// so selecting it again has nothing to do.
    func isShowingSelection(_ id: NodeID) -> Bool {
        guard selectedNodeID == id, let tab = selectedTab, !tab.isClosed, pane(showing: tab) != nil else { return false }
        return shownSplit == splitToShow
    }

    /// The other browser windows on this space redraw after a split change committed without a redraw.
    private func syncOtherWindowsOnSpace() {
        for other in application.windows where other !== self && other.spaceID == spaceID { other.syncWithState() }
    }

    /// After a split change committed without a redraw that keeps the selection: the other windows on the space
    /// redraw, and this one shows its pages once and restates the rows of the pages that were or are in it.
    private func showSplitChange(from old: SplitView?) {
        syncOtherWindowsOnSpace()
        showPages()
        sidebar.updateRows((old?.members ?? []) + (state.splitViews[spaceID]?.members ?? []) + [selectedNodeID].compactMap { $0 })
    }

    // MARK: Showing

    /// Shows the selected page, with the other pages of its space's split view when it is one of them. A
    /// window too small for every pane shows the focused page alone and says so.
    /// - Parameter staged: true shows the panes without creating the pages they do not have yet (a staged
    ///   restore creates them after the window shows).
    func showPages(staged: Bool = false) {
        guard !isShowingPages else { return }
        // In safe mode (`LaunchRecovery`) a redraw never creates a page; a click on its row does.
        let staged = staged || application.holdsRestore
        let showPagesInterval = FlowTrace.begin("ShowPages")
        defer { FlowTrace.end(showPagesInterval) }
        var abandoned: PendingPane?
        var launcherHadKeyboard = false
        // After the pages are drawn, so the window's minimum size no longer holds the empty pane's room, and after
        // `isShowingPages` clears: the resize that takes back the growth must draw the pages for the window's returned
        // size before the page shown takes the keyboard, and the guard would skip that redraw.
        defer {
            if let abandoned {
                takeBackGrowth(of: abandoned)
                // The launcher that went with the pane had the keyboard: the page shown now takes it.
                if launcherHadKeyboard { focusShownPage() }
            }
        }
        isShowingPages = true
        defer { isShowingPages = false }
        if let pending = pendingPane, let window {
            let current = isCurrent(pending)
            if !current || !makeRoom(for: pending.layout) {
                abandoned = pending
                if let bar = commandBar, bar.addingPane != nil { launcherHadKeyboard = bar.hasKeyboard }
                dropPendingPane()
                if current { showAddPaneSizeNotice() }
            } else if window.frame.size != pendingPane?.frame.size, nativeTransition == nil, !isZoomedOrFullScreen {
                // Growth for the empty pane, on opening or a later refit such as showing the sidebar, is the pane's to
                // take back. The resize notification may already have counted it; counting from the accounted frame
                // keeps it from being counted twice. Zoom and full screen are passing frames (`splitDidResize`).
                pendingPane?.grew(to: window.frame)
            }
        }
        if let pending = pendingPane {
            showPending(pending, staged: staged)
            return
        }
        var split = splitToShow
        let fits = split.map(makeRoom(for:)) ?? true
        if !fits {
            if !isSplitTooNarrow {
                let title = selectedTab?.displayTitle ?? "this page"
                sidebar.showNotice(Self.tooNarrowNotice(title, pages: split?.members.count ?? 2), style: .info, duration: 8)
            }
            split = nil
        } else if isSplitTooNarrow, sidebar.noticeView.text?.hasPrefix(Self.tooNarrowNoticeStart) == true {
            // Big enough again: the notice no longer tells the truth.
            sidebar.noticeView.hide()
        }
        isSplitTooNarrow = !fits
        shownSplit = split
        for pane in pageArea.panes { pane.isWaitingForPage = false }
        if var split {
            // Shares dragged moments ago and not yet saved win over the stored ones.
            if let held = heldShares(for: split, in: spaceID) { split = held }
            showEaselIfSelected(false)
            pageArea.showSplit(split)
            let panes = pageArea.panes
            for (index, pane) in panes.enumerated() {
                pane.apply(space.settings)
                pane.position = SplitPosition(index: index, count: panes.count)
                pane.isFocusedPane = selectedNodeID == split.members[index]
            }
            // In reading order: a page moving to an earlier pane leaves its old one free first.
            for (pane, id) in zip(panes, split.members) { pane.show(hostedTab(id), placeholder: placeholder, createsPage: !staged) }
        } else {
            // Shares dragged just before the split left the screen (another tab selected, a window too
            // small) are kept, not dropped with the pending save.
            saveSplitResize()
            pageArea.showSingle()
            content.position = nil
            content.isFocusedPane = true
            if showEaselIfSelected(true) {
                content.show(nil, placeholder: .nothingSelected, createsPage: false)
            } else {
                content.show(selectedTab, placeholder: placeholder, createsPage: !staged)
            }
        }
        finishShowingPages()
    }

    private func finishShowingPages() {
        content.followExtensionActionsTab()
        updateWindowMinimumSize()
        commandBar?.updatePlacement()
        shownPagesDidChange()
    }

    /// Puts the selected easel's canvas over the page area when `allowed` and an easel is selected, and takes
    /// it away otherwise, saving a note still being typed. Returns whether a canvas shows.
    @discardableResult
    private func showEaselIfSelected(_ allowed: Bool) -> Bool {
        guard allowed, let id = selectedEaselID else {
            if content.shownEasel != nil {
                easel?.saveTextNow()
                content.showEasel(nil)
            }
            return false
        }
        content.showEasel(easelController(showing: id).view)
        return true
    }

    /// The pages of the split the pane was added to (or the selected page alone) and the empty pane after them.
    private func showPending(_ pending: PendingPane, staged: Bool) {
        if isSplitTooNarrow, sidebar.noticeView.text?.hasPrefix(Self.tooNarrowNoticeStart) == true { sidebar.noticeView.hide() }
        isSplitTooNarrow = false
        // The store's split, unchanged: commands and the sidebar still read the pages it has.
        shownSplit = splitToShow
        let layout = pending.layout
        showEaselIfSelected(false)
        pageArea.showSplit(layout)
        let panes = pageArea.panes
        for (index, pane) in panes.enumerated() {
            let waiting = index == panes.count - 1
            pane.apply(space.settings)
            pane.position = SplitPosition(index: index, count: panes.count)
            pane.isFocusedPane = !waiting && selectedNodeID == layout.members[index]
            pane.isWaitingForPage = waiting
        }
        for (pane, id) in zip(panes, layout.members) {
            if pane.isWaitingForPage {
                pane.show(nil, placeholder: .nothingSelected)
            } else {
                pane.show(hostedTab(id), placeholder: placeholder, createsPage: !staged)
            }
        }
        finishShowingPages()
    }

    /// Whether the pages the empty pane was added beside are still the ones on screen: the same space, its
    /// split unchanged, one of them selected and every one live here.
    private func isCurrent(_ pending: PendingPane) -> Bool {
        let placement = pending.placement
        let pages = placement.layout.members.dropLast()
        return placement.space == spaceID && selectedNodeID.map(pages.contains) == true
            && state.splitViews[spaceID]?.members == placement.previousMembers
            && pages.allSatisfy { hostedTab($0) != nil }
    }

    /// The empty pane, while one waits for its page.
    var waitingPane: ContentViewController? {
        pendingPane == nil ? nil : pageArea.panes.last.flatMap { $0.isWaitingForPage ? $0 : nil }
    }

    /// Forgets the empty pane without drawing again, closing a launcher that was choosing for it.
    private func dropPendingPane() {
        pendingPane = nil
        if commandBar?.addingPane != nil { commandBar?.close(restoringFocus: false) }
        // Shares dragged before the pane was added were held, not saved, while it waited; they save as usual now.
        if pendingSplitShare != nil { scheduleSplitSave() }
    }

    /// Escape in its launcher, or its ×: the empty pane goes, the pages and shares are as they were, and a window
    /// the pane grew returns to its size. Nothing was saved, so nothing is undone in the store.
    func cancelPendingPane() {
        guard let pending = pendingPane else { return }
        dropPendingPane()
        showPages()
        takeBackGrowth(of: pending)
    }

    /// Takes back the empty pane's growth and autosaves the frame again; while the window is zoomed or full screen,
    /// or on its way, both wait until it is back at its windowed frame, which still holds the growth.
    private func takeBackGrowth(of pending: PendingPane) {
        guard window != nil else { return }
        if nativeTransition != nil || isZoomedOrFullScreen {
            growthAwaitingWindowedFrame = pending
            return
        }
        unwindGrowth(of: pending)
        releaseFrameAutosave()
    }

    /// Whether the window sits zoomed or full screen. AppKit's `isZoomed` alone also holds for a window that is simply
    /// at its largest size (its frame equals its standard frame, as when its maximum is below its minimum), which is
    /// not a zoom the person asked for; a zoom counts only when one ended there (`zoomedByTransition`).
    var isZoomedOrFullScreen: Bool {
        guard let window else { return false }
        return (zoomedByTransition && window.isZoomed) || window.styleMask.contains(.fullScreen)
    }

    /// The window settled after a zoom or a full-screen change. Its windowed frame is then accounted from the one it
    /// left: at the accounted size, the pane's growth stays its own; at another (the pane was added while zoomed or
    /// full screen), that frame is the person's. Growth the panes need beyond it, which AppKit may already have made
    /// by returning the window at its minimum size, is the pane's (`splitDidResize`); a larger size whose frame left
    /// already held the panes is the person's.
    func nativeTransitionDidEnd() {
        nativeTransition = nil
        zoomedByTransition = window?.isZoomed ?? false
        if let window, !isZoomedOrFullScreen {
            if let pending = pendingPane, pending.frame != window.frame {
                let left = lastWindowedFrame ?? window.frame
                if pending.frame.size == window.frame.size {
                    pendingPane?.frame = window.frame
                } else if pending.frame.size == left.size {
                    pendingPane?.frame = left
                } else {
                    pendingPane?.resizedByPerson(to: left)
                }
            }
            lastWindowedFrame = nil
        }
        splitDidResize()
    }

    /// Growth parked while the window was zoomed or full screen, once it is windowed again however it got there (a
    /// zoom, a drag, tiling) or it closes: taken back while the window is still at the frame that holds it, and the
    /// frame autosaved again either way.
    func settleAwaitingGrowth(closing: Bool = false) {
        guard window != nil, let waiting = growthAwaitingWindowedFrame,
              closing || (nativeTransition == nil && !isZoomedOrFullScreen) else { return }
        growthAwaitingWindowedFrame = nil
        if !closing { unwindGrowth(of: waiting) }
        releaseFrameAutosave()
    }

    /// While the empty pane waits, the window's frame is not autosaved: the size it grew by for the pane is
    /// temporary until a choice, and another window or the next launch would read it.
    private func holdFrameAutosave() {
        guard heldFrameAutosaveName == nil, let window, !window.frameAutosaveName.isEmpty else { return }
        heldFrameAutosaveName = window.frameAutosaveName
        window.setFrameAutosaveName("")
    }

    /// Autosaves the frame again, saving it as it is now: back at its size when the pane went, or grown when it
    /// was filled.
    private func releaseFrameAutosave() {
        guard let name = heldFrameAutosaveName, let window else { return }
        heldFrameAutosaveName = nil
        // AppKit refuses a name another window holds; that window's frame is then the one saved.
        if window.setFrameAutosaveName(name) { window.saveFrame(usingName: name) }
    }

    /// Takes back the size the window grew by for the empty pane, keeping where the person moved it, and any size
    /// they gave it, before or after.
    private func unwindGrowth(of pending: PendingPane) {
        guard let window, let frame = pending.frameWithoutGrowth(of: window.frame) else { return }
        window.setFrame(frame, display: window.isVisible)
    }

    /// The frame the next launch reopens the window at (`placement`): the windowed one while it is full screen, and
    /// without the growth of an empty pane, which is never saved as its frame.
    var restorableFrame: NSRect {
        guard let window else { return .zero }
        let frame = window.styleMask.contains(.fullScreen) ? lastWindowedFrame ?? window.frame : window.frame
        guard let pending = pendingPane ?? growthAwaitingWindowedFrame else { return frame }
        return pending.frameWithoutGrowth(of: frame) ?? frame
    }

    private func showAddPaneSizeNotice() {
        if sidebarItem.isCollapsed {
            pageArea.sizeNotice.show(Self.addPaneSizeNotice, style: .info)
        } else {
            sidebar.showNotice(Self.addPaneSizeNotice, style: .info)
        }
    }

    /// Opens the launcher over the empty pane again, after a click elsewhere closed it.
    func reopenPendingLauncher() {
        guard let pending = pendingPane else { return }
        if commandBar == nil { commandBar = CommandBarController(browser: self) }
        guard let bar = commandBar, bar.addingPane == nil else { return }
        // The ordinary launcher (⌘T) gives way to the one that fills the waiting pane.
        if bar.isOpen { bar.close(restoringFocus: false) }
        bar.show(adding: pending.placement)
    }

    static let tooNarrowNoticeStart = "This window is too narrow to show"

    static func tooNarrowNotice(_ title: String, pages: Int = 2) -> String {
        let all = pages == 2 ? "both pages" : "all \(pages) pages"
        return "\(tooNarrowNoticeStart) \(all), so only “\(title)” shows. Make the window bigger, or hide the sidebar, to see them."
    }

    /// Hosts the other pages of the space's split view here when `id` is one of them, moving them from
    /// another window if they are shown there. Returns those pages' nodes.
    @discardableResult
    func takeSplitMembers(of id: NodeID) -> [NodeID] {
        guard let split = state.splitViews[spaceID], split.contains(id) else { return [] }
        var taken: [NodeID] = []
        for other in split.members where other != id {
            guard let node = state.nodes[other], isVisible(node), let tab = application.liveTab(for: other, host: self) else { continue }
            take(tab)
            taken.append(other)
        }
        return taken
    }

    /// After the window was resized: a split on screen that no longer has room for every pane's minimum
    /// gives way to the focused page alone (or the window grows, as selecting does), and a split shown alone
    /// for want of room comes back once it fits. Resizes that cross neither line do nothing.
    func splitDidResize() {
        guard let window else { return }
        func fits(_ split: SplitView, in frame: NSRect? = nil) -> Bool {
            let content = window.contentRect(forFrameRect: frame ?? window.frame).size
            let needed = sizeNeeded(for: split)
            return content.width >= needed.width - 0.5 && content.height >= needed.height - 0.5
        }
        settleAwaitingGrowth()
        if let pending = pendingPane {
            // The window is accounted once it settles (`nativeTransitionDidEnd`).
            if nativeTransition != nil { return }
            // Zoom and full screen are passing frames: leaving them returns to the windowed frame accounted here,
            // growth included, so they change nothing that cancelling takes back. A drag sets the size the window
            // goes back to when it ends (`windowWasResizedByPerson`).
            let frame = window.frame
            if !isZoomedOrFullScreen, !window.inLiveResize, frame.size != pending.frame.size {
                if frame.width >= pending.frame.width, frame.height >= pending.frame.height, !fits(pending.layout, in: pending.frame) {
                    // Growth the accounted frame needed for the panes' room is the pane's, taken back with it: Loon's
                    // own, or AppKit's when showing the sidebar makes it widen the window to the columns' minimums,
                    // which is counted before any room check below can drop the pane.
                    pendingPane?.grew(to: frame)
                } else if fits(pending.layout) {
                    // A size the person gave it without a drag, such as tiling it.
                    windowWasResizedByPerson()
                }
            }
            if !fits(pending.layout) { return showPages() }
        } else if isSplitTooNarrow {
            if let split = splitToShow, fits(split) { showPages() }
        } else if let split = shownSplit, !fits(split) {
            showPages()
        }
    }

    /// The person resized the window while an empty pane waits: that size is the one cancelling goes back to.
    func windowWasResizedByPerson() {
        guard nativeTransition == nil, let frame = window?.frame, pendingPane != nil else { return }
        pendingPane?.resizedByPerson(to: frame)
    }

    /// The window moved: a move alone is the person's and stays when a waiting pane goes. A move that changed the
    /// size since it was accounted, as dragging a zoomed window out of zoom does, is accounted as a resize, and a
    /// move that leaves zoom settles growth parked while it was zoomed.
    func windowWasMoved() {
        guard nativeTransition == nil, let frame = window?.frame else { return }
        guard let pending = pendingPane, frame.size == pending.frame.size else { return splitDidResize() }
        pendingPane?.frame = frame
    }

    /// The size the window's content needs for the sidebar (when shown) and every pane of `split`; with
    /// `contentWidth`, in a window that wide, where the sidebar may show wider (`SidebarWidth`).
    private func sizeNeeded(for split: SplitView, contentWidth: CGFloat? = nil) -> NSSize {
        // The wider Library is only visiting: the panes give it their room, and the window keeps its size.
        let now = shelf?.isDrawn == true ? CGFloat(shownSidebarWidth(state.sidebar.width)) : sidebarWidth
        let shown = contentWidth.map { max(now, CGFloat(SidebarViewController.shownWidth(state.sidebar.width, inWindowOfWidth: $0))) }
        let sidebar = sidebarItem.isCollapsed ? 0 : (shown ?? now) + splitController.splitView.dividerThickness
        return NSSize(width: sidebar + PageAreaController.minimumWidth(for: split.members.count) + pageArea.horizontalInset,
                      height: PageAreaController.minimumHeight(for: split.members.count) + pageArea.verticalInset)
    }

    /// The window's frame grown, within its screen, until every pane of `split` fits; nil when it cannot. Only
    /// calculates: `makeRoom` applies it.
    private func fittingFrame(for split: SplitView, in window: NSWindow) -> NSRect? {
        var needed = sizeNeeded(for: split)
        let content = window.contentRect(forFrameRect: window.frame).size
        guard content.width < needed.width || content.height < needed.height else { return window.frame }
        guard !window.styleMask.contains(.fullScreen) else { return nil }
        var frame = window.frame
        // A wider window shows the sidebar wider again, which takes from the panes: grow until both fit.
        for _ in 0..<4 {
            let wider = sizeNeeded(for: split, contentWidth: max(content.width, needed.width))
            if wider.width <= needed.width + 0.5 { break }
            needed.width = wider.width
        }
        let extra = NSSize(width: max(0, needed.width - content.width), height: max(0, needed.height - content.height))
        frame.size.width += extra.width
        frame.size.height += extra.height
        frame.origin.y -= extra.height
        var limit = window.maxSize
        if let screen = window.screen {
            limit.width = min(limit.width, screen.visibleFrame.width)
            limit.height = min(limit.height, screen.visibleFrame.height)
        }
        guard frame.width <= limit.width, frame.height <= limit.height else { return nil }
        if let visible = window.screen?.visibleFrame {
            if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
        }
        return frame
    }

    /// Makes the window bigger, within its screen, so every pane fits; false, with the window as it was, when
    /// they cannot.
    private func makeRoom(for split: SplitView) -> Bool {
        guard let window else { return true }
        guard let frame = fittingFrame(for: split, in: window) else { return false }
        let before = window.frame
        if frame == before { return true }
        window.setFrame(frame, display: window.isVisible)
        // Measured after the resize, which set the sidebar's width for the new window.
        let needed = sizeNeeded(for: split)
        let now = window.contentRect(forFrameRect: window.frame).size
        guard now.width >= needed.width - 0.5 && now.height >= needed.height - 0.5 else {
            window.setFrame(before, display: window.isVisible)
            return false
        }
        return true
    }

    /// While a split shows, the window cannot be made smaller than its panes need; the page area keeps that
    /// width when the sidebar is dragged wider.
    func updateWindowMinimumSize() {
        guard let window else { return }
        let base = Self.minimumWindowSize
        let shown = pendingPane?.layout ?? shownSplit
        let needed = shown.map { sizeNeeded(for: $0) } ?? .zero
        let minSize = NSSize(width: max(base.width, needed.width), height: max(base.height, needed.height))
        let thickness = (shelf?.isDrawn == true ? nil : shown).map { PageAreaController.minimumWidth(for: $0.members.count) + pageArea.horizontalInset }
            ?? NSSplitViewItem.unspecifiedDimension
        // Only real changes: setting either one makes AppKit lay the window out again.
        if window.contentMinSize != minSize { window.contentMinSize = minSize }
        if pageAreaItem.minimumThickness != thickness { pageAreaItem.minimumThickness = thickness }
    }

    // MARK: Focus

    /// Gives a pane of the split on screen the focus, as a click into it does.
    func focus(_ pane: ContentViewController) {
        guard shownSplit != nil, let tab = pane.shownTab, tab.nodeID != selectedNodeID, hostedTab(tab.nodeID) === tab else { return }
        select(node: tab.nodeID)
    }

    /// A real click into any pane of the split on screen focuses that pane before the click is handled. A click
    /// in the waiting pane, away from its ×, only opens its launcher: true says the click goes no further, since
    /// the launcher's results would otherwise take it as a choice.
    @discardableResult
    func noteMouseDown(_ event: NSEvent) -> Bool {
        // The peek floats over the cards: a click on it is the sidebar's, never the card's beneath.
        if peek.contains(windowPoint: event.locationInWindow, of: event.window) { return false }
        // Floating over the page, the Library goes back to the tabs at a click anywhere else, which does nothing more.
        if let shelf, shelf.isOpen, peek.isShown, event.window === window {
            shelf.close(restoringFocus: true)
            return true
        }
        if fullScreenCover.page != nil { return false }
        // The Peek covers the page area: a click on it or on the dimmed page is the Peek's.
        if linkPeek?.isOpen == true { return false }
        if let waiting = waitingPane, let window, event.window === window, commandBar?.isOpen != true,
           waiting.view.bounds.contains(waiting.view.convert(event.locationInWindow, from: nil)) {
            let remove = waiting.paneHeader?.remove
            guard remove.map({ !$0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }) ?? true else { return false }
            reopenPendingLauncher()
            return true
        }
        guard shownSplit != nil, let window, event.window === window, commandBar?.isOpen != true else { return false }
        for pane in pageArea.panes where pane.isViewLoaded && pane.view.window === window {
            let point = pane.view.convert(event.locationInWindow, from: nil)
            if pane.view.bounds.contains(point) {
                // Removing a background pane must not first select it and hand focus to its successor.
                if let remove = pane.paneHeader?.remove, remove.bounds.contains(remove.convert(event.locationInWindow, from: nil)) { return false }
                focus(pane)
                return false
            }
        }
        return false
    }

    // MARK: Commands

    /// A row's explicit destination keeps the remembered-split fallback in a small window. Without a
    /// destination, the empty pane is added at once, growing the window if it must, and the launcher opens in
    /// it; nothing is saved until a page is chosen for it.
    func openSplitView(with other: NodeID? = nil) {
        guard let selected = selectedNodeID, selectedTab != nil else { return }
        if pendingPane != nil {
            if other == nil { return reopenPendingLauncher() }
            cancelPendingPane()
        }
        if let other {
            guard other != selected, let node = state.nodes[other], isVisible(node),
                  let split = shownSplit.map({ $0.adding(other) }) ?? SplitView(leading: selected, trailing: other) else { return }
            _ = addPane(other, to: split)
            return
        }
        let previous = state.splitViews[spaceID]?.members
        let members = shownSplit?.members ?? (isSplitTooNarrow ? previous : nil) ?? [selected]
        guard members.count < SplitView.maximumPages else { return }
        let layout = SplitView(members: members + [NodeID()])
        guard let window, fittingFrame(for: layout, in: window) != nil else { return showAddPaneSizeNotice() }
        pageArea.sizeNotice.hide()
        if sidebar.noticeView.text == Self.addPaneSizeNotice { sidebar.noticeView.hide() }
        if commandBar == nil { commandBar = CommandBarController(browser: self) }
        if commandBar?.isOpen == true { commandBar?.close(restoringFocus: true) }
        // Opening saves nothing: shares dragged just before are held unsaved while the waiting grid shows its own, and
        // come back if the pane is cancelled; a choice saves the waiting grid's shares instead.
        splitSaveTimer?.invalidate()
        splitSaveTimer = nil
        let placement = SplitPlacement(space: spaceID, previousMembers: previous, layout: layout)
        pendingPane = PendingPane(placement: placement, frame: window.frame)
        if let waiting = growthAwaitingWindowedFrame {
            // A pane cancelled while the window is zoomed or full screen left growth for the windowed frame; this pane
            // takes it over, so it goes when this one does.
            growthAwaitingWindowedFrame = nil
            pendingPane?.frame = waiting.frame
            pendingPane?.growth = waiting.growth
        }
        holdFrameAutosave()
        showPages()
        guard pendingPane != nil else { return }
        commandBar?.show(adding: placement)
    }

    static let addPaneSizeNotice = "Not enough room for another pane. Make the window larger."

    func canChooseSplitTab(_ id: NodeID) -> Bool {
        canAddToSplit(id) && hostedTab(id).map { !$0.isBlank } == true
    }

    /// An address carries whether a person typed or completed it, so its commit counts as typed.
    enum PaneDestination { case tab(NodeID), address(URL, typed: Bool) }

    /// Recheck both the original context and the fit before applying the chosen destination. A stale
    /// chooser never silently becomes a regular new tab or replaces the page in an existing pane.
    func confirmPane(_ placement: SplitPlacement, destination: PaneDestination) -> String? {
        guard let window, let pending = pendingPane, pending.placement.layout.members == placement.layout.members,
              isCurrent(pending)
        else { return "The pages have changed. Close this chooser and try again." }
        guard fittingFrame(for: pending.layout, in: window) != nil else { return Self.addPaneSizeNotice }
        // The shares dragged while the empty pane waited are saved with the choice, in the same transaction.
        let layout = pending.layout
        let members: [NodeID], url: URL?, typed: Bool
        switch destination {
        case .tab(let id):
            guard canChooseSplitTab(id) else { return "That tab is no longer available." }
            members = layout.members.dropLast() + [id]
            url = nil
            typed = false
        case .address(let address, let typedAddress):
            members = layout.members
            url = address
            typed = typedAddress
        }
        guard let id = members.last else { return "No pane is available." }
        // Validated: the choice replaces the empty pane, and a store refusal leaves the pane waiting. The held
        // shares were for the pages without this pane; the saved split has its own.
        let heldShares = pendingSplitShare
        pendingPane = nil
        pendingSplitShare = nil
        guard addPane(id, to: SplitView(members: members, widths: layout.widths, topShare: layout.topShare), at: url, typed: typed) else {
            pendingPane = pending
            pendingSplitShare = heldShares
            return "Could not add this pane."
        }
        releaseFrameAutosave()
        return nil
    }

    /// One store transaction adds the live tab (or a new tab already addressed) and focuses it.
    func addPane(_ id: NodeID, to split: SplitView, at url: URL? = nil, typed: Bool = false) -> Bool {
        let splitOpen = FlowTrace.begin("SplitOpen")
        defer { FlowTrace.end(splitOpen) }
        let replaced = state.splitViews[spaceID]?.members.filter { !split.contains($0) } ?? []
        var commands: [Command] = []
        if let url {
            if typed { application.noteTypedLoad(url, for: id) }
            let temporary = state.children(of: .temporary(spaceID))
            let index = temporary.firstIndex { $0.id == selectedNodeID }.map { $0 + 1 } ?? 0
            commands.append(.openTab(id: id, url: url, title: "", at: Location(.temporary(spaceID), index: index)))
        }
        commands += [.setSplitView(spaceID, split), .activate(id)]
        guard application.perform(commands, in: self, refresh: false) != nil else {
            application.discardTypedLoad(for: id)
            return false
        }
        if let url { application.noteRequestedURL(url, for: id) }
        syncOtherWindowsOnSpace()
        select(node: id, activate: false)
        if !replaced.isEmpty { sidebar.updateRows(replaced) }
        focusShownPage()
        return true
    }

    /// Takes a page out of the space's split view; it stays open as a tab, and the split goes on with the
    /// others (two or more), or ends. The keyboard moves from it to the page that takes its place.
    func removeFromSplitView(_ id: NodeID) {
        // Shares dragged earlier, held while an empty pane waited, are saved first, so the edit starts from them.
        saveSplitResize()
        guard let split = state.splitViews[spaceID], split.contains(id) else { return }
        let hadPageFocus = keyboardIsInPageArea
        let next = id == selectedNodeID ? split.successor(of: id) : nil
        let remaining = split.removing([id])
        let cleanup: [Command] = isUntouchedBlankTab(id) ? [.deleteNode(id)] : []
        if let next {
            // One commit; selecting `next` then shows the split without the page, so the window is drawn once. Only
            // a blank page's removal takes its row away, which needs the whole redraw.
            guard application.perform([.setSplitView(spaceID, remaining), .activate(next)] + cleanup, in: self,
                                      refresh: !cleanup.isEmpty) != nil else { return }
            if cleanup.isEmpty { syncOtherWindowsOnSpace() }
            select(node: next, activate: false, staged: application.holdsRestore)
        } else {
            guard application.perform([.setSplitView(spaceID, remaining)] + cleanup, in: self, refresh: !cleanup.isEmpty) != nil else { return }
            if cleanup.isEmpty { showSplitChange(from: split) }
        }
        if hadPageFocus { focusShownPage() }
    }

    /// Puts each page of a two-page split on the other side, each keeping its width.
    func swapSplitSides() {
        saveSplitResize()
        guard let split = state.splitViews[spaceID], split.members.count == 2 else { return }
        let hadPageFocus = keyboardIsInPageArea
        guard application.perform([.setSplitView(spaceID, split.swapped)], in: self, refresh: false) != nil else { return }
        showSplitChange(from: split)
        if hadPageFocus { focusShownPage() }
    }

    /// Moves a page one place earlier or later in the split's reading order; it trades places with the page
    /// there, each place keeping its size.
    func movePane(_ id: NodeID, by offset: Int) {
        saveSplitResize()
        guard let split = state.splitViews[spaceID], let index = split.position(of: id),
              let moved = split.moving(at: index, by: offset) else { return }
        let hadPageFocus = keyboardIsInPageArea
        guard application.perform([.setSplitView(spaceID, moved)], in: self, refresh: false) != nil else { return }
        showSplitChange(from: split)
        if hadPageFocus { focusShownPage() }
    }

    /// Ends the space's split view. Every page stays open as a tab; the one with the keyboard stays on screen.
    func closeSplitView() {
        saveSplitResize()
        guard let split = state.splitViews[spaceID] else { return }
        let hadPageFocus = keyboardIsInPageArea
        guard application.perform([.setSplitView(spaceID, nil)], in: self, refresh: false) != nil else { return }
        showSplitChange(from: split)
        if hadPageFocus { focusShownPage() }
    }

    /// The pane next to the focused one in `direction`, if there is one.
    func splitNeighbour(_ direction: SplitDirection) -> NodeID? {
        guard let split = shownSplit, let selected = selectedNodeID, let index = split.position(of: selected) else { return nil }
        // The grid on screen: with an empty pane waiting it has one more pane, last, which has no page to focus.
        let rows = (pendingPane?.layout ?? split).rows
        guard let row = rows.firstIndex(where: { $0.contains(index) }), let column = rows[row].firstIndex(of: index) else { return nil }
        let position: Int?
        switch direction {
        case .left: position = column > 0 ? rows[row][column - 1] : nil
        case .right: position = column + 1 < rows[row].count ? rows[row][column + 1] : nil
        case .up: position = row > 0 ? rows[row - 1][min(column, rows[row - 1].count - 1)] : nil
        case .down: position = row + 1 < rows.count ? rows[row + 1][min(column, rows[row + 1].count - 1)] : nil
        }
        return position.flatMap { split.members.indices.contains($0) ? split.members[$0] : nil }
    }

    /// Moves the keyboard to the pane next to the focused one (its address field for a blank page).
    func focusSplitPane(_ direction: SplitDirection) {
        guard let target = splitNeighbour(direction) else { return }
        select(node: target)
        if !(selectedTab?.isBlank ?? true) { focusShownPage() }
    }

    /// Whether the keyboard is in the page area (a page, its dialog or find bar) rather than elsewhere.
    private var keyboardIsInPageArea: Bool {
        guard let responder = window?.firstResponder else { return false }
        let view = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? responder as? NSView
        return view.map { $0.isDescendant(of: pageArea.view) } ?? false
    }

    /// A divider was dragged: the new shares are saved once the dragging pauses.
    func splitWasResized(widths: [Double], topShare: Double) {
        if let pending = pendingPane {
            if widths.count == pending.layout.members.count {
                pendingPane?.layout = SplitView(members: pending.layout.members, widths: widths, topShare: topShare)
            }
            return
        }
        pendingSplitShare = (spaceID, shownSplit?.members ?? [], widths, topShare)
        scheduleSplitSave()
    }

    private func scheduleSplitSave() {
        splitSaveTimer?.invalidate()
        splitSaveTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSplitResize() }
        }
    }

    /// Saves dragged shares now, if some are waiting.
    func saveSplitResize() {
        splitSaveTimer?.invalidate()
        splitSaveTimer = nil
        guard let pending = pendingSplitShare else { return }
        pendingSplitShare = nil
        // Saved to the split they were dragged in, whatever this window shows now.
        guard let split = state.splitViews[pending.space], let resized = heldShares(for: split, in: pending.space, held: pending) else { return }
        let changed = zip(split.widths, resized.widths).contains { abs($0 - $1) > 0.0005 } || abs(split.topShare - resized.topShare) > 0.0005
        guard changed else { return }
        application.perform([.setSplitView(pending.space, resized)], in: self, refresh: false)
    }

    /// `split` at the shares dragged for it and not yet saved, if any. Pages closed, deleted or moved away since
    /// (shares are held while an empty pane waits) leave the dragged split as the store's own removal leaves any
    /// split, so the shares drawn and the shares saved are the same.
    private func heldShares(for split: SplitView, in space: SpaceID,
                            held: (space: SpaceID, members: [NodeID], widths: [Double], topShare: Double)? = nil) -> SplitView? {
        guard let held = held ?? pendingSplitShare, held.space == space else { return nil }
        var dragged = SplitView(members: held.members, widths: held.widths, topShare: held.topShare)
        if dragged.members.count != split.members.count,
           let pruned = dragged.removing(Set(held.members.filter { !split.contains($0) })), pruned.members == split.members {
            dragged = pruned
        }
        guard split.widths.count == dragged.widths.count else { return nil }
        return SplitView(members: split.members, widths: dragged.widths, topShare: dragged.topShare)
    }

    // MARK: Menu actions

    /// Tabs > Open in Split View (⌃⇧=) and the selected row's entry add the empty pane and open the launcher in it;
    /// another row's entry names its tab, which goes beside the selected page (or joins the split on screen) at once.
    @objc func openInSplitView(_ sender: Any?) {
        if performOnChosen(#selector(openInSplitView(_:)), sender) { return }
        let other = (sender as? NSMenuItem)?.representedObject as? NodeID
        openSplitView(with: other == selectedNodeID ? nil : other)
    }

    @objc func removeFromSplitViewAction(_ sender: Any?) { targetNode(sender).map(removeFromSplitView) }
    @objc func movePaneEarlier(_ sender: Any?) { targetNode(sender).map { movePane($0, by: -1) } }
    @objc func movePaneLater(_ sender: Any?) { targetNode(sender).map { movePane($0, by: 1) } }
    @objc func focusLeftSplitSide(_ sender: Any?) { focusSplitPane(.left) }
    @objc func focusRightSplitSide(_ sender: Any?) { focusSplitPane(.right) }
    @objc func focusSplitPaneAbove(_ sender: Any?) { focusSplitPane(.up) }
    @objc func focusSplitPaneBelow(_ sender: Any?) { focusSplitPane(.down) }
    /// ⌃⇧1 to ⌃⇧4: the keyboard goes to that pane of the split on screen, counted in the order the panes are drawn.
    @objc func focusSplitPaneByNumber(_ sender: NSMenuItem) {
        guard let split = shownSplit, split.members.indices.contains(sender.tag - 1) else { return }
        select(node: split.members[sender.tag - 1])
        if !(selectedTab?.isBlank ?? true) { focusShownPage() }
    }
    @objc func swapSplitSides(_ sender: Any?) { swapSplitSides() }
    @objc func closeSplitView(_ sender: Any?) { closeSplitView() }

    private var canAddSplitPane: Bool {
        selectedTab != nil && (shownSplit?.members.count ?? 0) < SplitView.maximumPages
    }

    private func canAddToSplit(_ id: NodeID) -> Bool {
        canAddSplitPane && id != selectedNodeID && state.splitViews[spaceID]?.contains(id) != true
            && state.splitViewMemberProblem(id, in: spaceID) == nil
    }

    /// The chooser lists this window's live pages, including ones in collapsed folders. Building
    /// the menu on demand keeps ordinary row and progress updates independent of the number of tabs.
    func sidebarSplitMenu() -> NSMenu {
        let menu = NSMenu(title: "Split View")
        menu.autoenablesItems = false
        let choose = NSMenuItem(title: shownSplit == nil ? "Split With Open Tab" : "Add Open Tab", action: nil, keyEquivalent: "")
        choose.identifier = .init("split.chooseTab")
        choose.image = Theme.symbol("rectangle.split.2x1", "Split View")
        let choices = NSMenu()
        let candidates = application.liveTabs.values.filter { $0.host === self && !$0.isClosed && canAddToSplit($0.nodeID) }
        func title(_ tab: BrowserTab) -> String { state.nodes[tab.nodeID]?.customTitle ?? tab.displayTitle }
        // Duplicate page titles are common. Give just those choices a native subtitle, never
        // including URL credentials, queries, fragments or the parent path of a local file.
        func location(_ tab: BrowserTab) -> String {
            guard let url = tab.url else { return "New Tab" }
            guard let host = url.host() else { return url.isFileURL ? url.lastPathComponent : tab.displayTitle }
            return host + (url.port.map { ":\($0)" } ?? "") + url.path()
        }
        let groups = Dictionary(grouping: candidates, by: title)
        for name in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let pages = groups[name] ?? []
            let sites = Dictionary(grouping: pages, by: location)
            for site in sites.keys.sorted() {
                // Creation identity breaks ties independently of load completion and dictionary order.
                let copies = (sites[site] ?? []).sorted { $0.nodeID.description < $1.nodeID.description }
                for (index, tab) in copies.enumerated() {
                    let entry = NSMenuItem(title: name, action: #selector(chooseSplitTab(_:)), keyEquivalent: "")
                    if pages.count > 1 { entry.subtitle = copies.count > 1 ? "\(index + 1) of \(copies.count) · \(site)" : site }
                    entry.target = self
                    entry.representedObject = tab.nodeID
                    entry.toolTip = site
                    choices.addItem(entry)
                }
            }
        }
        choose.submenu = choices
        choose.isEnabled = choices.numberOfItems > 0
        if !choose.isEnabled {
            if selectedTab == nil { choose.title = "Open a Tab to Split" }
            else if !canAddSplitPane { choose.title = "All Four Panes in Use" }
            else { choose.title = "No Other Open Tabs to Add" }
        }
        menu.addItem(choose)
        return menu
    }

    @objc private func chooseSplitTab(_ item: NSMenuItem) {
        guard let id = item.representedObject as? NodeID, hostedTab(id) != nil, canAddToSplit(id) else { return }
        openSplitView(with: id)
    }

    /// Whether a split view command can run now, for menu validation.
    func validateSplitCommand(_ item: NSMenuItem) -> Bool? {
        let split = state.splitViews[spaceID]
        switch item.action {
        case #selector(openInSplitView(_:)):
            if let other = item.representedObject as? NodeID, other != selectedNodeID { return canAddToSplit(other) }
            return canAddSplitPane
        case #selector(chooseSplitTab(_:)):
            guard let id = item.representedObject as? NodeID else { return false }
            return hostedTab(id) != nil && canAddToSplit(id)
        case #selector(focusLeftSplitSide(_:)): return splitNeighbour(.left) != nil
        case #selector(focusRightSplitSide(_:)): return splitNeighbour(.right) != nil
        case #selector(focusSplitPaneAbove(_:)): return splitNeighbour(.up) != nil
        case #selector(focusSplitPaneBelow(_:)): return splitNeighbour(.down) != nil
        case #selector(focusSplitPaneByNumber(_:)):
            return shownSplit.map { $0.members.indices.contains(item.tag - 1) } ?? false
        case #selector(swapSplitSides(_:)):
            return (item.representedObject == nil ? shownSplit : split)?.members.count == 2
        case #selector(closeSplitView(_:)):
            return item.representedObject == nil ? shownSplit != nil : split != nil
        case #selector(removeFromSplitViewAction(_:)):
            return targetNode(item).map { split?.contains($0) == true } ?? false
        case #selector(movePaneEarlier(_:)), #selector(movePaneLater(_:)):
            guard let id = targetNode(item), let split, let index = split.position(of: id) else { return false }
            return split.moving(at: index, by: item.action == #selector(movePaneEarlier(_:)) ? -1 : 1) != nil
        default:
            return nil
        }
    }
}

/// What is dropped on the page area, or ⌥-clicked: one page of the sidebar (a tab, kept tab, web app or
/// favorite), or a link, which opens as a new temporary tab.
enum SplitDropItem: Equatable {
    case page(NodeID)
    case link(URL)

    /// The item a drag carries: its sidebar pages (one is a page; several, such as a split row's, stay a
    /// group and are refused), else a web address. Nil for anything else, which the page itself may take.
    @MainActor static func dragged(_ pasteboard: NSPasteboard) -> [SplitDropItem]? {
        let ids = SidebarViewController.draggedNodeIDs(pasteboard)
        if !ids.isEmpty { return ids.map(SplitDropItem.page) }
        return SidebarViewController.draggedURL(pasteboard).map { [.link($0)] }
    }
}

/// What a drop at one of the page area's drop places would do.
enum SplitDropAnswer: Equatable {
    /// The split it would make or grow, the dropped page at its place.
    case split(SplitView)
    /// The page is already at that place: nothing to do, and nothing to say.
    case unchanged
    /// Why it cannot; nothing changes.
    case refused(String)
}

// MARK: - Dropping on the page and ⌥-click

extension BrowserWindowController {
    static let splitFullNotice = "A split view shows four pages at most."
    static let splitGroupNotice = "Drop one page at a time to split the view."

    /// What dropping `item` at drop place `index` would do: the page on screen alone has places 0 (left) and 1
    /// (right); a split of n pages has places 0 to n, before each page and after the last. A page already in the
    /// split moves to the place; any other joins it there, the split taking Loon's layout for its new count.
    /// Only calculates; `dropOnPage` applies it.
    func splitDropAnswer(_ items: [SplitDropItem], at index: Int) -> SplitDropAnswer {
        guard let item = items.first, items.count == 1 else { return .refused(Self.splitGroupNotice) }
        guard pendingPane == nil else { return .refused("Choose a page for the empty pane first.") }
        guard selectedEaselID == nil else { return .refused("An easel can’t be in a split view.") }
        guard let selected = selectedNodeID, selectedTab != nil else { return .refused("Open a page first, then drop beside it.") }
        let members = shownSplit?.members ?? [selected]
        guard (0...members.count).contains(index) else { return .unchanged }
        var placed = members
        let id: NodeID
        switch item {
        case .link:
            id = NodeID()
        case .page(let page):
            id = page
            if let problem = splitDropProblem(page) { return .refused(problem) }
            if let old = members.firstIndex(of: page) {
                guard members.count > 1 else { return .unchanged }
                placed.remove(at: old)
                let target = old < index ? index - 1 : index
                placed.insert(page, at: target)
                return placed == members ? .unchanged : .split(SplitView(members: placed))
            }
        }
        guard members.count < SplitView.maximumPages else { return .refused(Self.splitFullNotice) }
        placed.insert(id, at: index)
        let split = SplitView(members: placed)
        guard let window, fittingFrame(for: split, in: window) != nil else { return .refused(Self.addPaneSizeNotice) }
        return .split(split)
    }

    /// Why the sidebar page `id` cannot join this window's split view, in words, or nil when it can.
    private func splitDropProblem(_ id: NodeID) -> String? {
        guard let node = state.nodes[id] else { return "That item no longer exists." }
        switch node.kind {
        case .folder: return "A folder can’t be in a split view."
        case .easel: return "An easel can’t be in a split view."
        default: break
        }
        if let profile = state.profileID(ofNode: id), profile != profileID {
            return "A page from another profile can’t join this split view."
        }
        guard isVisible(node) else { return "Only this space’s pages can be in its split view." }
        if node.kind == .webApp, node.displayMode == .window {
            return "A web app that opens in its own window can’t be in a split view."
        }
        return state.splitViewMemberProblem(id, in: spaceID).map { BrowserApplication.describe($0) }
    }

    /// Drops `items` at drop place `index` of the page area: the same live page, or a new temporary tab for a
    /// link, takes that place and the keyboard, in one store transaction. A refusal says why and changes
    /// nothing.
    @discardableResult
    func dropOnPage(_ items: [SplitDropItem], at index: Int) -> Bool {
        switch splitDropAnswer(items, at: index) {
        case .unchanged:
            return false
        case .refused(let reason):
            showSplitRefusal(reason)
            return false
        case .split(let split):
            pageArea.sizeNotice.clearHint()
            switch items.first {
            case .link(let url):
                // The answer reserved a fresh identity for the link's tab at its place.
                guard let id = split.members.first(where: { state.nodes[$0] == nil }) else { return false }
                return addPane(id, to: split, at: url)
            case .page(let id):
                if let old = shownSplit, old.contains(id) {
                    // A page of the split moving to another place: the same pages, reordered, the moved one focused.
                    guard application.perform([.setSplitView(spaceID, split), .activate(id)], in: self, refresh: false) != nil else { return false }
                    if selectedNodeID != id { select(node: id, activate: false) }
                    showSplitChange(from: old)
                    focusShownPage()
                    return true
                }
                return addPane(id, to: split)
            case nil:
                return false
            }
        }
    }

    /// Says why a drop or ⌥-click made no split, over the page (and in the sidebar too when it shows, where a
    /// row was ⌥-clicked).
    func showSplitRefusal(_ reason: String, inSidebar: Bool = false) {
        if inSidebar, !sidebarItem.isCollapsed {
            sidebar.showNotice(reason, style: .refusal, duration: 4)
        } else {
            pageArea.sizeNotice.show(reason, style: .refusal, duration: 4)
        }
        NSAccessibility.post(element: pageArea.sizeNotice, notification: .announcementRequested,
                             userInfo: [.announcement: reason, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// ⌥-click on a sidebar row or favorite, as in Arc: its page opens in a split beside the page on screen (after
    /// the last page of a split), the same live page with no reload. A page already on screen takes the keyboard;
    /// with no page on screen it is simply shown. A refusal says why and changes nothing.
    func openBesideShownPage(_ id: NodeID) {
        if selectedNodeID == id || shownSplit?.contains(id) == true || selectedTab == nil || selectedEaselID != nil {
            return select(node: id)
        }
        let members = shownSplit?.members.count ?? 1
        if case .refused(let reason) = splitDropAnswer([.page(id)], at: members) { return showSplitRefusal(reason, inSidebar: true) }
        dropOnPage([.page(id)], at: members)
    }

    /// ⌥-click on a link in `tab`'s page, as in Arc: the link opens as a new temporary tab in a split, just after
    /// the page it was clicked in. A tab not on screen here opens it as an ordinary new tab.
    func openLinkBeside(_ tab: BrowserTab, url: URL) {
        let place = shownSplit.flatMap { $0.position(of: tab.nodeID) } ?? (shownSplit == nil && tab === selectedTab ? 0 : nil)
        guard tab.host === self, let place else {
            newTab(url: url, activate: true, after: tab)
            return
        }
        dropOnPage([.link(url)], at: place + 1)
    }
}
