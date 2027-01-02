// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Loon's own visual tokens. Built on system colors and SF Symbols so light/dark mode,
/// accent color and increased contrast follow the person's macOS settings.
@MainActor
enum Theme {
    static let sidebarWidth: CGFloat = 250
    /// Sidebar rows, measured against Arc's at 2x: one row every 41 pt once the outline's 2 pt between rows is added,
    /// a 36 pt plate centered in it, a 16 pt icon 18 pt from the sidebar's edge and 14 pt words 44.5 pt from it.
    static let rowHeight: CGFloat = 39
    static let rowPlateHeight: CGFloat = 36
    static let compactRowHeight: CGFloat = 30
    static let rowTitleSize: CGFloat = 14
    static let compactRowTitleSize: CGFloat = 12
    /// From a row's icon to its title.
    static let rowIconGap: CGFloat = 10.5
    /// Where a top-level row's icon and title start, from the sidebar's leading edge; the space heading and the New Tab
    /// row line up with them.
    static let rowIconX: CGFloat = 18
    static var rowTitleX: CGFloat { rowIconX + siteIconSize + rowIconGap }
    /// How far the address field, pinned tiles, row plates and the line above New Tab keep from the sidebar's edges.
    static let sidebarInset: CGFloat = 8
    /// The corner of the address field, pinned tiles and row plates.
    static let sidebarCorner: CGFloat = 11
    static let corner: CGFloat = 8
    /// Site icons and letters in rows and favorite tiles.
    static let siteIconSize: CGFloat = 16
    /// Closed pages stay quieter, but real artwork must remain recognizable at sidebar size.
    static func siteIconAlpha(quiet: Bool, hasArtwork: Bool) -> CGFloat {
        quiet ? (hasArtwork ? 0.85 : 0.6) : 1
    }

