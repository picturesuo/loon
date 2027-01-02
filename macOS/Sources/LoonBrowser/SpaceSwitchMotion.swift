// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Only presentation layers move. AppKit hit testing, focus and accessibility always see the new space.
///
/// Between spaces of one profile only what differs slides: the heading and, of the list, the rows of the space's own
/// tabs. The kept items above them and the favorites are the same in both spaces and stay still. When either space has
/// folders only it shows, the list slides from the first of them down, line and New Tab too, for those stand elsewhere in
/// the other space. Between profiles everything slides.
@MainActor
final class SpaceSwitchMotion {
    private struct Picture {
        let space: SpaceID
        let view: NSView
        let layer: CALayer
    }

    private var departing: [Picture] = []
    private var animated: [CALayer] = []
    private var generation = 0
    /// Whether the list's kept rows stay still in the motion under way.
    private var movesOwnRows = false
    /// Whether the motion under way takes the list's rows from the one-space folders down, not the tabs' alone.
    private var movesFolders = false
    /// Stands for the list's moving rows, which a switch makes again: it moves as they do, so where they have got to
    /// can still be read when the rows that were moving are gone.
    private let rowsCarrier = CALayer()
    private var swipe: Swipe?
    /// How fast the fingers that ended a swipe were going, in points per second, for the slide that goes on from there.
    private var velocity: CGFloat = 0
    private static let key = "spaceSwitch"

    func cancel() {
        abandonSwipe()
        generation += 1
        for layer in animated { layer.removeAnimation(forKey: Self.key) }
        for picture in departing { picture.layer.removeFromSuperlayer() }
        animated.removeAll()
        departing.removeAll()
    }

