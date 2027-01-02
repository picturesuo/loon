// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// A neighboring space's heading and its own rows in view, drawn once from the store into one bitmap, for a
/// space swipe to bring in beside the fingers before the window switches. It makes no view: each part is placed where
/// the sidebar's views place theirs and drawn as they draw theirs, so the picture is what the window shows once it
/// switches. `SpaceSwipeDrawingTests` compares the two pixel by pixel.
///
/// What a row shows only for a moment or under the pointer is left out: the spinner of a page loading with no saved
/// icon, the hover pill and a half's close button.
@MainActor
struct SpaceSwipeDrawing {
    /// A drawn row: its page or folder, its split's pages in reading order, or none for New Tab, and whether its plate
    /// was drawn.
    struct Row: Equatable {
        var pages: [NodeID]
        var isSelected: Bool
    }

    /// The heading's picture and the rows', each framed in the sidebar's content view where the window shows that part
    /// after the switch. Nil for a part with nothing in view.
    let heading: CALayer?
    let list: CALayer?
    /// The rows drawn, top to bottom: those in view, however many the space has.
    let rows: [Row]

    /// A row of the list and where it starts: a node `level` folders deep, or New Tab.
    private struct Place {
        var node: NodeID?
        var level = 0
        var top: CGFloat
        var height: CGFloat
    }