    nonisolated static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
    /// Resolved when drawn; withAlphaComponent on a system color freezes one appearance.
    nonisolated static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { isDark($0) ? dark : light }
    }
    /// Light's chrome surface, under the sidebar, around the page and in the launcher's card: near-white as Arc's,
    /// whose sidebar reads (247, 248, 250) and whose search card (248, 248, 248) in Light. macOS's window background
    /// (236) drew Loon's sidebar at 233, the frame around the page at 220 and the card at 236, which read as dull grey
    /// beside it. It stays 9 levels under a white page, so the rounded page keeps its edge in the frame.
    static let lightSurface = NSColor(srgbRed: 246 / 255.0, green: 246 / 255.0, blue: 247 / 255.0, alpha: 1)
    /// How much of the sidebar's glass the light surface covers in Light: enough to read as Arc's white, with a little of
    /// what is behind the window still showing.
    static let lightSidebarCover: CGFloat = 0.9
    /// The surface the chrome is drawn over: `lightSurface` in Light, the window background in Dark.
    static let chromeSurface = adaptive(light: lightSurface, dark: .windowBackgroundColor)
    /// A card raised over the sidebar: white in Light, a faint lift in Dark.
    static let cardSurface = adaptive(light: NSColor.white.withAlphaComponent(0.92), dark: NSColor.white.withAlphaComponent(0.07))
    /// Text wells and their cards: address field, suggestions card, find field.
    static let controlFill = adaptive(light: NSColor.black.withAlphaComponent(0.06), dark: NSColor.white.withAlphaComponent(0.08))
    nonisolated static func controlFillAlpha(_ appearance: NSAppearance) -> CGFloat { isDark(appearance) ? 0.08 : 0.06 }
    /// The sidebar's address field and pinned tiles: Arc's white at 10 % in Dark, the text wells' strength in Light.
    static let sidebarFill = adaptive(light: NSColor.black.withAlphaComponent(0.06), dark: NSColor.white.withAlphaComponent(0.10))
    nonisolated static func sidebarFillAlpha(_ appearance: NSAppearance) -> CGFloat { isDark(appearance) ? 0.10 : 0.06 }
    /// The line above New Tab: Arc's white at 16 % in Dark, the separator in Light.
    static let sidebarDivider = adaptive(light: .separatorColor, dark: NSColor.white.withAlphaComponent(0.16))
    static let hoverFill = adaptive(light: NSColor.black.withAlphaComponent(0.05), dark: NSColor.white.withAlphaComponent(0.09))
    /// Behind a bottom-strip button while it is held down.
    static let pressFill = adaptive(light: NSColor.black.withAlphaComponent(0.1), dark: NSColor.white.withAlphaComponent(0.16))
    /// The half of a split row whose page has the keyboard, under the accent's outline.
    static let focusedHalfFill = adaptive(light: NSColor.white.withAlphaComponent(0.85), dark: NSColor.white.withAlphaComponent(0.16))
    /// Behind a row's title while it is renamed.
    static let editingFill = adaptive(light: .textBackgroundColor, dark: NSColor.white.withAlphaComponent(0.08))
    static let hairline = NSColor.separatorColor

    /// The colors of Arc's + panel, worked out from the space's accent: the same in Light and
    /// Dark, as Arc's are. From Arc's blue accent (101, 104, 255) they give its panel (6, 7, 38) and its chosen
    /// row's plate (51, 53, 141).
    struct AccentMenu: Equatable {
        /// The panel's fill: the accent's hue, more saturated, at 15 % brightness.
        var fill: NSColor
        /// The chosen row's plate: about halfway from the fill to the accent.
        var plate: NSColor
        /// The lines between groups.
        var divider: NSColor
    }

    static func accentMenu(_ accent: NSColor) -> AccentMenu {
        let color = accent.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.4, green: 0.41, blue: 1, alpha: 1)
        let fill = NSColor(hue: color.hueComponent, saturation: min(1, color.saturationComponent * 1.4), brightness: 0.15, alpha: 1)
        return AccentMenu(fill: fill, plate: SidebarChrome.mix(fill, color, 0.475), divider: color.withAlphaComponent(0.4))
    }
    /// Page prompts and the find bar share one raised sheet: white in Light, a grey a step above the window in Dark,
    /// so a prompt reads as the shell's own over any page.
    static let sheetFill = adaptive(light: .white, dark: NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1))
    static let sheetCorner: CGFloat = 14

    /// The shadow of a floating card (downloads panel, page requests, find; the launcher over its scrim casts a
    /// deeper one). Given as an NSShadow, which AppKit maps to the same layer values in every appearance; layer
    /// shadow values set directly are reset when the view joins a window or the appearance changes.
    static func cardShadow(alpha: CGFloat = 0.18, blur: CGFloat = 12, y: CGFloat = -3) -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = NSSize(width: 0, height: y)
        return shadow
    }

    static func symbol(_ name: String, _ description: String, pointSize: CGFloat = 13,
                       weight: NSFont.Weight = .regular) -> NSImage? {
        if let glyph = ChromeGlyph.image(name, label: description, size: pointSize + 2) { return glyph }
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
    }

    // The drawn images below are nonisolated, so their drawing handlers are too: AppKit may draw an image on
    // any thread. Their handlers capture only values worked out before them.

    /// The letter a site without an icon shows: its host's first, past a leading label that names no site, so
    /// app.slack.com shows S and open.spotify.com S. Other subdomains keep their own letter, which tells a company's
    /// tools apart (jira.example.com J, wiki.example.com W) where its name's letter would make them all alike.
    nonisolated static func monogramLetter(for host: String?) -> String {
        guard let host, !host.isEmpty else { return "•" }
        var name = Substring(host.lowercased())
        if let dot = name.firstIndex(of: "."), genericHostLabels.contains(String(name[..<dot])),
           name[name.index(after: dot)...].contains(".") {
            name = name[name.index(after: dot)...]
        }
        return name.first.map { String($0).uppercased() } ?? "•"
    }

    private nonisolated static let genericHostLabels: Set<String> = ["www", "m", "app", "open", "web", "my"]

    /// A site without an icon of its own: its initial on a stable hue per host, in rows and favorites alike.
    nonisolated static func monogram(for host: String?, size: CGFloat = 16, rounded: Bool = false) -> NSImage {
        let letter = monogramLetter(for: host)
        let hue = CGFloat(stableHash(host ?? "") % 360) / 360
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let radius = size * (rounded ? 0.5 : 0.28)
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSColor(calibratedHue: hue, saturation: 0.35, brightness: 0.62, alpha: 1).setFill()
            path.fill()
            let font = NSFont.systemFont(ofSize: size * 0.62, weight: .semibold)
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.white])
            let textSize = text.size()
            text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
    }

    /// Symbols offered for space icons. A space may also use any emoji.
    static let spaceSymbols = ["circle.grid.2x2", "house", "briefcase", "book", "hammer", "paintpalette", "leaf",
                               "gamecontroller", "music.note", "airplane", "cart", "heart", "star", "graduationcap",
                               "chart.bar", "cup.and.saucer", "camera", "globe", "sun.max", Space.homeIcon]

    /// Whether `icon` names a picture (the loon or a system symbol) and not an emoji typed by the person.
    nonisolated static func isPictureIcon(_ icon: String?) -> Bool {
        guard let icon else { return false }
        return icon == Space.homeIcon || NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil
    }

    /// The small loon a Home space starts with (`Space.homeIcon`), drawn here because no system symbol shows one: the
    /// app icon's flying loon in one color, its wing a fainter cutout. The collar and eye are left out, since under a
    /// point wide at 16 pt they read as noise. It fills a square of `size`, as wide as a system symbol of the same row.
    nonisolated static func loonIcon(size: CGFloat, color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / 16, y: rect.height / 16)
            let body = curves(loonBody), wing = curves(loonWing)
            // `setFill` resolves a dynamic color such as the sidebar's ink in the appearance being drawn.
            color.setFill()
            // The wing is cut out of the body and filled again fainter, so the sidebar shows through it whatever its color.
            context.saveGState()
            context.addRect(CGRect(x: 0, y: 0, width: 16, height: 16))
            context.addPath(wing)
            context.clip(using: .evenOdd)
            context.addPath(body)
            context.fillPath()
            context.restoreGState()
            context.addPath(body)
            context.clip()
            context.setAlpha(loonWingOpacity)
            context.addPath(wing)
            context.fillPath()
            return true
        }
        image.accessibilityDescription = "Loon"
        return image
    }

    /// The share of the ink the loon's wing is painted with.
    nonisolated static let loonWingOpacity: CGFloat = 0.7

    // The loon's body and wing, printed by scripts/icons/trace-home-loon.py from the app icon's outlines: SVG path data
    // of absolute moves and cubic curves on a 16-unit square, y downward.
    private nonisolated static let loonBody = "M3.17 7.9C3.62 8.52 3.96 9.21 4.47 9.77C5.94 11.4 8.18 11.89 10.09 10.72C11.21 10.04 11.61 9.46 13.04 9.35C13.22 9.33 13.4 9.33 13.58 9.34C13.84 9.36 15.9 9.64 15.46 8.9C15.24 8.52 14.48 8.47 14.18 8.24C13.78 7.95 13.83 7.43 13.31 7.09C12.58 6.61 11.05 7.18 10.22 7.31C10.05 7.33 9.82 7.39 9.65 7.35C9.6 7.33 9.55 7.31 9.5 7.27C9.35 7.16 9.19 6.92 9.06 6.77C8.61 6.29 8.13 5.91 7.51 5.67C5.81 5.01 4.3 5.43 2.6 5.2C2.18 5.14 1.78 5.04 1.39 4.88C1.21 4.81 0.95 4.65 0.78 4.62C0.74 4.61 0.7 4.61 0.67 4.62C0.46 4.68 0.49 5.06 0.52 5.21C0.57 5.46 0.73 5.67 0.87 5.88C1.55 6.84 2.22 7.26 3.17 7.9Z"
    private nonisolated static let loonWing = "M1.61 5.75C3.5 8.05 6.55 9.26 9.49 8.57C9.17 7.78 8.88 7.41 8.21 6.88C6.56 5.58 4.99 5.97 3.08 5.93C2.58 5.92 2.1 5.84 1.61 5.75Z"

    /// A path from SVG path data holding only absolute `M`, `C` and `Z` commands with unsigned numbers, as the loon's do.
    private nonisolated static func curves(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = "Z", numbers: [CGFloat] = [], number = ""
        func point(_ at: Int) -> CGPoint { CGPoint(x: numbers[at], y: numbers[at + 1]) }
        for character in data + " " {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            if let value = Double(number) { numbers.append(CGFloat(value)) }
            number = ""
            guard character.isLetter else { continue }
            switch command {
            case "M": path.move(to: point(0))
            case "C": path.addCurve(to: point(4), control1: point(0), control2: point(2))
            default: break
            }
            if character == "Z" { path.closeSubpath() }
            command = character
            numbers = []
        }
        return path
    }

    /// A space's icon: the loon, a symbol name, an emoji, or its initial when it has none.
    nonisolated static func spaceIcon(_ icon: String?, name: String, size: CGFloat, color: NSColor) -> NSImage {
        if icon == Space.homeIcon { return loonIcon(size: size, color: color) }
        if let icon, let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: name) {
            let configured = symbol.withSymbolConfiguration(.init(pointSize: size - 2, weight: .medium)
                .applying(.init(paletteColors: [color]))) ?? symbol
            return configured
        }
        let text = icon ?? name.first.map { String($0).uppercased() } ?? "•"
        let isEmoji = icon != nil
        return NSImage(size: NSSize(width: size + 4, height: size + 4), flipped: false) { rect in
            let font = NSFont.systemFont(ofSize: isEmoji ? size : size * 0.8, weight: .semibold)
            let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            let measured = string.size()
            string.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
            return true
        }
    }

    /// A profile's avatar: its initial on a circle in a color derived from its identity.
    nonisolated static func profileColor(_ id: ProfileID) -> NSColor {
        NSColor(calibratedHue: CGFloat(stableHash(id.description) % 360) / 360, saturation: 0.45, brightness: 0.70, alpha: 1)
    }

    nonisolated static func profileAvatar(_ profile: Profile, size: CGFloat) -> NSImage {
        let letter = profile.name.first.map { String($0).uppercased() } ?? "•"
        let color = profileColor(profile.id)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            let font = NSFont.systemFont(ofSize: size * 0.5, weight: .semibold)
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.white])
            let measured = text.size()
            text.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
            return true
        }
    }

    /// The colors offered for a space, by the customization panel and the sidebar look editor alike and by turns to new
    /// spaces: the editor's hues, in its order.
    static let accentPresets = SidebarLookController.hues.map { RGBAColor(accentHue: $0) }

    /// The look a new space takes at `position` in its profile: the next accent in turn, with no tint of its own.
    static func newSpaceSettings(at position: Int) -> SpaceSettings {
        var settings = SpaceSettings()
        let accent = accentPresets[position % accentPresets.count]
        settings.accent = accent
        settings.tint = RGBAColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 0)
        return settings
    }

    /// The preset to mark for a space's `accent`: the one nearest its hue, within 10°, which takes in the pink and purple
    /// earlier builds gave new spaces, 7° and 9° off. An accent from Arc or the color panel may be near none, and a gray
    /// has no hue; then none is marked until one is chosen.
    static func accentPreset(near accent: RGBAColor) -> Int? {
        if accent.red == accent.green, accent.green == accent.blue { return nil }
        let apart = SidebarLookController.hues.map { hue in
            let turn = abs(hue - accent.hueDegrees)
            return min(turn, 360 - turn)
        }
        return apart.indices.min { apart[$0] < apart[$1] }.flatMap { apart[$0] <= 10 ? $0 : nil }
    }

    nonisolated static func stableHash(_ text: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % 1_000_003)
    }
}

