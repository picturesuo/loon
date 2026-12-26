// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// What a sidebar row shows, noted from its views before the list changes, and drawn only if the row turns out to go.
///
/// Rendering a row's layer into a picture takes about 1 ms and laying out a new row for one takes longer, which a click
/// on a folder of many rows would wait for. A note takes a few reads, and `Pen` draws it as a space swipe's rows are
/// drawn. Like those it leaves out the spinner of a page loading with no saved icon.
@MainActor
struct RowNote {
    private enum Part {
        case image(NSImage, NSRect, tint: NSColor?, alpha: CGFloat, button: Bool)
        case text(String, NSFont, NSColor, NSRect)
        case box(NSRect, corner: CGFloat, fill: CGColor, edge: CGColor?, edgeWidth: CGFloat)
    }

    private let size: NSSize
    private let plate: () -> Void
    private var parts: [Part] = []

    init(of row: TabRowView) {
        size = row.bounds.size
        plate = row.plateDrawing
        for view in row.subviews { note(view, in: row) }
    }

    private mutating func note(_ view: NSView, in row: NSView) {
        guard !view.isHidden, view.alphaValue > 0 else { return }
        let frame = row.convert(view.bounds, from: view)
        if let layer = view.layer, let fill = layer.backgroundColor {
            parts.append(.box(frame, corner: layer.cornerRadius, fill: fill, edge: layer.borderWidth > 0 ? layer.borderColor : nil,
                              edgeWidth: layer.borderWidth))
        }
        switch view {
        case let view as NSImageView:
            if let image = view.image { parts.append(.image(image, frame, tint: view.contentTintColor, alpha: view.alphaValue, button: false)) }
        case let view as NSTextField:
            if let font = view.font, let color = view.textColor { parts.append(.text(view.stringValue, font, color, frame)) }
        case let view as NSButton:
            if !view.isTransparent, let image = view.image {
                parts.append(.image(image, frame, tint: view.contentTintColor, alpha: view.alphaValue, button: true))
            }
        default:
            for part in view.subviews { note(part, in: row) }
        }
    }

    /// The row's picture, in the scale and colors of `list`'s window.
    func picture(in list: NSView) -> CALayer? {
        Motion.drawing(size, in: list) { context in
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let pen = Pen(scale: list.window?.backingScaleFactor ?? 2, control: list, colors: list.window?.colorSpace ?? .sRGB)
            list.effectiveAppearance.performAsCurrentDrawingAppearance {
                plate()
                for part in parts {
                    switch part {
                    case .image(let image, let frame, let tint, let alpha, let button):
                        pen.show(image, in: frame, tint: tint, alpha: alpha, button: button)
                    case .text(let text, let font, let color, let frame):
                        pen.write(text, font: font, color: color, in: frame)
                    case .box(let frame, let corner, let fill, let edge, let edgeWidth):
                        pen.box(frame, corner: corner, fill: fill, edge: edge, edgeWidth: edgeWidth)
                    }
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
