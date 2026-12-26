// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The colors of the address field's Boost button, from the Boost icon part of the plan that redesigned Settings and
/// the Boost panel: quiet when off and blue while a Boost changes the page, each at least 3:1 against the address
/// field in Light and Dark over all 8 sidebar colors.
@MainActor
final class BoostButtonColorTests: XCTestCase {
    /// WCAG 2's minimum for an icon against what it is drawn on, the 3:1 the plan asks for.
    static let iconContrast = 3.0

    /// Light and Dark as a plain window has them, and as the glass around the sidebar's own content does, where the
    /// system's label colors are opaque greys.
    private static let looks: [(shown: NSAppearance.Name, plain: NSAppearance.Name)] =
        [(.aqua, .aqua), (.darkAqua, .darkAqua), (.vibrantLight, .aqua), (.vibrantDark, .darkAqua)]

    /// What the sidebar look editor's colors draw at each strength it offers, and Neutral Glass, in each of the looks.
    private func everySidebar(_ body: (String, SidebarChrome, NSAppearance) throws -> Void) throws {
        let strengths = SpaceSettings.tintStrengthRange
        let percents = [0] + Array(Int((strengths.lowerBound * 100).rounded())...Int((strengths.upperBound * 100).rounded()))
        for (name, _) in Self.looks {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for (hue, accent) in zip(SidebarLookController.hues, Theme.accentPresets) {
                for percent in percents {
                    let tint = SpaceSettings(accent: accent).shownTint(under: percent == 0 ? .neutral : .tinted,
                                                                       strength: Double(percent) / 100)
                    try body("\(name.rawValue), hue \(Int(hue)) at \(percent) %", SidebarChrome.make(tint: tint, appearance: appearance),
                             appearance)
                }
            }
        }
    }

    /// The person's own window drew the field in Dark about a `backgroundTolerance` lighter than the estimate, so the
    /// glyph has to read there too.
    func testTheQuietGlyphReadsOverEverySidebarColorAndIsNeverFullInk() throws {
        try everySidebar { sidebar, chrome, _ in
            let ink = chrome.fieldGlyph.withAlphaComponent(1)
            for (glass, drawn) in [("as estimated", 0), ("closer to the ink", SelectionStyle.backgroundTolerance)] {
                let field = SidebarChrome.mix(chrome.field, ink, drawn)
                XCTAssertGreaterThanOrEqual(chrome.contrast(of: chrome.fieldGlyph, over: field), Self.iconContrast,
                                            "\(sidebar), the glass \(glass)")
            }
            XCTAssertLessThan(chrome.fieldGlyph.alphaComponent, 1, "quiet: \(sidebar)")
        }
    }

    /// Over a sidebar with no color of its own the glyph is as quiet as the system's secondary label, as the link and
    /// site controls glyphs beside it always were.
    func testWithoutATintTheQuietGlyphHasTheSystemsSecondaryStrength() throws {
        for (shown, plain) in Self.looks {
            var system: CGFloat?
            try XCTUnwrap(NSAppearance(named: plain)).performAsCurrentDrawingAppearance {
                system = NSColor.secondaryLabelColor.usingColorSpace(.sRGB)?.alphaComponent
            }
            let chrome = SidebarChrome.make(appearance: try XCTUnwrap(NSAppearance(named: shown)))
            XCTAssertEqual(chrome.fieldGlyph.alphaComponent, try XCTUnwrap(system), accuracy: 0.05,
                           "within the one step the strength is raised by: \(shown.rawValue)")
        }
    }

    /// The Mac's blue, its accent unless the person chose another, stays blue while it is moved toward the text color:
    /// the same hue, with at least a quarter of its saturation left where Dark's strongest tints pale it most.
    func testTheLitGlyphReadsOverEverySidebarColorAndStaysBlue() throws {
        try everySidebar { sidebar, chrome, appearance in
            var system: NSColor?
            appearance.performAsCurrentDrawingAppearance { system = NSColor.systemBlue.usingColorSpace(.sRGB) }
            let blue = try XCTUnwrap(system)
            let lit = try XCTUnwrap(chrome.fieldGlyph(lit: blue).usingColorSpace(.sRGB))
            XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(lit, chrome.field), Self.iconContrast, sidebar)
            XCTAssertEqual(lit.alphaComponent, 1, sidebar)
            XCTAssertEqual(lit.hueComponent, blue.hueComponent, accuracy: 0.01, sidebar)
            XCTAssertGreaterThanOrEqual(lit.saturationComponent, 0.25 * blue.saturationComponent, sidebar)
        }
    }
}

