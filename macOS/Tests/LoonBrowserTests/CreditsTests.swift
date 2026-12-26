// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// Everyone who gets Loon gets its licence and the credits of the software it carries, readable from About Loon,
/// which shows the bundle's Credits.html. These read the source copies the build ships (macOS/App), as the About
/// panel reads them; PackagedAppTests check that a built app carries them.
@MainActor
final class CreditsTests: XCTestCase {
    /// macOS/App in the source these tests were built from.
    static let app = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App", directoryHint: .isDirectory)
        .standardizedFileURL

    /// The text the standard About panel shows for a Credits.html: AppKit's HTML import of the file.
    static func creditsText(_ url: URL) throws -> String {
        try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
    }

    /// Runs of whitespace as one space, so a licence reflowed into paragraphs compares with its wrapped original.
    static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Lucide's ISC licence asks that its notice go with every copy, so the notice and the credits name exactly
    /// the Lucide icons the window controls draw.
    func testTheLucideNoticeAndTheCreditsNameEveryGlyphTheChromeDraws() throws {
        func glyphs(in text: String, after label: String) throws -> Set<String> {
            let line = try XCTUnwrap(text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(label) }, label)
            return Set(line.dropFirst(label.count).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }
        let notice = try String(contentsOf: Self.app.appending(path: "Lucide-NOTICE.txt"), encoding: .utf8)
        XCTAssertEqual(try glyphs(in: notice, after: "Chrome glyphs:"), ChromeGlyph.lucideNames)
        let credits = try Self.creditsText(Self.app.appending(path: "Credits.html"))
        XCTAssertEqual(try glyphs(in: credits, after: "Glyphs:"), ChromeGlyph.lucideNames)
    }

    /// The credits carry Lucide's ISC and Feather's MIT licence texts word for word as the shipped notice has them,
    /// and name the licence of Loon, of the filter lists the blocker is made from, and of the Chromium engine.
    func testTheCreditsCarryTheLucideNoticeWordForWordAndNameEveryLicence() throws {
        let credits = Self.words(try Self.creditsText(Self.app.appending(path: "Credits.html")))
        let notice = try String(contentsOf: Self.app.appending(path: "Lucide-NOTICE.txt"), encoding: .utf8)
        // The notice's first paragraph names the glyphs and Lucide's source; the licences follow it.
        let licences = notice.components(separatedBy: "\n\n").dropFirst().map(Self.words).filter { !$0.isEmpty }
        XCTAssertEqual(licences.count, 9, "ISC: title, copyright, grant, warranty; MIT: title, copyright, grant, condition, warranty")
        for paragraph in licences {
            XCTAssertTrue(credits.contains(paragraph), paragraph)
        }
        for named in ["Mozilla Public License 2.0", "inside the app as LICENSE",
                      "EasyList and EasyPrivacy", "Creative Commons Attribution-ShareAlike 3.0 Unported",
                      "Chromium Embedded Framework (CEF)", "Chromium-CREDITS.html"] {
            XCTAssertTrue(credits.contains(named), named)
        }
    }

    /// A legal requirement for release: About Loon says plainly that Loon is not Arc's, since Loon imports from Arc and names it.
    func testTheCreditsSayLoonIsNotAffiliatedWithArc() throws {
        let credits = Self.words(try Self.creditsText(Self.app.appending(path: "Credits.html")))
        XCTAssertTrue(credits.contains("Loon is not affiliated with Arc or The Browser Company."), credits)
    }
}
