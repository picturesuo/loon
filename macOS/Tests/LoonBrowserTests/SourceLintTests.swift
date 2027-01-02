// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest

/// Source rules for Swift, AppKit and WebKit sharp edges that each shipped as a bug once. Every rule reads the app's
/// Swift sources (macOS/Sources) with comments removed and fails with the file and line of each match. A line ending in
/// `// lint-allow: <rule> <reason>` is exempt from that rule.
final class SourceLintTests: XCTestCase {
    /// AppKit may run an image's drawing handler on any thread, and Swift 6 traps a closure isolated to the main actor
    /// that runs elsewhere: a handler formed in a `nonisolated` function is not isolated.
    func testImageDrawingHandlersAreFormedOffTheMainActor() {
        check("nonisolated-image-handler", "an NSImage drawing handler is formed outside a nonisolated function") { file, index in
            guard file.code[index].has(#"NSImage\(size:[^)]*flipped:"#) else { return false }
            let declaration = file.code[...index].last { $0.has(#"\bfunc\b"#) }
            return declaration?.has(#"\bnonisolated\b"#) != true
        }
    }

    /// NSTableView and NSOutlineView do not implement `draggingEnded(_:)`, so calling super unchecked raises an
    /// unrecognized selector exception.
    func testSuperDraggingEndedIsCheckedFirst() {
        check("checked-dragging-ended", "super.draggingEnded is called without instancesRespond(to:) just above") { file, index in
            file.code[index].has(#"super\.draggingEnded\("#)
                && !file.lines(index - 3...index).contains { $0.has(#"instancesRespond\(to:"#) }
        }
    }

    /// `FileHandle.write(_:)` and `FileHandle(forWritingAtPath:)` raise Objective-C exceptions Swift cannot catch;
    /// `try handle.write(contentsOf:)` throws instead.
    func testFileHandlesWriteWithThrowingCalls() {
        check("throwing-file-write", "use try handle.write(contentsOf:) and a throwing way to open the file") { file, index in
            file.code[index].has(#"\.write\(Data\(|FileHandle\(forWritingAtPath:"#)
        }
    }

    /// A script run without naming a content world runs in the page's, where the page can replace what it calls
    ///.
    func testScriptsNameTheirContentWorld() {
        check("script-content-world", "a page script call does not name Loon's content world") { file, index in
            guard file.code[index].has(#"\b(evaluateJavaScript|callAsyncJavaScript)\("#) else { return false }
            return !file.call(at: index).has(#"\b(in|contentWorld): *(\.defaultClient|[A-Za-z.]*[Ww]orld)\b"#)
        }
    }

    /// A web view's `url` is the navigation still loading; a site's settings follow the committed page.
    func testSiteSettingsFollowTheCommittedPage() {
        check("committed-site", "site(of:) is handed the web view's provisional URL") { file, index in
            file.code[index].has(#"site\(of:[^)]*webView\??\.url"#)
        }
    }

    /// An unowned reference crashes when its object goes first, as an app shut down by a discarding background check
    /// did under its windows; a weak one lets the code see that.
    func testNoUnownedReferences() {
        check("no-unowned", "use weak and handle nil") { file, index in file.code[index].has(#"\bunowned\b"#) }
    }

    /// A color derived from a dynamic system color once keeps the appearance it was derived in.
    func testDynamicSystemColorsAreNotFrozenInStatics() {
        let colors = "label|secondaryLabel|tertiaryLabel|quaternaryLabel|text|textBackground|windowBackground|controlBackground"
            + "|control|separator|selectedContentBackground|unemphasizedSelectedContentBackground|underPageBackground|controlAccent"
        check("frozen-system-color", "a static copy derived from a dynamic system color keeps one appearance") { file, index in
            file.code[index].has(#"static (let|var) [A-Za-z]+(: NSColor)? *= *NSColor\.("# + colors + #")Color\."#)
        }
    }

    /// AppKit resets a layer-backed view's layer shadow from `view.shadow`.
    func testShadowsAreSetOnTheView() {
        check("view-shadow", "set view.shadow; AppKit resets the layer's shadow") { file, index in
            file.code[index].has(#"layer\??\.shadow(Opacity|Radius|Offset|Color) *="#)
        }
    }

    /// A site's icon can be dark on a dark surface: it goes on its white plate.
    func testSiteArtworkSitsOnItsPlate() {
        check("site-icon-plate", "site artwork is shown without SiteIconPlate.image") { file, index in
            file.code[index].has(#"\.artwork\(for:"#)
                && !file.lines(index...index + 3).contains { $0.has(#"SiteIconPlate\.image\("#) }
        }
    }

    /// `Theme.spaceIcon` picks a space's initial when it has no icon; a fallback beside it hides that.
    func testSpaceIconsKeepTheirInitial() {
        check("space-icon-fallback", "Theme.spaceIcon already falls back to the space's initial") { file, index in
            file.code[index].has(#"spaceIcon\([^)]*\?\?"#)
        }
    }

    /// `underPageBackgroundColor` resolves in the current drawing appearance, not the page's.
    func testUnderPageColorResolvesInThePagesAppearance() {
        check("under-page-appearance", "underPageBackgroundColor is read outside performAsCurrentDrawingAppearance") { file, index in
            file.code[index].has("underPageBackgroundColor") && !file.code[index].has(#"\.observe\("#)
                && !file.lines(index - 2...index).contains { $0.has("performAsCurrentDrawingAppearance") }
        }
    }

    /// A table animates a row's new height and slides the rows under it unless the change runs in an animation group
    /// of no duration.
    func testRowHeightsChangeAtOnce() {
        check("row-height-at-once", "noteHeightOfRows runs outside a zero-duration animation group") { file, index in
            let line = file.code[index]
            guard line.has(#"noteHeightOfRows\(withIndexesChanged:"#), !line.has(#"override func|super\."#) else { return false }
            let above = file.lines(index - 3...index)
            return !(above.contains { $0.has("runAnimationGroup") } && above.contains { $0.has(#"duration = 0\b"#) })
        }
    }

    /// A popover's edge is in its anchor's coordinates, upside down in a flipped view.
    /// Every popover opens through a helper taking `opening: PopoverSide`, which maps the side through `isFlipped`.
    func testPopoversOpenThroughThePopoverSideHelper() {
        check("popover-side", "open it with show(from:opening:), which maps the side through the anchor's isFlipped") { file, index in
            guard file.code[index].has(#"preferredEdge:"#) else { return false }
            let declaration = file.code[...index].last { $0.has(#"\bfunc\b"#) }
            return declaration?.has(#"\bopening[a-z ]*: PopoverSide\b"#) != true
        }
    }

    /// The shorthand date format writes the Mac's time zone, whatever calendar the day came from.
    func testDatesNameTheirCalendarAndTimeZone() {
        check("date-time-zone", "use Date.FormatStyle with an explicit calendar and timeZone") { file, index in
            file.code[index].has(#"\.formatted\(date:"#)
        }
    }

    func testEveryAllowanceNamesARuleAndAReason() {
        let rules: Set = ["nonisolated-image-handler", "checked-dragging-ended", "throwing-file-write", "script-content-world",
                          "committed-site", "no-unowned", "frozen-system-color", "view-shadow", "site-icon-plate",
                          "space-icon-fallback", "under-page-appearance", "row-height-at-once", "popover-side", "date-time-zone"]
        for file in Self.sources {
            for (index, raw) in file.raw.enumerated() {
                guard let range = raw.range(of: "// lint-allow:") else { continue }
                let words = raw[range.upperBound...].split(separator: " ")
                if words.count < 2 || !rules.contains(String(words[0])) {
                    XCTFail("\(file.path):\(index + 1): a lint-allow names one rule of this test and then why")
                }
            }
        }
    }

    // MARK: Reading the sources

    struct Source {
        let path: String
        let raw: [String]
        /// `raw` without comments and with string contents blanked, line for line.
        let code: [String]

        /// The code of the lines in `range` that exist.
        func lines(_ range: ClosedRange<Int>) -> ArraySlice<String> {
            code[max(range.lowerBound, 0)...min(range.upperBound, code.count - 1)]
        }

        /// The call starting on line `index`, read to its closing parenthesis, at most 12 lines.
        func call(at index: Int) -> String {
            var depth = 0
            var text = ""
            for line in lines(index...index + 11) {
                for character in line {
                    text.append(character)
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1; if depth == 0 { return text } }
                }
                text.append("\n")
            }
            return text
        }
    }

    static let sources: [Source] = {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path } ?? []
        return files.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let path = "macOS/Sources" + url.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)
            return Source(path: path.replacingOccurrences(of: "//", with: "/"), raw: text.components(separatedBy: "\n"),
                          code: codeOnly(text).components(separatedBy: "\n"))
        }
    }()

    /// Swift text with comments removed and the contents of string literals replaced by spaces, keeping interpolated
    /// code and every line break, so rules see only code and line numbers stay the same.
    static func codeOnly(_ text: String) -> String {
        enum Context { case code(depth: Int), string(multiline: Bool, hashes: Int) }
        let characters = Array(text)
        var stack: [Context] = [.code(depth: 0)]
        var blockComments = 0
        var output = ""
        var index = 0
        func at(_ literal: String) -> Bool {
            index + literal.count <= characters.count && characters[index..<(index + literal.count)].elementsEqual(literal)
        }
        while index < characters.count {
            let character = characters[index]
            if character == "\n" { output.append("\n"); index += 1; continue }
            if blockComments > 0 {
                if at("*/") { blockComments -= 1; index += 2 } else if at("/*") { blockComments += 1; index += 2 } else { index += 1 }
                continue
            }
            switch stack[stack.count - 1] {
            case .code(let depth):
                if at("//") {
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                    continue
                }
                if at("/*") { blockComments = 1; index += 2; continue }
                let hashes = characters[index...].prefix { $0 == "#" }.count
                index += hashes
                output += String(repeating: "#", count: hashes)
                if at("\"\"\"") {
                    stack.append(.string(multiline: true, hashes: hashes)); output += "\"\"\""; index += 3; continue
                }
                if at("\"") { stack.append(.string(multiline: false, hashes: hashes)); output += "\""; index += 1; continue }
                if hashes > 0 { continue }
                if character == "(" { stack[stack.count - 1] = .code(depth: depth + 1) }
                if character == ")" {
                    if depth == 0, stack.count > 1 { stack.removeLast() } else { stack[stack.count - 1] = .code(depth: max(depth - 1, 0)) }
                }
                output.append(character)
                index += 1
            case .string(let multiline, let hashes):
                let pounds = String(repeating: "#", count: hashes)
                if at("\\" + pounds + "(") { stack.append(.code(depth: 0)); output += "\\" + pounds + "("; index += hashes + 2; continue }
                if at("\\" + pounds) {
                    output += String(repeating: " ", count: hashes + 1)
                    index += hashes + 1
                    if index < characters.count, characters[index] != "\n" { output += " "; index += 1 }
                    continue
                }
                let close = (multiline ? "\"\"\"" : "\"") + pounds
                if at(close) { stack.removeLast(); output += close; index += close.count; continue }
                output.append(" ")
                index += 1
            }
        }
        return output
    }

    /// Fails at each line where `matches` holds and no `// lint-allow: <rule>` exempts it.
    private func check(_ rule: String, _ message: String, matches: (Source, Int) -> Bool) {
        XCTAssertFalse(Self.sources.isEmpty, "no Swift sources found")
        for file in Self.sources {
            for index in file.code.indices where matches(file, index) {
                if file.raw[index].has(#"// lint-allow: "# + rule + #" \S"#) { continue }
                XCTFail("\(file.path):\(index + 1): [\(rule)] \(message)")
            }
        }
    }
}

private extension StringProtocol {
    func has(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}
