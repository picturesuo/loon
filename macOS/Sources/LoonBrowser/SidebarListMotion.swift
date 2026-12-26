// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The motion of one change to the sidebar's rows and tiles: what stays slides from where it was, what is new fades in,
/// and what is gone fades out as a picture.
///
/// It notes where things are before the change and compares after it, whatever the change was. The slides are added to
/// the ones still running, so a change that comes mid-slide goes on from where each row is drawn.
@MainActor
struct SidebarListMotion {
    /// A row or tile before the change.
    private struct Item {
        /// Where it was: a row in the scroll view, which can move as a whole, and a tile in the sidebar.
        var frame: NSRect
        var layer: CALayer?
        /// The motions its layer was still running, by key.
        var running: [String: CAAnimation]
        /// What a row in view showed, for its picture should it go.
        var note: RowNote?
        /// Dropped here, so it is drawn over the rows that make room for it.
        var isDropped = false
    }

    /// A row in view now, and how far down the list it was and is.
    private struct Way {
        var view: NSView
        var old: Item?
        var was: CGFloat, now: CGFloat

        /// Whether this row goes past `other`, which makes room for it. Of two that trade places it is the upper one.
        func passes(_ other: Way) -> Bool {
            guard other.old != nil, (other.was - was) * (other.now - now) < 0 else { return false }
            let further = abs(now - was) - abs(other.now - other.was)
            return abs(further) < 0.5 ? was < other.was : further > 0
        }
    }

    private static let slideKey = "list.slide."
    private static let fadeKey = "list.fade"
    private static let topKey = "list.top"
    private static let passingKey = "passing"
    /// What the picture of a row on its way past the list's edge is named.
    static let passingName = "list.passing"
    /// Tells the slides of quick changes in a row apart, which one key would replace.
    private static var slides = 0

    private let sidebar: SidebarViewController
    private var rows: [SidebarItem.Kind: Item] = [:]
    private var tiles: [NodeID: Item] = [:]
    /// The rows that go: what each showed, how strongly and how far from its place it was drawn, and where it was in the
    /// list and in the scroll view.
    private var leaving: [(note: RowNote, opacity: Float, drawnOff: CGFloat, place: NSRect, frame: NSRect)] = []
    /// The parts of the sidebar that move with the favorites' height, and where they were.
    private var parts: [(view: NSView, frame: NSRect)] = []

    /// A row on its way past the list's edge: its picture, and what that shows.
    struct Passing {
        fileprivate let picture: CALayer, note: RowNote
        fileprivate var running: [String: CAAnimation]
    }

