// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

/// The command bar of one browser window, also its launcher (⌘T): a search field over at most five rows, as
/// in Arc. With nothing typed it lists the tabs most recently active in any space; typing lists the top hit, a
/// row that opens the typed text as an address or searches the web for it, the searches the profile's engine
/// suggests, then the best matching tabs, kept items and favorites, spaces and commands (`CommandBarSearch`). Return
/// does what clicking the entry in the sidebar (or the command's menu item) does, and every entry is looked
/// up again at that moment. Return with nothing typed and nothing chosen opens a blank tab with the address
/// field ready.
@MainActor
final class CommandBarController: NSObject {
    unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    let overlay = CommandBarView()
    private(set) var query = ""
    /// Every row that can be chosen, in the order listed.
    private(set) var rows: [CommandBarEntry] = []
    /// The open-or-search row; nil while nothing is typed.
    private(set) var action: CommandBarEntry?
    /// The row of the visited site completed in the field; nil while none is.
    private(set) var site: CommandBarEntry?
    /// The engine's suggestions listed for `query`: its own answer, or while that is on its way, those of an
    /// earlier answer that still start with what is typed.
    private(set) var suggestions: [String] = []
    /// The engine's answers while the bar is open, by the typed text they answer, so typing back over text asks
    /// nothing again.
    private var suggestionAnswers: [String: [String]] = [:]
    /// The request for `query`'s suggestions under way.
    private var suggestionRequest: Task<Void, Never>?
    /// Completes a visited site of the window's profile as it is typed.
    let siteCompletion = InlineSiteCompletion()
    /// The entry the selection follows when the results change.
    private(set) var selectedTarget: CommandBarEntry.Target?
    private(set) var addingPane: SplitPlacement?
    private weak var previousResponder: NSResponder?
    /// Where the card was last placed and the pane it is aimed at; nil while the bar is closed.
    private(set) var placement: LauncherLayout.Placement?

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init()
        overlay.field.delegate = self
        overlay.table.dataSource = self
        overlay.table.delegate = self
        overlay.table.target = self
        overlay.table.action = #selector(rowClicked)
        overlay.onDismiss = { [weak self] in self?.cancel() }
        overlay.onClickOutside = { [weak self] point in self?.clicked(outsideCardAt: point) }
        overlay.onOpenTyped = { [weak self] in self?.performRawInput() }
        // A switch between Light and Dark redraws the results in the colors readable in the new appearance.
        overlay.onInkChange = { [weak self] in
            guard let self, self.isOpen else { return }
            self.render()
        }
        overlay.onLayout = { [weak self] in self?.updatePlacement() }
        siteCompletion.complete(from: { [weak browser] in browser?.application }, profile: { [weak browser] in browser?.profileID })
    }

    var isOpen: Bool { overlay.superview != nil }

    /// The bar's view while it is open, for snapshots.
    var shownOverlay: NSView? { isOpen ? overlay : nil }

    /// The listed items of the profile: the rows without those of the typed text and the visited site.
    var results: [CommandBarEntry] { rows.filter(\.kind.isListedItem) }

    var selectedIndex: Int? {
        selectedTarget.flatMap { target in rows.firstIndex { $0.target == target } }
    }

    var selectedEntry: CommandBarEntry? { selectedIndex.map { rows[$0] } }

    // MARK: Opening and closing

    func toggle() {
        if isOpen { close(restoringFocus: true) } else { show() }
    }

    /// - Parameter text: what the field starts with, selected, so typing replaces it.
    func show(adding placement: SplitPlacement? = nil, text: String = "") {
        guard !isOpen, let window = browser.window else { return }
        guard browser.fullScreenPage == nil else {
            return browser.afterFullScreen { [weak self] _ in self?.show(adding: placement, text: text) }
        }
        browser.closeOverlays(except: overlay)
        addingPane = placement
        overlay.setAddingPane(placement != nil)
        previousResponder = Self.focusOwner(of: window)
        // Over the whole window, sidebar included, so all of it is shaded and a click anywhere outside the card
        // reaches the bar (`clicked(outsideCardAt:)`). The window's split view lays out only its sidebar and page area, so the overlay stays
        // a plain subview above them.
        let host = browser.splitController.splitView
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        // The overlay takes the window's size before the card is placed in it.
        host.layoutSubtreeIfNeeded()
        updatePlacement()
        setQuery(text)
        window.makeFirstResponder(overlay.field)
        overlay.field.currentEditor()?.selectAll(nil)
    }

    /// Places the card for the window as it is now: in the middle of the whole window, or inside the empty pane
    /// a split adds while that pane waits for its page. `LauncherLayout` decides where from the window's
    /// measurements; the view only applies it. The window calls this whenever the sidebar, the
    /// window or a pane changes size while the bar is open.
    func updatePlacement() {
        guard isOpen else { return }
        let bounds = overlay.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        // In the overlay's bounds, measured from its top left as the layout expects.
        func frame(of view: NSView) -> CGRect {
            let rect = overlay.convert(view.bounds, from: view)
            return CGRect(x: rect.minX, y: overlay.isFlipped ? rect.minY : bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let panes = browser.pageArea.panes
        let paneFrames: [CGRect]
        let target: Int?
        if addingPane != nil {
            // The empty pane is on screen, last in reading order, and the card goes inside it.
            paneFrames = panes.map { frame(of: $0.view) }
            target = paneFrames.indices.last
        } else {
            paneFrames = panes.map { frame(of: $0.view) }
            target = browser.shownSplit == nil ? nil : panes.firstIndex { $0.isFocusedPane }
        }
        let placed = LauncherLayout.placement(contentSize: bounds.size, paneFrames: paneFrames, focusedPane: target,
                                              staysOverPane: addingPane != nil)
        placement = placed
        overlay.place(card: placed.frame)
    }

    /// Closes the bar. A cancel puts keyboard focus back where it was; an activation focuses the
    /// page it shows instead.
    func close(restoringFocus: Bool) {
        guard isOpen, let window = browser.window else { return }
        // Only the bar's own focus goes with it; a control focused while it stayed open, such as the address
        // field with ⌘L, keeps the keyboard.
        if hasKeyboard { window.makeFirstResponder(nil) }
        overlay.removeFromSuperview()
        browser.dropSearchListIfUnused()
        searched = nil
        recent = nil
        overlay.field.stringValue = ""
        query = ""
        rows = []
        action = nil
        site = nil
        suggestionRequest?.cancel()
        suggestionRequest = nil
        suggestions = []
        suggestionAnswers = [:]
        siteCompletion.reset()
        selectedTarget = nil
        placement = nil
        addingPane = nil
        let previous = previousResponder
        previousResponder = nil
        if restoringFocus { restoreFocus(previous) }
    }

    /// Escape: closes the bar, and while it chooses for the empty pane Open in Split View added, removes that pane.
    func cancel() {
        let adding = addingPane != nil
        close(restoringFocus: true)
        if adding { browser.cancelPendingPane() }
    }

    /// A click outside the card closes the bar. While it chooses for the empty pane, a click in that pane keeps
    /// it open (its × removes the pane), and a click in another pane leaves the empty pane waiting and gives
    /// that pane the keyboard.
    private func clicked(outsideCardAt point: NSPoint) {
        guard addingPane != nil, let waiting = browser.waitingPane else { return close(restoringFocus: true) }
        func contains(_ view: NSView) -> Bool { view.bounds.contains(view.convert(point, from: nil)) }
        if let remove = waiting.paneHeader?.remove, contains(remove) { return cancel() }
        if contains(waiting.view) { return }
        guard let pane = browser.pageArea.panes.first(where: { $0 !== waiting && contains($0.view) }) else { return close(restoringFocus: true) }
        // The click itself never reaches the page under the shade, so the keyboard goes to that page here.
        close(restoringFocus: false)
        browser.focus(pane)
        browser.focusShownPage()
    }

    /// Gives keyboard focus back to `previous`, or to the shown page when it is no longer in the window.
    /// Focus that was on the page goes back through the page, so a dialog it now waits on gets it.
    private func restoreFocus(_ previous: NSResponder?) {
        guard let window = browser.window else { return }
        if let view = previous as? NSView, view.window === window, view.superview != nil,
           !(browser.selectedTab?.pageView.map { view.isDescendant(of: $0) } ?? false) {
            window.makeFirstResponder(view)
        } else if let responder = previous, !(responder is NSView) {
            window.makeFirstResponder(responder)
        } else {
            focusShownPage()
        }
    }

    /// Whether the bar's field, or another control in it, has keyboard focus.
    var hasKeyboard: Bool {
        guard let window = browser.window, let owner = Self.focusOwner(of: window) as? NSView else { return false }
        return owner.isDescendant(of: overlay)
    }

    /// The control that has keyboard focus, taking a field's editor for the field itself.
    private static func focusOwner(of window: NSWindow) -> NSResponder? {
        guard let responder = window.firstResponder else { return nil }
        if let text = responder as? NSTextView, text.isFieldEditor, let owner = text.delegate as? NSView { return owner }
        return responder === window ? nil : responder
    }

    /// Gives the shown page keyboard focus, if a page is shown.
    func focusShownPage() { browser.focusShownPage() }

    /// The page of the split on screen whose pane the launcher is aimed at: what the launcher opens takes that
    /// page's place there. Nil while the window shows no split.
    var targetMember: NodeID? {
        guard addingPane == nil, let index = placement?.targetPane, let split = browser.shownSplit, split.members.indices.contains(index) else { return nil }
        return split.members[index]
    }

    // MARK: Results

    func setQuery(_ text: String) {
        overlay.field.stringValue = text
        siteCompletion.reset(typed: text)
        showTyped(text)
    }

    /// Lists what matches `text`, the typed text without a completed site, which the field may show after it.
    private func showTyped(_ text: String) {
        query = text
        overlay.setNotice(nil)
        site = siteCompletion.completion.map(CommandBarSearch.siteEntry(for:))
        let typed = CommandBarSearch.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        suggestions = suggestionAnswers[text] ?? suggestions.filter { CommandBarSearch.fold($0).hasPrefix(typed) }
        (rows, action) = computeRows()
        requestSuggestions()
        // Nothing typed chooses nothing, so Return opens a blank tab; typing chooses the first row, the top hit.
        // Adding a pane, nothing typed chooses the first tab, the one shown last, so Return puts it in the split.
        if Self.isBlank(text) {
            selectedTarget = addingPane != nil ? rows.first { $0.kind == .tab }?.target : nil
        } else {
            selectedTarget = rows.first?.target
        }
        render()
    }

    static func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func computeRows() -> (rows: [CommandBarEntry], action: CommandBarEntry?) {
        let action = CommandBarSearch.action(for: query, input: browser.context.addressInput)
        if addingPane != nil {
            let tabs = browser.application.liveTabs.values.compactMap { tab -> CommandBarEntry? in
                guard browser.canChooseSplitTab(tab.nodeID) else { return nil }
                let node = browser.state.nodes[tab.nodeID]
                return CommandBarEntry(target: .node(tab.nodeID), kind: .tab,
                                       title: node?.customTitle ?? tab.displayTitle,
                                       location: browser.space.name, address: SplitPaneHeader.siteName(tab.url), isCurrentSpace: true,
                                       lastActiveAt: node?.lastActiveAt)
            }.sorted { lhs, rhs in
                // Most recently shown first, as the ⌘T launcher's Recent tabs, so the tab left last leads.
                let lhsDate = lhs.lastActiveAt ?? .distantPast, rhsDate = rhs.lastActiveAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                let order = lhs.title.localizedStandardCompare(rhs.title)
                if order != .orderedSame { return order == .orderedAscending }
                if case .node(let a) = lhs.target, case .node(let b) = rhs.target { return a.description < b.description }
                return false
            }
            // The completed site, its home page when it completed to one of its pages, every open tab that can join,
            // then the typed text's row; past five rows the list scrolls, since a tab left out could not be chosen
            // for the pane.
            let home = siteCompletion.completion.flatMap(CommandBarSearch.homeEntry(for:))
            return ((site.map { [$0] } ?? []) + (home.map { [$0] } ?? []) + CommandBarSearch.filter(tabs, query: query)
                    + (action.map { [$0] } ?? []), action)
        }
        let state = browser.state
        let revision = browser.application.store.stateRevision, shown = browser.selectedTab?.nodeID
        if Self.isBlank(query) {
            let key = RecentKey(revision: revision, space: browser.spaceID, shown: shown)
            if let recent, recent.key == key { return (recent.rows, action) }
            let rows = CommandBarSearch.recentTabs(in: state, profile: browser.profileID, currentSpace: browser.spaceID, shown: shown)
            recent = (key, rows)
            return (rows, action)
        }
        let key = SearchedKey(revision: revision, space: browser.spaceID, commands: browser.launcherCommands)
        if searched?.key != key {
            searched = Searched(key: key, rows: Array(browser.searchList.rows(with: key.commands)), words: [], matched: [])
        }
        let words = CommandBarSearch.searchWords(query)
        // A letter typed on at the end can only drop rows, so only the rows the text before it matched are read again.
        let candidates = searched.flatMap { CommandBarSearch.narrows($0.words, to: words) ? $0.matched : nil }
        let completion = siteCompletion.completion
        let visited = completion?.site.site
        let suggested = suggestsSearches(for: action) ? CommandBarSearch.suggestionEntries(suggestions, query: query) : []
        let pages = CommandBarSearch.historyPageEntries(browser.application.oftenPages.rows(in: browser.profileID), query: query,
                                                         completion: completion, listed: [])
        var matched: [Int] = []
        let rows = CommandBarSearch.typedRows(searched?.rows ?? [], among: candidates, query: query, site: site,
                                              home: completion.flatMap(CommandBarSearch.homeEntry(for:)), action: action,
                                              suggestions: suggested, pages: pages, shown: shown, matched: &matched) { entry in
            guard let visited, case .node(let id) = entry.target, let url = state.nodes[id]?.url else { return false }
            // Completed to an often visited page, only a tab showing that page stands for it.
            if let page = completion?.page { return url == page.url }
            return SiteMemory.site(of: url) == visited
        }
        searched?.words = words
        searched?.matched = matched
        return (rows, action)
    }

    /// The library as of a revision, as a window showing `space` searches it with `commands`.
    private struct SearchedKey: Equatable {
        var revision: Int
        var space: SpaceID
        var commands: [LauncherCommand]
    }
    /// The rows last searched, the words searched for and the indices of the rows that matched them.
    private struct Searched {
        var key: SearchedKey
        var rows: [SearchRow]
        var words: [String]
        var matched: [Int]
    }
    private var searched: Searched?

    private struct RecentKey: Equatable {
        var revision: Int
        var space: SpaceID
        var shown: NodeID?
    }
    /// The recent tabs nothing typed lists: the same until the library changes, the window shows another space or page.
    private var recent: (key: RecentKey, rows: [CommandBarEntry])?

    /// Whether the engine is asked for searches to suggest for the typed text, whose row is `action`: only for text
    /// that is searched rather than opened as an address, so no address typed here leaves the Mac before Return, and
    /// only while Settings > Privacy allows it. Not while choosing a pane's tab, where the list is the tabs that can join.
    private func suggestsSearches(for action: CommandBarEntry?) -> Bool {
        addingPane == nil && action?.kind == .searchWeb && browser.application.showsSearchSuggestions
    }

    /// Asks the engine for suggestions for the typed text, unless an answer for it is already here. An answer
    /// for text no longer typed is kept for when it is typed again but not shown. While the person has chosen
    /// another row than the first, the rows stay as they are, so the row they chose never moves under them; the
    /// answer shows with the next change of the typed text.
    private func requestSuggestions() {
        suggestionRequest?.cancel()
        suggestionRequest = nil
        let asked = query
        guard suggestsSearches(for: action), suggestionAnswers[asked] == nil else { return }
        let input = browser.context.addressInput
        let source = browser.application.searchSuggestions
        suggestionRequest = Task { [weak self] in
            let found = await source(asked, input)
            guard !Task.isCancelled, let self, isOpen, query == asked else { return }
            suggestionRequest = nil
            suggestionAnswers[asked] = found
            guard selectedTarget == nil || selectedTarget == rows.first?.target else { return }
            suggestions = found
            let (fresh, freshAction) = computeRows()
            guard fresh != rows else { return }
            (rows, action) = (fresh, freshAction)
            if selectedTarget != nil { selectedTarget = rows.first?.target }
            render()
        }
    }

    /// Recomputes the results after the store or a page title changed, keeping the selection on
    /// the same entry while it is still listed.
    func reload() {
        guard isOpen else { return }
        revalidateSiteCompletion()
        let fresh = computeRows()
        guard fresh.rows != rows || fresh.action != action else { return }
        let index = selectedIndex
        let hadSelection = selectedTarget != nil
        (rows, action) = fresh
        if hadSelection, selectedIndex == nil {
            let rows = rows
            selectedTarget = rows.isEmpty ? nil : rows[min(index ?? 0, rows.count - 1)].target
        }
        render()
    }

    /// A page row's short name, as its sidebar row shows it; nil for other rows and while it is worked out. Looked
    /// up only for rows drawn, so building and filtering the entries costs no more than before short names.
    private func shortName(of entry: CommandBarEntry) -> String? {
        guard case .node(let id) = entry.target, let node = browser.state.nodes[id] else { return nil }
        let tab = browser.application.liveTabs[id]
        let title = NodeCellView.title(of: node, tab: tab)
        guard title.isPageTitle else { return nil }
        return browser.context.displayNames.page(title: title.text, url: NodeCellView.pageURL(of: node, tab: tab))?.name
    }

    /// Short names arrived: the rows in view show them, keeping the selection.
    func displayNamesArrived() { reloadVisibleRows() }

    private func reloadVisibleRows() {
        guard isOpen else { return }
        let table = overlay.table
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
    }

    private var typedAddress: URL? {
        guard action?.kind == .openAddress, case .url(let url) = browser.context.addressInput.resolve(query) else { return nil }
        return url
    }

    private var fieldArtwork: NSImage? {
        if let url = completedSite?.homeURL { return siteIcon(for: url) }
        return artwork(for: typedAddress)
    }

    private func artwork(for url: URL?) -> NSImage? {
        browser.context.favoriteIcons.artwork(for: url).map { SiteIconPlate.image($0, on: overlay.ink.background) }
    }

    private func siteIcon(for url: URL?, rounded: Bool = false) -> NSImage {
        artwork(for: url) ?? Theme.monogram(for: url?.host(), size: CommandBarCell.iconSize, rounded: rounded)
    }

    /// An icon arriving changes no row's identity. Do not retype a completion or move the keyboard selection.
    func siteIconsArrived() {
        guard isOpen else { return }
        overlay.setSiteIcon(fieldArtwork)
        reloadVisibleRows()
    }

    private func render() {
        overlay.accent = browser.highlightColor
        overlay.setSiteIcon(fieldArtwork)
        let table = overlay.table, shown = table.numberOfRows
        if chosenFill != renderedFill || shown == 0 { return reloadAllRows() }
        // The rows already made are configured again, and only the difference in count is put in or taken out:
        // `reloadData` made every row's cell and row view again on each letter typed.
        table.beginUpdates()
        if rows.count > shown {
            table.insertRows(at: IndexSet(integersIn: shown..<rows.count), withAnimation: [])
        } else if rows.count < shown {
            table.removeRows(at: IndexSet(integersIn: rows.count..<shown), withAnimation: [])
        }
        table.endUpdates()
        let kept = min(shown, rows.count)
        if kept > 0 { table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<kept), columnIndexes: [0]) }
        overlay.showResults(rows: rows.count, query: query)
        syncSelection()
    }

    /// Makes every row's cell and row view again, as a new fill needs: a row view keeps the fill it was made with.
    func reloadAllRows() {
        renderedFill = chosenFill
        overlay.table.reloadData()
        overlay.showResults(rows: rows.count, query: query)
        syncSelection()
    }

    /// The chosen row's fill the rows were last made with; a row view keeps the fill it was made with.
    private var renderedFill: NSColor?
    /// `chosenFill` for the highlight it was worked out for: every row asks for it.
    fileprivate var fills: (highlight: NSColor, chosen: NSColor)?

    private func syncSelection() {
        let table = overlay.table
        if let row = selectedIndex {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        showSelectedCue()
        overlay.field.setAccessibilityValueDescription(selectedEntry.map { entry in
            [entry.rowTitle, entry.detail, actionLabel(for: entry)].filter { !$0.isEmpty }.joined(separator: ", ")
        })
    }

    /// The rows in view show which one is chosen: filled with the highlight color, its words white.
    private func showSelectedCue() {
        let table = overlay.table
        let selected = table.selectedRow
        table.enumerateAvailableRowViews { rowView, row in
            (rowView.view(atColumn: 0) as? CommandBarCell)?.setSelected(row == selected)
        }
    }

    /// What Return does on `entry`, as the selected row says it. In Add Pane mode a tab opens in the new pane.
    func actionLabel(for entry: CommandBarEntry) -> String {
        if addingPane != nil { return entry.kind == .tab ? "Open" : entry.kind.actionLabel }
        return isOpenTab(entry) ? CommandBarEntry.Kind.tab.actionLabel : entry.kind.actionLabel
    }

    // MARK: Selection

    func moveSelection(by offset: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let next = min(max((selectedIndex ?? (offset > 0 ? -1 : rows.count)) + offset, 0), rows.count - 1)
        selectedTarget = rows[next].target
        overlay.setNotice(nil)
        syncSelection()
    }

    @objc private func rowClicked() {
        // A pointer click names the row; an accessibility press acts on the selected one.
        let row = overlay.table.clickedRow >= 0 ? overlay.table.clickedRow : overlay.table.selectedRow
        guard rows.indices.contains(row) else { return syncSelection() }
        selectedTarget = rows[row].target
        activateSelection()
    }

    // MARK: Acting

    /// Does the selected entry's action. The entry is resolved against the store first; an entry
    /// that no longer exists in this window's profile is dropped with a notice and the bar stays.
    func activateSelection() {
        guard isOpen else { return }
        // A completion whose site was forgotten meanwhile is taken back first. When it was the chosen row,
        // Return opens nothing: the person sees what was typed and its matches before choosing again.
        if revalidateSiteCompletion() { return }
        guard let entry = selectedEntry else {
            if addingPane == nil, Self.isBlank(query) { openBlankTab() }
            return
        }
        guard let work = resolve(entry.target) else {
            (rows, action) = computeRows()
            if selectedIndex == nil { selectedTarget = rows.first?.target }
            render()
            overlay.setNotice("That item is no longer available.")
            return
        }
        work()
    }

    /// ⌘↩: opens or searches the typed text whatever is selected, even when items match it. While a visited
    /// site is completed after it, the typed text is searched, even text that reads as an address, also when
    /// that site was forgotten while it showed.
    func performRawInput() {
        guard isOpen else { return }
        if siteCompletion.shows(overlay.field.stringValue) {
            open(browser.context.addressInput.search(query).url, typed: false)
        } else {
            openTypedText()
        }
    }

    /// The visited site completed in the field, while the profile still names it for what was typed.
    private var completedSite: SiteCompletion? { siteCompletion.site(for: overlay.field.stringValue) }

    /// Whether a page of History listed here may still open: an often page the profile suggests, or the home page of
    /// the site completed in the field.
    private func isStillSuggested(_ url: URL) -> Bool {
        browser.application.oftenPages.suggests(url, in: browser.profileID) || completedSite?.homeURL == url
    }

    /// Drops a completion whose site the window's profile no longer remembers (cleared, pushed out by newer
    /// sites, or another profile shown), putting back what was typed and listing what matches it. Another row
    /// the person chose stays chosen while it is listed, and nothing chosen stays so. When the chosen row is gone, the dropped site or a
    /// row another window changed meanwhile, nothing is chosen and a notice says why, so no other row takes
    /// its place unseen; true then.
    @discardableResult
    func revalidateSiteCompletion() -> Bool {
        guard isOpen else { return false }
        guard siteCompletion.revalidate(in: overlay.field) || (site != nil && completedSite == nil) else { return false }
        let chosen = selectedTarget
        showTyped(siteCompletion.typed)
        if chosen == nil || (chosen != .action(.openSite) && rows.contains(where: { $0.target == chosen })) {
            selectedTarget = chosen
            syncSelection()
            return false
        }
        selectedTarget = nil
        syncSelection()
        overlay.setNotice(chosen == .action(.openSite) ? "That site is no longer suggested." : "That item is no longer available.")
        return true
    }

    /// Opens the typed text as it is now in a new temporary tab of this window's current space and
    /// profile, the way the address field would resolve it; in a split, the tab goes in the pane the launcher
    /// is aimed at. A blocked address or one that is not a web page is refused with a notice and the bar
    /// stays; so does a tab that could not be made.
    private func openTypedText() {
        guard let destination = browser.context.addressInput.resolve(query) else { return }
        open(destination.url, typed: { if case .url = destination { true } else { false } }())
    }

    /// Opens what the field completed, the site's home page or its often visited page, the way typed text opens.
    private func openSite(_ completion: SiteCompletion) {
        open(completion.url, typed: true)
    }

    /// Opens `url` from the launcher; `typed` when a person typed its address, so its site counts as typed.
    private func open(_ url: URL, typed: Bool) {
        guard AddressInput.isWebAddress(url) else {
            overlay.setNotice("Loon opens web addresses (http or https) and searches from here.")
            return
        }
        if let message = AddressInput.blockedPortMessage(for: url) {
            overlay.setNotice(message)
            return
        }
        if addingPane != nil {
            addPane(.address(url, typed: typed))
            return
        }
        if let member = targetMember {
            guard browser.showInSplitPane(replacing: member, url: url, typed: typed) != nil else { return }
        } else {
            guard browser.newTab(url: url, typed: typed) != nil else { return }
        }
        close(restoringFocus: false)
        focusShownPage()
    }

    private func addPane(_ destination: BrowserWindowController.PaneDestination) {
        guard let addingPane else { return }
        if let message = browser.confirmPane(addingPane, destination: destination) {
            overlay.setNotice(message)
        } else {
            close(restoringFocus: false)
            focusShownPage()
        }
    }

    /// Return with nothing typed or chosen: a blank tab with the address field ready, as ⌘T used to give; in
    /// a split, in the pane the launcher is aimed at.
    private func openBlankTab() {
        let member = targetMember
        close(restoringFocus: false)
        if let member, browser.showInSplitPane(replacing: member) != nil {
            browser.focusAddressField(revealingSidebar: true)
        } else {
            browser.newTab(focusAddress: true)
        }
    }

    /// Shows a tab or web app the launcher found. In a split, a page of this space that is not in the split
    /// goes in the pane the launcher was aimed at, in `member`'s place; a page already in the split, or one in
    /// another space, is shown where it is.
    private func show(found id: NodeID, inPaneOf member: NodeID?) {
        if let member, browser.shownSplit?.contains(id) == false,
           browser.state.splitViewMemberProblem(id, in: browser.spaceID) == nil {
            browser.reveal(id)
            if browser.showInSplitPane(replacing: member, existing: id) != nil { return }
        }
        browser.showFound(node: id)
    }

    /// The work for `target` as the state is now, or nil when it is gone or belongs to another profile.
    private func resolve(_ target: CommandBarEntry.Target) -> (() -> Void)? {
        if addingPane != nil {
            switch target {
            case .node(let id): return { [self] in addPane(.tab(id)) }
            case .action(.openSite):
                guard let completion = completedSite else { return nil }
                return { [self] in openSite(completion) }
            case .action: return { [self] in openTypedText() }
            case .page(let url):
                guard isStillSuggested(url) else { return nil }
                return { [self] in open(url, typed: true) }
            default: return nil
            }
        }
        let state = browser.state
        let profile = browser.profileID
        switch target {
        case .action(.searchSuggestion(let words)):
            return { [self] in open(browser.context.addressInput.search(words).url, typed: false) }
        case .page(let url):
            guard isStillSuggested(url) else { return nil }
            return { [self] in open(url, typed: true) }
        case .action(.openSite):
            guard let completion = completedSite else { return nil }
            return { [self] in openSite(completion) }
        case .action:
            return { [self] in openTypedText() }
        case .command(let command):
            guard browser.launcherCommands.contains(command) else { return nil }
            return { [self] in
                // Focus goes back where it was; a command that moves it (a new folder's name, a new tab) does so.
                close(restoringFocus: true)
                browser.perform(command)
            }
        case .space(let id):
            guard state.spaces[id]?.profileID == profile else { return nil }
            return { [self] in
                close(restoringFocus: false)
                browser.show(space: id)
                focusShownPage()
            }
        case .node(let id):
            guard let node = state.nodes[id], state.profileID(ofNode: id) == profile else { return nil }
            switch node.kind {
            case .folder:
                return { [self] in
                    let previous = previousResponder
                    close(restoringFocus: false)
                    reveal(folder: id)
                    restoreFocus(previous)
                }
            case .easel:
                return nil
            case .webApp where node.displayMode == .window:
                return { [self] in
                    close(restoringFocus: false)
                    browser.application.openAppWindow(id)
                }
            case .tab, .webApp:
                return { [self] in
                    // The pane the launcher is aimed at is known only while the bar is open.
                    let member = targetMember
                    close(restoringFocus: false)
                    show(found: id, inPaneOf: member)
                    focusShownPage()
                }
            }
        }
    }

    /// Opens the folder and the folders around it in the sidebar, in its space when only another one shows it.
    private func reveal(folder id: NodeID) {
        guard browser.state.nodes[id] != nil else { return }
        browser.showSidebar()
        browser.showFound(node: id)
    }

    // MARK: Receipts

    /// What the bar shows, for background checks and tests.
    func summary() -> [String: Any] {
        [
            "open": isOpen, "query": query,
            "results": rows.map { ["kind": $0.kind.label, "title": $0.title, "location": $0.location,
                                   "address": $0.address ?? NSNull()] as [String: Any] },
            "lines": rows.map(\.rowTitle),
            "selected": selectedIndex ?? NSNull(),
            "message": overlay.messageText ?? NSNull(),
            "notice": overlay.noticeText ?? NSNull(),
        ]
    }
}

