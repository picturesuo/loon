// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The page area of a browser window: one page, or a split view's two to four pages laid out by a
/// `PaneGridView` (two or three side by side, four in two rows of two) with thin dividers between them.
/// Each pane is a full page area of its own (its page, progress line, prompts and find bar); panes are
/// positional, so reordering a split moves the pages between them, and the same live web views move.
@MainActor
final class PageAreaController: NSViewController {
    /// Arc's page insets, measured from its screenshots at 2 pixels a point: the page card sits this far from the
    /// window's top, right and bottom edges while the sidebar shows, and a split keeps this margin on every side and
    /// between its panes.
    static let islandInset: CGFloat = 10
    /// The page card's distance from the sidebar while the sidebar shows.
    static let sidebarGap: CGFloat = 8
    nonisolated static let islandRadius: CGFloat = 13
    /// The narrowest a pane may get with two to a row (two side by side, or each column of four).
    static let minimumPaneWidth: CGFloat = 320
    /// The narrowest a pane may get with three side by side.
    static let minimumThirdWidth: CGFloat = 260
    /// The shortest a pane may get in a split of two rows.
    static let minimumPaneHeight: CGFloat = 200

    let sizeNotice = NoticeView(overPage: true)
    private var settings: SpaceSettings?
    private(set) var isFullScreen = false
    /// With the sidebar hidden a page shown alone reaches every edge of the window, as in Arc, and the window's own
    /// corners round it; a split keeps its margins. The window buttons show only on the peek (`SidebarPeek`).
    private(set) var isSidebarHidden = false
    /// How far the page reaches past the page area's right edge while the sidebar slides (`SidebarSlide`), where it
    /// keeps the size it has with the sidebar hidden; 0 at rest.
    private(set) var overhang: CGFloat = 0
    /// Whether the page reaching past the edge is the one that fills the window once the sidebar is hidden, rather than
    /// the card beside a sidebar that gets wider.
    private var overhangFillsWindow = false
    private var fillsWindow: Bool { isSidebarHidden || overhangFillsWindow }

    func reach(past overhang: CGFloat, fillingWindow: Bool) {
        let fills = fillingWindow && overhang > 0
        guard overhang != self.overhang || fills != overhangFillsWindow else { return }
        self.overhang = overhang
        overhangFillsWindow = fills
        updateIslandAppearance()
    }

    /// The page card's distances from the page area's edges.
    var insets: NSEdgeInsets {
        if fillsWindow && !isSplit { return NSEdgeInsetsZero }
        let inset = Self.islandInset
        return NSEdgeInsets(top: inset, left: fillsWindow ? inset : Self.sidebarGap, bottom: inset, right: inset)
    }
    var horizontalInset: CGFloat { insets.left + insets.right }
    var verticalInset: CGFloat { insets.top + insets.bottom }
    private var gridPins: (top: NSLayoutConstraint, leading: NSLayoutConstraint, bottom: NSLayoutConstraint, trailing: NSLayoutConstraint)?
    /// The first pane, and the only one while no split is shown.
    let leading: ContentViewController
    /// The other panes, made the first time a split needs them and kept for the next one.
    private(set) var extraPanes: [ContentViewController] = []
    let grid = PaneGridView()
    /// The pages' layout and shares while a split is shown.
    private(set) var shownLayout: SplitView?
    /// Called while the person drags a divider, with the split's new shares.
    var onUserResize: ((_ widths: [Double], _ topShare: Double) -> Void)?
    /// Configures a newly made pane the way the window configures the first one.
    var makePane: (() -> ContentViewController)?
    /// Called after the page area laid its panes out, so what is placed over them can follow.
    var onPaneLayout: (() -> Void)?
    /// What dropping a sidebar page or a link at a drop place would do (the window's `splitDropAnswer`); nil
    /// where no split can be made, such as a web app window.
    var answerDrop: ((_ items: [SplitDropItem], _ index: Int) -> SplitDropAnswer)?
    /// Makes the drop (the window's `dropOnPage`).
    var makeDrop: ((_ items: [SplitDropItem], _ index: Int) -> Bool)?
    /// Lights up the drop place under a drag.
    let dropPlaceView = SplitDropPlaceView()
    /// Pin the first pane to the page area while it shows alone, so a page shown alone is laid out exactly
    /// as before split views existed.
    private var leadingPins: [NSLayoutConstraint] = []