    /// Draws `space` as `browser`'s sidebar would show it after a switch there from a space of the same profile:
    /// `selection`'s row selected, in `chrome` and `accent`, the list where that switch leaves it. The rows are the space's
    /// tabs, or, from its one-space `folders` on, those with the line and New Tab too
    /// (`SidebarViewController.ownRowsRect`).
    init?(of space: Space, selecting selection: NodeID?, from folders: Bool, chrome: SidebarChrome, accent: NSColor,
          in browser: BrowserWindowController, scale: CGFloat) {
        let sidebar = browser.sidebar, outline = sidebar.outlineView, header = sidebar.spaceHeading
        guard let root = sidebar.contentView, let scroll = outline.enclosingScrollView else { return nil }
        let state = browser.state
        let split = SidebarViewController.splitRow(state, space: space.id)
        var tabs: [(position: Int, id: NodeID)] = []
        var kept: [NodeID?: [(position: Int, id: NodeID)]] = [:]
        var hasKeptItems = false
        for node in state.nodes.values {
            if node.container == .temporary(space.id) {
                // A split's other pages are halves of its row.
                if let split, split.lead != node.id, split.members.contains(node.id) { continue }
                tabs.append((node.position, node.id))
            } else if node.container == .kept(space.profileID), !browser.hidesEasel(node) {
                hasKeptItems = hasKeptItems || state.isVisible(node, in: space)
                // At the top only the space's own folders are drawn: the shared rows are the same in both spaces and stay.
                if folders, node.parentID != nil || state.folderSpaces[node.id] == space.id {
                    kept[node.parentID, default: []].append((node.position, node.id))
                }
            }
        }

        // The colors the window's own views are drawn in: a picture in them shows on the screen as those views do.
        let colors = root.window?.colorSpace ?? .sRGB
        let pen = Pen(scale: scale, control: outline, colors: colors)
        let clip = scroll.contentView, viewport = clip.bounds, insets = clip.contentInsets
        let rowHeight = sidebar.compact ? Theme.compactRowHeight : Theme.rowHeight
        let gap = outline.intercellSpacing.height, pitch = rowHeight + gap
        // The rows above are every space's, so the space's own start where the shown space's do.
        let top = sidebar.ownRowsRect(from: folders).minY
        var places: [Place] = [], end = top
        func add(_ node: NodeID?, level: Int = 0, height: CGFloat? = nil) {
            places.append(Place(node: node, level: level, top: end, height: height ?? pitch))
            end += height ?? pitch
        }
        func add(rowsIn parent: NodeID?, level: Int) {
            for id in SidebarViewController.inOrder(kept[parent] ?? []) {
                add(id, level: level)
                if state.nodes[id]?.isExpanded == true { add(rowsIn: id, level: level + 1) }
            }
        }
        if folders {
            add(rowsIn: nil, level: 0)
            add(nil, height: pitch + (hasKeptItems ? NewTabRowView.lineHeight : 0))
        }
        for id in SidebarViewController.inOrder(tabs) { add(id) }
        // A switch within a profile keeps the list where it is, as far as the new rows reach (`rebuildOutline`).
        let scrolled = pen.snap(max(-insets.top, min(viewport.minY, end + insets.bottom - viewport.height)))
        let bandTop = max(top, scrolled), bandBottom = scrolled + viewport.height
        let inView = places.filter { $0.top + $0.height > bandTop && $0.top < bandBottom }

        // Only whole rows are drawn, with room around them for the plate's shadow, and the part in view is cut out
        // after: a label cut by the edge of what it is drawn into lays its text out again in what is left.
        let room = SelectionStyle.shadowRoom
        let rowsTop = inView.first?.top ?? top
        let rowsHeight = inView.last.map { $0.top + $0.height - rowsTop + 2 * room } ?? 0
        let headSize = header.bounds.size, rowWidth = outline.bounds.width
        guard let bitmap = Self.bitmap(NSSize(width: max(headSize.width, rowWidth), height: rowsHeight + headSize.height), scale: scale,
                                       colors: colors),
              let base = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let headTop = rowsHeight
        base.cgContext.translateBy(x: 0, y: bitmap.size.height)
        base.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: base.cgContext, flipped: true)
        let selectedRow = selection.map { id in split.flatMap { $0.members.contains(id) ? $0.lead : nil } ?? id }
        var drawn: [Row] = []
        outline.effectiveAppearance.performAsCurrentDrawingAppearance {
            let plate = SelectionStyle.plate(accent: accent, background: chrome.background, appearance: outline.effectiveAppearance,
                                             increaseContrast: chrome.increaseContrast, emphasized: false)
            let cellEnd = outline.numberOfColumns > 0 ? outline.rect(ofColumn: 0).maxX : rowWidth
            for place in inView {
                let row = NSRect(x: 0, y: room + place.top - rowsTop, width: rowWidth, height: place.height)
                guard let id = place.node else {
                    pen.newTab(in: row.insetBy(dx: 0, dy: gap / 2), cellEnd: cellEnd, showsLine: hasKeptItems, chrome: chrome)
                    drawn.append(Row(pages: [], isSelected: false))
                    continue
                }
                let isSelected = id == selectedRow
                if isSelected {
                    let inset = max(0, (row.height - Theme.rowPlateHeight) / 2)
                    plate.draw(in: NSBezierPath(roundedRect: row.insetBy(dx: Theme.sidebarInset, dy: inset),
                                                xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner))
                }
                // The cell sits in the middle of its row's height, the room between rows above and below it.
                let cellX = Theme.rowIconX - NodeCellView.iconInset + CGFloat(place.level) * outline.indentationPerLevel
                let cell = NSRect(x: cellX, y: row.minY + gap / 2, width: max(0, cellEnd - cellX), height: rowHeight)
                var pages = [id]
                if let split, split.lead == id {
                    pages = split.members
                    let focused = selection.flatMap { split.members.contains($0) ? $0 : nil }
                    let wide = focused.flatMap { split.members.firstIndex(of: $0) }
                    for (half, member) in zip(Self.halves(split.members.count, in: cell, rowWidth: rowWidth, wide: wide), split.members) {
                        guard let node = state.nodes[member] else { continue }
                        pen.page(node, in: half, half: true, selected: member == focused, space: space.id, chrome: chrome,
                                 accent: accent, compact: sidebar.compact, browser: browser)
                    }
                } else if let node = state.nodes[id] {
                    pen.page(node, in: cell, half: false, selected: isSelected, space: space.id, chrome: chrome, accent: accent,
                             compact: sidebar.compact, browser: browser)
                }
                drawn.append(Row(pages: pages, isSelected: isSelected))
            }
        }
        header.effectiveAppearance.performAsCurrentDrawingAppearance {
            pen.heading(space, in: NSRect(x: 0, y: headTop, width: headSize.width, height: headSize.height), color: chrome.secondary,
                        hasKeptItems: hasKeptItems, caret: header.showsCaret(hasKeptItems: hasKeptItems) ? header.caretButton.image : nil,
                        edit: header.editButton.isHidden ? nil : header.editButton.image)
        }
        NSGraphicsContext.restoreGraphicsState()
        rows = drawn
        guard let image = bitmap.cgImage else { return nil }