    /// Notes the sidebar's rows and tiles, and pictures the tiles on screen that `staysTile` says are about to go.
    /// `passing` is what `endPassing` gave. Nil when nothing would be seen to move.
    init?(of sidebar: SidebarViewController, passing: [SidebarItem.Kind: Passing] = [:], dropped: SidebarViewController.Drop?,
          staysRow: (NodeID) -> Bool, staysTile: (NodeID) -> Bool) {
        guard let root = sidebar.contentView, Motion.plays(in: root) else { return nil }
        self.sidebar = sidebar
        let outline = sidebar.outlineView, grid = sidebar.favoritesGrid
        guard let scroll = outline.enclosingScrollView else { return nil }
        parts = [sidebar.spaceHeading, scroll].map { ($0, root.convert($0.bounds, from: $0)) }
        let shown = outline.visibleRect
        // A viewport to each side too: a list that scrolls as it changes brings in rows from there.
        let near = shown.insetBy(dx: 0, dy: -shown.height)
        for row in Range(outline.rows(in: near)) ?? 0..<0 {
            guard let item = outline.item(atRow: row) as? SidebarItem else { continue }
            let view = outline.rowView(atRow: row, makeIfNecessary: false)
            let frame = outline.rect(ofRow: row)
            let past = passing[item.kind]
            let note = (frame.intersects(shown) ? (view as? TabRowView).map(RowNote.init) : nil) ?? past?.note
            if let id = item.nodeID, let layer = view?.layer, let note, frame.intersects(shown), !staysRow(id) {
                let drawn = layer.animationKeys()?.isEmpty == false ? layer.presentation() : nil
                leaving.append((note, drawn?.opacity ?? 1, drawn.map { $0.position.y - layer.position.y } ?? 0, frame,
                                scroll.convert(frame, from: outline)))
            }
            rows[item.kind] = Item(frame: scroll.convert(frame, from: outline), layer: view?.layer,
                                   running: past?.running ?? Self.running(on: view?.layer), note: note)
        }
        for tile in grid.tiles {
            if !staysTile(tile.nodeID), let picture = Motion.picture(of: tile, in: root) { Motion.leave(picture, in: root, above: true) }
            tiles[tile.nodeID] = Item(frame: root.convert(tile.bounds, from: tile), layer: tile.layer, running: Self.running(on: tile.layer))
        }
        if let dropped {
            for (index, id) in dropped.ids.enumerated() {
                let frame = dropped.frame.offsetBy(dx: 0, dy: CGFloat(index) * dropped.frame.height)
                let kind = SidebarItem.Kind.node(id)
                rows[kind] = Item(frame: scroll.convert(frame, from: outline), layer: rows[kind]?.layer, running: [:], note: rows[kind]?.note,
                                  isDropped: true)
                tiles[id] = Item(frame: root.convert(frame, from: outline), layer: tiles[id]?.layer, running: [:], isDropped: true)
            }
        }
    }