    var isSplit: Bool { shownLayout != nil }
    /// The panes on screen, in reading order.
    var panes: [ContentViewController] {
        guard let count = shownLayout?.members.count else { return [leading] }
        return [leading] + extraPanes.prefix(count - 1)
    }
    /// The second pane (the right one of two), once made.
    var trailing: ContentViewController? { extraPanes.first }
    /// The first pane's share of its row while a split is shown.
    var leadingFraction: Double { shownLayout?.leadingFraction ?? 0.5 }

    init(leading: ContentViewController) {
        self.leading = leading
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where a pane starts before the window lays the page area out, so its own constraints (a prompt bar
    /// of some width) are satisfiable from the start rather than at a zero size.
    static let initialPaneFrame = NSRect(x: 0, y: 0, width: 640, height: 480)

    override func loadView() {
        let root = IslandBackdropView(frame: Self.initialPaneFrame)
        root.onAppearanceChange = { [weak self] in self?.updateIslandAppearance() }
        grid.frame = root.bounds
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.identifier = NSUserInterfaceItemIdentifier("page.split")
        grid.wantsLayer = true
        grid.layer?.masksToBounds = true
        grid.onUserResize = { [weak self] widths, top in
            guard let self, let layout = self.shownLayout else { return }
            self.shownLayout = SplitView(members: layout.members, widths: widths, topShare: top)
            self.onUserResize?(widths, top)
        }
        grid.onLayout = { [weak self] in
            self?.updateFocusGlow()
            self?.onPaneLayout?()
        }
        grid.dropTarget = self
        grid.registerForDraggedTypes([.loonNode, .URL])
        root.addSubview(grid)
        sizeNotice.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sizeNotice)
        NSLayoutConstraint.activate([
            sizeNotice.centerXAnchor.constraint(equalTo: grid.centerXAnchor),
            sizeNotice.bottomAnchor.constraint(equalTo: grid.bottomAnchor, constant: -12),
            sizeNotice.widthAnchor.constraint(equalToConstant: 320).withPriority(.defaultHigh),
            sizeNotice.widthAnchor.constraint(lessThanOrEqualTo: grid.widthAnchor, constant: -16),
        ])
        let pins = (top: grid.topAnchor.constraint(equalTo: root.topAnchor),
                    leading: grid.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                    bottom: root.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
                    trailing: root.trailingAnchor.constraint(equalTo: grid.trailingAnchor))
        NSLayoutConstraint.activate([pins.top, pins.leading, pins.bottom, pins.trailing])
        gridPins = pins
        grid.addSubview(focusGlow, positioned: .below, relativeTo: nil)
        addChild(leading)
        let page = leading.view
        page.translatesAutoresizingMaskIntoConstraints = false
        grid.addSubview(page)
        leadingPins = [
            page.topAnchor.constraint(equalTo: grid.topAnchor),
            page.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
        ]
        NSLayoutConstraint.activate(leadingPins)
        view = root
        updateIslandAppearance()
    }

    func apply(_ settings: SpaceSettings) {
        self.settings = settings
        if isViewLoaded { updateIslandAppearance() }
    }

    func setFullScreen(_ fullScreen: Bool) {
        guard isFullScreen != fullScreen else { return }
        isFullScreen = fullScreen
    }

    func setSidebarHidden(_ hidden: Bool) {
        guard isSidebarHidden != hidden else { return }
        isSidebarHidden = hidden
        updateIslandAppearance()
    }

    private func updateIslandAppearance() {
        guard isViewLoaded else { return }
        let insets = self.insets
        if let gridPins {
            if gridPins.top.constant != insets.top { gridPins.top.constant = insets.top }
            if gridPins.leading.constant != insets.left { gridPins.leading.constant = insets.left }
            if gridPins.bottom.constant != insets.bottom { gridPins.bottom.constant = insets.bottom }
            let trailing = insets.right - overhang
            if gridPins.trailing.constant != trailing { gridPins.trailing.constant = trailing }
        }
        let edgeToEdge = insets.top == 0
        grid.layer?.cornerRadius = edgeToEdge ? 0 : Self.islandRadius
        // Each pane of a split clips its own corners, and the focused pane's glow reaches past its edges.
        grid.layer?.masksToBounds = !isSplit
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            grid.layer?.backgroundColor = isSplit ? nil : NSColor.windowBackgroundColor.cgColor
        }
        if let settings {
            (view as? TintedView)?.tint = SidebarChrome.gutter(tint: settings.tint, appearance: view.effectiveAppearance)
            focusGlow.color = NSColor(settings.accent)
        }
        updateFocusGlow()
    }

