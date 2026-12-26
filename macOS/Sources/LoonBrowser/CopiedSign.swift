// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// What a Copy Link button shows once it copied: a checkmark in place of its link for a moment, which VoiceOver
/// reads as "Link copied".
@MainActor
final class CopiedSign {
    private let button: NSButton
    private let pointSize: CGFloat
    /// Called when the checkmark comes and when it goes.
    private let onChange: () -> Void
    /// The address the checkmark stands for; nil while the button shows its link.
    private var copied: String?
    /// The button's own look, to put back.
    private var link: (image: NSImage?, tint: NSColor?) = (nil, nil)
    private var timer: Timer?
    var isShowing: Bool { copied != nil }

    init(on button: NSButton, pointSize: CGFloat, onChange: @escaping () -> Void = {}) {
        self.button = button
        self.pointSize = pointSize
        self.onChange = onChange
    }

    /// Says that `address`, the shown page's, was copied.
    func show(for address: String) {
        if !isShowing { link = (button.image, button.contentTintColor) }
        copied = address
        button.image = Theme.symbol("checkmark", "Link copied", pointSize: pointSize, weight: .semibold)
        button.contentTintColor = .labelColor
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.end() }
        }
        NSAccessibility.post(element: button, notification: .announcementRequested,
                             userInfo: [.announcement: "Link copied", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        onChange()
    }

    /// Told the shown page's address each time it is drawn: a checkmark for another one would not be true.
    func pageShows(_ address: String) {
        if let copied, copied != address { end() }
    }

    private func end() {
        copied = nil
        timer?.invalidate()
        button.image = link.image
        button.contentTintColor = link.tint
        onChange()
    }
}