        func layer(_ part: NSRect, framed frame: NSRect) -> CALayer? {
            let pixels = CGRect(x: (part.minX * scale).rounded(), y: (part.minY * scale).rounded(),
                                width: (part.width * scale).rounded(), height: (part.height * scale).rounded())
            guard !pixels.isEmpty, let contents = image.cropping(to: pixels) else { return nil }
            let layer = CALayer()
            layer.contents = contents
            layer.frame = frame
            return layer
        }
        // The heading is not flipped; the bitmap's rows run down from its top.
        let shownHead = header.visibleRect.intersection(header.bounds)
        heading = layer(NSRect(x: shownHead.minX, y: headTop + headSize.height - shownHead.maxY, width: shownHead.width, height: shownHead.height),
                        framed: header.convert(shownHead, to: root))
        // In the scroll view's coordinates, a point of the list is as far below the clip view's top as it is below
        // where the list is scrolled to.
        let band = NSRect(x: clip.frame.minX, y: clip.frame.minY + bandTop - scrolled, width: viewport.width,
                          height: min(bandBottom, rowsTop + rowsHeight - room) - bandTop)
        let shownBand = inView.isEmpty ? .zero : band.intersection(scroll.visibleRect).intersection(scroll.bounds)
        list = layer(NSRect(x: shownBand.minX - clip.frame.minX + viewport.minX,
                            y: room + shownBand.minY - clip.frame.minY + scrolled - rowsTop,
                            width: shownBand.width, height: shownBand.height),
                     framed: scroll.convert(shownBand, to: root))
        // The list fades at an edge with rows past it, as `OverlayScrollView` fades it once these rows are its own.
        if let list, let scroll = scroll as? OverlayScrollView {
            let edges = scroll.fadingEdges
            let opacity: (top: CGFloat, bottom: CGFloat) = (edges.top && scrolled > 0.5 ? 0 : 1,
                                                            edges.bottom && end - (scrolled + viewport.height) > 0.5 ? 0 : 1)
            let shownClip = scroll.convert(clip.frame.intersection(scroll.visibleRect), to: root)
            if opacity != (1, 1), shownClip.height > 2 * OverlayScrollView.edgeFade {
                let mask = CAGradientLayer()
                OverlayScrollView.shape(mask, over: shownClip.offsetBy(dx: -list.frame.minX, dy: -list.frame.minY), opacity: opacity,
                                        down: root.layer?.contentsAreFlipped() ?? root.isFlipped)
                list.mask = mask
            }
        }
    }

    /// The frames of a split row's halves in its `cell`, as `SplitRowCellView.layout` gives them: 3 pt inside the row's
    /// plate, which runs 8 pt in from each edge of the row.
    private static func halves(_ count: Int, in cell: NSRect, rowWidth: CGFloat, wide: Int?) -> [NSRect] {
        let start = Theme.sidebarInset + SplitRowCellView.inset - cell.minX
        let end = max(start, min(cell.width, rowWidth - Theme.sidebarInset - cell.minX) - SplitRowCellView.inset)
        return SplitRowCellView.spans(count: count, from: start, to: end, wide: wide).map { span in
            NSRect(x: cell.minX + span.x, y: cell.minY + SplitRowCellView.inset, width: span.width,
                   height: max(0, cell.height - 2 * SplitRowCellView.inset))
        }
    }

    /// A bitmap of `size` points, rounded up to whole pixels, in `colors`.
    static func bitmap(_ size: NSSize, scale: CGFloat, colors: NSColorSpace) -> NSBitmapImageRep? {
        let wide = Int((size.width * scale).rounded(.up)), high = Int((size.height * scale).rounded(.up))
        guard wide > 0, high > 0 else { return nil }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: colors)
        // The whole pixels' size, so a point is `scale` pixels both ways.
        rep?.size = NSSize(width: CGFloat(wide) / scale, height: CGFloat(high) / scale)
        return rep
    }
}