    /// The soft accent glow around the pane that has the keyboard, drawn under the panes so only what reaches past
    /// the pane's edges shows.
    let focusGlow = FocusGlowView()

    func updateFocusGlow() {
        guard isViewLoaded else { return }
        guard isSplit, let pane = panes.first(where: { $0.isFocusedPane && $0.view.superview === grid }) else {
            focusGlow.isHidden = true
            return
        }
        // Panes join the grid at its back, so the glow goes back under them.
        if grid.subviews.first !== focusGlow { grid.addSubview(focusGlow, positioned: .below, relativeTo: nil) }
        let frame = pane.view.frame.insetBy(dx: -FocusGlowView.reach, dy: -FocusGlowView.reach)
        if focusGlow.frame != frame { focusGlow.frame = frame }
        focusGlow.isHidden = false
    }

    /// Shows a split's pages in its layout and shares. The first pane stays in the window throughout (its
    /// page never leaves it); the others join or leave the grid.
    func showSplit(_ layout: SplitView) {
        loadViewIfNeeded()
        let count = layout.members.count
        while extraPanes.count < count - 1 {
            let pane = makePane?() ?? ContentViewController()
            pane.view.frame = Self.initialPaneFrame
            extraPanes.append(pane)
        }
        if !isSplit {
            NSLayoutConstraint.deactivate(leadingPins)
            leading.view.translatesAutoresizingMaskIntoConstraints = true
        }
        let wanted = Array(extraPanes.prefix(count - 1))
        for pane in extraPanes where !wanted.contains(where: { $0 === pane }) && pane.parent != nil { detach(pane) }
        for pane in wanted where pane.parent == nil {
            addChild(pane)
            pane.view.translatesAutoresizingMaskIntoConstraints = true
            grid.addSubview(pane.view, positioned: .below, relativeTo: nil)
        }
        let enteringSplit = !isSplit
        shownLayout = layout
        if enteringSplit { updateIslandAppearance() }
        grid.show(panes: [leading.view] + wanted.map(\.view), layout: layout)
    }

    /// Shows the first pane alone. The other panes are kept, empty, for the next split.
    func showSingle() {
        loadViewIfNeeded()
        guard isSplit else { return }
        for pane in extraPanes where pane.parent != nil { detach(pane) }
        shownLayout = nil
        updateIslandAppearance()
        grid.show(panes: [], layout: nil)
        leading.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate(leadingPins)
    }

    private func detach(_ pane: ContentViewController) {
        pane.show(nil)
        pane.view.removeFromSuperview()
        pane.removeFromParent()
    }

    // MARK: Dropping a page to split

    /// A place a dragged page can be dropped: `index` is where it goes in the split's reading order (0 and 1 for
    /// the left and right of a page shown alone), and `frame`, in the grid's coordinates, is what lights up.
    struct DropPlace: Equatable {
        var index: Int
        var frame: NSRect
    }

