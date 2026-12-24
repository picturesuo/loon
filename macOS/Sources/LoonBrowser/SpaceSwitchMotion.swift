// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Only presentation layers move. AppKit hit testing, focus and accessibility always see the new space.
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
    private var swipe: Swipe?
    private static let duration = 0.3
    private static let key = "spaceSwitch"
    private static let ease = CAMediaTimingFunction(controlPoints: 1 / 3, 1, 2 / 3, 1)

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
        let reduce = ShelfController.reduceMotion
        let duration = reduce ? 0.15 : Self.duration
        let colors = [sidebar.background, browser.pageArea.view as? TintedView].compactMap { view -> (TintedView, CGColor)? in
            guard let view else { return nil }
            return (view, view.layer?.presentation()?.backgroundColor ?? view.tint.cgColor)
        }
        let strengths = Dictionary(uniqueKeysWithValues: sidebar.spaceBar.chips.map {
            ($0.spaceID, $0.layer?.presentation()?.opacity ?? Float($0.alphaValue))
        })
        var parts: [NSView] = []
        if !reduce, !sidebar.contentView.isHiddenOrHasHiddenAncestor, let scroll = sidebar.outlineView.enclosingScrollView {
            parts = [sidebar.spaceHeading, scroll]
            if let favorites = sidebar.favoritesGrid.enclosingScrollView,
               old.profileID != next.profileID || departing.contains(where: { $0.view === favorites }) {
                parts.append(favorites)
            }
        }
        let trace = FlowTrace.begin("SpacePicture")
        let pictures = parts.compactMap { capture($0, space: old.id) }
        FlowTrace.end(trace)
        let sameProfile = old.profileID == next.profileID
        let later = sameProfile ? next.position > old.position :
            (browser.state.profiles[next.profileID]?.position ?? 0) > (browser.state.profiles[old.profileID]?.position ?? 0)
        let forward = step.map { $0 > 0 } ?? later
        return { [self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.generation += 1
            let token = self.generation
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    self.cancel()
                }
            }
            defer { CATransaction.commit() }
            for (view, from) in colors where from != view.tint.cgColor {
                self.fade(view.layer, "backgroundColor", from, view.tint.cgColor, duration)
            }
            for chip in sidebar.spaceBar.chips {
                let start = strengths[chip.spaceID] ?? Float(SpaceChip.otherSpaceStrength)
                if start != Float(chip.alphaValue) {
                    self.fade(chip.layer, "opacity", start, Float(chip.alphaValue), duration)
                }
            }
            if !parts.isEmpty, !sameProfile || old.settings.sidebarWidth != next.settings.sidebarWidth {
                sidebar.contentView.layoutSubtreeIfNeeded()
            }
            self.slide(parts, pictures: pictures, to: next.id, in: sidebar.contentView, direction: forward ? 1 : -1)
        }
    }

    private func capture(_ view: NSView, space: SpaceID, scale: CGFloat? = nil) -> Picture? {
        // Rasterize the viewport, never the outline document (which may contain thousands of rows).
        // A view that does not clip counts room outside itself as visible, where its neighbors would be drawn too.
        let rect = view.visibleRect.intersection(view.bounds)
        guard !rect.isEmpty, let bitmap = scale.map({ Self.bitmap(rect.size, scale: $0) }) ?? view.bitmapImageRepForCachingDisplay(in: rect)
        else { return nil }
        // Drawn into a picture, a text field draws its words and so does the label AppKit keeps inside it, which makes
        // see-through ink darker than on screen.
        let labels = Self.innerLabels(in: view)
        labels.forEach { $0.alphaValue = 0 }
        view.cacheDisplay(in: rect, to: bitmap)
        labels.forEach { $0.alphaValue = 1 }
        guard let image = bitmap.cgImage else { return nil }
        let photo = CALayer()
        photo.contents = image
        photo.frame = view.convert(rect, to: view.superview)
        return Picture(space: space, view: view, layer: photo)
    }

    /// The labels AppKit keeps inside the text fields in `view`, but for a field being edited.
    private static func innerLabels(in view: NSView) -> [NSView] {
        if let field = view as? NSTextField {
            return field.currentEditor() == nil ? field.subviews : []
        }
        return view.subviews.flatMap(innerLabels)
    }

    private func fade(_ layer: CALayer?, _ path: String, _ from: Any, _ to: Any, _ duration: Double) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = Self.ease
        layer.add(animation, forKey: Self.key)
        animated.append(layer)
    }

    private func slide(_ parts: [NSView], pictures: [Picture], to destination: SpaceID,
                       in root: NSView, direction: CGFloat) {
        let previous = departing
        departing = pictures
        defer {
            for photo in previous where parts.isEmpty || photo.space == destination { photo.layer.removeFromSuperlayer() }
        }
        guard !parts.isEmpty else {
            for photo in previous { photo.view.layer?.removeAnimation(forKey: Self.key) }
            return
        }
        let distance = direction * root.bounds.width
        // A third space can arrive before the first has left. Keep its remaining travel rather than cutting it.
        for photo in previous where photo.space != destination { departing.append(photo) }
        for part in parts {
            guard let live = part.layer else { continue }
            let offset = displacement(live)
            if let photo = pictures.first(where: { $0.view === part }) {
                root.layer?.addSublayer(photo.layer)
                move(photo.layer, from: offset, to: -distance)
            }
            let returning = previous.first { $0.view === part && $0.space == destination }
            let entry = returning.map { displacement($0.layer) } ?? (distance + offset)
            move(live, from: entry, to: 0)
        }
    }

    private func displacement(_ layer: CALayer) -> CGFloat {
        guard layer.animation(forKey: Self.key) != nil, let shown = layer.presentation() else { return 0 }
        return shown.position.x - layer.position.x
    }

    /// Slides a layer flat: turned out of its plane, part of it would be drawn behind its siblings.
    private func move(_ layer: CALayer, from: CGFloat, to: CGFloat) {
        let position = CABasicAnimation(keyPath: "position.x")
        position.fromValue = layer.position.x + from
        position.toValue = layer.position.x + to
        position.duration = Self.duration
        position.timingFunction = Self.ease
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
    /// pictured without switching, come in beside them.
    private final class Swipe {
        weak var browser: BrowserWindowController?
        let parts: [NSView]
        let width: CGFloat
        /// The next space at +1 and the previous at -1, in the order the Spaces menu and ⌥⌘→ / ⌥⌘← walk, wrapping.
        let neighbors: [Int: Space]
        /// The sidebar wash and the gutter around the page, with the color each shows now.
        let colors: [(view: TintedView, color: CGColor)]
        var preview: SpaceSwipePreview?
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

    /// The offscreen sidebar the followed swipe pictures its neighbor in, for tests.
    var swipeCopy: SidebarViewController? { swipe?.preview?.sidebar }

    /// Starts following a horizontal swipe in the window's sidebar. False when the swipe should switch once after 56 pt
    /// instead: with Reduce Motion, in a hidden or private window, with one space, or while a switch is still moving,
    /// so that quick swipes in a row each go on from where the last one is.
    func beginSwipe(in browser: BrowserWindowController) -> Bool {
        abandonSwipe()
        guard animated.isEmpty, departing.isEmpty, !ShelfController.reduceMotion, browser.window?.isVisible == true,
              !NSApp.isHidden, !browser.application.isPrivate else { return false }
        let sidebar = browser.sidebar
        let root = sidebar.contentView!
        guard !root.isHiddenOrHasHiddenAncestor, root.bounds.width > 0, root.layer != nil,
              let scroll = sidebar.outlineView.enclosingScrollView else { return false }
        let spaces = browser.state.spaces(in: browser.profileID)
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == browser.spaceID }) else { return false }
        let parts: [NSView] = [sidebar.spaceHeading, scroll]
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
            if let layer = part.layer { hold(layer, at: swipe.offset) }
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
        generation += 1
        let token = generation
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.cancel()
            }
        }
        defer { CATransaction.commit() }
        departing = shown
        for part in swipe.parts {
            if let layer = part.layer { move(layer, from: displacement(layer), to: 0) }
        }
        for photo in shown {
            move(photo.layer, from: displacement(photo.layer), to: CGFloat(swipe.step) * swipe.width)
        }
        for (view, color) in swipe.colors {
            if let shown = view.layer?.presentation()?.backgroundColor, shown != color {
                fade(view.layer, "backgroundColor", shown, color, Self.duration)
            }
        }
        for chip in browser.sidebar.spaceBar.chips {
            if let shown = chip.layer?.presentation()?.opacity, shown != Float(chip.alphaValue) {
                fade(chip.layer, "opacity", shown, Float(chip.alphaValue), Self.duration)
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

    /// Draws the neighbor's heading and rows in the offscreen copy of the sidebar and takes their pictures, framed where
    /// the window will show them after the switch.
    private func picture(_ neighbor: Space, for swipe: Swipe, in browser: BrowserWindowController) {
        let trace = FlowTrace.begin("SpaceSwipePicture")
        defer { FlowTrace.end(trace) }
        swipe.pictures[neighbor.id] = []
        let live = browser.sidebar
        guard let scroll = live.outlineView.enclosingScrollView else { return }
        if swipe.preview == nil { swipe.preview = SpaceSwipePreview(copying: browser) }
        guard let copy = swipe.preview?.sidebar, let copiedScroll = copy.outlineView.enclosingScrollView else { return }
        var settings = neighbor.settings
        settings.tint = browser.application.shownTint(for: settings)
        copy.picture(neighbor, selecting: browser.selectionToRestore(in: neighbor), settings: settings,
                     scrolledTo: scroll.contentView.bounds.origin)
        let scale = browser.window?.backingScaleFactor ?? 2
        swipe.pictures[neighbor.id] = zip([live.spaceHeading, scroll] as [NSView], [copy.spaceHeading, copiedScroll] as [NSView])
            .compactMap { part, copied in
                capture(copied, space: neighbor.id, scale: scale).map { Picture(space: neighbor.id, view: part, layer: $0.layer) }
            }
        let gutter = (browser.pageArea.view as? TintedView).map {
            SidebarChrome.gutter(tint: settings.tint, appearance: $0.effectiveAppearance).cgColor
        }
        swipe.targets[neighbor.id] = [copy.background.tint.cgColor] + (gutter.map { [$0] } ?? [])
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

    private static func bitmap(_ size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
                                   pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        return rep
    }
}

/// An offscreen copy of a window's sidebar that draws a neighboring space for a swipe to picture, so the window never
/// switches before the fingers let go. It sits in a window that is never shown, at the same size and place as the
/// window's own sidebar, so its rows land where the window will show them; the swipe lets it go when it ends.
@MainActor
final class SpaceSwipePreview {
    let sidebar = SidebarViewController()
    private let window: NSWindow

    init?(copying browser: BrowserWindowController) {
        let live = browser.sidebar
        guard let root = live.contentView, let host = root.window else { return nil }
        window = NSWindow(contentRect: host.contentRect(forFrameRect: host.frame), styleMask: host.styleMask,
                          backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = host.titlebarAppearsTransparent
        window.titleVisibility = host.titleVisibility
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.appearance = host.effectiveAppearance
        sidebar.browser = browser
        // The window's sidebar sits in glass, which gives its text the vibrant colors; nothing does that here.
        sidebar.view.appearance = root.effectiveAppearance
        sidebar.view.frame = root.convert(root.bounds, to: nil)
        sidebar.sidebarButton.alphaValue = live.sidebarButton.alphaValue
        window.contentView?.addSubview(sidebar.view)
    }
}

