// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The sidebar's notice that a downloaded version of Loon waits (`AppUpdates.waiting`): "Update available" over a
/// full-width Restart button, on a raised card as the default browser offer is. Stacked, so both stay whole in the
/// narrowest sidebar, where they do not fit side by side.
@MainActor
final class UpdateCard: NSView {
    static let title = "Update available"
    let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: UpdateCard.title)
    let button = CapsuleButton("Restart", kind: .prominent, size: 12.5, height: 26)
    var accent: NSColor = .controlAccentColor {
        didSet {
            button.accent = accent
            iconView.contentTintColor = accent
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("update.card")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.title)
        iconView.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        iconView.contentTintColor = accent
        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        button.identifier = NSUserInterfaceItemIdentifier("update.restart")
        button.setAccessibilityLabel("Restart to Update")
        button.toolTip = "Install the new version of Loon and open your windows and tabs again"
        for view in [iconView, titleLabel, button] as [NSView] { addSubview(view) }
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            button.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.cardSurface.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}