    /// The drop place at `point` (in the grid's coordinates): the left or right third of the page shown alone, or
    /// of a pane of a split, which puts the page before or after that pane's. The middle third is no drop place.
    func dropPlace(at point: NSPoint) -> DropPlace? {
        let frames = isSplit ? panes.map(\.view.frame) : [grid.bounds]
        guard let index = frames.firstIndex(where: { $0.contains(point) }) else { return nil }
        let frame = frames[index]
        let third = (frame.width / 3).rounded()
        if point.x < frame.minX + third {
            return DropPlace(index: index, frame: NSRect(x: frame.minX, y: frame.minY, width: third, height: frame.height))
        }
        if point.x >= frame.maxX - third {
            return DropPlace(index: index + 1, frame: NSRect(x: frame.maxX - third, y: frame.minY, width: third, height: frame.height))
        }
        return nil
    }

    /// The page area `page` is shown in, which takes drags of sidebar pages and links at its drop places.
    static func splitDropTarget(of page: NSView) -> PageAreaController? {
        var view = page.superview
        while let current = view {
            if let grid = current as? PaneGridView { return grid.dropTarget }
            view = current.superview
        }
        return nil
    }

    /// What a drag over the page area does at its location: the operation, with its drop place lit, or a refusal
    /// saying why; nil when the drag is not a page or a link, or a link is over no drop place, so the page under it
    /// takes it as before.
    func dragUpdated(_ info: any NSDraggingInfo) -> NSDragOperation? {
        guard let answerDrop, let items = SplitDropItem.dragged(info.draggingPasteboard) else { return nil }
        let carriesPages = items.contains { if case .page = $0 { true } else { false } }
        guard let place = dropPlace(at: grid.convert(info.draggingLocation, from: nil)) else {
            endDropFeedback()
            // A sidebar page let go over the middle of a page never loads its address there.
            return carriesPages ? [] : nil
        }
        switch answerDrop(items, place.index) {
        case .split:
            sizeNotice.clearHint()
            showDropPlace(place)
            let allowed = info.draggingSourceOperationMask
            return carriesPages && allowed.contains(.move) ? .move : allowed.contains(.copy) ? .copy : .generic
        case .unchanged:
            endDropFeedback()
            return []
        case .refused(let reason):
            dropPlaceView.isHidden = true
            sizeNotice.showHint(reason, style: .refusal)
            return []
        }
    }

    /// Makes the drop at the drag's location; false, with nothing changed, where there is no drop place.
    func performDrop(_ info: any NSDraggingInfo) -> Bool {
        endDropFeedback()
        guard let makeDrop, let items = SplitDropItem.dragged(info.draggingPasteboard),
              let place = dropPlace(at: grid.convert(info.draggingLocation, from: nil)) else { return false }
        return makeDrop(items, place.index)
    }

    /// The drag left the page area or ended: nothing stays lit, and a refusal's words go.
    func endDropFeedback() {
        dropPlaceView.isHidden = true
        sizeNotice.clearHint()
    }

    private func showDropPlace(_ place: DropPlace) {
        dropPlaceView.accent = settings.map { NSColor($0.accent) } ?? .controlAccentColor
        if dropPlaceView.superview !== grid || grid.subviews.last !== dropPlaceView {
            grid.addSubview(dropPlaceView, positioned: .above, relativeTo: nil)
        }
        dropPlaceView.frame = place.frame
        dropPlaceView.isHidden = false
    }

    /// Whether `screenPoint` is over the page area, where a drag of a page out of the split row ends in a drop place
    /// or a refusal rather than leaving the split.
    func contains(screenPoint: NSPoint) -> Bool {
        guard let window = view.window else { return false }
        return grid.convert(grid.bounds, to: nil).contains(window.convertPoint(fromScreen: screenPoint))
    }

    /// The width a split of `count` pages needs with its minimums and dividers.
    static func minimumWidth(for count: Int) -> CGFloat {
        switch count {
        case 3: 3 * minimumThirdWidth + 2 * PaneGridView.dividerWidth
        default: 2 * minimumPaneWidth + PaneGridView.dividerWidth
        }
    }

    /// The height a split of `count` pages needs: two rows of four need room for both.
    static func minimumHeight(for count: Int) -> CGFloat {
        count == 4 ? 2 * minimumPaneHeight + PaneGridView.dividerWidth : 0
    }

    /// The width two pages side by side need with their minimums and the divider between them.
    static var minimumSplitWidth: CGFloat { minimumWidth(for: 2) }
}

