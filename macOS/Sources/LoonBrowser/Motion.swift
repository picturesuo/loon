// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import QuartzCore

/// How Loon moves: one slide and one fade, for everything that would otherwise jump.
///
/// A press changes Loon at once, and only the drawn picture catches up. Rows, selection, focus, clicks and
/// accessibility are final before a motion starts, nothing waits for one to end, and a second press starts from where
/// things are drawn. With Reduce Motion the slides are cuts and the fades stay.
@MainActor
enum Motion {
    /// The slide: a spring that settles in this time without passing its end.
    static let slideDuration: TimeInterval = 0.22
    /// When the slide's spring is within a thousandth of its way from rest, and is taken for done.
    static let restDuration = slideDuration * 1.5
    static let fadeDuration: TimeInterval = 0.12
    static let fadeCurve = CAMediaTimingFunction(name: .easeOut)

    /// Stands in for the system's Reduce Motion setting in tests, which must not depend on the Mac's own setting.
    static var reducedOverride: Bool?
    static var reduced: Bool { reducedOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Whether a motion in `view` would be seen: nothing moves in a hidden window, at launch or on restore.
    static func plays(in view: NSView?) -> Bool {
        guard let view, let window = view.window else { return false }
        return window.isVisible && !NSApp.isHidden && !view.isHiddenOrHasHiddenAncestor
    }

    /// The slide of `keyPath`. `speed` is how fast it is already going, in whole ways per second; one faster than the
    /// spring itself would carry it past its end.
    static func slide(_ keyPath: String, from: Any?, to: Any?, speed: CGFloat = 0) -> CASpringAnimation {
        let slide = CASpringAnimation(perceptualDuration: slideDuration, bounce: 0)
        slide.keyPath = keyPath
        slide.fromValue = from
        slide.toValue = to
        slide.initialVelocity = min(max(0, speed), 2 * .pi / slideDuration)
        slide.duration = restDuration
        return slide
    }

    static func fade(_ keyPath: String = "opacity", from: Any?, to: Any?) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: keyPath)
        fade.fromValue = from
        fade.toValue = to
        fade.duration = fadeDuration
        fade.timingFunction = fadeCurve
        return fade
    }

    /// Runs `body` once the motions added in this turn have run for `delay`. A timer, as Core Animation tells of no end
    /// while the display sleeps; in the common modes, so a held mouse button or an open menu does not put it off.
    @discardableResult
    static func after(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Timer {
        // Core Animation starts them when the turn ends, however long it still lays out: the first fire is that moment.
        nonisolated(unsafe) var started = false
        let timer = Timer(timeInterval: 0.001, repeats: true) { timer in
            guard started else {
                started = true
                timer.fireDate = Date(timeIntervalSinceNow: delay)
                return
            }
            timer.invalidate()
            MainActor.assumeIsolated { body() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: Views that come and go

    /// Shows or hides `view` at once, and fades what is drawn of it in or out.
    static func set(_ view: NSView, hidden: Bool) {
        guard view.isHidden != hidden else { return }
        if hidden { fadeOut(view) }
        view.isHidden = hidden
        if !hidden { fadeIn(view) }
    }

    /// Takes `view` out of its superview at once and fades out what was drawn of it.
    static func remove(_ view: NSView) {
        if !view.isHidden { fadeOut(view) }
        view.removeFromSuperview()
    }

    /// Fades in a view that has just come.
    static func fadeIn(_ view: NSView) {
        guard plays(in: view) else { return }
        // AppKit gives a new view its layer only when it next draws, too late for a fade that starts now.
        if view.layer == nil { view.wantsLayer = true }
        view.layer?.add(fade(from: 0, to: 1), forKey: "motion.fadeIn")
    }

    /// Leaves a fading picture of a view that is about to go. A picture, as the view's own layer loses what AppKit
    /// drew in it once the view hides.
    private static func fadeOut(_ view: NSView) {
        guard plays(in: view), let parent = view.superview, let picture = picture(of: view, room: 24, in: parent) else { return }
        leave(picture, in: parent, above: true)
    }

    /// Fades between what `view` shows and what it is about to show in its place.
    static func crossfade(_ view: NSView) {
        guard plays(in: view) else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = fadeDuration
        fade.timingFunction = fadeCurve
        view.layer?.add(fade, forKey: "motion.crossfade")
    }

    // MARK: Pictures

    /// A picture of what `view`'s layer shows, `room` points past its edges included, framed in `parent`'s layer where
    /// it is drawn now. It is a layer alone, so it takes no click. Nil before the view was ever drawn.
    static func picture(of view: NSView, room: CGFloat = 0, in parent: NSView) -> CALayer? {
        guard let layer = view.layer, let superview = view.superview else { return nil }
        let bounds = view.bounds.insetBy(dx: -room, dy: -room)
        guard let picture = drawing(bounds.size, in: view, { context in
            // Under a flipped view a layer draws itself top side down.
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            writingOnce(in: view) { layer.render(in: context) }
        }) else { return nil }
        var frame = superview.convert(bounds, from: view)
        if let shown = layer.presentation(), layer.animationKeys()?.isEmpty == false {
            frame = frame.offsetBy(dx: shown.position.x - layer.position.x, dy: shown.position.y - layer.position.y)
            picture.opacity = shown.opacity
        }
        picture.frame = parent.convert(frame, from: superview)
        return picture
    }

    /// Runs `draw`, which draws `view` into a picture. There a text field draws its words and so does the label AppKit
    /// keeps inside it, which makes see-through ink darker than on screen: the labels sit it out.
    static func writingOnce(in view: NSView, _ draw: () -> Void) {
        let labels = innerLabels(in: view)
        labels.forEach { $0.alphaValue = 0 }
        draw()
        labels.forEach { $0.alphaValue = 1 }
    }

    /// The labels AppKit keeps inside the text fields in `view`, but for a field being edited.
    private static func innerLabels(in view: NSView) -> [NSView] {
        if let field = view as? NSTextField {
            return field.currentEditor() == nil ? field.subviews : []
        }
        return view.subviews.flatMap(innerLabels)
    }

    /// A layer of `size` points holding what `draw` draws, in the scale and colors of `view`'s window.
    static func drawing(_ size: NSSize, in view: NSView, _ draw: (CGContext) -> Void) -> CALayer? {
        let scale = view.window?.backingScaleFactor ?? 2
        // A shadow falls as far as the context's own scale says, so the scale is the bitmap's and not added to it.
        guard let bitmap = SpaceSwipeDrawing.bitmap(size, scale: scale, colors: view.window?.colorSpace ?? .sRGB),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        draw(context)
        guard let image = bitmap.cgImage else { return nil }
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds.size = size
        return layer
    }

    /// Lays `picture` in `parent`, above or below all else it holds, and fades it out.
    static func leave(_ picture: CALayer, in parent: NSView, above: Bool = false) {
        guard let layer = parent.layer else { return }
        let drawn = picture.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.name = leavingName
        picture.opacity = 0
        // AppKit puts its views' layers back in order, which a place among them would not survive.
        picture.zPosition = above ? 1 : -1
        layer.addSublayer(picture)
        CATransaction.commit()
        picture.add(fade(from: drawn, to: 0), forKey: "motion.leave")
        after(fadeDuration) { picture.removeFromSuperlayer() }
    }

    /// What a leaving picture's layer is named, for tests.
    static let leavingName = "motion.leaving"
}
