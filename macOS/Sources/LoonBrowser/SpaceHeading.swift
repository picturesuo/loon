// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The current space's icon and name, above the profile's kept items. A click hides or shows the kept items; a
/// double-click names the space in place, where Return keeps the new name and Escape the old one. A caret after the
/// name hides or shows them too, as Arc's caret beside a space's title hides its pinned tabs: it shows while the pointer
/// is over the heading, and stays while they are hidden so the list does not seem lost.
@MainActor
final class SpaceHeadingView: NSView, NSTextFieldDelegate {
    weak var sidebar: SidebarViewController?
    let iconView = NSImageView()
    let nameField = NSTextField(labelWithString: "")
    let caretButton = NSButton()
    /// Whether the kept items are hidden, which they are in every space at once.
    private(set) var keptHidden = false
    /// Whether the profile has kept items, which the caret is for: with none it never shows.
    private var hasKeptItems = false
    private var isHovering = false
    /// Whether the kept items were hidden before the last single click, for a double-click to put back.
    private var keptHiddenBeforeClick = false
    /// Set while Escape ends the rename, so its end is not read as a commit.
    private var cancelling = false
    /// The space being named, fixed when the rename starts: the draft is saved to it even if another space shows
    /// before editing ends, never to whichever space is current then.
    private(set) var renamingSpaceID: SpaceID?
    /// While renaming, the field takes the heading's whole width, so a short name has room to grow as it is typed.
    private var editorWidth: NSLayoutConstraint!
    /// Keeps the caret's room after the name while there are kept items, whether or not the caret shows, so a long
    /// name is not cut shorter as the pointer comes and goes. A rename gives the field the whole width instead.
    private var caretRoom: NSLayoutConstraint!
    /// Runs on every click, before it hides or shows the kept items.
    var onClick: () -> Void = {}
    /// What a click and the caret do: hides the kept items when given true, shows them when given false.
    var onCollapse: (Bool) -> Void = { _ in }

