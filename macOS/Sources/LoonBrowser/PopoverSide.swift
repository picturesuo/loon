// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The side of its anchor a popover opens on. AppKit takes the edge in the anchor's own coordinates, where minY is the
/// top of a flipped view (a button, a text field) and the bottom of any other, so a fixed vertical edge opens on either
/// side depending on the anchor. Every popover opens through `show(from:opening:)`, which SourceLintTests holds to.
enum PopoverSide {
    case above, below
    /// Past the anchor's right edge, toward the page: the sidebar is always at the window's left.
    case right

    @MainActor
    func edge(of anchor: NSView) -> NSRectEdge {
        switch self {
        case .above: anchor.isFlipped ? .minY : .maxY
        case .below: anchor.isFlipped ? .maxY : .minY
        case .right: .maxX
        }
    }
}

extension NSPopover {
    /// Opens from `anchor`'s bounds on `side`; AppKit moves it to the other side only when the screen has no room.
    func show(from anchor: NSView, opening side: PopoverSide) {
        show(relativeTo: anchor.bounds, of: anchor, preferredEdge: side.edge(of: anchor))
    }
}

extension NSSharingServicePicker {
    @MainActor
    func show(relativeTo rect: NSRect, of anchor: NSView, opening side: PopoverSide) {
        show(relativeTo: rect, of: anchor, preferredEdge: side.edge(of: anchor))
    }
}