// MARK: - Field and list

extension CommandBarController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        siteCompletion.textDidChange(in: overlay.field)
        showTyped(siteCompletion.typed)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        siteCompletion.noteCommand(selector, in: textView)
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): activateSelection()
        case #selector(NSResponder.cancelOperation(_:)): cancel()
        // The list is part of the field's keyboard flow; Tab does not leave the bar.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }
}

extension CommandBarController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: CommandBarCell.reuseID, owner: nil) as? CommandBarCell) ?? CommandBarCell()
        let entry = rows[row]
        let addressIcon = entry.kind == .openAddress ? artwork(for: typedAddress) : nil
        let tint: NSColor? = switch entry.kind {
        case .openAddress, .searchWeb: addressIcon == nil ? browser.highlightColor : nil
        case .folder, .command, .searchSuggestion: overlay.ink.secondary
        default: nil
        }
        let isOpenTab = isOpenTab(entry)
        cell.configure(entry, title: shortName(of: entry) ?? entry.rowTitle, domain: isOpenTab ? nil : domain(of: entry),
                       cue: actionLabel(for: entry), isOpenTab: isOpenTab, icon: addressIcon ?? icon(for: entry), tint: tint,
                       ink: overlay.ink, accent: chosenFill, selected: row == selectedIndex)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = CommandBarRowView()
        rowView.accent = chosenFill
        return rowView
    }

    /// The chosen row's fill: the highlight color, deepened only as far as its white words need.
    var chosenFill: NSColor {
        let highlight = browser.highlightColor
        if let fill = fills, fill.highlight == highlight { return fill.chosen }
        let chosen = SidebarChrome.readableUnderWhite(highlight)
        fills = (highlight, chosen)
        return chosen
    }

    /// Whether `entry` is a tab open in this window's profile, which Return switches to: a space's temporary tab,
    /// or a kept tab, favorite or web app that has a page.
    private func isOpenTab(_ entry: CommandBarEntry) -> Bool {
        guard case .node(let id) = entry.target else { return false }
        switch entry.kind {
        case .tab: return true
        case .keptTab, .favorite, .webApp: return browser.application.liveTabs[id] != nil
        default: return false
        }
    }

    /// The site a page row that is not open would open, shown after its title as Arc shows a site's domain.
    /// It is read from the page's URL, not the shown address text, so a page with no host (a file, a data
    /// page) shows none.
    private func domain(of entry: CommandBarEntry) -> String? {
        let url: URL?
        switch entry.target {
        case .node(let id): url = browser.state.nodes[id].flatMap { $0.homeURL ?? $0.url }
        case .page(let page) where entry.kind == .historyPage: url = page
        default: return nil
        }
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showSelectedCue() }

    private func icon(for entry: CommandBarEntry) -> NSImage {
        let state = browser.state
        switch entry.target {
        case .action(.openSite):
            return siteIcon(for: completedSite?.url)
        case .page(let url):
            return siteIcon(for: url)
        case .action(let action):
            let name = action == .openAddress ? "globe" : "magnifyingglass"
            return Theme.symbol(name, entry.title, pointSize: 13, weight: .medium) ?? NSImage()
        case .command(let command):
            return Theme.symbol(command.symbol, entry.title, pointSize: 13, weight: .medium) ?? NSImage()
        case .space(let id):
            guard let space = state.spaces[id] else { return Theme.spaceIcon(nil, name: entry.title, size: 14, color: .secondaryLabelColor) }
            return Theme.spaceIcon(space.icon, name: space.name, size: 14, color: NSColor(space.settings.accent))
        case .node(let id):
            let node = state.nodes[id]
            if entry.kind == .folder {
                return Theme.symbol("folder", "Folder", pointSize: 13) ?? NSImage()
            }
            let url = node?.kind == .webApp ? node?.homeURL ?? node?.url : browser.application.liveTabs[id]?.iconURL ?? node?.url
            return siteIcon(for: url, rounded: entry.kind == .webApp)
        }
    }
}

// MARK: - Menu action

extension BrowserWindowController {
    /// Search Tabs and Spaces… (⇧⌘A) and New Tab (⌘T): opens the launcher, or closes it when it is open.
    @objc func showCommandBar(_ sender: Any?) {
        if commandBar == nil { commandBar = CommandBarController(browser: self) }
        commandBar?.toggle()
    }

    /// Opens the launcher with `text` in its field, selected; in a split it is aimed at the focused pane.
    func showLauncher(editing text: String) {
        if commandBar == nil { commandBar = CommandBarController(browser: self) }
        commandBar?.show(text: text)
    }

    /// Closes the window's other overlay (the launcher or the Library), so only one is open and
    /// Escape always means the one on screen.
    func closeOverlays(except keep: NSView? = nil) {
        if let bar = commandBar, bar.isOpen, bar.overlay !== keep { bar.close(restoringFocus: false) }
        if let shelf, shelf.isOpen, shelf.view !== keep { shelf.close(restoringFocus: false) }
        if let recentFiles, recentFiles.view !== keep { recentFiles.hide() }
    }
}