    func prepare(in browser: BrowserWindowController, to next: Space, step: Int?) -> (() -> Void)? {
        guard next.id != browser.spaceID else { return nil }
        // A switch that arrives mid-swipe (a key, a click, the store) takes the rows on from where the fingers left them.
        abandonSwipe()
        guard browser.window?.isVisible == true, !NSApp.isHidden, !browser.application.isPrivate,
              let old = browser.state.spaces[browser.spaceID] else {
            cancel()
            return nil
        }
        let sidebar = browser.sidebar
        let colors = [sidebar.background, browser.pageArea.view as? TintedView].compactMap { view -> (TintedView, CGColor)? in
            guard let view else { return nil }
            return (view, view.layer?.presentation()?.backgroundColor ?? view.tint.cgColor)
        }
        let strengths = Dictionary(uniqueKeysWithValues: sidebar.spaceBar.chips.map {
            ($0.spaceID, $0.layer?.presentation()?.opacity ?? Float($0.alphaValue))
        })
        let sameProfile = old.profileID == next.profileID
        var parts: [NSView] = []
        if !Motion.reduced, !sidebar.contentView.isHiddenOrHasHiddenAncestor, let scroll = sidebar.outlineView.enclosingScrollView {
            parts = [sidebar.spaceHeading, scroll]
            if let favorites = sidebar.favoritesGrid.enclosingScrollView,
               !sameProfile || departing.contains(where: { $0.view === favorites }) {
                parts.append(favorites)
            }
            movesOwnRows = parts.count == 2
            movesFolders = Self.movesFolders(between: old, and: next, in: browser.state)
        }
        let trace = FlowTrace.begin("SpacePicture")
        let pictures = pictures(of: parts, showing: old, in: browser)
        FlowTrace.end(trace)
        let later = sameProfile ? next.position > old.position :
            (browser.state.profiles[next.profileID]?.position ?? 0) > (browser.state.profiles[old.profileID]?.position ?? 0)
        let forward = step.map { $0 > 0 } ?? later
        return { [self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.endWhenDone()
            defer { CATransaction.commit() }
            for (view, from) in colors where from != view.tint.cgColor {
                self.fade(view.layer, "backgroundColor", from, view.tint.cgColor)
            }
            for chip in sidebar.spaceBar.chips {
                let start = strengths[chip.spaceID] ?? Float(SpaceChip.otherSpaceStrength)
                if start != Float(chip.alphaValue) {
                    self.fade(chip.layer, "opacity", start, Float(chip.alphaValue))
                }
            }
            if !parts.isEmpty, !sameProfile {
                sidebar.contentView.layoutSubtreeIfNeeded()
            }
            self.slide(parts, pictures: pictures, to: next.id, in: sidebar, direction: forward ? 1 : -1)
        }
    }

    /// Whether either space shows folders the other does not.
    private static func movesFolders(between one: Space, and other: Space, in state: BrowserState) -> Bool {
        !state.sidebar.hidesKeptItems && state.folderSpaces.values.contains { $0 == one.id || $0 == other.id }
    }

    /// The layers that slide for one part of `sidebar`: the part's own, or of the list only the space's own rows.
    private func layers(of part: NSView, in sidebar: SidebarViewController) -> [CALayer] {
        guard movesOwnRows, part === sidebar.outlineView.enclosingScrollView else { return [part.layer].compactMap { $0 } }
        if rowsCarrier.superlayer == nil { sidebar.contentView.layer?.addSublayer(rowsCarrier) }
        return [rowsCarrier] + sidebar.visibleOwnRows(from: movesFolders).compactMap(\.layer)
    }

    /// The pictures of `parts` that leave with `space`: drawn from the store between spaces of one profile, and
    /// otherwise photographed, which takes longer.
    private func pictures(of parts: [NSView], showing space: Space, in browser: BrowserWindowController) -> [Picture] {
        let sidebar = browser.sidebar
        guard !parts.isEmpty else { return [] }
        guard movesOwnRows, let drawing = SpaceSwipeDrawing(of: space, selecting: browser.selectedNodeID, from: movesFolders,
                                                             chrome: sidebar.chrome, accent: sidebar.accent, in: browser, scale: browser.window?.backingScaleFactor ?? 2)
        else { return parts.compactMap { capture($0, of: sidebar, space: space.id) } }
        return zip(parts, [drawing.heading, drawing.list]).compactMap { part, layer in
            layer.map { Picture(space: space.id, view: part, layer: $0) }
        }
    }

    private func capture(_ view: NSView, of sidebar: SidebarViewController, space: SpaceID) -> Picture? {
        // Rasterize the viewport, never the outline document (which may contain thousands of rows).
        // A view that does not clip counts room outside itself as visible, where its neighbors would be drawn too.
        let rect = view.visibleRect.intersection(view.bounds)
        guard !rect.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        Self.photograph(view, in: rect, to: bitmap)
        guard let image = bitmap.cgImage else { return nil }
        let photo = CALayer()
        photo.contents = image
        photo.frame = view.convert(rect, to: view.superview)
        return Picture(space: space, view: view, layer: photo)
    }

    /// Draws what `view` shows in `rect` into `bitmap`, as the screen shows it.
    static func photograph(_ view: NSView, in rect: NSRect, to bitmap: NSBitmapImageRep) {
        Motion.writingOnce(in: view) { view.cacheDisplay(in: rect, to: bitmap) }
    }

    /// Ends the motion under way when its slide has come to rest, unless another has begun by then.
    private func endWhenDone() {
        generation += 1
        let token = generation
        Motion.after(Motion.restDuration) { [weak self] in
            guard let self, generation == token else { return }
            cancel()
        }
    }

    /// Takes a color or strength to its new value along with the slide, or in a fade where nothing slides.
    private func fade(_ layer: CALayer?, _ path: String, _ from: Any, _ to: Any) {
        guard let layer else { return }
        layer.add(Motion.reduced ? Motion.fade(path, from: from, to: to) : Motion.slide(path, from: from, to: to), forKey: Self.key)
        animated.append(layer)
    }

    private func slide(_ parts: [NSView], pictures: [Picture], to destination: SpaceID,
                       in sidebar: SidebarViewController, direction: CGFloat) {
        let previous = departing
        departing = pictures
        defer {
            for photo in previous where parts.isEmpty || photo.space == destination { photo.layer.removeFromSuperlayer() }
        }
        guard !parts.isEmpty else {
            for photo in previous {
                for layer in layers(of: photo.view, in: sidebar) { layer.removeAnimation(forKey: Self.key) }
            }
            return
        }
        let root = sidebar.contentView!
        let distance = direction * root.bounds.width
        // A third space can arrive before the first has left. Keep its remaining travel rather than cutting it.
        for photo in previous where photo.space != destination { departing.append(photo) }
        for part in parts {
            let live = layers(of: part, in: sidebar)
            guard let first = live.first else { continue }
            let offset = displacement(first)
            if let photo = pictures.first(where: { $0.view === part }) {
                root.layer?.addSublayer(photo.layer)
                move(photo.layer, from: offset, to: -distance)
            }
            let returning = previous.first { $0.view === part && $0.space == destination }
            let entry = returning.map { displacement($0.layer) } ?? (distance + offset)
            for layer in live { move(layer, from: entry, to: 0) }
        }
    }

    private func displacement(_ layer: CALayer) -> CGFloat {
        guard layer.animation(forKey: Self.key) != nil, let shown = layer.presentation() else { return 0 }
        return shown.position.x - layer.position.x
    }

    /// Slides a layer flat: turned out of its plane, part of it would be drawn behind its siblings.
    private func move(_ layer: CALayer, from: CGFloat, to: CGFloat) {
        let position = Motion.slide("position.x", from: layer.position.x + from, to: layer.position.x + to,
                                    speed: from == to ? 0 : velocity / (to - from))
        // A later switch can still be in flight when this picture finishes departing.
        if to != 0 {
            position.fillMode = .forwards
            position.isRemovedOnCompletion = false
        }
        layer.add(position, forKey: Self.key)
        animated.append(layer)
    }
}

// MARK: Following a swipe

extension SpaceSwitchMotion {
    /// A two-finger swipe the sidebar follows: the space's rows move with the fingers and the neighboring space's rows,
    /// drawn without switching (`SpaceSwipeDrawing`), come in beside them.
    private final class Swipe {
        weak var browser: BrowserWindowController?
        let parts: [NSView]
        let width: CGFloat
        /// The next space at +1 and the previous at -1, in the order the Spaces menu and ⌥⌘→ / ⌥⌘← walk, wrapping.
        let neighbors: [Int: Space]
        /// The sidebar wash and the gutter around the page, with the color each shows now.
        let colors: [(view: TintedView, color: CGColor)]
        var drawings: [SpaceID: SpaceSwipeDrawing] = [:]
        var pictures: [SpaceID: [Picture]] = [:]
        /// The wash and gutter colors each neighbor shows, in the order of `colors`.
        var targets: [SpaceID: [CGColor]] = [:]
        var offset: CGFloat = 0

