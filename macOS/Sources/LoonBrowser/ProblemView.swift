// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

@MainActor
final class ProblemView: NSView {
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.isSelectable = true
        detailLabel.preferredMaxLayoutWidth = 460
        icon.contentTintColor = .tertiaryLabelColor
        actionButton.bezelStyle = .push
        actionButton.controlSize = .large
        actionButton.keyEquivalent = "\r"
        actionButton.identifier = NSUserInterfaceItemIdentifier("problem.action")
        let stack = NSStackView(views: [icon, titleLabel, detailLabel, actionButton])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(20, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }

    func configure(symbol: String, title: String, detail: String, action: String) {
        icon.image = Theme.symbol(symbol, title, pointSize: 40, weight: .light)
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        actionButton.title = action
    }
}