/// Text and icon colors for the sidebar's chrome (section headings, hints, buttons) that stay
/// readable over a space's tint. Each color starts at its usual quiet strength and gets only as
/// much stronger as the tinted background needs to reach WCAG contrast for small text.
struct SidebarChrome: Equatable {
    /// The estimated sidebar background: the window background with the space's tint over it.
    var background: NSColor
    /// Headings and buttons.
    var secondary: NSColor
    /// Hints and quiet icons.
    var tertiary: NSColor
    /// The estimated address field fill: the field's own fill over the sidebar background.
    var field: NSColor
    /// The address field's own fill, drawn over the sidebar: `Theme.sidebarFill`, weakened only where its placeholder
    /// could not otherwise reach the minimum contrast.
    var fieldFill: NSColor
    /// The address field's placeholder and search glyph, readable over the field's fill. Used
    /// instead of the vibrant system colors, which tints and offscreen renders can make unreadable.
    var fieldHint: NSColor
    /// The address field's link, site controls and Boosts glyphs, a Boost on or not: half ink, about the system's
    /// secondary label, stronger only where it needs to be to reach `SelectionStyle.focusedEdgeContrast`, the least an
    /// icon reads at, over the field's fill one `SelectionStyle.backgroundTolerance` closer to the ink, where the glass
    /// can draw it.
    /// The system's own strength cannot be asked for here: in the glass's vibrant appearance that label is an opaque grey.
    var fieldGlyph = NSColor.secondaryLabelColor
    /// Whether the window asks for more contrast (Increase Contrast or a high-contrast appearance), as the sidebar
    /// decided it; the selection plate gains a separator edge.
    var increaseContrast = false