        init(browser: BrowserWindowController, parts: [NSView], width: CGFloat, neighbors: [Int: Space],
             colors: [(view: TintedView, color: CGColor)]) {
            self.browser = browser
            self.parts = parts
            self.width = width
            self.neighbors = neighbors
            self.colors = colors
        }

        var step: Int { offset < 0 ? 1 : -1 }
    }

    /// Whether a swipe is being followed. A switch from elsewhere mid-swipe ends it.
    var isFollowingSwipe: Bool { swipe != nil }

    /// What the followed swipe has drawn of each neighbor it has shown, for tests.
    var swipeDrawings: [SpaceID: SpaceSwipeDrawing] { swipe?.drawings ?? [:] }

    /// Starts following a horizontal swipe in the window's sidebar. False when the swipe should switch once after 56 pt
    /// instead: with Reduce Motion, in a hidden or private window, with one space, or while a switch is still moving,
    /// so that quick swipes in a row each go on from where the last one is.
    func beginSwipe(in browser: BrowserWindowController) -> Bool {
        abandonSwipe()
        guard animated.isEmpty, departing.isEmpty, !Motion.reduced, browser.window?.isVisible == true,
              !NSApp.isHidden, !browser.application.isPrivate else { return false }
        let sidebar = browser.sidebar
        let root = sidebar.contentView!
        guard !root.isHiddenOrHasHiddenAncestor, root.bounds.width > 0, root.layer != nil,
              let scroll = sidebar.outlineView.enclosingScrollView else { return false }
        let spaces = browser.state.spaces(in: browser.profileID)
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == browser.spaceID }) else { return false }
        let parts: [NSView] = [sidebar.spaceHeading, scroll]
        movesOwnRows = true
        let colors = [sidebar.background, browser.pageArea.view as? TintedView].compactMap { view -> (view: TintedView, color: CGColor)? in
            guard let view else { return nil }
            return (view, view.tint.cgColor)
        }
        swipe = Swipe(browser: browser, parts: parts, width: root.bounds.width,
                      neighbors: [1: spaces[(index + 1) % spaces.count], -1: spaces[(index - 1 + spaces.count) % spaces.count]],
                      colors: colors)
        return true
    }

    /// Moves the rows `offset` points with the fingers, negative to the left, toward the next space, at most one
    /// sidebar width. The strength of the space buttons and the colors follow how far it is.
    func followSwipe(to offset: CGFloat) {
        guard let swipe, let browser = swipe.browser, let root = browser.sidebar.contentView.layer else { return }
        swipe.offset = max(-swipe.width, min(swipe.width, offset))
        let neighbor = swipe.neighbors[swipe.step]!
        if let shown = browser.state.spaces[browser.spaceID] {
            let folders = Self.movesFolders(between: shown, and: neighbor, in: browser.state)
            if folders != movesFolders {
                // Turning back toward the other neighbor can leave rows still that moved for the first one.
                for part in swipe.parts { layers(of: part, in: browser.sidebar).forEach { $0.removeAnimation(forKey: Self.key) } }
                movesFolders = folders
            }
        }
        if swipe.offset != 0, swipe.pictures[neighbor.id] == nil { picture(neighbor, for: swipe, in: browser) }
        let progress = abs(swipe.offset) / swipe.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (space, photos) in swipe.pictures {
            for photo in photos {
                guard space == neighbor.id, swipe.offset != 0 else { photo.layer.removeFromSuperlayer(); continue }
                if photo.layer.superlayer == nil { root.addSublayer(photo.layer) }
                hold(photo.layer, at: swipe.offset + CGFloat(swipe.step) * swipe.width)
            }
        }
        for part in swipe.parts {
            for layer in layers(of: part, in: browser.sidebar) { hold(layer, at: swipe.offset) }
        }
        // A swipe turning back past where it began heads for the other neighbor: what only the first one changed is let go.
        let targets = swipe.targets[neighbor.id] ?? swipe.colors.map(\.color)
        for ((view, from), to) in zip(swipe.colors, targets) {
            if from == to { view.layer?.removeAnimation(forKey: Self.key) } else {
                hold(view.layer, "backgroundColor", Self.mix(from, to, progress))
            }
        }
        for chip in browser.sidebar.spaceBar.chips {
            let from = chip.alphaValue, to = chip.strength(selected: chip.spaceID == neighbor.id)
            if from == to { chip.layer?.removeAnimation(forKey: Self.key) } else {
                hold(chip.layer, "opacity", Float(from + (to - from) * progress))
            }
        }
    }

    /// The fingers' speed, in points per second, that finishes a swipe however short it is.
    static let flickSpeed: CGFloat = 500

    /// The fingers lifted at `velocity` points per second, negative to the left, or the swipe was called off (nil).
    /// Past half the sidebar's width, or with a flick on toward the neighbor, the switch finishes; otherwise, or with a
    /// flick back, everything returns and nothing switches.
    func letGoOfSwipe(velocity: CGFloat?) {
        guard let swipe else { return }
        let toward = (velocity ?? 0) * CGFloat(-swipe.step)
        let switching = velocity != nil && swipe.offset != 0 && toward > -Self.flickSpeed
            && (abs(swipe.offset) >= swipe.width / 2 || toward >= Self.flickSpeed)
        self.velocity = velocity ?? 0
        defer { self.velocity = 0 }
        endSwipe(switching: switching)
    }

    private func endSwipe(switching: Bool) {
        guard let swipe, let browser = swipe.browser else { return abandonSwipe() }
        let neighbor = swipe.offset == 0 ? nil : swipe.neighbors[swipe.step]
        let shown = neighbor.flatMap { swipe.pictures[$0.id] } ?? []
        for (space, photos) in swipe.pictures where space != neighbor?.id {
            photos.forEach { $0.layer.removeFromSuperlayer() }
        }
        self.swipe = nil
        if switching, let neighbor {
            // The neighbor's pictures stand where the switch's own arriving rows start (`slide`), and leave as they arrive.
            departing = shown
            browser.show(space: neighbor.id, step: swipe.step)
            if browser.spaceID != neighbor.id { cancel() }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        endWhenDone()
        defer { CATransaction.commit() }
        departing = shown
        for part in swipe.parts {
            for layer in layers(of: part, in: browser.sidebar) { move(layer, from: displacement(layer), to: 0) }
        }
        for photo in shown {
            move(photo.layer, from: displacement(photo.layer), to: CGFloat(swipe.step) * swipe.width)
        }
        for (view, color) in swipe.colors {
            if let shown = view.layer?.presentation()?.backgroundColor, shown != color {
                fade(view.layer, "backgroundColor", shown, color)
            }
        }
        for chip in browser.sidebar.spaceBar.chips {
            if let shown = chip.layer?.presentation()?.opacity, shown != Float(chip.alphaValue) {
                fade(chip.layer, "opacity", shown, Float(chip.alphaValue))
            }
        }
    }

    /// Lets a swipe go without moving anything back: what it held is removed with the rest of `animated`, or taken
    /// over by the switch that ended it.
    private func abandonSwipe() {
        guard let swipe else { return }
        self.swipe = nil
        for photos in swipe.pictures.values { photos.forEach { $0.layer.removeFromSuperlayer() } }
    }

    /// Draws the neighbor's heading and its rows in view, once for the swipe, framed where the window will show them
    /// after the switch.
    private func picture(_ neighbor: Space, for swipe: Swipe, in browser: BrowserWindowController) {
        let trace = FlowTrace.begin("SpaceSwipePicture")
        defer { FlowTrace.end(trace) }
        swipe.pictures[neighbor.id] = []
        let sidebar = browser.sidebar
        guard let scroll = sidebar.outlineView.enclosingScrollView else { return }
        var settings = neighbor.settings
        settings.tint = browser.application.shownTint(for: settings)
        let look = sidebar.look(of: settings)
        let gutter = (browser.pageArea.view as? TintedView).map {
            SidebarChrome.gutter(tint: settings.tint, appearance: $0.effectiveAppearance).cgColor
        }
        swipe.targets[neighbor.id] = [look.background.cgColor] + (gutter.map { [$0] } ?? [])
        guard let drawing = SpaceSwipeDrawing(of: neighbor, selecting: browser.selectionToRestore(in: neighbor), from: movesFolders,
                                              chrome: look.chrome, accent: look.accent, in: browser, scale: browser.window?.backingScaleFactor ?? 2)
        else { return }
        swipe.drawings[neighbor.id] = drawing
        let parts: [(NSView, CALayer?)] = [(sidebar.spaceHeading, drawing.heading), (scroll, drawing.list)]
        swipe.pictures[neighbor.id] = parts.compactMap { part, layer in layer.map { Picture(space: neighbor.id, view: part, layer: $0) } }
    }

    /// Keeps a layer `offset` points from its place until the next call.
    private func hold(_ layer: CALayer, at offset: CGFloat) {
        let position = CABasicAnimation(keyPath: "position.x")
        // Additive, so the rows stay with the fingers if AppKit lays them out again mid-swipe.
        position.isAdditive = true
        position.fromValue = offset
        position.toValue = offset
        held(position, on: layer)
    }

    private func hold(_ layer: CALayer?, _ path: String, _ value: Any) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = value
        animation.toValue = value
        held(animation, on: layer)
    }

    private func held(_ animation: CAAnimation, on layer: CALayer) {
        // Long enough to outlast any swipe; the swipe's end replaces or removes it.
        animation.duration = 24 * 60 * 60
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: Self.key)
        if !animated.contains(where: { $0 === layer }) { animated.append(layer) }
    }

    private static func mix(_ from: CGColor, _ to: CGColor, _ fraction: CGFloat) -> CGColor {
        guard let a = NSColor(cgColor: from)?.usingColorSpace(.sRGB), let b = NSColor(cgColor: to)?.usingColorSpace(.sRGB),
              let mixed = a.blended(withFraction: fraction, of: b) else { return fraction < 0.5 ? from : to }
        return mixed.cgColor
    }
}
