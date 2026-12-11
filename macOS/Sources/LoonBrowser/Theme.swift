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
    static let topStripHeight: CGFloat = 36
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

    /// The colors of Arc's + panel and View Library pill, worked out from the space's accent: the same in Light and
    /// Dark, as Arc's are. From Arc's blue accent (101, 104, 255) they give its panel (6, 7, 38) and its chosen
    /// row's plate (51, 53, 141).
    struct AccentMenu: Equatable {
        /// The panel's and pill's fill: the accent's hue, more saturated, at 15 % brightness.
        var fill: NSColor
        /// The chosen row's plate: about halfway from the fill to the accent.
        var plate: NSColor
        /// The lines between groups and the pill's edge.
        var divider: NSColor
        /// The small boxes that hold a shortcut's keys on the pill, and the keys' color in them.
        var keyBox: NSColor
        var keyInk: NSColor
    }

    static func accentMenu(_ accent: NSColor) -> AccentMenu {
        let color = accent.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.4, green: 0.41, blue: 1, alpha: 1)
        let fill = NSColor(hue: color.hueComponent, saturation: min(1, color.saturationComponent * 1.4), brightness: 0.15, alpha: 1)
        return AccentMenu(fill: fill, plate: SidebarChrome.mix(fill, color, 0.475), divider: color.withAlphaComponent(0.4),
                          keyBox: SidebarChrome.mix(color, .white, 0.7), keyInk: SidebarChrome.mix(color, fill, 0.3))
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

    /// A site without an icon of its own: its initial on a stable hue per host, in rows and favorites alike.
    nonisolated static func monogram(for host: String?, size: CGFloat = 16, rounded: Bool = false) -> NSImage {
        let letter = host.flatMap { host -> String? in
            let trimmed = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            return trimmed.first.map { String($0).uppercased() }
        } ?? "•"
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
                               "chart.bar", "cup.and.saucer", "camera", "globe"]

    /// A space's icon: a symbol name, an emoji, or its initial when it has neither.
    nonisolated static func spaceIcon(_ icon: String?, name: String, size: CGFloat, color: NSColor) -> NSImage {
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

    /// Accent presets for new spaces and the customization panel. Original palette.
    static let accentPresets: [RGBAColor] = [
        RGBAColor(red: 0.36, green: 0.42, blue: 0.95), RGBAColor(red: 0.17, green: 0.62, blue: 0.56),
        RGBAColor(red: 0.89, green: 0.45, blue: 0.20), RGBAColor(red: 0.80, green: 0.27, blue: 0.47),
        RGBAColor(red: 0.53, green: 0.38, blue: 0.86), RGBAColor(red: 0.30, green: 0.60, blue: 0.25),
        RGBAColor(red: 0.20, green: 0.55, blue: 0.85), RGBAColor(red: 0.55, green: 0.50, blue: 0.42),
    ]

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
    /// The address field's placeholder and search glyph, readable over the field's fill. Used
    /// instead of the vibrant system colors, which tints and offscreen renders can make unreadable.
    var fieldHint: NSColor
    /// Whether the window asks for more contrast (Increase Contrast or a high-contrast appearance), as the sidebar
    /// decided it; the selection plate gains a separator edge.
    var increaseContrast = false

    static let minimumContrast = 4.5

    @MainActor
    static func make(tint: RGBAColor, appearance: NSAppearance) -> SidebarChrome {
        var base = NSColor.gray
        var ink = NSColor.black
        appearance.performAsCurrentDrawingAppearance {
            base = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
            ink = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .black
        }
        let background = composite(NSColor(tint), over: base)
        let field = composite(ink.withAlphaComponent(Theme.sidebarFillAlpha(appearance)), over: background)
        func readable(from alpha: CGFloat, over surface: NSColor) -> NSColor {
            var alpha = alpha
            while alpha < 1, contrast(composite(ink.withAlphaComponent(alpha), over: surface), surface) < minimumContrast {
                alpha = min(1, alpha + 0.05)
            }
            return ink.withAlphaComponent(alpha)
        }
        return SidebarChrome(background: background, secondary: readable(from: 0.55, over: background),
                             tertiary: readable(from: 0.4, over: background), field: field,
                             fieldHint: readable(from: 0.4, over: field))
    }

    /// The same readable colors over the plain window background, for panels drawn on it such as the
    /// command bar's card.
    @MainActor
    static func make(appearance: NSAppearance) -> SidebarChrome {
        make(tint: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0), appearance: appearance)
    }

    /// How far apart, in CIELAB lightness, the gutter around the page stays from the window background
    /// the page is backed with. The old default tint (0.12 over the window background) sat about 6 apart.
    static let minimumGutterLightnessStep = 5.0

    /// The gutter around the page: the tinted sidebar background, washed toward the ink (darker in
    /// Light, lighter in Dark) until it stands apart from the window background. The page is backed
    /// with that window background, and most pages are white in Light, so with Neutral Glass (no tint)
    /// or a pale one the gutter matched the page and its rounded inset disappeared.
    @MainActor
    static func gutter(tint: RGBAColor, appearance: NSAppearance) -> NSColor {
        var base = NSColor.gray
        var ink = NSColor.black
        appearance.performAsCurrentDrawingAppearance {
            base = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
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

    /// WCAG 2 contrast ratio of two opaque colors.
    static func contrast(_ x: NSColor, _ y: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let c = color.usingColorSpace(.sRGB) ?? color
            func channel(_ v: CGFloat) -> Double {
                let v = Double(v)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
        }
        let (l1, l2) = (luminance(x), luminance(y))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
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
            let outside = NSBezierPath(rect: shape.bounds.insetBy(dx: -8, dy: -8))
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
