// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The current space's icon and name, above its kept items. A click opens the sidebar's look; a double-click
/// names the space in place, where Return keeps the new name and Escape the old one.
@MainActor
final class SpaceHeadingView: NSView, NSTextFieldDelegate {
    weak var sidebar: SidebarViewController?
    let iconView = NSImageView()
    let nameField = NSTextField(labelWithString: "")
    /// The single click's look, held back for the double-click interval so a double-click only renames.
    private var pendingClick: Timer?
    /// Set while Escape ends the rename, so its end is not read as a commit.
    private var cancelling = false
    /// The space being named, fixed when the rename starts: the draft is saved to it even if another space shows
    /// before editing ends, never to whichever space is current then.
    private(set) var renamingSpaceID: SpaceID?
    /// While renaming, the field takes the heading's whole width, so a short name has room to grow as it is typed.
    private var editorWidth: NSLayoutConstraint!
    /// What a click does; tests replace it, and it otherwise opens the look.
    var onClick: () -> Void = {}

    static let height: CGFloat = 26

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("space.heading")
        translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = .systemFont(ofSize: 13, weight: .semibold)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.cell?.usesSingleLineMode = true
        nameField.maximumNumberOfLines = 1
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.delegate = self
        nameField.identifier = NSUserInterfaceItemIdentifier("space.heading.name")
        addSubview(iconView)
        addSubview(nameField)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            // The heading spans the sidebar; its icon and name line up with the rows' icons and titles.
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.rowIconX),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Theme.rowIconGap),
            nameField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Theme.rowIconX),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        editorWidth = nameField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.rowIconX)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Edit the sidebar’s look. Double-click to rename the space.")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isRenaming: Bool { nameField.isEditable }
    /// Whether a single click is still waiting out the double-click interval before it opens the look.
    var hasPendingClick: Bool { pendingClick != nil }

    /// Shows the space's icon and name in the sidebar's quiet color; leaves a name being typed alone.
    func configure(_ space: Space, color: NSColor) {
        // The space being named was deleted, here or in another window, and the window fell back to another space
        // without a switch: there is nothing left to save the draft to, and it must not name the replacement.
        if isRenaming, let id = renamingSpaceID, id != space.id, sidebar?.browser?.state.spaces[id] == nil {
            cancelling = true
            endRename()
        }
        iconView.image = Theme.spaceIcon(space.icon, name: space.name, size: 16, color: color)
        nameField.textColor = color
        if !isRenaming { nameField.stringValue = space.name }
        toolTip = space.name
        setAccessibilityLabel(space.name)
    }

    // MARK: Clicks

    /// The heading is a control, not a place to drag the window from.
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // While renaming, the field takes its own clicks; otherwise the whole heading is one target.
        guard let hit = super.hitTest(point) else { return nil }
        return isRenaming && hit.isDescendant(of: nameField) ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        pendingClick?.invalidate()
        pendingClick = nil
        if event.clickCount >= 2 {
            beginRename()
            return
        }
        pendingClick = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pendingClick = nil
                self?.onClick()
            }
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    // MARK: Rename

    func beginRename() {
        // A private window's heading names the window, not a space that could be renamed.
        guard sidebar?.isPrivate != true else { return }
        guard let window, !isRenaming, let space = sidebar?.browser?.spaceID else { return }
        renamingSpaceID = space
        pendingClick?.invalidate()
        pendingClick = nil
        nameField.isEditable = true
        nameField.isSelectable = true
        editorWidth.isActive = true
        nameField.isBezeled = false
        nameField.drawsBackground = false
        window.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    /// Ends the rename as a click elsewhere would, saving the draft to its own space.
    func endRename() {
        guard isRenaming else { return }
        window?.makeFirstResponder(sidebar?.outlineView)
        // Taking the keyboard away ends the field editor, which finishes the rename; if the field no longer had the
        // keyboard, the draft is taken from it here.
        guard isRenaming else { return }
        nameField.validateEditing()
        nameField.abortEditing()
        finishRename()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        cancelling = true
        window?.makeFirstResponder(sidebar?.outlineView)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishRename() }

    private func finishRename() {
        guard isRenaming else { return }
        let text = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = !cancelling
        let target = renamingSpaceID
        cancelling = false
        renamingSpaceID = nil
        editorWidth.isActive = false
        nameField.isEditable = false
        nameField.isSelectable = false
        guard let browser = sidebar?.browser else { return }
        if commit, !text.isEmpty, let target, let space = browser.state.spaces[target], text != space.name {
            browser.application.perform([.renameSpace(target, name: text)], in: browser)
        }
        // A cancelled, empty or refused name, or a rename that ended because another space showed, shows the
        // current space's name.
        if let current = browser.state.spaces[browser.spaceID] { nameField.stringValue = current.name }
        // Return leaves the keyboard with the window; it goes back to the list. A click elsewhere keeps its target.
        if let window, window.firstResponder === window || window.firstResponder === nameField {
            window.makeFirstResponder(sidebar?.outlineView)
        }
        // An empty space held back its launcher while it was being named (`offerLauncherIfEmpty`).
        browser.shownPagesDidChange()
    }
}