@MainActor
private final class IslandBackdropView: TintedView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// Lays out a split view's panes by frame: one row of two or three, or two rows of two, each page taking its
/// share of its row and, with two rows, the top row its share of the height, kept above each pane's minimum
/// when the area allows (an area too small for every minimum shares it out equally instead). The thin
/// dividers between panes are the system separator color; dragging one moves the shares on either side of
/// it, and VoiceOver reads and adjusts each one as a splitter.
@MainActor
final class PaneGridView: NSView {
    /// Arc's gap between split panes, the same as the split's margins.
    static let dividerWidth = PageAreaController.islandInset
    private(set) var panes: [NSView] = []
    private(set) var layoutShape: SplitView?
    private(set) var dividers: [PaneDivider] = []
    /// Called while a divider is dragged, with the new shares.
    var onUserResize: ((_ widths: [Double], _ topShare: Double) -> Void)?
    /// Called after each layout of the grid, whose panes may have moved.
    var onLayout: (() -> Void)?
    /// Takes drags of sidebar pages and links over the grid (a pane's header, a divider); a page's own view hands
    /// them on too (`PageWebView`, `ChromiumPageView`).
    weak var dropTarget: PageAreaController?

    override var isFlipped: Bool { true }

    func show(panes: [NSView], layout: SplitView?) {
        self.panes = panes
        layoutShape = layout
        let wanted = layout.map(Self.dividerSpecs(for:)) ?? []
        if dividers.map(\.spec) != wanted {
            dividers.forEach { $0.removeFromSuperview() }
            dividers = wanted.map { PaneDivider(spec: $0, grid: self) }
            dividers.forEach { addSubview($0) }
        }
        setAccessibilityElement(layout != nil)
        setAccessibilityRole(layout != nil ? .splitGroup : nil)
        setAccessibilityLabel(layout != nil ? "Split view" : nil)
        needsLayout = true
        layoutSubtreeIfNeeded()
        layoutPanes()
    }

    /// The dividers a layout has: between neighbours in each row, then (four pages) between the rows.
    static func dividerSpecs(for layout: SplitView) -> [PaneDivider.Spec] {
        var specs: [PaneDivider.Spec] = []
        for (row, positions) in layout.rows.enumerated() {
            for index in positions.dropLast() { specs.append(.init(row: row, before: index)) }
        }
        if layout.rows.count == 2 { specs.append(.init(row: nil, before: 0)) }
        return specs
    }

    override func layout() {
        super.layout()
        layoutPanes()
        onLayout?()
    }

