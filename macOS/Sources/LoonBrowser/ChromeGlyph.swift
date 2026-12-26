// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Original Lucide 0.468.0 vector geometry, under ISC / Feather MIT (see Lucide-NOTICE.txt), and Loon's own drawings.
/// This renderer takes only bundled constants, never a site's bytes or URLs.
@MainActor
enum ChromeGlyph {
    /// Keyed by the symbol name the chrome asks for; each draws the Lucide icon named beside its geometry, or
    /// Loon's own drawing where that is nil.
    private static let glyphs: [String: (lucide: String?, paths: String)] = [
        "sidebar.left": ("panel-left", #"<rect width="18" height="18" x="3" y="3" rx="2" /><path d="M9 3v18" />"#),
        "chevron.left": ("chevron-left", #"<path d="m15 18-6-6 6-6" />"#),
        "chevron.right": ("chevron-right", #"<path d="m9 18 6-6-6-6" />"#),
        "arrow.left": ("arrow-left", #"<path d="m12 19-7-7 7-7" /><path d="M19 12H5" />"#),
        "arrow.right": ("arrow-right", #"<path d="M5 12h14" /><path d="m12 5 7 7-7 7" />"#),
        // The sidebar's Back and Forward, in Arc's proportions: at 17 pt they draw 14.5 pt wide and 12 pt tall, where
        // Lucide's square arrow draws 11.3 pt each way.
        "arrow.backward": (nil, #"<path d="m10.25 19.5-7.5-7.5 7.5-7.5" /><path d="M21.25 12H2.75" />"#),
        "arrow.forward": (nil, #"<path d="M2.75 12h18.5" /><path d="m13.75 4.5 7.5 7.5-7.5 7.5" />"#),
        "arrow.clockwise": ("rotate-cw", #"<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8" /><path d="M21 3v5h-5" />"#),
        "tray.and.arrow.down": ("download", #"<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4" /><polyline points="7 10 12 15 17 10" /><line x1="12" x2="12" y1="15" y2="3" />"#),
        "plus": ("plus", #"<path d="M5 12h14" /><path d="M12 5v14" />"#),
        "xmark": ("x", #"<path d="M18 6 6 18" /><path d="m6 6 12 12" />"#),
        "easel": ("presentation", #"<path d="M2 3h20" /><path d="M21 3v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V3" /><path d="m7 21 5-5 5 5" />"#),
        // Boosts. The key is not "paintpalette", which a space can wear as its icon in the system's own drawing.
        "wand.and.stars": ("palette", #"<circle cx="13.5" cy="6.5" r=".5" fill="black" /><circle cx="17.5" cy="10.5" r=".5" fill="black" /><circle cx="8.5" cy="7.5" r=".5" fill="black" /><circle cx="6.5" cy="12.5" r=".5" fill="black" /><path d="M12 2C6.5 2 2 6.5 2 12s4.5 10 10 10c.926 0 1.648-.746 1.648-1.688 0-.437-.18-.835-.437-1.125-.29-.289-.438-.652-.438-1.125a1.64 1.64 0 0 1 1.668-1.668h1.996c3.051 0 5.555-2.503 5.555-5.554C21.965 6.012 17.461 2 12 2z" />"#),
    ]
    /// The Lucide icons the chrome draws, which Lucide-NOTICE.txt and Credits.html must name.
    static var lucideNames: Set<String> { Set(glyphs.values.compactMap(\.lucide)) }
    private static var originals: [String: NSImage] = [:]
    static func image(_ name: String, label: String, size: CGFloat) -> NSImage? {
        guard let paths = glyphs[name]?.paths else { return nil }
        if originals[name] == nil {
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">"# + paths + "</svg>"
            originals[name] = NSImage(data: Data(svg.utf8))
        }
        guard let image = originals[name]?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