    /// Starts the motion from what was noted to what the sidebar shows now.
    func play() {
        guard let root = sidebar.contentView, let scroll = sidebar.outlineView.enclosingScrollView else { return }
        let outline = sidebar.outlineView
        root.layoutSubtreeIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (view, frame) in parts { slide(view, by: offset(from: frame, in: root, to: view)) }
        let shown = outline.visibleRect
        let ways = (Range(outline.rows(in: shown)) ?? 0..<0).compactMap { row -> Way? in
            guard let item = outline.item(atRow: row) as? SidebarItem,
                  let view = outline.rowView(atRow: row, makeIfNecessary: true) else { return nil }
            let old = rows[item.kind], now = scroll.convert(outline.rect(ofRow: row), from: outline).minY
            return Way(view: view, old: old, was: old?.frame.minY ?? now, now: now)
        }
        for way in ways { settle(way.view, from: way.old, in: scroll, over: way.old?.isDropped == true || ways.contains(where: way.passes)) }
        // Rows are see-through, so the words of two would be read across each other where the rows below a row that goes
        // slide over its place, or leave the place of a new one: the first of them wipes that row away, or in.
        for (note, opacity, drawnOff, place, frame) in leaving {
            guard let picture = note.picture(in: outline) else { continue }
            picture.opacity = opacity
            picture.frame = place.offsetBy(dx: 0, dy: drawnOff)
            Motion.leave(picture, in: outline)
            // A list that scrolls as it shortens takes the picture along with the rows above it.
            let rest = scroll.convert(place, from: outline)
            slide(picture, by: CGVector(dx: 0, dy: frame.minY - rest.minY))
            guard let next = ways.filter({ $0.old != nil && $0.was > frame.minY }).min(by: { $0.was < $1.was }) else { continue }
            wipe(picture, width: frame.width, from: next.was - frame.minY, to: next.now - rest.minY)
        }
        for way in ways where way.old == nil {
            guard let next = ways.first(where: { $0.old != nil && $0.now > way.now }), next.was < next.now, let layer = way.view.layer else { continue }
            wipe(layer, width: way.view.bounds.width, from: next.was - way.now, to: next.now - way.now)
        }
        // A row pushed past the edge is still seen on its way there. AppKit draws no words out of view, and they are in
        // the middle of the row, so a picture of what the row showed goes there instead. No row is made for it.
        func words(in row: NSRect) -> NSRect { row.insetBy(dx: 0, dy: row.height * 0.3) }
        for (kind, old) in rows where words(in: old.frame).intersects(scroll.bounds) || !old.running.isEmpty {
            let row = outline.row(forItem: sidebar.item(kind))
            guard !Motion.reduced, let note = old.note, row >= 0, case let place = outline.rect(ofRow: row),
                  case let middle = words(in: place), middle.minY < shown.minY || middle.maxY > shown.maxY,
                  case let way = old.frame.minY - scroll.convert(place, from: outline).minY, abs(way) > 0.5 || !old.running.isEmpty,
                  let picture = note.picture(in: outline) else { continue }
            picture.name = Self.passingName
            picture.frame = place
            outline.layer?.addSublayer(picture)
            for (key, motion) in old.running { picture.add(motion, forKey: key) }
            slide(picture, by: CGVector(dx: 0, dy: way))
            if let view = outline.rowView(atRow: row, makeIfNecessary: false) {
                if !ways.contains(where: { $0.view === view }) { settle(view, from: old, in: scroll) }
                // Longer than the slide, as a row half in view must not show again before the picture goes.
                view.layer?.add(Self.hold("opacity", 0, for: 2 * Motion.restDuration), forKey: Self.passingKey)
            }
            sidebar.passing[kind] = Passing(picture: picture, note: note, running: [:])
        }
        if !sidebar.passing.isEmpty {
            let pictures = sidebar.passing.values.map(\.picture)
            Motion.after(Motion.restDuration) { [weak sidebar] in
                // Another change may have ended these and sent others on their way.
                guard let sidebar, pictures.contains(where: { $0.superlayer != nil }) else { return }
                Self.endPassing(in: sidebar)
            }
        }
        let line = sidebar.favoritesGrid.tiles.map { tile -> (tile: FavoriteTile, old: Item?, was: CGFloat, now: NSRect) in
            var old = tiles[tile.nodeID]
            // A tile that wraps to another line would cross its neighbors: it fades in there instead.
            if let was = old, !was.isDropped, abs(offset(from: was.frame, in: root, to: tile).dy) > 0.5 { old = nil }
            return (tile, old, tile.frame.minX + (old.map { offset(from: $0.frame, in: root, to: tile).dx } ?? 0), tile.frame)
        }
        for (index, place) in line.enumerated() {
            settle(place.tile, from: place.old, in: root, over: place.old?.isDropped == true)
            // Tiles are see-through too: the one that leaves the place of a new one wipes it in.
            guard place.old == nil, let next = line[(index + 1)...].first(where: { $0.old != nil }), next.now.minY == place.now.minY,
                  next.was < next.now.minX, let layer = place.tile.layer else { continue }
            wipe(layer, width: place.now.height, from: next.was - place.now.minX, to: next.now.minX - place.now.minX, sideways: true)
        }
    }

    /// Takes out the pictures of rows on their way past the edge, before the rows change again, and gives what a motion
    /// that starts now needs to go on with them.
    @discardableResult
    static func endPassing(in sidebar: SidebarViewController) -> [SidebarItem.Kind: Passing] {
        guard !sidebar.passing.isEmpty else { return [:] }
        let ended = sidebar.passing.mapValues { Passing(picture: $0.picture, note: $0.note, running: running(on: $0.picture)) }
        sidebar.passing = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in ended.values { row.picture.removeFromSuperlayer() }
        sidebar.outlineView.enumerateAvailableRowViews { view, _ in view.layer?.removeAnimation(forKey: passingKey) }
        CATransaction.commit()
        return ended
    }

    private static func hold(_ keyPath: String, _ value: Any, for duration: TimeInterval) -> CABasicAnimation {
        let hold = CABasicAnimation(keyPath: keyPath)
        hold.fromValue = value
        hold.toValue = value
        hold.duration = duration
        return hold
    }

