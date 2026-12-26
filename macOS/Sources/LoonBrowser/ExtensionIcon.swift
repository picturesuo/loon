// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The icons an installed extension's package names in its manifest.
@MainActor
enum ExtensionIcon {
    /// The extension's own icon (`icons`) closest to `pixels` wide, drawn at `side` points; nil when the package has none
    /// Loon can read.
    static func own(in folder: URL, pixels: Int, side: CGFloat) -> NSImage? {
        manifest(in: folder).flatMap { named($0["icons"], in: folder, pixels: pixels, side: side) }
    }

    /// The icon its button shows until the extension sets another: `action.default_icon`, else its own.
    static func action(in folder: URL, pixels: Int, side: CGFloat) -> NSImage? {
        guard let manifest = manifest(in: folder) else { return nil }
        return named((manifest["action"] as? [String: Any])?["default_icon"], in: folder, pixels: pixels, side: side)
            ?? named(manifest["icons"], in: folder, pixels: pixels, side: side)
    }

    static func manifest(in folder: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The icon the extension names in `declared`: one path, or paths by their width in pixels.
    static func named(_ declared: Any?, in folder: URL, pixels: Int, side: CGFloat) -> NSImage? {
        let path = declared as? String ?? (declared as? [String: String])?
            .min { abs((Int($0.key) ?? 0) - pixels) < abs((Int($1.key) ?? 0) - pixels) }?.value
        guard let path else { return nil }
        let file = folder.appending(path: String(path.trimmingPrefix("/"))).standardizedFileURL
        // A package names its own files only.
        guard file.path.hasPrefix(folder.standardizedFileURL.path + "/") else { return nil }
        let image = NSImage(contentsOf: file)
        image?.size = NSSize(width: side, height: side)
        return image
    }
}