/// Draws a row's and the heading's parts into the current context, whose origin is its top left, each where Auto Layout
/// puts the view that shows it and as that view draws it.
@MainActor
struct Pen {
    let scale: CGFloat
    /// A flipped view for the label cell to draw in.
    let control: NSView
    private let label: NSTextFieldCell
    private let colors: CGColorSpace
    /// Only says what an image makes its picture for: `scale` pixels a point, in the window's colors, 16 bits deep, as
    /// an image view's layer holds its picture on a wide-color display.
    private let pixels: NSGraphicsContext?

    init(scale: CGFloat, control: NSView, colors: NSColorSpace) {
        self.scale = scale
        self.control = control
        self.colors = colors.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()
        label = NSTextFieldCell(textCell: "")
        label.lineBreakMode = .byTruncatingTail
        let side = Int((4 * scale).rounded(.up))
        let asked = Self.floats(16, wide: side, high: side, colors: self.colors)
        asked?.scaleBy(x: scale, y: scale)
        pixels = asked.map { NSGraphicsContext(cgContext: $0, flipped: false) }
    }

    /// A context whose pixels' parts are floats of `bits` bits, in `colors`.
    private static func floats(_ bits: Int, wide: Int, high: Int, colors: CGColorSpace) -> CGContext? {
        let order: CGBitmapInfo = bits == 16 ? .byteOrder16Little : .byteOrder32Little
        return CGContext(data: nil, width: wide, height: high, bitsPerComponent: bits, bytesPerRow: 0, space: colors,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | order.rawValue)
    }

    /// To a whole pixel, a half going up, as Auto Layout places a frame's edge in its superview.
    func snap(_ value: CGFloat) -> CGFloat { (value * scale + 0.5).rounded(.down) / scale }

    /// A part `size` big, `x` from the left of `container` and in the middle of its height. The row's cells and the
    /// heading are not flipped, so the part's edge is a whole pixel from the container's bottom.
    private func place(_ size: NSSize, at x: CGFloat, in container: NSRect) -> NSRect {
        NSRect(x: container.minX + x, y: container.maxY - snap((container.height - size.height) / 2) - size.height,
               width: size.width, height: size.height)
    }

    /// The frame of an image view whose alignment box Auto Layout made `box`: a symbol's picture reaches past the box
    /// its letters' height is measured in.
    private func frame(of image: NSImage, around box: NSRect) -> NSRect {
        let inner = image.alignmentRect, size = image.size
        return NSRect(x: box.minX - inner.minX, y: box.minY - (size.height - inner.maxY),
                      width: box.width + size.width - inner.width, height: box.height + size.height - inner.height)
    }

    /// The frame of an image view or button showing `image`, its alignment box `width` wide and as tall as the image's
    /// own, in the middle of `container`'s height.
    private func frame(of image: NSImage, width: CGFloat, at x: CGFloat, in container: NSRect) -> NSRect {
        let inner = image.alignmentRect
        // The frame's edge is what lands on a whole pixel, not the box inside it.
        let bottom = snap((container.height - inner.height) / 2 - inner.minY)
        return NSRect(x: container.minX + x - inner.minX, y: container.maxY - bottom - image.size.height,
                      width: width + image.size.width - inner.width, height: image.size.height)
    }

    private func size(of text: String, font: NSFont) -> NSSize {
        label.stringValue = text
        label.font = font
        return label.cellSize
    }

    func write(_ text: String, font: NSFont, color: NSColor, in frame: NSRect, singleLine: Bool = false) {
        label.stringValue = text
        label.font = font
        label.textColor = color
        label.usesSingleLineMode = singleLine
        label.draw(withFrame: frame, in: control)
    }

