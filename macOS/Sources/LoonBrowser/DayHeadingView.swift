// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A day's heading above its archived tabs or its files' tiles: Today, Yesterday or the date
/// (`ShelfController.dayHeading`), in the sidebar's secondary ink.
@MainActor
final class DayHeadingView: NSTableCellView, NSCollectionViewElement {
    static let reuseID = NSUserInterfaceItemIdentifier("DayHeading")
    static let height: CGFloat = 26
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ShelfOverlayView.gridInset + 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ day: String, chrome: SidebarChrome?) {
        label.stringValue = day
        apply(chrome)
    }
}

// Outside the class body: there the compiler takes `apply` for a mistyped `NSCollectionViewElement.apply(_:)`.
extension DayHeadingView {
    func apply(_ chrome: SidebarChrome?) { label.textColor = chrome?.secondary ?? .secondaryLabelColor }
}
