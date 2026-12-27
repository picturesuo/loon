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
        case quit, showInFinder, tryAgain, startNew, openCopy, switchToRunningCopy

        var title: String {
            switch self {
            case .quit: "Quit"
            case .showInFinder: "Show in Finder"
            case .tryAgain: "Try Again"
            case .startNew: "Start with a New Library"
            case .openCopy: "Open Copy"
            case .switchToRunningCopy: "Switch to Loon"
            }
        }
    }

    var onAction: ((Action) -> Void)?
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// One radio button for each copy, in order; those not offered are off.
    private(set) var copyButtons: [NSButton] = []
    /// The buttons, left to right.
    private(set) var buttons: [NSButton] = []
    private let actions: [Action]
    private let copies: [LibraryCopy]
    /// The most of the list that shows at once; more scrolls.
    private static let listHeight: CGFloat = 220

    /// Lists `copies`, the first one offered chosen. `actions` go left to right; the last is the default (Return)
    /// unless it is Quit or Show in Finder.
    init(message: String, copies: [LibraryCopy], actions: [Action]) {
        self.actions = actions
        self.copies = copies
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let icon = NSImageView(image: Theme.symbol("externaldrive.badge.exclamationmark", "Library problem",
                                                   pointSize: 36, weight: .light) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "Loon can’t open your library")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        messageLabel.stringValue = message
        messageLabel.alignment = .center
        messageLabel.preferredMaxLayoutWidth = 460
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.isSelectable = true
        buttons = actions.enumerated().map { index, action in
            let button = NSButton(title: action.title, target: self, action: #selector(press(_:)))
            button.tag = index
            return button
        }
        if let last = actions.last, last != .quit, last != .showInFinder { buttons.last?.keyEquivalent = "\r" }
        let row = NSStackView(views: buttons)
        let list = copies.isEmpty ? nil : makeList()
        let stack = NSStackView(views: [icon, title, messageLabel] + [list].compactMap(\.self) + [row])
        stack.orientation = .vertical
        stack.spacing = 12
        if let list {
            stack.setCustomSpacing(18, after: messageLabel)
            stack.setCustomSpacing(20, after: list)
        }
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

    /// The copy Open Copy opens.
    var selectedCopy: LibraryBackup.Copy? {
        copyButtons.firstIndex { $0.state == .on }.map { copies[$0].copy }
    }

    /// The copies, a row each: its date, then what it holds or why it is not offered.
    private func makeList() -> NSView {
        copyButtons = copies.map { copy in
            let button = NSButton(radioButtonWithTitle: copy.date, target: self, action: #selector(choose(_:)))
            button.isEnabled = copy.isOffered
            button.setAccessibilityLabel("\(copy.date), \(copy.detail)")
            return button
        }
        copyButtons.first(where: \.isEnabled)?.state = .on
        let details = copies.map { copy in
            let label = NSTextField(labelWithString: copy.detail)
            label.textColor = copy.isOffered ? .secondaryLabelColor : .tertiaryLabelColor
            return label
        }
        let grid = NSGridView(views: zip(copyButtons, details).map { [$0, $1] })
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 24
        let size = grid.fittingSize
        guard size.height > Self.listHeight else {
            // Else the stack stretches it to the message's width and the details drift away from their dates.
            grid.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            return grid
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let page = FlippedView(frame: NSRect(x: 0, y: 0, width: size.width + 20, height: size.height))
        grid.frame = NSRect(origin: .zero, size: size)
        page.addSubview(grid)
        scroll.documentView = page
        scroll.widthAnchor.constraint(equalToConstant: page.frame.width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: Self.listHeight).isActive = true
        return scroll
    }

    /// Radio buttons with one action in one view turn each other off; there is nothing else to do.
    @objc private func choose(_ sender: NSButton) {}

    @objc private func press(_ sender: NSButton) { onAction?(actions[sender.tag]) }
}
