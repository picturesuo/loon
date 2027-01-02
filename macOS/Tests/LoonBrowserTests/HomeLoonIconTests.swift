// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
@testable import LoonBrowser
import XCTest

/// The Home space's loon is the app icon's flying loon in one color that follows the sidebar's ink, its wing a faint
/// cutout and no eye or collar, as asked for a quieter Home icon.
final class HomeLoonIconTests: XCTestCase {
    /// The icon at 16 pt drawn on a clear 2x bitmap in `appearance`; pixel (x, y) is point (x / 2, y / 2) from the top left.
    private func drawn(_ color: NSColor, in appearance: NSAppearance.Name) -> NSBitmapImageRep {
        let image = Theme.spaceIcon(Space.homeIcon, name: Space.homeName, size: 16, color: color)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = NSSize(width: 16, height: 16)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
            NSGraphicsContext.restoreGraphicsState()
        }
        return bitmap
    }

    private func alpha(_ bitmap: NSBitmapImageRep, atPoint x: CGFloat, _ y: CGFloat) -> CGFloat {
        bitmap.colorAt(x: Int(x * 2), y: Int(y * 2))?.alphaComponent ?? 0
    }

    func testTheLoonIsPaintedOnlyInTheSidebarsInkBlackInLightAndWhiteInDark() {
        for (appearance, ink) in [(NSAppearance.Name.aqua, CGFloat(0)), (.darkAqua, 1)] {
            let bitmap = drawn(.labelColor, in: appearance)
            var painted = 0, offInk: [String] = []
            for x in 0..<32 {
                for y in 0..<32 {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.alphaComponent > 0.1 else { continue }
                    painted += 1
                    if [color.redComponent, color.greenComponent, color.blueComponent].contains(where: { abs($0 - ink) > 0.03 }) {
                        offInk.append("\(x),\(y)")
                    }
                }
            }
            XCTAssertGreaterThan(painted, 60, "\(appearance.rawValue): the loon is drawn")
            XCTAssertEqual(offInk, [], "\(appearance.rawValue): pixels in another color")
        }
    }

    func testTheWingIsAFaintCutoutAndTheHeadHasNoEye() {
        let bitmap = drawn(.black, in: .aqua)
        // Points on the 16-unit square of scripts/icons/trace-home-loon.py: inside the wing, and the head where the app
        // icon's eye sits.
        XCTAssertEqual(alpha(bitmap, atPoint: 5.7, 7.2), 0.7, accuracy: 0.03, "the wing lets the sidebar show through")
        XCTAssertEqual(alpha(bitmap, atPoint: 13, 8.1), 1, accuracy: 0.03, "the head is solid, with no eye")
        XCTAssertEqual(alpha(bitmap, atPoint: 8, 2), 0, accuracy: 0.03, "above the loon is clear")
    }
}
