// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A slim sheet at the top of a page area while its page waits on a site that has not answered
/// (`BrowserTab.unansweredHost`): "example.com hasn't answered yet." with Stop. The page before stays usable under it.
@MainActor
final class NoAnswerBar: NSView {
    let messageLabel = NSTextField(labelWithString: "")
    let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    var onStop: (() -> Void)?

    private static let height: CGFloat = 40

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.sheetCorner
        shadow = Theme.cardShadow()
        identifier = NSUserInterfaceItemIdentifier("noAnswer")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.lineBreakMode = .byTruncatingMiddle
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.identifier = NSUserInterfaceItemIdentifier("noAnswer.message")
        stopButton.bezelStyle = .push
        stopButton.controlSize = .small
        stopButton.target = self
        stopButton.action = #selector(stopPressed)
        stopButton.identifier = NSUserInterfaceItemIdentifier("noAnswer.stop")
        for child in [messageLabel, stopButton] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            stopButton.leadingAnchor.constraint(equalTo: messageLabel.trailingAnchor, constant: 12),
            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stopButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the wait on `tab`'s site, or hides when it has none. Returns whether it shows.
    @discardableResult
    func show(waitOf tab: BrowserTab?) -> Bool {
        guard let host = tab?.unansweredHost, tab?.pageError == nil else {
            Motion.set(self, hidden: true)
            return false
        }
        messageLabel.stringValue = "\(host) hasn’t answered yet."
        setAccessibilityLabel(messageLabel.stringValue)
        Motion.set(self, hidden: false)
        return true
    }

    @objc private func stopPressed() { onStop?() }

    override func layout() {
        super.layout()
        // The fill is opaque, so the outline casts the same shadow the drawn sheet did.
        castShadowFromOutline(cornerRadius: Theme.sheetCorner)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.sheetFill.cgColor
        layer?.borderColor = Theme.hairline.cgColor
        layer?.borderWidth = 1
    }
}
