// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The white plate under a site icon that would be lost on the surface it is drawn over: GitHub's mark and
/// ChatGPT's are near-black on a clear background, and a dark sidebar, window or card swallows them. The icon
/// keeps its own colors, as under Safari's plate; recoloring it could turn a site's mark into another's.
enum SiteIconPlate {
    /// WCAG 2's minimum for graphics (success criterion 1.4.11). Words need `SidebarChrome.minimumContrast`.
    static let minimumContrast = 3.0
    /// How much of what an icon draws must reach `minimumContrast` for the icon to show. A light glyph on a
    /// black square shows by its glyph alone (Uber's is 8 % of its icon, X's 14 %), while GitHub's, ChatGPT's
    /// and The New York Times's marks reach it nowhere on a dark sidebar.
    static let minimumShare = 0.05
    /// From the plate's edge to the icon. The plate fills the 16 pt a row or tile gives an icon, as a white
    /// square icon such as Wikipedia's does, so the icon on it is 12 pt.
    static let inset: CGFloat = 2

    private final class Kept {
        /// Whether the icon takes the plate, for each surface asked about. Windows on spaces with different tints
        /// ask in turn, as do the History window and the recent tabs switcher, so one answer would be worked out
        /// again on every redraw.
        var answers: [NSColor: Bool] = [:]
        /// Made at the first yes. The plate is the same on every background.
        var plated: NSImage?
    }

    /// The answers for each icon, which rows and tiles ask for again on every redraw. Keys are held weakly and
    /// by identity, so they last as long as the profile keeps the icon.
    @MainActor private static let kept = NSMapTable<NSImage, Kept>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                                   valueOptions: .strongMemory)

    /// What a row or tile on `surface` draws for `artwork`: the artwork on the plate where the artwork does not
    /// show on the surface and both the plate on the surface and the artwork on the plate do; else the artwork
    /// itself. A light sidebar so never gets a plate: white would not stand out from it, and an orange mark that
    /// falls just short of the contrast there would gain a box around it.
    @MainActor static func image(_ artwork: NSImage, on surface: NSColor) -> NSImage {
        let entry = kept.object(forKey: artwork) ?? Kept()
        if let known = entry.answers[surface] { return known ? entry.plated ?? artwork : artwork }
        let picture = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let takesPlate = SidebarChrome.contrast(.white, surface) >= minimumContrast
            && picture.map { !shows($0, on: surface) && shows($0, on: .white) } == true
        // Dragging a tint's strength asks about a new background at every step.
        if entry.answers.count >= 8 { entry.answers.removeAll() }
        entry.answers[surface] = takesPlate
        if takesPlate, entry.plated == nil, let picture { entry.plated = plate(under: picture, size: Theme.siteIconSize) }
        kept.setObject(entry, forKey: artwork)
        return takesPlate ? entry.plated ?? artwork : artwork
    }

    /// The same for a surface whose color follows Light and Dark, such as a window's or a table's background, as
    /// `appearance` gives it. Such a color read without its appearance is the app's, whatever the window shows.
    @MainActor static func image(_ artwork: NSImage, on surface: NSColor, in appearance: NSAppearance) -> NSImage {
        var fixed = surface
        appearance.performAsCurrentDrawingAppearance { fixed = surface.usingColorSpace(.sRGB) ?? surface }
        return image(artwork, on: fixed)
    }

    /// Whether enough of `picture` stands out from the opaque `surface` it is drawn over: at least
    /// `minimumShare` of what it draws, each pixel counted by its opacity, at `minimumContrast` or more.
    static func shows(_ picture: CGImage, on surface: NSColor) -> Bool {
        let width = picture.width, height = picture.height
        guard width > 0, height > 0, let under = surface.usingColorSpace(.sRGB),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return true }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drew = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return true }
        let (red, green, blue) = (Double(under.redComponent), Double(under.greenComponent), Double(under.blueComponent))
        let base = SidebarChrome.luminance(red: red, green: green, blue: blue)
        var drawn = 0.0, showing = 0.0
        for pixel in stride(from: 0, to: pixels.count, by: 4) where pixels[pixel + 3] > 0 {
            let alpha = Double(pixels[pixel + 3]) / 255
            // The channels are premultiplied, so over the surface each is itself plus the surface's share.
            let over = SidebarChrome.luminance(red: Double(pixels[pixel]) / 255 + red * (1 - alpha),
                                               green: Double(pixels[pixel + 1]) / 255 + green * (1 - alpha),
                                               blue: Double(pixels[pixel + 2]) / 255 + blue * (1 - alpha))
            drawn += alpha
            if SidebarChrome.contrast(luminance: over, base) >= minimumContrast { showing += alpha }
        }
        return drawn > 0 && showing >= drawn * minimumShare
    }

    /// The handler captures the decoded picture, never the `NSImage` that `kept` holds weakly, and like `Theme`'s
    /// drawn images it may run on any thread.
    private static func plate(under picture: CGImage, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.white.setFill()
            // The letter tile's corner (`Theme.monogram`), so a plate and a letter are the same shape in a list.
            NSBezierPath(roundedRect: rect, xRadius: size * 0.28, yRadius: size * 0.28).fill()
            guard let context = NSGraphicsContext.current?.cgContext else { return true }
            let room = rect.insetBy(dx: inset, dy: inset)
            let scale = min(room.width / CGFloat(picture.width), room.height / CGFloat(picture.height))
            let fitted = NSSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
            context.interpolationQuality = .high
            context.draw(picture, in: NSRect(x: room.midX - fitted.width / 2, y: room.midY - fitted.height / 2,
                                             width: fitted.width, height: fitted.height))
            return true
        }
    }
}