    /// Draws `image` as an image view whose frame is `area` shows it, fitted and in its middle, or, for `button`, as a
    /// borderless button there does. A template image takes `tint`.
    func show(_ image: NSImage, in area: NSRect, tint: NSColor? = nil, alpha: CGFloat = 1, button: Bool = false) {
        guard let cg = NSGraphicsContext.current?.cgContext, image.size.width > 0, image.size.height > 0 else { return }
        let fit = min(1, area.width / image.size.width, area.height / image.size.height)
        let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
        var x = (area.width - size.width) / 2, top = (area.height - size.height) / 2
        if button {
            // A button is flipped and puts its picture on a whole pixel from its top left.
            x = snap(x)
            top = snap(top)
        } else {
            // An image view is not, and puts it on a whole point from its bottom left.
            x = x.rounded()
            top = area.height - size.height - top.rounded()
        }
        var proposed = NSRect(origin: .zero, size: size)
        guard var picture = image.cgImage(forProposedRect: &proposed, context: pixels, hints: nil) else { return }
        if let tint, image.isTemplate {
            guard let inked = ink(picture, with: tint) else { return }
            picture = inked
        }
        cg.saveGState()
        cg.setAlpha(alpha)
        cg.translateBy(x: area.minX + x, y: area.minY + top + size.height)
        cg.scaleBy(x: 1, y: -1)
        cg.draw(picture, in: CGRect(origin: .zero, size: size))
        cg.restoreGState()
    }

    /// A template's picture in `tint`, as an image view's layer shows it: the tint through the picture's cover, rounded
    /// to 16 bits once. Tinted in a 16-bit context it is rounded twice, and some edges come out a step off.
    private func ink(_ picture: CGImage, with tint: NSColor) -> CGImage? {
        let wide = picture.width, high = picture.height, all = CGRect(x: 0, y: 0, width: wide, height: high)
        guard let fine = Self.floats(32, wide: wide, high: high, colors: colors),
              let held = Self.floats(16, wide: wide, high: high, colors: colors) else { return nil }
        fine.draw(picture, in: all)
        fine.setBlendMode(.sourceIn)
        fine.setFillColor(tint.cgColor)
        fine.fill(all)
        guard let tinted = fine.makeImage() else { return nil }
        held.setBlendMode(.copy)
        held.draw(tinted, in: all)
        return held.makeImage()
    }