    static let height: CGFloat = 26

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("space.heading")
        translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = .systemFont(ofSize: Self.nameSize, weight: .semibold)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.cell?.usesSingleLineMode = true
        nameField.maximumNumberOfLines = 1
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.delegate = self
        nameField.identifier = NSUserInterfaceItemIdentifier("space.heading.name")
        caretButton.translatesAutoresizingMaskIntoConstraints = false
        caretButton.isBordered = false
        caretButton.imagePosition = .imageOnly
        caretButton.imageScaling = .scaleNone
        caretButton.identifier = NSUserInterfaceItemIdentifier("space.heading.caret")
        caretButton.target = self
        caretButton.action = #selector(caretClicked)
        caretButton.isHidden = true
        addSubview(iconView)
        addSubview(nameField)
        addSubview(caretButton)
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
            // A 20 pt target, wider than its 9 pt glyph, just after the name.
            caretButton.leadingAnchor.constraint(equalTo: nameField.trailingAnchor, constant: 1),
            caretButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            caretButton.widthAnchor.constraint(equalToConstant: Self.caretSide),
            caretButton.heightAnchor.constraint(equalToConstant: Self.caretSide),
        ])
        editorWidth = nameField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.rowIconX)
        // Above the name's compression resistance, so a long name is cut short to keep the caret in the heading.
        caretRoom = caretButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Theme.rowIconX + Self.caretOverhang)
        caretRoom.priority = .defaultHigh
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
    }

    static let caretSide: CGFloat = 20
    /// How far the caret's target may reach past where a name without one ends.
    static let caretOverhang: CGFloat = 4
    static let nameSize: CGFloat = 13

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isRenaming: Bool { nameField.isEditable }

    /// Shows the space's icon and name in the sidebar's quiet color, and the caret for the kept items when there are
    /// any; leaves a name being typed alone.
    func configure(_ space: Space, color: NSColor, hasKeptItems: Bool, keptHidden: Bool) {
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
        self.hasKeptItems = hasKeptItems
        self.keptHidden = keptHidden
        let title = keptHidden ? "Show Kept Tabs" : "Hide Kept Tabs"
        let press = hasKeptItems ? (keptHidden ? "Shows the kept tabs. " : "Hides the kept tabs. ") : ""
        setAccessibilityHelp(press + "Double-click to rename the space.")
        caretButton.image = Theme.symbol(keptHidden ? "chevron.right" : "chevron.down", title, pointSize: 9, weight: .semibold)
        caretButton.contentTintColor = color
        caretButton.toolTip = title
        caretButton.setAccessibilityLabel(title)
        setAccessibilityCustomActions(hasKeptItems ? [NSAccessibilityCustomAction(name: title) { [weak self] in
            self?.caretClicked()
            return true
        }] : nil)
        refreshCaret()
    }

    /// Shown with kept items to hide or show, while the pointer is over the heading or they are hidden, never during
    /// a rename, whose field takes the heading's width.
    private func refreshCaret() {
        caretRoom.isActive = hasKeptItems && !isRenaming
        caretButton.isHidden = !hasKeptItems || isRenaming || !(isHovering || keptHidden)
    }

    @objc private func caretClicked() {
        guard hasKeptItems else { return }
        onCollapse(!keptHidden)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        refreshCaret()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        refreshCaret()
    }

    // MARK: Clicks

    /// The heading is a control, not a place to drag the window from.
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // While renaming, the field takes its own clicks; otherwise the whole heading is one target but for the caret.
        guard let hit = super.hitTest(point) else { return nil }
        if hit === caretButton { return hit }
        return isRenaming && hit.isDescendant(of: nameField) ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount >= 2 else {
            keptHiddenBeforeClick = keptHidden
            return click()
        }
        // The first click hid or showed the kept items at once; the second one, a rename, puts them back.
        if hasKeptItems, keptHidden != keptHiddenBeforeClick { onCollapse(keptHiddenBeforeClick) }
        beginRename()
    }

    private func click() {
        onClick()
        caretClicked()
    }

    override func accessibilityPerformPress() -> Bool {
        click()
        return true
    }

    // MARK: Rename

    func beginRename() {
        // A private window's heading names the window, not a space that could be renamed.
        guard sidebar?.isPrivate != true else { return }
        guard let window, !isRenaming, let space = sidebar?.browser?.spaceID else { return }
        renamingSpaceID = space
        nameField.isEditable = true
        nameField.isSelectable = true
        editorWidth.isActive = true
        refreshCaret()
        nameField.isBezeled = false
        nameField.drawsBackground = false
        window.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    /// The list starts a ring whenever it takes the keyboard, and a ring holds a peek open. A name edited here was
    /// not reached from the ring.
    private func giveListKeyboard() {
        window?.makeFirstResponder(sidebar?.outlineView)
        sidebar?.clearRing()
    }

    /// Ends the rename as a click elsewhere would, saving the draft to its own space.
    func endRename() {
        guard isRenaming else { return }
        giveListKeyboard()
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
        giveListKeyboard()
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
        refreshCaret()
        guard let browser = sidebar?.browser else { return }
        if commit, !text.isEmpty, let target, let space = browser.state.spaces[target], text != space.name {
            browser.application.perform([.renameSpace(target, name: text)], in: browser)
        }
        // A cancelled, empty or refused name, or a rename that ended because another space showed, shows the
        // current space's name.
        if let current = browser.state.spaces[browser.spaceID] { nameField.stringValue = current.name }
        // Return leaves the keyboard with the window; it goes back to the list. A click elsewhere keeps its target.
        if let window, window.firstResponder === window || window.firstResponder === nameField {
            giveListKeyboard()
        }
        // An empty space held back its launcher while it was being named (`offerLauncherIfEmpty`).
        browser.shownPagesDidChange()
    }
}