    static let minimumContrast = 4.5

    @MainActor
    static func make(tint: RGBAColor, appearance: NSAppearance) -> SidebarChrome {
        var base = NSColor.gray
        var ink = NSColor.black
        appearance.performAsCurrentDrawingAppearance {
            base = Theme.chromeSurface.usingColorSpace(.sRGB) ?? .gray
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
        }
        let background = composite(NSColor(tint), over: base)
        // The fill is the ink at low strength, so it moves the field toward the ink. Over a pale tint in Dark, white
        // at 10 % takes the field too close to white for white words to read, so the fill steps down until full ink
        // reaches the minimum over it.
        var fillAlpha = Theme.sidebarFillAlpha(appearance)
        var field = composite(ink.withAlphaComponent(fillAlpha), over: background)
        while fillAlpha > 0, contrast(ink, field) < minimumContrast {
            fillAlpha = max(0, fillAlpha - 0.01)
            field = composite(ink.withAlphaComponent(fillAlpha), over: background)
        }
        func readable(from alpha: CGFloat, over surface: NSColor, at ratio: Double = minimumContrast) -> NSColor {
            var alpha = alpha
            while alpha < 1, contrast(composite(ink.withAlphaComponent(alpha), over: surface), surface) < ratio {
                alpha = min(1, alpha + 0.05)
            }
            return ink.withAlphaComponent(alpha)
        }
        return SidebarChrome(background: background, secondary: readable(from: 0.55, over: background),
                             tertiary: readable(from: 0.4, over: background), field: field,
                             fieldFill: ink.withAlphaComponent(fillAlpha), fieldHint: readable(from: 0.4, over: field),
                             fieldGlyph: readable(from: 0.5, over: mix(field, ink, SelectionStyle.backgroundTolerance),
                                                  at: SelectionStyle.focusedEdgeContrast))
    }

