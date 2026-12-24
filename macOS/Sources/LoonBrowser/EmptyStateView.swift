// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// What an empty list or grid shows in its place: a glyph over a headline and a hint of up to three lines, centered.
@MainActor
final class EmptyStateView: NSStackView {
    private let glyph = NSImageView()
    private var glyphName = ""
    private let headline = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        // The glyph only repeats the headline, so VoiceOver reads the two lines alone.
        glyph.setAccessibilityElement(false)
        headline.font = .systemFont(ofSize: 13, weight: .semibold)
        headline.alignment = .center
        hint.font = .systemFont(ofSize: 11.5)
        hint.alignment = .center
        hint.maximumNumberOfLines = 3
        for view in [glyph, headline, hint] { addArrangedSubview(view) }
        orientation = .vertical
        alignment = .centerX
        spacing = 3
        setCustomSpacing(8, after: glyph)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(glyph name: String, headline: String, hint: String) {
        // The symbol is looked up only when it changes; the words are set every time, as they are cheap.
        if name != glyphName {
            glyphName = name
            glyph.image = Theme.symbol(name, "", pointSize: 22)
        }
        self.headline.stringValue = headline
        self.hint.stringValue = hint
    }

    /// The headline and hint while shown, nil while hidden.
    var shownHeadline: String? { isHidden ? nil : headline.stringValue }
    var shownHint: String? { isHidden ? nil : hint.stringValue }

    func apply(_ chrome: SidebarChrome) {
        glyph.contentTintColor = chrome.secondary
        headline.textColor = .labelColor
        hint.textColor = chrome.secondary
    }
}
