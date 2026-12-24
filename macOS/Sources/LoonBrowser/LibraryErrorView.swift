// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Shown instead of a browser window when the library cannot be opened.
@MainActor
final class LibraryErrorView: NSView {
    enum Action: Equatable {
        case quit, showInFinder, tryAgain, startNew, openBackup, switchToRunningCopy

        var title: String {
            switch self {
            case .quit: "Quit"
            case .showInFinder: "Show in Finder"
            case .tryAgain: "Try Again"
            case .startNew: "Start with a New Library"
            case .openBackup: "Open Last Backup"
            case .switchToRunningCopy: "Switch to Loon"
            }
        }
    }

    var onAction: ((Action) -> Void)?
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// The buttons, left to right.
    private(set) var buttons: [NSButton] = []
    private let actions: [Action]

    /// `actions` left to right; the last is the default (Return) unless it is Quit or Show in Finder.
    init(message: String, location: String, actions: [Action]) {
        self.actions = actions
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let icon = NSImageView(image: Theme.symbol("externaldrive.badge.exclamationmark", "Library problem",
                                                   pointSize: 36, weight: .light) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "Loon can’t open your library")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        messageLabel.stringValue = "\(message)\n\nYour spaces and tabs are stored in \(location). Loon has not repaired, changed or removed them."
        messageLabel.alignment = .center
        messageLabel.preferredMaxLayoutWidth = 500
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.isSelectable = true
        buttons = actions.enumerated().map { index, action in
            let button = NSButton(title: action.title, target: self, action: #selector(press(_:)))
            button.tag = index
            return button
        }
        if let last = actions.last, last != .quit, last != .showInFinder { buttons.last?.keyEquivalent = "\r" }
        let row = NSStackView(views: buttons)
        let stack = NSStackView(views: [icon, title, messageLabel, row])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 28),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 600),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The button for `action`, if the window offers it.
    func button(_ action: Action) -> NSButton? { actions.firstIndex(of: action).map { buttons[$0] } }

    @objc private func press(_ sender: NSButton) { onAction?(actions[sender.tag]) }
}
