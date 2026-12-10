// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Original Lucide 0.468.0 vector geometry, under ISC / Feather MIT. See Lucide-NOTICE.txt.
/// This renderer takes only bundled constants, never a site's bytes or URLs.
@MainActor
enum ChromeGlyph {
    private static let paths = [
        "sidebar.left": #"<rect width="18" height="18" x="3" y="3" rx="2" /><path d="M9 3v18" />"#,
        "chevron.left": #"<path d="m15 18-6-6 6-6" />"#,
        "chevron.right": #"<path d="m9 18 6-6-6-6" />"#,
        "arrow.clockwise": #"<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8" /><path d="M21 3v5h-5" />"#,
        "tray.and.arrow.down": #"<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4" /><polyline points="7 10 12 15 17 10" /><line x1="12" x2="12" y1="15" y2="3" />"#,
        "plus": #"<path d="M5 12h14" /><path d="M12 5v14" />"#,
        "xmark": #"<path d="M18 6 6 18" /><path d="m6 6 12 12" />"#,
        "easel": #"<path d="M2 3h20" /><path d="M21 3v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V3" /><path d="m7 21 5-5 5 5" />"#,
    ]
    private static var originals: [String: NSImage] = [:]
    static func image(_ name: String, label: String, size: CGFloat) -> NSImage? {
        guard let paths = paths[name] else { return nil }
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