    /// What is painted over a sidebar's glass: `tint` as it is, nothing for Neutral Glass, or, where the glass must not
    /// show through, the solid background it is estimated to make.
    func glassTint(_ tint: RGBAColor, solid: Bool) -> NSColor {
        solid ? background : tint.alpha == 0 ? .clear : NSColor(tint)
    }

    /// The near-white wash under that tint in Light; Dark's glass takes none.
    @MainActor
    static func glassWash(in appearance: NSAppearance) -> NSColor {
        Theme.isDark(appearance) ? .clear : Theme.lightSurface.withAlphaComponent(Theme.lightSidebarCover)
    }

    /// Whether `appearance` is one macOS shows for Increase Contrast.
    static func isHighContrast(_ appearance: NSAppearance.Name) -> Bool {
        [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantLight,
         .accessibilityHighContrastVibrantDark].contains(appearance)
    }

    /// The same readable colors over the plain chrome surface, for panels drawn on it such as the
    /// command bar's card.
    @MainActor
    static func make(appearance: NSAppearance) -> SidebarChrome {
        make(tint: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0), appearance: appearance)
    }

    /// How far apart, in CIELAB lightness, the gutter around the page stays from the page's edge. The old default tint
    /// (0.12 over the window background) sat about 6 apart.
    static let minimumGutterLightnessStep = 5.0

    /// The gutter around the page: the tinted sidebar background, washed toward the ink (darker in Light, lighter in
    /// Dark) until it stands apart from what the page shows at its edge: a white page in Light, the window background
    /// the page is backed with in Dark. With Neutral Glass (no tint) or a pale one the gutter otherwise matched the page
    /// and its rounded inset disappeared.
    @MainActor
    static func gutter(tint: RGBAColor, appearance: NSAppearance) -> NSColor {
        let dark = Theme.isDark(appearance)
        var base = NSColor.white
        var ink = NSColor.black
        appearance.performAsCurrentDrawingAppearance {
            if dark { base = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray }
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
        }
        let background = make(tint: tint, appearance: appearance).background
        var surface = background
        var alpha: CGFloat = 0
        while alpha < 0.3, abs(lightness(surface) - lightness(base)) < minimumGutterLightnessStep {
            alpha += 0.01
            surface = composite(ink.withAlphaComponent(alpha), over: background)
        }
        return surface
    }

    /// `top` drawn over the opaque `base`, in sRGB.
    static func composite(_ top: NSColor, over base: NSColor) -> NSColor {
        let t = top.usingColorSpace(.sRGB) ?? top, b = base.usingColorSpace(.sRGB) ?? base
        let a = t.alphaComponent
        return NSColor(srgbRed: t.redComponent * a + b.redComponent * (1 - a),
                       green: t.greenComponent * a + b.greenComponent * (1 - a),
                       blue: t.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
    }

    /// WCAG 2 relative luminance of an sRGB color's channels, each from 0 to 1.
    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func channel(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// WCAG 2 contrast ratio of two relative luminances.
    static func contrast(luminance x: Double, _ y: Double) -> Double {
        (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// WCAG 2 contrast ratio of two opaque colors.
    static func contrast(_ x: NSColor, _ y: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let c = color.usingColorSpace(.sRGB) ?? color
            return Self.luminance(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
        }
        return contrast(luminance: luminance(x), luminance(y))
    }

    /// The contrast a color in this chrome actually gets over the background (or `surface`).
    func contrast(of color: NSColor, over surface: NSColor? = nil) -> Double {
        let surface = surface ?? background
        return Self.contrast(Self.composite(color, over: surface), surface)
    }

    /// CIELAB lightness (L*, 0 to 100) of an opaque color.
    static func lightness(_ color: NSColor) -> Double {
        let c = color.usingColorSpace(.sRGB) ?? color
        func channel(_ v: CGFloat) -> Double {
            let v = Double(v)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let y = 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
        return y > 0.008856 ? 116 * pow(y, 1.0 / 3) - 16 : 903.3 * y
    }

    /// `x` mixed toward `y` by `amount` (0 is `x`, 1 is `y`), in sRGB.
    static func mix(_ x: NSColor, _ y: NSColor, _ amount: CGFloat) -> NSColor {
        let a = x.usingColorSpace(.sRGB) ?? x, b = y.usingColorSpace(.sRGB) ?? y
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * amount,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * amount,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * amount,
                       alpha: a.alphaComponent + (b.alphaComponent - a.alphaComponent) * amount)
    }

    /// `fill` as it is, or mixed toward black only as far as white text on it needs `minimumContrast`, so a dark
    /// or mid color keeps its exact shade and a light one deepens just enough.
    static func readableUnderWhite(_ fill: NSColor) -> NSColor {
        let ratio = minimumContrast
        let opaque = (fill.usingColorSpace(.sRGB) ?? fill).withAlphaComponent(1)
        guard contrast(.white, opaque) < ratio else { return opaque }
        var (low, high): (CGFloat, CGFloat) = (0, 1)
        for _ in 0..<20 {
            let amount = (low + high) / 2
            if contrast(.white, mix(opaque, .black, amount)) >= ratio { high = amount } else { low = amount }
        }
        return mix(opaque, .black, high)
    }
}

/// How a selected row, favorite tile or space chip is drawn.
///
/// Rows, favorite tiles and the launcher's results use the `plate`: a neutral raised surface, white in Light with a
/// soft shadow and a hairline ring, a light grey wash in Dark with a hairline ring. It carries no accent at rest, so a
/// tinted sidebar cannot swallow it and every space's selection reads the same; the accent appears only as the ring
/// while the list has the keyboard.
///
/// Space chips and the controls that pick one of a few options use `make`: the accent at a fifth, washed toward the
/// ink (darker in Light, lighter in Dark) until it stands apart from its background at least as clearly as macOS's own
/// unfocused selection does in that appearance, measured as CIELAB lightness, as long as what is drawn on it stays
/// readable. The edge is the accent, faint.
struct SelectionStyle: Equatable {
    var fill: NSColor
    var edge: NSColor
    var edgeWidth: CGFloat
    /// The opacity of the plate's black shadow, `plateShadowOffset` down with `plateShadowBlur`; 0 draws none.
    var shadowAlpha: CGFloat = 0

    static let accentAlpha: CGFloat = 0.20
    static let restingEdgeAlpha: CGFloat = 0.35
    static let focusedEdgeWidth: CGFloat = 1.5
    static let focusedEdgeContrast = 3.0
    static let maximumWash: CGFloat = 0.6
    /// How far the real background can be from the estimate toward the ink, as a mix: the sidebar's glass
    /// shows what is behind the window. Offscreen captures drew it up to 0.11 lighter in Dark. The title is
    /// kept readable over that too.
    static let backgroundTolerance: CGFloat = 0.15

    // The plate, in points and white or black opacities.
    static let plateLightAlpha: CGFloat = 0.85
    static let plateDarkAlpha: CGFloat = 0.20
    static let plateLightRingAlpha: CGFloat = 0.07
    static let plateDarkRingAlpha: CGFloat = 0.06
    static let plateRingWidth: CGFloat = 0.5
    static let plateShadowAlpha: CGFloat = 0.13
    static let plateShadowOffset: CGFloat = 1
    static let plateShadowBlur: CGFloat = 2
    /// How far around a plate `draw(in:)` lets its shadow fall.
    static let shadowRoom: CGFloat = 8
    /// The edge Increase Contrast adds in the separator color, and the neutral edge of a thinned plate.
    static let contrastEdgeWidth: CGFloat = 1

    /// The neutral plate over `background`, keeping `content` (the title) at `contentContrast`. `emphasized` (the list
    /// has the keyboard) rings it in the accent, moved toward `ink` until it reads at 3:1 against both the background
    /// and the plate beside it. At rest Increase Contrast edges it with `separator` at `contrastEdgeWidth`, and without
    /// it the hairline ring shows; a plate whose wash had to thin for the title has that edge strengthened in step
    /// toward a neutral one reading at 3:1 against the background, so it still shows with no wash left.
    static func plate(dark: Bool, accent: NSColor, background: NSColor, ink: NSColor, content: NSColor, contentContrast: Double,
                      separator: NSColor, increaseContrast: Bool, emphasized: Bool) -> SelectionStyle {
        // A light wash lowers the contrast of Dark's light title, and over a strongly tinted sidebar the full 20 % would
        // drop it below `contentContrast`; the wash then thins only as far as the title needs, over the estimated
        // background and one `backgroundTolerance` closer to the ink.
        let backgrounds = [background, SidebarChrome.mix(background, ink, backgroundTolerance)]
        func readable(_ fill: NSColor) -> Bool {
            backgrounds.allSatisfy { base in
                let surface = SidebarChrome.composite(fill, over: base)
                return SidebarChrome.contrast(SidebarChrome.composite(content, over: surface), surface) >= contentContrast
            }
        }
        let nominal = dark ? plateDarkAlpha : plateLightAlpha
        var alpha = nominal
        while alpha > 0, !readable(NSColor(white: 1, alpha: alpha)) { alpha = max(0, alpha - 0.01) }
        let fill = NSColor(white: 1, alpha: alpha)
        let shadow = dark ? 0 : plateShadowAlpha
        if emphasized {
            let edge = focusEdge(accent: accent, backgrounds: [background, SidebarChrome.composite(fill, over: background)], ink: ink)
            return SelectionStyle(fill: fill, edge: edge, edgeWidth: focusedEdgeWidth, shadowAlpha: shadow)
        }
        let ring = increaseContrast ? separator
            : dark ? NSColor(white: 1, alpha: plateDarkRingAlpha) : NSColor(white: 0, alpha: plateLightRingAlpha)
        let ringWidth = increaseContrast ? contrastEdgeWidth : plateRingWidth
        // As the wash is lost the edge takes its place, in step: from the resting ring at the full wash to a neutral
        // grey reading at 3:1 against the background (the background moved toward the ink) at none.
        let lost = (nominal - alpha) / nominal
        guard lost > 0.001 else { return SelectionStyle(fill: fill, edge: ring, edgeWidth: ringWidth, shadowAlpha: shadow) }
        let neutral = focusEdge(accent: background, backgrounds: [background], ink: ink)
        return SelectionStyle(fill: fill, edge: SidebarChrome.mix(ring, neutral, lost),
                              edgeWidth: ringWidth + (contrastEdgeWidth - ringWidth) * lost, shadowAlpha: shadow)
    }

    /// The plate for a view drawing in `appearance` over `background` (the window background when nil).
    /// `increaseContrast` is the window's decision (`SidebarChrome.increaseContrast`), not the view's appearance: the
    /// sidebar's glass can keep a vibrant appearance while the setting is on.
    @MainActor
    static func plate(accent: NSColor, background: NSColor?, appearance: NSAppearance, increaseContrast: Bool,
                      emphasized: Bool) -> SelectionStyle {
        var surface = NSColor.gray, ink = NSColor.black, label = NSColor.black, separator = NSColor.gray
        appearance.performAsCurrentDrawingAppearance {
            surface = background ?? NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
            label = NSColor.labelColor.usingColorSpace(.sRGB) ?? .black
        }
        // The separator in the plain form of the appearance: in a vibrant one, as inside the sidebar's glass, it is an
        // opaque grey close to the sidebar that trims a plate instead of edging it, so rows and tiles would differ.
        let plain = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                .accessibilityHighContrastDarkAqua]).flatMap(NSAppearance.init(named:))
        (plain ?? appearance).performAsCurrentDrawingAppearance {
            separator = NSColor.separatorColor.usingColorSpace(.sRGB) ?? .gray
        }
        return plate(dark: Theme.isDark(appearance), accent: accent, background: surface, ink: ink, content: label,
                     contentContrast: SidebarChrome.minimumContrast, separator: separator, increaseContrast: increaseContrast,
                     emphasized: emphasized)
    }

    /// Fills `shape` with the style and strokes its edge. The shadow is drawn outside the shape only, so it does not
    /// show through the translucent plate; it falls below the shape, so a view drawing a plate as tall as itself has to
    /// draw outside its bounds (`clipsToBounds` false).
    func draw(in shape: NSBezierPath) {
        if shadowAlpha > 0 {
            NSGraphicsContext.saveGraphicsState()
            let outside = NSBezierPath(rect: shape.bounds.insetBy(dx: -Self.shadowRoom, dy: -Self.shadowRoom))
            outside.append(shape)
            outside.windingRule = .evenOdd
            outside.addClip()
            // An NSShadow's vertical offset is read in the context's base space, which points up in some contexts and
            // down in others whatever the view's flippedness, so the drop is made in user space instead: the caster is
            // the shape moved down a point and far to one side, and the shadow carries it back sideways only. The
            // caster itself then lies outside the clip and never paints the plate's anti-aliased edge black.
            let down: CGFloat = NSGraphicsContext.current?.isFlipped == true ? 1 : -1
            let away = shape.bounds.width + 32
            let caster = shape.copy() as! NSBezierPath
            caster.transform(using: AffineTransform(translationByX: -away, byY: down * Self.plateShadowOffset))
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: shadowAlpha)
            shadow.shadowBlurRadius = Self.plateShadowBlur
            shadow.shadowOffset = NSSize(width: away, height: 0)
            shadow.set()
            NSColor.black.setFill()
            caster.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        fill.setFill()
        shape.fill()
        edge.setStroke()
        shape.lineWidth = edgeWidth
        shape.stroke()
    }

    /// Fades out this plate, which `view` drew in `shape` until now, behind the rest of what it shows.
    @MainActor
    func leave(in shape: NSBezierPath, of view: NSView) {
        guard Motion.plays(in: view) else { return }
        let room = view.bounds.insetBy(dx: -Self.shadowRoom, dy: -Self.shadowRoom)
        guard let picture = Motion.drawing(room.size, in: view, { context in
            if view.isFlipped {
                context.translateBy(x: 0, y: room.height)
                context.scaleBy(x: 1, y: -1)
            }
            context.translateBy(x: -room.minX, y: -room.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
            view.effectiveAppearance.performAsCurrentDrawingAppearance { draw(in: shape) }
            NSGraphicsContext.restoreGraphicsState()
        }) else { return }
        picture.frame = room
        Motion.leave(picture, in: view)
    }

    /// The style over `background`, keeping `content` (the title, or a chip's icon) at `contentContrast`.
    static func make(accent: NSColor, background: NSColor, ink: NSColor, content: NSColor, contentContrast: Double,
                     target: Double) -> SelectionStyle {
        let accent = accent.usingColorSpace(.sRGB) ?? accent
        func fill(_ wash: CGFloat) -> NSColor {
            // The accent at `accentAlpha` and the ink at `wash` over it, as one color drawn over the background.
            let a = accentAlpha, alpha = 1 - (1 - a) * (1 - wash)
            let i = ink.usingColorSpace(.sRGB) ?? ink
            func channel(_ inkValue: CGFloat, _ accentValue: CGFloat) -> CGFloat {
                (inkValue * wash + (1 - wash) * a * accentValue) / alpha
            }
            return NSColor(srgbRed: channel(i.redComponent, accent.redComponent), green: channel(i.greenComponent, accent.greenComponent),
                           blue: channel(i.blueComponent, accent.blueComponent), alpha: alpha)
        }
        func standsApart(_ color: NSColor) -> Double {
            abs(SidebarChrome.lightness(SidebarChrome.composite(color, over: background)) - SidebarChrome.lightness(background))
        }
        let backgrounds = [background, SidebarChrome.mix(background, ink, backgroundTolerance)]
        func readable(_ color: NSColor) -> Bool {
            backgrounds.allSatisfy { base in
                let surface = SidebarChrome.composite(color, over: base)
                return SidebarChrome.contrast(SidebarChrome.composite(content, over: surface), surface) >= contentContrast
            }
        }
        var wash: CGFloat = 0
        while standsApart(fill(wash)) < target, wash + 0.02 <= maximumWash, readable(fill(wash + 0.02)) { wash += 0.02 }
        return SelectionStyle(fill: fill(wash), edge: accent.withAlphaComponent(restingEdgeAlpha), edgeWidth: 1)
    }

    /// The style for a view drawing in `appearance` over `background` (the window background when nil),
    /// with the ink, label color and target that appearance gives.
    @MainActor
    static func make(accent: NSColor, background: NSColor?, appearance: NSAppearance) -> SelectionStyle {
        var surface = NSColor.gray, ink = NSColor.black, label = NSColor.black, target = 0.0
        appearance.performAsCurrentDrawingAppearance {
            surface = background ?? NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
            label = NSColor.labelColor.usingColorSpace(.sRGB) ?? .black
            target = systemTarget()
        }
        return make(accent: accent, background: surface, ink: ink, content: label, contentContrast: SidebarChrome.minimumContrast,
                    target: target)
    }

    /// How far macOS's own unfocused selection stands apart from the window background, in the current
    /// drawing appearance (it grows with Increase Contrast).
    @MainActor
    static func systemTarget() -> Double {
        guard let window = NSColor.windowBackgroundColor.usingColorSpace(.sRGB),
              let selection = NSColor.unemphasizedSelectedContentBackgroundColor.usingColorSpace(.sRGB) else { return 12 }
        return abs(SidebarChrome.lightness(SidebarChrome.composite(selection, over: window)) - SidebarChrome.lightness(window))
    }

    /// The accent, moved toward the ink until it reads at 3:1 against `background`: the edge of a focused
    /// selection, the ring of a field being edited and the icon of the selected space's chip.
    static func focusEdge(accent: NSColor, background: NSColor, ink: NSColor) -> NSColor {
        focusEdge(accent: accent, backgrounds: [background], ink: ink)
    }

    /// The accent, moved toward the ink until it reads at 3:1 against every one of `backgrounds`.
    static func focusEdge(accent: NSColor, backgrounds: [NSColor], ink: NSColor) -> NSColor {
        let accent = (accent.usingColorSpace(.sRGB) ?? accent).withAlphaComponent(1)
        var amount: CGFloat = 0
        while amount < 1, backgrounds.contains(where: {
            SidebarChrome.contrast(SidebarChrome.mix(accent, ink, amount), $0) < focusedEdgeContrast
        }) {
            amount += 0.05
        }
        return SidebarChrome.mix(accent, ink, min(amount, 1))
    }
}

extension NSImage {
    /// This glyph in `color`, for a view that draws it itself. A symbol configuration's palette colors only the
    /// system's symbols: Loon's own glyphs (`ChromeGlyph`) ignore it and would draw black.
    nonisolated func inked(_ color: NSColor) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}
