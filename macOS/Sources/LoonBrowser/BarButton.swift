// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A button that tells its owner, which draws the plate behind it, while it is held down.
@MainActor
class PressButton: NSButton {
    /// Told when the button is held down (true) and let go (false).
    var pressed: ((Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        pressed?(true)
        // A button's mouseDown tracks the press itself and returns once it is let go.
        super.mouseDown(with: event)
        pressed?(false)
    }
}

/// A borderless square button of a bar: the sidebar's, the find bar's, a Peek's and the space bar's. The space bar
/// draws a plate behind its buttons, which `pressed` tells when to darken; a button given a `plateCorner` draws its
/// own, which fills its frame under the pointer and darkens while it is pressed.
@MainActor
class BarButton: PressButton {
    private let plateCorner: CGFloat?
    private(set) var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(side: CGFloat, plateCorner: CGFloat? = nil) {
        self.plateCorner = plateCorner
        super.init(frame: .zero)
        bezelStyle = .accessoryBarAction
        isBordered = false
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        if plateCorner != nil { trackPointer([.mouseEnteredAndExited, .activeInActiveApp]) }
    }

    /// A button showing a symbol alone, named by `label` for VoiceOver and its tooltip.
    convenience init(symbol: String, label: String, id: String, side: CGFloat = 28, pointSize: CGFloat = 14,
                     plateCorner: CGFloat? = nil) {
        self.init(side: side, plateCorner: plateCorner)
        image = Theme.symbol(symbol, label, pointSize: pointSize, weight: .medium)
        imagePosition = .imageOnly
        setAccessibilityLabel(label)
        toolTip = label
        identifier = NSUserInterfaceItemIdentifier(id)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // A borderless button keeps its bezel's alignment insets, which drew a 24 pt button 31 or 32 pt tall.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    private var plateFill: NSColor? {
        guard plateCorner != nil, isEnabled, isHighlighted || hovering else { return nil }
        return isHighlighted ? Theme.pressFill : Theme.hoverFill
    }

    override func draw(_ dirtyRect: NSRect) {
        if let plateCorner, let plateFill {
            plateFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: plateCorner, yRadius: plateCorner).fill()
        }
        super.draw(dirtyRect)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // A button that moved to another window under the pointer would keep its plate until the pointer left it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovering = false
    }
}