    override func accessibilitySplitters() -> [Any]? { dividers.isEmpty ? nil : dividers }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { dropTarget?.dragUpdated(sender) ?? [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { dropTarget?.dragUpdated(sender) ?? [] }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropTarget?.endDropFeedback() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { dropTarget?.endDropFeedback() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { dropTarget?.performDrop(sender) ?? false }

    /// The frames the panes and dividers take in `bounds` for the current layout.
    private func layoutPanes() {
        guard let layout = layoutShape, panes.count == layout.members.count else { return }
        // An area below the split's minimum keeps the panes' frames: smaller ones would break their constraints,
        // and the window shows the focused page alone once it notices the resize (`splitDidResize`).
        let count = layout.members.count
        guard bounds.width >= PageAreaController.minimumWidth(for: count) - 0.5,
              bounds.height >= PageAreaController.minimumHeight(for: count) - 0.5 else { return }
        let frames = Self.frames(for: layout, in: bounds)
        for (pane, frame) in zip(panes, frames.panes) where pane.frame != frame { pane.frame = frame }
        for divider in dividers {
            let line = divider.spec.row.map { _ in frames.panes[divider.spec.before] }.map {
                NSRect(x: $0.maxX, y: $0.minY, width: Self.dividerWidth, height: $0.height)
            } ?? NSRect(x: 0, y: frames.panes[0].maxY, width: bounds.width, height: Self.dividerWidth)
            divider.line = line
        }
    }

    struct Frames { var panes: [NSRect] }

    /// Where each pane goes in `bounds`: rows top to bottom, pages left to right at their shares.
    static func frames(for layout: SplitView, in bounds: NSRect) -> Frames {
        let rows = layout.rows
        let gap = dividerWidth
        var heights: [CGFloat]
        if rows.count == 2 {
            let available = max(0, bounds.height - gap)
            let minimum = PageAreaController.minimumPaneHeight
            var top = (available * layout.topShare).rounded()
            top = available >= 2 * minimum ? min(max(top, minimum), available - minimum) : (available / 2).rounded()
            heights = [top, available - top]
        } else {
            heights = [bounds.height]
        }
        var frames = Array(repeating: NSRect.zero, count: layout.members.count)
        var y = bounds.minY
        for (row, positions) in rows.enumerated() {
            let available = max(0, bounds.width - gap * CGFloat(positions.count - 1))
            let minimum = positions.count == 3 ? PageAreaController.minimumThirdWidth : PageAreaController.minimumPaneWidth
            let widths = Self.columnWidths(shares: positions.map { layout.widths[$0] }, available: available, minimum: minimum)
            var x = bounds.minX
            for (column, position) in positions.enumerated() {
                frames[position] = NSRect(x: x, y: y, width: widths[column], height: heights[row])
                x += widths[column] + gap
            }
            y += heights[row] + gap
        }
        return Frames(panes: frames)
    }

    /// Splits `available` points between columns by their shares, none below `minimum` while all can have it,
    /// whole points, the last taking what is left. Without room for every minimum, the columns share equally.
    static func columnWidths(shares: [Double], available: CGFloat, minimum: CGFloat) -> [CGFloat] {
        let count = shares.count
        guard count > 0 else { return [] }
        guard available >= minimum * CGFloat(count) else {
            let each = (available / CGFloat(count)).rounded(.down)
            return (0..<count).map { $0 == count - 1 ? available - each * CGFloat(count - 1) : each }
        }
        var widths = shares.map { CGFloat($0) * available }
        // Raise any column below its minimum, taking the difference from the others in proportion to their room.
        for _ in 0..<count {
            let short = widths.indices.filter { widths[$0] < minimum }
            guard !short.isEmpty else { break }
            let needed = short.reduce(0) { $0 + (minimum - widths[$1]) }
            for index in short { widths[index] = minimum }
            let donors = widths.indices.filter { !short.contains($0) && widths[$0] > minimum }
            let room = donors.reduce(0) { $0 + (widths[$1] - minimum) }
            guard room > 0 else { break }
            for index in donors { widths[index] -= needed * (widths[index] - minimum) / room }
        }
        var result = widths.map { $0.rounded() }
        result[count - 1] = available - result.dropLast().reduce(0, +)
        return result
    }

    // MARK: Moving a divider

    /// Moves `divider` to `point` (in the grid's coordinates), changing the shares on either side of it within
    /// their minimums and ranges, and reports the new shares.
    func move(_ divider: PaneDivider, to point: NSPoint) {
        guard var layout = layoutShape, panes.count == layout.members.count else { return }
        let frames = Self.frames(for: layout, in: bounds).panes
        if let row = divider.spec.row {
            let positions = layout.rows[row]
            let left = divider.spec.before, right = left + 1
            let minimum = positions.count == 3 ? PageAreaController.minimumThirdWidth : PageAreaController.minimumPaneWidth
            let span = frames[right].maxX - frames[left].minX - Self.dividerWidth
            guard span > 2 * minimum else { return }
            let leftWidth = min(max(point.x - frames[left].minX, minimum), span - minimum)
            let pair = layout.widths[left] + layout.widths[right]
            var leftShare = pair * Double(leftWidth / span)
            let range = positions.count == 2 ? SplitView.leadingFractionRange : SplitView.shareRange
            leftShare = min(max(leftShare, range.lowerBound), min(range.upperBound, pair - range.lowerBound))
            layout.widths[left] = leftShare
            layout.widths[right] = pair - leftShare
            if layout.members.count == 2 { layout.leadingFraction = leftShare }
        } else {
            let available = bounds.height - Self.dividerWidth
            guard available > 2 * PageAreaController.minimumPaneHeight else { return }
            let top = min(max(point.y - bounds.minY, PageAreaController.minimumPaneHeight), available - PageAreaController.minimumPaneHeight)
            layout.topShare = SplitView.leadingFractionRange.clamp(Double(top / available))
        }
        guard layout.sharesAreValid else { return }
        layoutShape = layout
        layoutPanes()
        // Moving the panes lays out nothing above them, so the grid's own layout would not say they moved.
        onLayout?()
        onUserResize?(layout.widths, layout.topShare)
    }

    /// The share VoiceOver reads for a divider: the page before it's share of its row, or the top row's share.
    func share(at divider: PaneDivider) -> Double {
        guard let layout = layoutShape else { return 0 }
        return divider.spec.row == nil ? layout.topShare : layout.widths[divider.spec.before]
    }

    /// Words for where the pages either side of a divider are, for VoiceOver.
    func dividerLabel(_ divider: PaneDivider) -> String {
        guard let layout = layoutShape else { return "Divider" }
        guard divider.spec.row != nil else { return "Divider between the top and bottom pages" }
        let names = SplitPosition.names(count: layout.members.count)
        return "Divider between the \(names[divider.spec.before]) and \(names[divider.spec.before + 1]) pages"
    }
}

/// A divider between two panes: a quiet gutter with a visible grip, the resize cursor over it, and a
/// VoiceOver splitter whose value is the share before it.
@MainActor
final class PaneDivider: NSView {
    /// Between columns `before` and `before + 1` of row `row`, or (row nil) between the two rows.
    struct Spec: Equatable { var row: Int?; var before: Int }
    let spec: Spec
    private weak var grid: PaneGridView?
    static let grabWidth: CGFloat = 12
    /// The gutter, in the grid's coordinates; the view itself is wider, to be grabbed.
    var line: NSRect = .zero {
        didSet {
            let grab = spec.row == nil ? line.insetBy(dx: 0, dy: -(Self.grabWidth - line.height) / 2)
                : line.insetBy(dx: -(Self.grabWidth - line.width) / 2, dy: 0)
            if frame != grab { frame = grab }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    init(spec: Spec, grid: PaneGridView) {
        self.spec = spec
        self.grid = grid
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("page.split.divider")
        toolTip = "Drag to resize the pages"
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let gutter = convert(line, from: superview)
        let size = spec.row == nil ? NSSize(width: 28, height: 3) : NSSize(width: 3, height: 28)
        let grip = NSRect(x: gutter.midX - size.width / 2, y: gutter.midY - size.height / 2,
                          width: size.width, height: size.height)
        SidebarChrome.make(appearance: effectiveAppearance).secondary.setFill()
        NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: spec.row == nil ? .resizeUpDown : .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let grid else { return }
        let start = grid.convert(event.locationInWindow, from: nil)
        let offset = NSPoint(x: start.x - line.minX, y: start.y - line.minY)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = grid.convert(next.locationInWindow, from: nil)
            grid.move(self, to: NSPoint(x: point.x - offset.x, y: point.y - offset.y))
            if next.type == .leftMouseUp { break }
        }
    }

    override func accessibilityLabel() -> String? { grid?.dividerLabel(self) }
    override func accessibilityValue() -> Any? { grid.map { NSNumber(value: $0.share(at: self)) } }

    override func accessibilityPerformIncrement() -> Bool { nudge(by: 0.05) }
    override func accessibilityPerformDecrement() -> Bool { nudge(by: -0.05) }

    /// Moves the divider by a share of the space either side of it, as VoiceOver's adjust does.
    private func nudge(by share: Double) -> Bool {
        guard let grid, let superview else { return false }
        let step = CGFloat(share) * (spec.row == nil ? superview.bounds.height : superview.bounds.width)
        grid.move(self, to: spec.row == nil ? NSPoint(x: line.minX, y: line.minY + step)
                                            : NSPoint(x: line.minX + step, y: line.minY))
        return true
    }
}

/// Where a page sits in a split, for its sidebar row, its pane and VoiceOver.
struct SplitPosition: Equatable {
    var index: Int
    var count: Int

    static func names(count: Int) -> [String] {
        switch count {
        case 3: ["left", "middle", "right"]
        case 4: ["top left", "top right", "bottom left", "bottom right"]
        default: ["left", "right"]
        }
    }

    var name: String { Self.names(count: count)[index] }

    /// How VoiceOver says where the page is: "on the left", "in the middle", "at the top right".
    var spoken: String {
        switch name {
        case "middle": "in the middle"
        case "left", "right": "on the \(name)"
        default: "at the \(name)"
        }
    }

    /// The pane's own name: "Left page", "Top right page".
    var paneLabel: String { name.prefix(1).uppercased() + name.dropFirst() + " page" }

    /// The sidebar badge: a half for two pages, a third or a quarter for more.
    var symbol: String {
        switch (count, index) {
        case (2, 0): "rectangle.lefthalf.filled"
        case (2, _): "rectangle.righthalf.filled"
        case (3, _): "rectangle.split.3x1"
        default: "rectangle.split.2x2"
        }
    }
}

/// The outline around the side that has the keyboard while a split is shown. Clicks go through it.
@MainActor
final class FocusRingView: NSView {
    var color: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    let cornerRadius = PageAreaController.islandRadius
    static let width: CGFloat = 2

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let chrome = SidebarChrome.make(appearance: effectiveAppearance)
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = Self.width
        layer?.borderColor = SelectionStyle.focusEdge(accent: color, background: chrome.background,
                                                      ink: chrome.secondary.withAlphaComponent(1)).cgColor
    }
}

/// Arc's soft accent glow around the pane with the keyboard: a small picture of its corners whose middle the layer
/// stretches to the pane. Drawn at the pane's own size, its blur took most of a frame at every step of a resize. It is
/// a picture rather than a layer shadow so offscreen pictures of the window (`WindowSnapshot`) show it too.
@MainActor
final class FocusGlowView: NSView {
    /// How far past the pane the glow is laid out: room for its 6 pt blur to fade out.
    nonisolated static let reach: CGFloat = 12
    nonisolated static let blur: CGFloat = 6
    var color: NSColor = .controlAccentColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        // This far in from each corner of the glow its edges are straight and even, so the one point left between two
        // corners stands for the rest of an edge of any length.
        let corner = Self.reach + PageAreaController.islandRadius + Self.blur, side = corner * 2 + 1
        layer.contents = Self.picture(color, side: side).layerContents(forContentsScale: layer.contentsScale)
        layer.contentsCenter = CGRect(x: corner / side, y: corner / side, width: 1 / side, height: 1 / side)
    }

    /// The picture is drawn for one display's scale, and AppKit does not ask for it again on another display.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    /// The glow of a square pane, `side` points across with the glow. Nonisolated because AppKit may draw an image on
    /// any thread.
    private nonisolated static func picture(_ color: NSColor, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            let shadow = NSShadow()
            shadow.shadowBlurRadius = blur
            shadow.shadowOffset = .zero
            shadow.shadowColor = color.withAlphaComponent(0.7)
            let radius = PageAreaController.islandRadius
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: reach, dy: reach), xRadius: radius, yRadius: radius)
            // Only the glow past the card is drawn: a pane that is not opaque (one waiting for its page) shows no fill.
            let outside = NSBezierPath(rect: bounds)
            outside.append(outline)
            outside.windingRule = .evenOdd
            outside.addClip()
            shadow.set()
            color.setFill()
            outline.fill()
            return true
        }
    }
}

/// The drop place a dragged page is over, lit in the space's accent: dropping puts the page there. Clicks and
/// drags go through it.
@MainActor
final class SplitDropPlaceView: NSView {
    var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("page.split.dropPlace")
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 4
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                 xRadius: PageAreaController.islandRadius - inset, yRadius: PageAreaController.islandRadius - inset)
        accent.withAlphaComponent(0.22).setFill()
        shape.fill()
        accent.setStroke()
        shape.lineWidth = 2
        shape.stroke()
    }
}
