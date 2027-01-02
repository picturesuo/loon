// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A borderless button drawn as a capsule, as the Library's buttons and its switch's halves are: a filled pill
/// that darkens under the pointer and while pressed. Drawn here rather than with a system bezel, whose shapes
/// differ by release. In the Library's Tab loop even with Keyboard Navigation off, so it has a keyboard path.
@MainActor
class PillButton: NSButton {
    private(set) var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    /// Room beside the title, added to its width.
    private let padding: CGFloat

    /// `height` is left to the owner's constraints when nil.
    init(height: CGFloat?, padding: CGFloat = 0) {
        self.padding = padding
        super.init(frame: .zero)
        isBordered = false
        translatesAutoresizingMaskIntoConstraints = false
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
        trackPointer([.mouseEnteredAndExited, .activeInActiveApp])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += padding
        return size
    }

    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    // A borderless button keeps its bezel's alignment insets, which drew a 32 pt capsule 33.5 pt tall.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    var capsule: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.controlFill.setFill()
        capsule.fill()
        // The pill already has its fill at rest, so hover and press darken it.
        if isEnabled && (isHighlighted || hovering) {
            Theme.hoverFill.setFill()
            capsule.fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { capsule.fill() }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // A pill that moved to another window under the pointer would keep its hover until the pointer left it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovering = false
    }
}

/// A capsule button for a friendly prompt: `prominent` is filled with the accent under white words (the one thing to
/// do), `soft` is a pale wash of the accent under accent words, and `quiet` is words alone in the secondary color.
/// The accent is deepened only as far as white words need (`SidebarChrome.readableUnderWhite`).
@MainActor
final class CapsuleButton: PillButton {
    enum Kind { case prominent, soft, quiet }
    let kind: Kind
    var accent: NSColor = .controlAccentColor { didSet { refreshTitle(); needsDisplay = true } }
    private let size: CGFloat

    init(_ title: String, kind: Kind, size: CGFloat = 12, height: CGFloat? = 26, padding: CGFloat = 22) {
        self.kind = kind
        self.size = size
        super.init(height: height, padding: kind == .quiet ? 8 : padding)
        self.title = title
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var refreshing = false
    override var title: String { didSet { if !refreshing { refreshTitle() } } }

    private var fill: NSColor { SidebarChrome.readableUnderWhite(accent) }

    private func refreshTitle() {
        // Setting the attributed title sets `title` again.
        refreshing = true
        defer { refreshing = false }
        let color: NSColor = switch kind {
        case .prominent: .white
        case .soft: accent
        case .quiet: .secondaryLabelColor
        }
        let weight: NSFont.Weight = kind == .quiet ? .medium : .semibold
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTitle()
    }

    override func draw(_ dirtyRect: NSRect) {
        switch kind {
        case .prominent:
            fill.setFill()
            capsule.fill()
        case .soft:
            accent.withAlphaComponent(0.14).setFill()
            capsule.fill()
        case .quiet:
            break
        }
        if isEnabled && (isHighlighted || hovering) {
            (kind == .prominent ? NSColor.black.withAlphaComponent(0.12) : Theme.hoverFill).setFill()
            capsule.fill()
        }
        // Drawn here rather than by super, whose PillButton fill is the plain control fill these replace.
        let text = attributedTitle
        let measured = text.size()
        text.draw(at: NSPoint(x: bounds.midX - measured.width / 2, y: bounds.midY - measured.height / 2))
    }
}

/// Short labels drawn as small capsules, laid out left to right and wrapped onto as many rows as the width needs,
/// as the Arc import summary's counts are ("3 spaces", "6 favorites").
@MainActor
final class ChipFlowView: NSView {
    /// The chips' height and type size: small in the sidebar, larger on the welcome.
    let chipHeight: CGFloat
    let fontSize: CGFloat
    static let spacing: CGFloat = 5

    init(chipHeight: CGFloat = 20, fontSize: CGFloat = 11) {
        self.chipHeight = chipHeight
        self.fontSize = fontSize
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    private(set) var titles: [String] = []
    /// Each row centered in the width, as on the welcome's import step; leading otherwise.
    var centered = false
    private var chips: [(capsule: NSView, label: NSTextField)] = []
    private var laidOutWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    func set(_ titles: [String]) {
        self.titles = titles
        chips.forEach { $0.capsule.removeFromSuperview() }
        chips = titles.map { title in
            let capsule = NSView()
            capsule.wantsLayer = true
            capsule.layer?.cornerRadius = chipHeight / 2
            capsule.layer?.borderWidth = 1
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: fontSize, weight: .medium)
            label.textColor = .labelColor
            capsule.addSubview(label)
            addSubview(capsule)
            return (capsule, label)
        }
        updateColors()
        laidOutWidth = 0
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for chip in chips {
                chip.capsule.layer?.backgroundColor = Theme.controlFill.cgColor
                chip.capsule.layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Each chip's frame for `width`, and the height they take.
    private func frames(for width: CGFloat) -> ([NSRect], CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0
        var frames: [NSRect] = []
        var rowStart = 0
        func centerRow(endingAt end: Int) {
            guard centered, end > rowStart else { return }
            let shift = max(0, (width - frames[end - 1].maxX) / 2)
            for index in rowStart..<end { frames[index].origin.x += shift }
            rowStart = end
        }
        for chip in chips {
            let w = ceil(chip.label.intrinsicContentSize.width) + chipHeight
            if x > 0, x + w > width {
                centerRow(endingAt: frames.count)
                x = 0
                y += chipHeight + Self.spacing
            }
            frames.append(NSRect(x: x, y: y, width: w, height: chipHeight))
            x += w + Self.spacing
        }
        centerRow(endingAt: frames.count)
        return (frames, chips.isEmpty ? 0 : y + chipHeight)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: frames(for: laidOutWidth > 0 ? laidOutWidth : 220).1)
    }

    override func layout() {
        super.layout()
        let (placed, _) = frames(for: bounds.width)
        for (chip, frame) in zip(chips, placed) {
            chip.capsule.frame = frame
            // A label's frame exactly its intrinsic width can drop the last glyph's edge; the room either side is spare.
            let size = chip.label.intrinsicContentSize
            let width = ceil(size.width) + 4
            chip.label.frame = NSRect(x: (frame.width - width) / 2, y: (frame.height - size.height) / 2,
                                      width: width, height: size.height)
            chip.label.alignment = .center
        }
        // The rows depend on the width the sidebar gives, as a wrapping label's lines do (`NoticeView.layout`).
        if bounds.width > 0, abs(bounds.width - laidOutWidth) > 0.5 {
            laidOutWidth = bounds.width
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
        }
    }
}
