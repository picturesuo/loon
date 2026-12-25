// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The floating cards (launcher, File Library, page requests, find) keep their soft shadow in a hidden
/// window, through Light/Dark switches. Shadow values set on the layer alone were reset by AppKit: to none
/// once the view joined a window, and to NSShadow's default after an appearance switch.
@MainActor
final class CardShadowTests: ShellTestCase {
    func testFloatingCardsKeepTheirShadowThroughAppearanceSwitches() throws {
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        /// Each card with its shadow: blur radius, color alpha and vertical offset.
        func check(_ cards: [(String, NSView, radius: CGFloat, alpha: CGFloat, y: CGFloat)]) {
            for (name, appearance) in [("in Light", NSAppearance.Name.aqua), ("after switching to Dark", .darkAqua),
                                       ("after switching back to Light", .aqua)] {
                window.window?.appearance = NSAppearance(named: appearance)
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                for (card, view, radius, alpha, y) in cards {
                    let what = "\(card) card, \(name)"
                    XCTAssertNotNil(view.window, "\(what) is in the window")
                    XCTAssertEqual(view.layer?.shadowOpacity ?? 0, 1, accuracy: 0.01, what)
                    XCTAssertEqual(view.layer?.shadowRadius ?? 0, radius, accuracy: 0.01, what)
                    XCTAssertEqual(view.layer?.shadowOffset.height ?? 0, y, accuracy: 0.01, what)
                    XCTAssertEqual(view.layer?.shadowColor?.alpha ?? 0, alpha, accuracy: 0.01, what)
                }
            }
        }
        // The launcher and the File Library are never open together.
        window.showCommandBar(nil)
        let launcher = try XCTUnwrap(window.commandBar?.overlay.card)
        // The launcher, modal-like over its scrim, casts a deeper shadow than the small cards.
        check([("launcher", launcher, 22, 0.28, -8), ("prompt", window.content.promptBar, 12, 0.18, -3),
               ("find", window.content.findBar, 12, 0.18, -3)])
        window.commandBar?.close(restoringFocus: false)
        window.showDownloads(nil)
        // The Library's shadow falls evenly to the side where it covers the page.
        check([("File Library", try XCTUnwrap(window.shelf?.overlay.panel), 24, 0.25, 0)])
    }

    /// The opaque cards cast their shadow from their outline, so Core Animation draws it without an offscreen pass
    /// over the card's content on every frame it moves or resizes: the launcher resizes as rows come and go, and the
    /// prompt and find bars with their pane. The outline must keep up with the card's size.
    func testOpaqueCardsCastTheirShadowFromAnOutlineTheirSize() throws {
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        window.showCommandBar(nil)
        let launcher = try XCTUnwrap(window.commandBar?.overlay.card)
        func check(_ what: String) {
            root.layoutSubtreeIfNeeded()
            for (name, card) in [("launcher", launcher as NSView), ("prompt", window.content.promptBar),
                                 ("find", window.content.findBar)] {
                XCTAssertEqual(card.layer?.shadowPath?.boundingBox, card.bounds, "\(name) card's outline, \(what)")
            }
            // Every layer in the window that casts a shadow while the launcher is open has an outline to cast it from.
            var unoutlined: [CALayer] = []
            func visit(_ layer: CALayer) {
                if !layer.isHidden, layer.shadowOpacity > 0, layer.shadowPath == nil { unoutlined.append(layer) }
                layer.sublayers?.forEach(visit)
            }
            root.layer.map(visit)
            XCTAssertEqual(unoutlined.map(\.description), [], "shadows drawn from their content's alpha, \(what)")
        }
        check("as it opens")
        window.window?.setContentSize(NSSize(width: 1100, height: 700))
        check("after the window shrank")
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        check("after the window grew")
    }
}
