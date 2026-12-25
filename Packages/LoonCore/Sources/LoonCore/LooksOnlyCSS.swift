// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The CSS a Boost file may carry: rules, plain or inside `@media` or `@supports`, made only of the parts listed here.
///
/// It is a list of what is allowed because a page fetches a font it declared as soon as it draws a character that font
/// covers, picks a face it had not used, or measures the font. A rule on what a page shows could time that fetch to
/// tell the page's server about the person, and it takes no font name or address: other letter case, generated
/// content, another weight, a width in `ch`, an underline or hidden text shown again each do it in WebKit. A part is
/// listed only if nothing it does asks for a page's font; the app's `BoostFontTests` tries every property in WebKit.
enum LooksOnlyCSS {
    static let properties = Set("""
        color opacity accent-color caret-color fill stroke stroke-width mix-blend-mode isolation
        background background-color background-image background-position background-size background-repeat
        background-origin background-clip background-attachment background-blend-mode
        -webkit-background-clip -webkit-text-fill-color
        border border-width border-style border-color border-collapse border-spacing
        border-top border-right border-bottom border-left border-block border-inline
        border-top-width border-right-width border-bottom-width border-left-width
        border-top-style border-right-style border-bottom-style border-left-style
        border-top-color border-right-color border-bottom-color border-left-color
        border-radius border-top-left-radius border-top-right-radius border-bottom-left-radius border-bottom-right-radius
        outline outline-width outline-style outline-color outline-offset box-shadow text-shadow
        filter backdrop-filter -webkit-backdrop-filter
        margin margin-top margin-right margin-bottom margin-left margin-block margin-inline
        margin-block-start margin-block-end margin-inline-start margin-inline-end
        padding padding-top padding-right padding-bottom padding-left padding-block padding-inline
        padding-block-start padding-block-end padding-inline-start padding-inline-end
        width min-width max-width height min-height max-height
        inline-size min-inline-size max-inline-size block-size min-block-size max-block-size
        box-sizing aspect-ratio object-fit object-position
        display visibility position top right bottom left inset z-index float clear overflow overflow-x overflow-y
        vertical-align gap row-gap column-gap order
        flex flex-basis flex-direction flex-flow flex-grow flex-shrink flex-wrap
        grid-template-columns grid-template-rows grid-template-areas grid-column grid-row grid-area grid-auto-flow
        grid-auto-columns grid-auto-rows
        align-content align-items align-self justify-content justify-items justify-self
        place-content place-items place-self
        font-family font-size line-height letter-spacing word-spacing text-align text-indent
        text-decoration text-decoration-color text-decoration-style text-decoration-thickness
        text-underline-offset white-space word-break overflow-wrap word-wrap
        transform transform-origin translate rotate scale
        pointer-events -webkit-user-select scrollbar-width scrollbar-color
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static let functions = Set("""
        calc min max clamp
        rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix light-dark
        linear-gradient radial-gradient conic-gradient
        repeating-linear-gradient repeating-radial-gradient repeating-conic-gradient
        repeat minmax fit-content
        blur brightness contrast drop-shadow grayscale hue-rotate invert opacity saturate sepia
        translate translatex translatey translatez translate3d scale scalex scaley scalez scale3d
        rotate rotatex rotatey rotatez rotate3d skew skewx skewy matrix matrix3d perspective
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Units that need nothing from a font but its size. `ch`, `ex`, `cap`, `ic` and `lh` measure the font itself.
    static let units = Set("""
        px em rem vw vh vi vb vmin vmax svw svh lvw lvh dvw dvh fr deg grad rad turn cm mm in pt pc q
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The one value some properties may take. Text a page hid is drawn for the first time once shown, and WebKit
    /// loads an element's font to place a line under it even when the element is empty or hidden.
    static let values = ["display": "none", "visibility": "hidden", "text-decoration": "none"]

    /// Pseudo-classes that say where an element is or whether the pointer or keyboard is on it, never what a field
    /// holds. No pseudo-element is here: a rule on `::before` alone makes WebKit load the font of an empty element.
    static let pseudoClasses = Set("""
        root link visited hover active focus focus-visible focus-within not is where has lang dir
        first-child last-child only-child nth-child nth-last-child
        first-of-type last-of-type only-of-type nth-of-type nth-last-of-type
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Why `css` is not looks-only CSS, or nil. Anything a CSS reader could split differently from this one, such as
    /// a bracket that never opened or a line break in a string, is refused rather than guessed at.
    ///
    /// It reads Unicode scalars, as CSS does: a `Character` can join `{` to an accent after it, and hide it.
    static func problem(in css: String) -> SharedBoost.Problem? {
        // CSS reads an unquoted address as one token up to its `)`, quotes and braces included, and skips the two
        // HTML comment marks between rules, so the reading below holds only without them.
        if mentionsAddress(css) { return .notLooks("url()") }
        let scalars = Array(css.unicodeScalars)
        for mark in ["<!--", "-->"] where scalars.contains(mark.unicodeScalars) { return .notLooks(mark) }

        var text = [Unicode.Scalar]()
        var closers = [Unicode.Scalar]()
        var quote: Unicode.Scalar?
        /// The rules open around the text being read: true for an `@` rule, which holds rules, false for a style
        /// rule, which holds declarations.
        var holdsRules = [Bool]()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if scalar == "\\" {
                text.append(scalar)
                if index < scalars.count { text.append(scalars[index]) }
                index += 1
            } else if let open = quote {
                if lineBreaks.contains(scalar) { return .unreadableCSS }
                if scalar == open { quote = nil }
                text.append(scalar)
            } else if scalar == "/", index < scalars.count, scalars[index] == "*" {
                index = scalars[(index + 1)...].firstRange(of: "*/".unicodeScalars)?.upperBound ?? scalars.count
                text.append(" ")
            } else if ["{", "}", ";"].contains(scalar) {
                guard closers.isEmpty else { return .unreadableCSS }
                let read = trimmed(text[...])
                text = []
                if scalar == "{" {
                    guard holdsRules.last != false else { return .notLooks("nested rules") }
                    if let rule = atRule(read) {
                        guard ["@media", "@supports"].contains(rule) else { return .notLooks(rule) }
                    } else if let problem = problem(inSelector: read) {
                        return problem
                    }
                    holdsRules.append(read.first == "@")
                } else {
                    if let problem = problem(inDeclaration: read) { return problem }
                    if scalar == "}", holdsRules.popLast() == nil { return .unreadableCSS }
                }
            } else {
                switch scalar {
                case "\"", "'": quote = scalar
                case "(": closers.append(")")
                case "[": closers.append("]")
                case ")", "]": if closers.popLast() != scalar { return .unreadableCSS }
                default: break
                }
                text.append(scalar)
            }
        }
        // CSS closes whatever the sheet's end leaves open, so the text left is read like any other.
        return problem(inDeclaration: trimmed(text[...]))
    }

    /// Why `selector`, a part a Boost hides, is not looks-only, or nil.
    static func problem(inSelector selector: String) -> SharedBoost.Problem? {
        mentionsAddress(selector) ? .notLooks("url()") : problem(inSelector: Array(selector.unicodeScalars)[...])
    }

    private static func problem(inSelector text: ArraySlice<Unicode.Scalar>) -> SharedBoost.Problem? {
        var rest = text
        while let scalar = rest.popFirst() {
            switch scalar {
            case "\\": rest = rest.dropFirst()
            case "\"", "'":
                while let next = rest.popFirst(), next != scalar { if next == "\\" { rest = rest.dropFirst() } }
            case ":":
                let name = string(rest.prefix { isNamePart($0) || $0 == ":" || $0 == "\\" }).lowercased()
                guard pseudoClasses.contains(name) else { return .notLooks(":" + name) }
            case "[":
                // A page may keep what a person types in a field's `value` attribute.
                let name = string(unescaped(rest.prefix { !["]", "=", "~", "^", "$"].contains($0) })).lowercased()
                if name.split(whereSeparator: { $0 == "|" || $0 == "*" || $0.isWhitespace }).last == "value" { return .notLooks("[value]") }
            default: break
            }
        }
        return nil
    }

    private static func problem(inDeclaration text: ArraySlice<Unicode.Scalar>) -> SharedBoost.Problem? {
        guard !text.isEmpty else { return nil }
        if let rule = atRule(text) { return .notLooks(rule) }
        guard let colon = text.firstIndex(of: ":") else { return .unreadableCSS }
        let property = string(trimmed(text[..<colon])).lowercased()
        guard properties.contains(property) else { return .notLooks(property) }
        var value = trimmed(text[(colon + 1)...])
        if let mark = value.lastIndex(of: "!") { value = trimmed(value[..<mark]) }
        if property == "font-family" {
            // Written plainly a generic family is a keyword; quoted, or beside another word, it is a name a page may
            // declare. `inherit` and its kind take the page's own font back.
            for family in value.split(separator: ",", omittingEmptySubsequences: false).map(trimmed)
            where !Boost.genericFonts.contains(string(family).lowercased()) { return .pageFont(string(family)) }
            return nil
        }
        if let allowed = values[property] {
            return string(value).lowercased() == allowed ? nil : .notLooks("\(property): \(string(value))")
        }
        // No looks-only value needs an escape, which could spell any name.
        guard !value.contains("\\") else { return .notLooks("\\") }
        var rest = value
        while let scalar = rest.first {
            guard isNamePart(scalar) else { rest = rest.dropFirst(); continue }
            let word = rest.prefix(while: isNamePart)
            let isColor = rest.startIndex > value.startIndex && value[rest.startIndex - 1] == "#"
            rest = rest[word.endIndex...]
            let name = string(word).lowercased()
            if rest.first == "(" {
                guard functions.contains(name) else { return .notLooks(name + "()") }
            } else if ["inherit", "revert-layer"].contains(name) {
                // These can bring back an image the page itself declared and never showed.
                return .notLooks(name)
            } else if !isColor, let unit = name.wholeMatch(of: /-?[0-9]+(?:e-?[0-9]+)?(.*)/)?.1, !unit.isEmpty, !units.contains(String(unit)) {
                return .notLooks("the unit \(unit)")
            }
        }
        return nil
    }

    /// Whether `css` holds `url(`, however its escapes spell it.
    private static func mentionsAddress(_ css: String) -> Bool {
        string(unescaped(Array(css.unicodeScalars)[...])).lowercased().unicodeScalars.contains("url(".unicodeScalars)
    }

    /// The name of the `@` rule `text` starts, in lower case with its `@`, or nil when it starts none.
    private static func atRule(_ text: ArraySlice<Unicode.Scalar>) -> String? {
        guard text.first == "@" else { return nil }
        return "@" + string(text.dropFirst().prefix { isNamePart($0) || $0 == "\\" }).lowercased()
    }

    /// Whether CSS keeps `scalar` in the name it is written in: every character past ASCII is part of a name.
    private static func isNamePart(_ scalar: Unicode.Scalar) -> Bool {
        !scalar.isASCII || scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_"
    }

    private static let lineBreaks: Set<Unicode.Scalar> = ["\n", "\r", "\u{0C}"]

    /// `text` without the whitespace around it: CSS's own only, since any other space is part of a name, so serif
    /// followed by a no-break space is a family a page may declare.
    private static func trimmed(_ text: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        let space = lineBreaks.union([" ", "\t"])
        guard let first = text.firstIndex(where: { !space.contains($0) }),
              let last = text.lastIndex(where: { !space.contains($0) }) else { return [] }
        return text[first...last]
    }

    private static func string(_ text: some Collection<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text)
        return String(view)
    }

    /// `text` with its backslash escapes replaced by the characters they stand for, as CSS reads them: up to six
    /// hex digits and one following space, or any other character as itself.
    private static func unescaped(_ text: ArraySlice<Unicode.Scalar>) -> [Unicode.Scalar] {
        var output = [Unicode.Scalar]()
        var rest = text
        while let scalar = rest.popFirst() {
            guard scalar == "\\", let next = rest.first else { output.append(scalar); continue }
            let digits = rest.prefix(6).prefix { $0.properties.isASCIIHexDigit }
            rest = rest.dropFirst(max(1, digits.count))
            if digits.isEmpty {
                output.append(next)
            } else {
                if rest.starts(with: "\r\n".unicodeScalars) { rest = rest.dropFirst() }
                if let space = rest.first, space == " " || space == "\t" || lineBreaks.contains(space) { rest = rest.dropFirst() }
                output.append(UInt32(string(digits), radix: 16).flatMap(Unicode.Scalar.init) ?? "\u{FFFD}")
            }
        }
        return output
    }
}