/// The Boost button in the window, from the same plan: it wears the quiet color while no Boost is on and the lit one
/// while a Boost changes the page.
@MainActor
final class BoostButtonTests: ShellTestCase {
    /// On the plan card's own sidebar, the look editor's teal at its strongest, the system's secondary label reads at
    /// 2.7:1 in Dark and its blue under 2:1. The pictures show the button at its real 17 points.
    func testTheButtonIsQuietWhenOffAndBlueWhileABoostChangesThePageOverAStrongTint() async throws {
        _ = try await openTab("/field-notes", title: "Atlas field notes")
        let field = window.sidebar.addressField, button = field.boostButton
        defer { window.window?.appearance = nil }
        let teal = RGBAColor(sidebarHue: 175, alpha: SpaceSettings.tintStrengthRange.upperBound)
        var boost = try XCTUnwrap(Boost(name: "Readable", url: server.url("/field-notes")))
        boost.css = "p { color: teal }"

        /// The contrast `color` has where the button is drawn: over the field's fill, in the sidebar's appearance.
        func contrast(of color: NSColor?) throws -> Double {
            let chrome = window.sidebar.chrome
            var drawn: NSColor?
            window.sidebar.view.effectiveAppearance.performAsCurrentDrawingAppearance {
                drawn = color?.usingColorSpace(.sRGB)
            }
            return chrome.contrast(of: try XCTUnwrap(drawn), over: chrome.field)
        }
        func show(_ appearance: NSAppearance.Name) {
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            drawSidebar(with: teal)
        }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            show(appearance)
            XCTAssertEqual(button.accessibilityLabel(), "Boost This Site", name)
            XCTAssertEqual(button.contentTintColor, field.siteControlsButton.contentTintColor,
                           "at rest it is the grey of the glyphs beside it: \(name)")
            XCTAssertLessThan(try XCTUnwrap(button.contentTintColor).alphaComponent, 1, "quiet, never full ink: \(name)")
            XCTAssertGreaterThanOrEqual(try contrast(of: button.contentTintColor), BoostButtonColorTests.iconContrast, name)
            try await saveScreenshot("boost-button-teal-off-\(name)", appearance: appearance)
        }

        try browser.tryPerform([.addBoost(boost)])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            show(appearance)
            XCTAssertEqual(button.accessibilityLabel(), "Edit Boost Readable", name)
            var accent: NSColor?
            window.sidebar.view.effectiveAppearance.performAsCurrentDrawingAppearance {
                accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)
            }
            XCTAssertEqual(button.contentTintColor, window.sidebar.chrome.fieldGlyph(lit: try XCTUnwrap(accent)),
                           "it takes the Mac's accent, as far as the field lets it read: \(name)")
            XCTAssertNotEqual(button.contentTintColor, field.siteControlsButton.contentTintColor,
                              "it stands apart from the glyphs at rest: \(name)")
            XCTAssertGreaterThanOrEqual(try contrast(of: button.contentTintColor), BoostButtonColorTests.iconContrast, name)
            try await saveScreenshot("boost-button-teal-lit-\(name)", appearance: appearance)
        }
    }

    /// The plan's sentence for a Boosts page with none of the person's own follows the Boost button's picture and
    /// says "this" of it, and the plan has the app say "Boost button", which is what VoiceOver hears in its place.
    func testTheEmptyBoostsPageShowsTheBoostButtonAndNamesItForVoiceOver() throws {
        let settings = SettingsWindowController.show(for: browser, pane: .boosts)
        let tile = try XCTUnwrap(settings.boostsIfShown).emptyTile
        let picture = try XCTUnwrap(tile.subviews.lazy.compactMap { $0 as? NSImageView }.first, "the Boost button's picture")
        XCTAssertGreaterThan(picture.image?.size.width ?? 0, 0, "a symbol name nothing draws leaves an empty picture")
        tile.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(picture.frame.maxX, tile.titleLabel.convert(tile.titleLabel.bounds, to: tile).minX,
                                 "the picture comes first, so \"this\" is it")
        XCTAssertEqual(tile.titleLabel.stringValue, "Click this at the end of any address to make one.")
        XCTAssertTrue(tile.isAccessibilityElement())
        XCTAssertEqual(tile.accessibilityValue() as? String, "Click the Boost button at the end of any address to make one.")
        XCTAssertFalse(tile.titleLabel.isAccessibilityElement(), "VoiceOver reads the sentence once")
    }
}