    /// A half's chip or another plain box, as its layer draws it: the fill, and for the page with the keyboard an edge
    /// inside it whose pixels are whole.
    func box(_ frame: NSRect, corner: CGFloat, fill: CGColor, edge: CGColor?, edgeWidth: CGFloat) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let outer = CGPath(roundedRect: frame, cornerWidth: corner, cornerHeight: corner, transform: nil)
        cg.saveGState()
        cg.addPath(outer)
        cg.setFillColor(fill)
        cg.fillPath()
        if let edge {
            let inner = max(0, corner - edgeWidth)
            cg.addPath(outer)
            cg.clip()
            cg.setShouldAntialias(false)
            cg.addRect(frame)
            cg.addPath(CGPath(roundedRect: frame.insetBy(dx: edgeWidth, dy: edgeWidth), cornerWidth: inner, cornerHeight: inner, transform: nil))
            cg.setFillColor(edge)
            cg.fillPath(using: .evenOdd)
        }
        cg.restoreGState()
    }

    /// A node's row in `cell`, or a tab's half of a split row: what `NodeCellView.configure` shows, laid out as the cell's
    /// constraints lay it out.
    func page(_ node: Node, in cell: NSRect, half: Bool, selected: Bool, space: SpaceID, chrome: SidebarChrome, accent: NSColor,
              compact: Bool, browser: BrowserWindowController) {
        let tab = browser.application.liveTabs[node.id]
        let site = NodeCellView.siteIcon(of: node, tab: tab, icons: browser.context.favoriteIcons, chrome: chrome)
        let font = NSFont.systemFont(ofSize: compact || half ? Theme.compactRowTitleSize : Theme.rowTitleSize,
                                     weight: NodeCellView.titleWeight(node.kind, selected: selected))
        var title = NodeCellView.title(of: node, tab: tab).text
        var forms: [String] = []
        var showsTitle = true
        if half {
            box(cell, corner: NodeCellView.halfCorner, fill: (selected ? Theme.focusedHalfFill : Theme.hoverFill).cgColor,
                edge: selected ? accent.cgColor : nil, edgeWidth: SelectionStyle.focusedEdgeWidth)
            showsTitle = NodeCellView.halfFits(title, font: font, inWidth: cell.width)
        } else if let name = browser.sidebar.shortName(of: node, tab: tab, in: browser).name {
            forms = name.forms
            title = forms.first ?? title
        }
        let side = Theme.siteIconSize
        let iconX = half ? (showsTitle ? NodeCellView.halfIconInset : snap((cell.width - side) / 2)) : NodeCellView.iconInset
        let icon = NodeCellView.icon(of: node, tab: tab, site: site, chrome: chrome)
        if !site.loading, let image = icon.image {
            show(image, in: frame(of: image, around: place(NSSize(width: side, height: side), at: iconX, in: cell)),
                 tint: icon.tint, alpha: site.alpha)
        }
        // From the row's end leftward, as `layoutAccessories`: the close button, the badge, the media glyphs.
        var edge = cell.width, atRowEnd = true
        if selected, !half {
            let close = NodeCellView.closeSide
            edge -= NodeCellView.endInset + close
            atRowEnd = false
            if let mark = NodeCellView.closeMark {
                show(mark, in: frame(of: mark, around: place(NSSize(width: close, height: close), at: edge, in: cell)), tint: chrome.secondary, button: true)
            }
        }
        let split = browser.splitPosition(of: node.id, in: space)
        if !half, let badge = split.map(NodeCellView.splitBadge) ?? (node.kind == .webApp ? NodeCellView.appBadge(node) : nil) {
            edge -= (atRowEnd ? NodeCellView.endInset : NodeCellView.accessoryGap) + NodeCellView.badgeWidth
            atRowEnd = false
            show(badge, in: frame(of: badge, width: NodeCellView.badgeWidth, at: edge, in: cell), tint: chrome.tertiary)
        }
        if !half, let tab, tab.hasPageView {
            let media = NodeCellView.media(of: tab, ink: chrome.secondary)
            var marks: [(image: NSImage, tint: NSColor, isSpeaker: Bool)] = []
            for (mark, isSpeaker) in [(media.camera, false), (media.microphone, false), (media.speaker, true)] {
                if let mark, let image = mark.image { marks.append((image, mark.tint, isSpeaker)) }
            }
            if !marks.isEmpty {
                let widths = marks.map { mark in
                    mark.isSpeaker ? NodeCellView.speakerSide
                        : NodeCellView.glyphWidth + mark.image.size.width - mark.image.alignmentRect.width
                }
                edge -= (atRowEnd ? NodeCellView.endInset : NodeCellView.accessoryGap) + widths.reduce(0, +)
                    + NodeCellView.mediaGap * CGFloat(marks.count - 1)
                atRowEnd = false
                var x = edge
                for (mark, width) in zip(marks, widths) {
                    if mark.isSpeaker {
                        show(mark.image, in: frame(of: mark.image, around: place(NSSize(width: width, height: width), at: x, in: cell)),
                             tint: mark.tint, button: true)
                    } else {
                        show(mark.image, in: frame(of: mark.image, width: NodeCellView.glyphWidth, at: x + mark.image.alignmentRect.minX, in: cell),
                             tint: mark.tint)
                    }
                    x += width + NodeCellView.mediaGap
                }
            }
        }
        guard showsTitle else { return }
        // A label's frame reaches 2 pt past its text on each side.
        let leading = iconX + side + (half ? NodeCellView.halfIconGap : Theme.rowIconGap) - 2
        let trailing = edge - (atRowEnd ? (half ? NodeCellView.halfIconInset : NodeCellView.endInset) : NodeCellView.titleGap) + 2
        let words = place(NSSize(width: max(0, trailing - leading), height: size(of: title, font: font).height), at: leading, in: cell)
        if forms.count > 1 { title = NodeCellView.form(of: forms, fitting: words.width, font: font) }
        write(title, font: font, color: site.quiet ? chrome.secondary : .labelColor, in: words)
    }

    /// The New Tab row in `cell`, which reaches the sidebar's left edge and ends at `cellEnd`, with the line above it
    /// while there are kept rows: what `NewTabRowView.layout` places.
    func newTab(in cell: NSRect, cellEnd: CGFloat, showsLine: Bool, chrome: SidebarChrome) {
        let top = cell.minY + (showsLine ? NewTabRowView.lineHeight : 0), height = cell.maxY - top
        if showsLine {
            let inset = NewTabRowView.lineInset
            box(NSRect(x: inset, y: cell.minY + NewTabRowView.lineTop, width: max(0, cellEnd - 2 * inset), height: 1), corner: 0,
                fill: Theme.sidebarDivider.cgColor, edge: nil, edgeWidth: 0)
        }
        if let plus = NewTabRowView.plusMark {
            show(plus, in: NSRect(x: Theme.rowIconX, y: top + (height - 16) / 2, width: 16, height: 16), tint: chrome.secondary)
        }
        let font = NSFont.systemFont(ofSize: Theme.rowTitleSize), words = size(of: NewTabRowView.words, font: font)
        let leading = Theme.rowTitleX - 2
        write(NewTabRowView.words, font: font, color: chrome.secondary,
              in: NSRect(x: leading, y: top + (height - words.height) / 2, width: max(0, cellEnd - 10 + 2 - leading), height: words.height))
    }

    /// The space's icon and name in `rect`, and the kept items' `caret` and the `edit` button when the window's heading
    /// shows them, laid out as `SpaceHeadingView`'s constraints lay them out.
    func heading(_ space: Space, in rect: NSRect, color: NSColor, hasKeptItems: Bool, caret: NSImage?, edit: NSImage?) {
        let icon = Theme.spaceIcon(space.icon, name: space.name, size: Theme.siteIconSize, color: color)
        show(icon, in: frame(of: icon, around: place(NSSize(width: Theme.siteIconSize, height: Theme.siteIconSize), at: Theme.rowIconX, in: rect)))
        let font = NSFont.systemFont(ofSize: SpaceHeadingView.nameSize, weight: .semibold)
        let natural = size(of: space.name, font: font)
        let leading = Theme.rowTitleX - 2
        // The caret's room after the name is kept while there are kept items, whether or not the caret shows; with the
        // edit button, both end before it.
        let end = rect.width - Theme.rowIconX, editStart = end - SpaceHeadingView.editSide
        let caretRoom = 1 + SpaceHeadingView.caretSide
        var nameEnd = edit == nil ? end : editStart - SpaceHeadingView.editGap
        if hasKeptItems { nameEnd = min(nameEnd, (edit == nil ? end + SpaceHeadingView.caretOverhang : editStart) - caretRoom) }
        let limit = nameEnd + 2
        let width = max(0, min((natural.width * scale).rounded(.up) / scale, limit - leading))
        let name = place(NSSize(width: width, height: natural.height), at: leading, in: rect)
        write(space.name, font: font, color: color, in: name, singleLine: true)
        if let caret {
            let side = SpaceHeadingView.caretSide
            show(caret, in: frame(of: caret, around: place(NSSize(width: side, height: side), at: name.maxX - rect.minX - 2 + 1, in: rect)),
                 tint: color, button: true)
        }
        if let edit {
            let side = SpaceHeadingView.editSide
            show(edit, in: frame(of: edit, around: place(NSSize(width: side, height: side), at: editStart, in: rect)),
                 tint: color, button: true)
        }
    }
}
