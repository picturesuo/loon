// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import QuartzCore

/// The small motions the sidebar's icons make when what they stand for changes: a folder's front tips open or shut
/// (`FolderGlyph`), and a space's icon hops when the space is opened (`SpaceChip`). Each is a damped spring read at a
/// moment, so a redraw at any time, in a row reused while it moves too, draws the frame for that moment.
enum IconMotion {
    /// How long a folder's front moves. Its spring is within 2 % of rest by then, a tenth of a point of the glyph.
    static let folderDuration: CFTimeInterval = 0.4
    /// How long a space's icon hops. Its spring is within 4 % of rest by then, a tenth of a point.
    static let hopDuration: CFTimeInterval = 0.7
    /// How high a space's icon hops, in points.
    static let hopHeight: CGFloat = 3

    /// A spring's travel from 0 to 1 `elapsed` seconds after it is let go: it passes 1 by about a tenth, comes back and
    /// rests at 1 from `folderDuration` on.
    static func settle(_ elapsed: CFTimeInterval) -> CGFloat {
        guard elapsed > 0 else { return 0 }
        guard elapsed < folderDuration else { return 1 }
        let damping = 0.6, frequency = 18.0, root = (1 - damping * damping).squareRoot(), damped = frequency * root
        return CGFloat(1 - exp(-damping * frequency * elapsed)
                       * (cos(damped * elapsed) + damping / root * sin(damped * elapsed)))
    }

    /// A hop's height `elapsed` seconds after it starts, as a fraction of its highest: up to 1 at about 0.09 s, down
    /// past rest by about a quarter, and still at 0 from `hopDuration` on.
    static func hop(_ elapsed: CFTimeInterval) -> CGFloat {
        guard elapsed > 0, elapsed < hopDuration else { return 0 }
        let damping = 0.4, frequency = 14.0, root = (1 - damping * damping).squareRoot(), damped = frequency * root
        let height = { (t: Double) in exp(-damping * frequency * t) * sin(damped * t) }
        // The spring's first and highest point, where its speed is zero.
        let top = atan(root / damping) / damped
        return CGFloat(height(elapsed) / height(top))
    }
}

/// Calls `frame` 60 times a second until a moment, the last call coming at or just after it. A timer rather than a
/// display link: a window on no screen, such as a hidden test window or one moved off every display, gets no display
/// refresh, and a motion must still play and end drawn at rest.
@MainActor
final class MotionClock {
    static let interval: TimeInterval = 1.0 / 60
    private let frame: () -> Void
    private var timer: Timer?
    private var deadline: CFTimeInterval = 0

    init(frame: @escaping () -> Void) {
        self.frame = frame
    }

    // The run loop keeps a repeating timer until it is invalidated, even once the view it moved is gone.
    isolated deinit {
        timer?.invalidate()
    }

    /// Runs until `deadline`, on `CACurrentMediaTime`'s clock; a run already going takes the new deadline.
    func run(until deadline: CFTimeInterval) {
        self.deadline = deadline
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes, so it plays on while a menu is open or the pointer drags.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        if CACurrentMediaTime() >= deadline { stop() }
        frame()
    }

    /// Stops without another call.
    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// A folder's icon, drawn rather than taken from SF Symbols, which has no open folder: a back with a tab and a front
/// that tips forward and down as the folder opens. It is drawn in the 24-unit grid of the chrome's other glyphs
/// (`ChromeGlyph`), at 15 points on a 16-point square, a little larger than their 14 as the SF Symbols folder it
/// replaced was, with a 1.9-unit stroke that comes out as thick as their 2-unit one, about 1.2 points.
enum FolderGlyph {
    /// The back, from its bottom left corner clockwise on screen, in the grid with y downward, and each corner's radius.
    private static let back: [CGPoint] = [CGPoint(x: 1.5, y: 20), CGPoint(x: 1.5, y: 4), CGPoint(x: 8, y: 4),
                                          CGPoint(x: 10, y: 6.5), CGPoint(x: 21.5, y: 6.5), CGPoint(x: 21.5, y: 20)]
    private static let backRadii: [CGFloat] = [2, 2, 1.5, 1.5, 2, 2]
    /// The front shut, flush with the back below a line under the tab, and open, its top edge lower and leaning out
    /// past the back's right side; it keeps its bottom edge, where it is folded.
    private static let shutFront: [CGPoint] = [CGPoint(x: 1.5, y: 10), CGPoint(x: 21.5, y: 10),
                                               CGPoint(x: 21.5, y: 20), CGPoint(x: 1.5, y: 20)]
    private static let openFront: [CGPoint] = [CGPoint(x: 5, y: 12.5), CGPoint(x: 23.5, y: 12.5),
                                               CGPoint(x: 21.5, y: 20), CGPoint(x: 1.5, y: 20)]
    private static let frontRadii: [CGFloat] = [1.5, 1.5, 2, 2]
    static let side: CGFloat = 16
    private static let scale: CGFloat = 15 / 24, inset: CGFloat = 0.5, lineWidth: CGFloat = 1.9

    /// The icon `openness` of the way open: 0 shut, 1 open, a little past 1 while its spring overshoots. A template
    /// image, tinted by the view that shows it.
    static func image(openness: CGFloat) -> NSImage {
        let front = zip(shutFront, openFront).map { shut, open in
            CGPoint(x: shut.x + (open.x - shut.x) * openness, y: shut.y + (open.y - shut.y) * openness)
        }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: inset, y: inset)
            context.scaleBy(x: scale, y: scale)
            context.setLineWidth(lineWidth)
            context.setLineJoin(.round)
            context.setStrokeColor(NSColor.black.cgColor)
            context.addPath(rounded(back, radii: backRadii))
            context.strokePath()
            // The front hides the back's lines behind it.
            let frontPath = rounded(front, radii: frontRadii)
            context.setBlendMode(.clear)
            context.addPath(frontPath)
            context.fillPath()
            context.setBlendMode(.normal)
            context.addPath(frontPath)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = openness >= 0.5 ? "Open folder" : "Folder"
        return image
    }

    /// A closed shape through `points` with each corner rounded by its radius, or by half its shorter side.
    private static func rounded(_ points: [CGPoint], radii: [CGFloat]) -> CGPath {
        let path = CGMutablePath()
        for (index, corner) in points.enumerated() {
            let before = points[(index + points.count - 1) % points.count], after = points[(index + 1) % points.count]
            func toward(_ other: CGPoint) -> CGPoint {
                let dx = other.x - corner.x, dy = other.y - corner.y, length = max(hypot(dx, dy), 0.001)
                let distance = min(radii[index], length / 2)
                return CGPoint(x: corner.x + dx / length * distance, y: corner.y + dy / length * distance)
            }
            if index == 0 { path.move(to: toward(before)) } else { path.addLine(to: toward(before)) }
            path.addQuadCurve(to: toward(after), control: corner)
        }
        path.closeSubpath()
        return path
    }
}
