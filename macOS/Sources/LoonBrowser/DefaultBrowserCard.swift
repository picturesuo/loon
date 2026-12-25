// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The sidebar's offer to make Loon the default browser (`BrowserApplication.offersDefaultBrowser`): Loon's icon, a
/// title, a full-width Make Loon Default button and a dismiss button, on a raised card as the sidebar's notices are.
@MainActor
final class DefaultBrowserCard: NSView {
    static let title = "Make Loon your default browser"
    static let buttonTitle = "Make Loon Default"
    let iconView = NSImageView()
    let titleLabel = NSTextField(wrappingLabelWithString: DefaultBrowserCard.title)
    let button = CapsuleButton(DefaultBrowserCard.buttonTitle, kind: .prominent, size: 12.5, height: 28)
    let dismiss = BarButton(symbol: "xmark", label: "Dismiss Default Browser Offer", id: "defaultBrowser.dismiss",
                            side: 20, pointSize: 10)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("defaultBrowser.card")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.title)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.preferredMaxLayoutWidth = 140
        button.identifier = NSUserInterfaceItemIdentifier("defaultBrowser.offer")
        button.setAccessibilityLabel(Self.title)
        button.toolTip = "Open links from other apps in Loon"
        for view in [iconView, titleLabel, button, dismiss] as [NSView] { addSubview(view) }
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor, constant: -4),
            // Centered on the icon while it fits beside it; a third line in a narrow sidebar pushes the card taller.
            titleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor).withPriority(.defaultHigh),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            dismiss.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            dismiss.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            button.topAnchor.constraint(greaterThanOrEqualTo: iconView.bottomAnchor, constant: 10),
            button.topAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor, constant: 10),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        showIcon()
        NotificationCenter.default.addObserver(self, selector: #selector(iconChanged), name: AppIconController.didChangeNotification,
                                               object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func iconChanged() { showIcon() }

    /// The icon the app shows, so the card follows the person's App Icon choice.
    private func showIcon() {
        iconView.image = AppIconController.shared.image ?? NSApp.applicationIconImage
    }

    /// The title wraps at the width the card leaves it, worked out from the card's own width before its subviews
    /// are placed, so a narrow sidebar's third line is in the card's height in the same pass.
    override func layout() {
        // The icon's inset and width, the gaps either side of the title, the dismiss button and its inset.
        let width = bounds.width - (10 + 34 + 8) - (4 + 20 + 6)
        if width > 0, abs(titleLabel.preferredMaxLayoutWidth - width) > 0.5 {
            titleLabel.preferredMaxLayoutWidth = width
            titleLabel.invalidateIntrinsicContentSize()
        }
        super.layout()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.cardSurface.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}