    private func settle(_ view: NSView, from old: Item?, in space: NSView, over others: Bool = false) {
        // AppKit gives a new view its layer only when it next draws, too late for a motion that starts now.
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        if layer !== old?.layer {
            // The list uses its row views again for other rows, and makes a moved row's anew: the motion is the row's.
            for key in Self.running(on: layer).keys { layer.removeAnimation(forKey: key) }
            layer.mask = nil
            for (key, motion) in old?.running ?? [:] { layer.add(motion, forKey: key) }
        }
        guard let old else {
            layer.add(Motion.fade(from: 0, to: 1), forKey: Self.fadeKey)
            return
        }
        slide(view, by: offset(from: old.frame, in: space, to: view))
        guard others, !Motion.reduced else { return }
        // Rows are see-through: one going over others is backed by the sidebar's color, or the two would read as one.
        // The sidebar's own is glass, which that color only comes near, so the backing has a card's round corners.
        let top = CAAnimationGroup()
        top.duration = Motion.restDuration
        top.animations = [Self.hold("zPosition", 1, for: Motion.restDuration)]
        if view is NSTableRowView {
            let back = CAKeyframeAnimation(keyPath: "backgroundColor"), color = sidebar.chrome.background
            back.values = [color.cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
            back.keyTimes = [0, 0.6, 1]
            back.duration = Motion.restDuration
            top.animations! += [back, Self.hold("cornerRadius", Theme.sidebarCorner, for: Motion.restDuration)]
        }
        layer.add(top, forKey: Self.topKey)
    }

    /// Shows `layer`, `width` wide, down to `start` points below its top, an edge that slides to `end`. `sideways` the
    /// edge is that far from its left, and `width` is its height.
    private func wipe(_ layer: CALayer, width: CGFloat, from start: CGFloat, to end: CGFloat, sideways: Bool = false) {
        guard !Motion.reduced else { return }
        // Room for the shadow of a selected row.
        let room = Theme.sidebarInset, height = max(start, end, 0) + room
        let shown = CALayer()
        shown.backgroundColor = .black
        let frame = NSRect(x: -room, y: end - height, width: width + 2 * room, height: height)
        shown.frame = sideways ? NSRect(x: frame.minY, y: frame.minX, width: frame.height, height: frame.width) : frame
        layer.mask = shown
        slide(shown, by: sideways ? CGVector(dx: start - end, dy: 0) : CGVector(dx: 0, dy: start - end))
        Motion.after(Motion.restDuration) { if layer.mask === shown { layer.mask = nil } }
    }

    /// How far the top left corner of `frame`, a place in `space`, is from `view`'s, in its superview's coordinates.
    private func offset(from frame: NSRect, in space: NSView, to view: NSView) -> CGVector {
        guard let superview = view.superview else { return .zero }
        let was = superview.convert(frame, from: space), now = view.frame
        return CGVector(dx: was.minX - now.minX, dy: superview.isFlipped ? was.minY - now.minY : was.maxY - now.maxY)
    }

    private func slide(_ view: NSView, by offset: CGVector) {
        if view.layer == nil { view.wantsLayer = true }
        if let layer = view.layer { slide(layer, by: offset) }
    }

    private func slide(_ layer: CALayer, by offset: CGVector) {
        guard !Motion.reduced, abs(offset.dx) > 0.5 || abs(offset.dy) > 0.5 else { return }
        let slide = Motion.slide("position", from: NSValue(point: NSPoint(x: offset.dx, y: offset.dy)), to: NSValue(point: .zero))
        slide.isAdditive = true
        Self.slides += 1
        layer.add(slide, forKey: Self.slideKey + String(Self.slides))
    }

    private static func running(on layer: CALayer?) -> [String: CAAnimation] {
        guard let layer, let keys = layer.animationKeys() else { return [:] }
        return Dictionary(uniqueKeysWithValues: keys.filter { $0.hasPrefix("list.") }.compactMap { key in
            layer.animation(forKey: key).map { (key, $0) }
        })
    }
}
