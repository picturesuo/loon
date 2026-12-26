// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The shell's fills resolve per appearance when drawn, rather than freezing whichever appearance
/// was current the first time the token was read.
@MainActor
final class ThemeAdaptiveColorTests: XCTestCase {
    private func components(_ color: NSColor, in name: NSAppearance.Name) -> [CGFloat] {
        var result: [CGFloat] = []
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let resolved = color.usingColorSpace(.sRGB)!
            result = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent, resolved.alphaComponent]
        }
        return result
    }

    private func assertComponents(_ actual: [CGFloat], _ expected: [CGFloat], _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, 4, message, file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a, e, accuracy: 0.001, message, file: file, line: line)
        }
    }

    func testControlFillResolvesPerAppearance() {
        assertComponents(components(Theme.controlFill, in: .aqua), [0, 0, 0, 0.06], "controlFill light")
        assertComponents(components(Theme.controlFill, in: .darkAqua), [1, 1, 1, 0.08], "controlFill dark")
    }

    func testHoverFillResolvesPerAppearance() {
        assertComponents(components(Theme.hoverFill, in: .aqua), [0, 0, 0, 0.05], "hoverFill light")
        assertComponents(components(Theme.hoverFill, in: .darkAqua), [1, 1, 1, 0.09], "hoverFill dark")
    }

    /// The old tokens froze at their first use: resolving under Dark first left them white in Light.
    func testResolvingDarkFirstDoesNotFreezeTheLightValue() {
        for (color, light, dark) in [(Theme.controlFill, [CGFloat(0), 0, 0, 0.06], [CGFloat(1), 1, 1, 0.08]),
                                     (Theme.hoverFill, [0, 0, 0, 0.05], [1, 1, 1, 0.09])] {
            assertComponents(components(color, in: .darkAqua), dark, "dark first")
            assertComponents(components(color, in: .aqua), light, "light after dark")
            assertComponents(components(color, in: .darkAqua), dark, "dark again")
        }
    }
}

/// Theme's drawn images (site monograms, space icons drawn as text, profile avatars) can be rendered on any thread,
/// as AppKit may draw an image off the main thread.
final class ThemeImageThreadingTests: XCTestCase {
    func testThemesDrawnImagesRenderOffTheMainThread() async throws {
        let profile = Profile(id: ProfileID(), name: "Ana", position: 0, lastSelectedSpaceID: SpaceID())
        let images: [(String, NSImage)] = await MainActor.run {
            [("monogram", Theme.monogram(for: "example.com", size: 16)),
             ("rounded monogram", Theme.monogram(for: "example.com", size: 16, rounded: true)),
             ("space initial", Theme.spaceIcon(nil, name: "Work", size: 15, color: .labelColor)),
             ("space emoji", Theme.spaceIcon("🌿", name: "Garden", size: 15, color: .labelColor)),
             ("profile avatar", Theme.profileAvatar(profile, size: 22))]
        }
        for (name, image) in images {
            let drawn: Bool = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let side = Int(image.size.width.rounded(.up))
                    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
                    NSGraphicsContext.restoreGraphicsState()
                    var painted = false
                    for x in 0..<side { for y in 0..<side where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { painted = true } }
                    continuation.resume(returning: painted)
                }
            }
            XCTAssertTrue(drawn, "\(name) is drawn")
        }
    }
}

/// A bug fix: a site without an icon showed its host's first letter, so app.slack.com read A and open.spotify.com O.
final class SiteInitialTests: XCTestCase {
    func testASiteShowsItsNamesLetterPastAPrefixThatNamesNoSite() {
        XCTAssertEqual(Theme.monogramLetter(for: "app.slack.com"), "S")
        XCTAssertEqual(Theme.monogramLetter(for: "open.spotify.com"), "S")
        XCTAssertEqual(Theme.monogramLetter(for: "www.figma.com"), "F")
        XCTAssertEqual(Theme.monogramLetter(for: "m.youtube.com"), "Y")
    }

    func testOtherSubdomainsKeepTheirOwnLetter() {
        XCTAssertEqual(Theme.monogramLetter(for: "mail.google.com"), "M")
        XCTAssertEqual(Theme.monogramLetter(for: "jira.example.com"), "J")
        XCTAssertEqual(Theme.monogramLetter(for: "app.com"), "A", "a site named app keeps its letter")
        XCTAssertEqual(Theme.monogramLetter(for: "127.0.0.1"), "1")
        XCTAssertEqual(Theme.monogramLetter(for: nil), "•")
    }
}
