// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

extension NSView {
    /// Sends this view the pointer events `options` names (`.mouseEnteredAndExited`, `.mouseMoved`) over its visible
    /// part, while the window or app `options` names is active. Call it once, from the initializer: with
    /// `.inVisibleRect` AppKit keeps the area's rectangle current through layout, scrolling and window moves, so it
    /// is never removed and added again in `updateTrackingAreas`.
    func trackPointer(_ options: NSTrackingArea.Options) {
        addTrackingArea(NSTrackingArea(rect: .zero, options: options.union(.inVisibleRect), owner: self, userInfo: nil))
    }

    /// Casts the layer's shadow from the view's rounded outline rather than from the alpha of everything it draws,
    /// which Core Animation otherwise works out in an offscreen pass on every frame the view moves or resizes. Call
    /// it from `layout()`, so the outline follows the view's size; it must match the drawn corners.
    func castShadowFromOutline(cornerRadius: CGFloat) {
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    }
}
