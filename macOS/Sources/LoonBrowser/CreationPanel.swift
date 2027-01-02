// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// What the space bar's + opens, as Arc's: a dark panel in the space's accent above the +, its caret pointing at
/// it, with a row per thing to create in groups split by thin lines, each row's shortcut at its right where all of them
/// fit. New Tab, the last row, is chosen when it opens. The arrow keys move the choice, Return or a click creates it, and
/// Escape, the + or a click anywhere else closes the panel.
@MainActor
final class CreationPanel: NSView {
    struct Entry: Equatable {
        /// The `create.` identifier menu validation knows the + entries by (`SpaceBar.isCreationEntry`).
        var id: String
        var title: String
        var symbol: String
        var action: Selector
        var shortcut: Shortcut

        static func == (a: Entry, b: Entry) -> Bool { a.id == b.id }
    }

    /// Arc's measurements, in points.
    static let width: CGFloat = 210, corner: CGFloat = 12, rowPitch: CGFloat = 40, padding: CGFloat = 8
    /// The room a line between two groups takes: 8 pt either side of the 1 pt line.
    static let groupGap: CGFloat = 17
    static let caretSize = NSSize(width: 12, height: 6)
    static let symbolInset: CGFloat = 16, symbolSize: CGFloat = 20, titleInset: CGFloat = 50, shortcutInset: CGFloat = 20
    static let plateHeight: CGFloat = 44, plateInset: CGFloat = 8, plateCorner: CGFloat = 10
    static let dividerInset: CGFloat = 12
    /// How far the caret's tip sits above the +'s top.
    static let gapAboveButton: CGFloat = 10

    let groups: [[Entry]]
    var entries: [Entry] { groups.flatMap { $0 } }
    private unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    let colors: Theme.AccentMenu
    private(set) var rows: [CreationRowView] = []
    /// Whether each entry can run now, as the menu bar's item for it would say.
    private(set) var enabled: [Bool] = []
    /// The chosen row, drawn on the plate.
    private(set) var selectedIndex: Int? { didSet { if selectedIndex != oldValue { needsDisplay = true } } }
    private weak var anchor: NSView?
    private weak var restoreFocus: NSResponder?
    private var clickMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var pressedRow: Int?
    /// Called once the panel has closed.
    var onClose: (() -> Void)?

    init(entries: [[Entry]], browser: BrowserWindowController, accent: NSColor) {
        groups = entries
        self.browser = browser
        colors = Theme.accentMenu(accent)
        super.init(frame: .zero)
        trackPointer([.mouseMoved, .activeInKeyWindow])
        identifier = NSUserInterfaceItemIdentifier("spaces.createPanel")
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel("New")
        for entry in self.entries {
            let item = menuItem(for: entry)
            enabled.append(browser.validateMenuItem(item))
            let row = CreationRowView(entry: entry, panel: self)
            row.isEnabled = enabled.last!
            rows.append(row)
            addSubview(row)
        }
        // New Tab, at the bottom, is chosen at first, as in Arc.
        selectedIndex = enabled.lastIndex(of: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The body's height: the rows, a line between each two groups and the padding above and below.
    var bodyHeight: CGFloat {
        2 * Self.padding + CGFloat(entries.count) * Self.rowPitch + CGFloat(max(0, groups.count - 1)) * Self.groupGap
    }

    /// Each row's frame, top to bottom, and each line's y between the groups.
    private var rowFrames: (rows: [NSRect], dividers: [CGFloat]) {
        var y = Self.padding, frames: [NSRect] = [], dividers: [CGFloat] = []
        for (index, group) in groups.enumerated() {
            if index > 0 {
                dividers.append(y + (Self.groupGap / 2).rounded(.down))
                y += Self.groupGap
            }
            for _ in group {
                frames.append(NSRect(x: 0, y: y, width: bounds.width, height: Self.rowPitch))
                y += Self.rowPitch
            }
        }
        return (frames, dividers)
    }

    // MARK: Showing and closing

    /// Puts the panel in `root` (the sidebar's content) above `button`, takes the keyboard and starts watching for
    /// a click elsewhere.
    func show(in root: NSView, above button: NSView) {
        anchor = button
        translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(self, positioned: .above, relativeTo: nil)
        let width = widthAnchor.constraint(equalToConstant: Self.width)
        // In a sidebar narrower than the panel and its margins, the panel narrows. Below the split view's hold on the
        // sidebar's width (260), or the panel would widen the sidebar instead.
        width.priority = .defaultLow
        NSLayoutConstraint.activate([
            width,
            widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -16),
            heightAnchor.constraint(equalToConstant: bodyHeight + Self.caretSize.height),
            trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            bottomAnchor.constraint(equalTo: button.topAnchor, constant: -Self.gapAboveButton),
        ])
        root.layoutSubtreeIfNeeded()
        let window = root.window
        restoreFocus = window?.firstResponder
        window?.makeFirstResponder(self)
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // NSEvent is not Sendable, so only the answer crosses out of the main actor.
            let taken = MainActor.assumeIsolated { self.map { $0.clickedSomewhere(event) == nil } ?? false }
            return taken ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        Motion.fadeIn(self)
        NSAccessibility.post(element: self, notification: .created)
    }

    var isOpen: Bool { superview != nil }

    /// A click outside the panel closes it. One on the + is used up here, so the + closes the panel rather than
    /// opening it again.
    func clickedSomewhere(_ event: NSEvent) -> NSEvent? {
        guard isOpen else { return event }
        if event.window === window {
            let point = convert(event.locationInWindow, from: nil)
            if bounds.contains(point) { return event }
            if let anchor, anchor.convert(anchor.bounds, to: nil).contains(event.locationInWindow) {
                close()
                return nil
            }
        }
        close()
        return event
    }

    func close() {
        guard isOpen else { return }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        let window = self.window
        let hadKeyboard = window?.firstResponder === self
        Motion.remove(self)
        if hadKeyboard, let window {
            if let view = restoreFocus as? NSView, view.window === window { window.makeFirstResponder(view) }
            else { window.makeFirstResponder(nil) }
        }
        onClose?()
    }

    // MARK: Choosing

    /// The menu item an entry is validated and sent through, as the menu bar's item for the same command would be.
    func menuItem(for entry: Entry) -> NSMenuItem {
        let item = NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: entry.shortcut.key)
        item.keyEquivalentModifierMask = entry.shortcut.modifiers
        item.target = browser
        item.identifier = NSUserInterfaceItemIdentifier(entry.id)
        return item
    }

    /// Closes the panel, then runs the entry at `index` on this panel's window, when it can run.
    func pick(_ index: Int) {
        guard entries.indices.contains(index), enabled[index] else { return }
        let entry = entries[index]
        close()
        NSApp.sendAction(entry.action, to: browser, from: menuItem(for: entry))
    }

    /// Picks the entry with `title`, as a click on its row does.
    func pick(title: String) {
        if let index = entries.firstIndex(where: { $0.title == title }) { pick(index) }
    }

    /// Moves the choice to the next entry that can run, up (`by` -1) or down (1), stopping at either end.
    func moveSelection(by step: Int) {
        var index = selectedIndex ?? (step > 0 ? -1 : entries.count)
        repeat { index += step } while entries.indices.contains(index) && !enabled[index]
        if entries.indices.contains(index) { selectedIndex = index }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 126: moveSelection(by: -1)
        case 125: moveSelection(by: 1)
        case 36, 76, 49: if let selectedIndex { pick(selectedIndex) }
        case 53: close()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    // MARK: Pointer

    private func row(at point: NSPoint) -> Int? {
        rows.firstIndex { $0.frame.contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        if let index = row(at: convert(event.locationInWindow, from: nil)), enabled[index] { selectedIndex = index }
    }

    override func mouseDown(with event: NSEvent) {
        pressedRow = row(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = nil }
        guard let index = row(at: convert(event.locationInWindow, from: nil)), index == pressedRow else { return }
        pick(index)
    }

    /// The rows take no clicks of their own: the panel finds the row under the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        return frame.contains(point) ? (convert(point, from: superview).y < bodyHeight ? self : nil) : nil
    }

    // MARK: Drawing

    override func layout() {
        super.layout()
        let fitsShortcuts = rows.allSatisfy { $0.widthWithShortcut <= bounds.width }
        for (row, frame) in zip(rows, rowFrames.rows) {
            row.frame = frame
            row.showsShortcut = fitsShortcuts
        }
    }

    /// Where the caret's tip is, across the panel: under the +'s center, kept clear of the rounded corners.
    var caretX: CGFloat {
        guard let anchor, anchor.superview != nil else { return bounds.maxX - 24 }
        let center = convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), from: anchor).x
        let margin = Self.corner + Self.caretSize.width / 2
        return min(max(center, margin), bounds.maxX - margin)
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSRect(x: 0, y: 0, width: bounds.width, height: bodyHeight)
        let shape = NSBezierPath(roundedRect: body, xRadius: Self.corner, yRadius: Self.corner)
        let caret = NSBezierPath()
        let x = caretX, size = Self.caretSize
        caret.move(to: NSPoint(x: x - size.width / 2, y: body.maxY - 0.5))
        caret.line(to: NSPoint(x: x, y: body.maxY + size.height))
        caret.line(to: NSPoint(x: x + size.width / 2, y: body.maxY - 0.5))
        caret.close()
        shape.append(caret)
        colors.fill.setFill()
        shape.fill()
        let layout = rowFrames
        colors.divider.setFill()
        for y in layout.dividers {
            NSRect(x: Self.dividerInset, y: y, width: bounds.width - 2 * Self.dividerInset, height: 1).fill()
        }
        if let selectedIndex, layout.rows.indices.contains(selectedIndex) {
            let row = layout.rows[selectedIndex]
            let plate = NSRect(x: Self.plateInset, y: row.midY - Self.plateHeight / 2, width: bounds.width - 2 * Self.plateInset,
                               height: Self.plateHeight)
            colors.plate.setFill()
            NSBezierPath(roundedRect: plate, xRadius: Self.plateCorner, yRadius: Self.plateCorner).fill()
        }
    }
}

/// One row of the + panel: the entry's symbol, its title and its shortcut. The panel draws the plate behind the
/// chosen row and handles the pointer; VoiceOver presses the row itself.
@MainActor
final class CreationRowView: NSView {
    let entry: CreationPanel.Entry
    private unowned let panel: CreationPanel // lint-allow: no-unowned owner reference, to become weak
    let symbol = NSImageView()
    let titleLabel: NSTextField
    let shortcutLabel: NSTextField
    private var titleBeforeShortcut: NSLayoutConstraint!
    /// Off in a panel too narrow for every title and shortcut, which keeps the titles whole.
    var showsShortcut = true {
        didSet {
            guard showsShortcut != oldValue else { return }
            shortcutLabel.isHidden = !showsShortcut
            titleBeforeShortcut.isActive = showsShortcut
        }
    }
    /// The narrowest row that shows its title and its shortcut whole.
    var widthWithShortcut: CGFloat {
        CreationPanel.titleInset + titleLabel.intrinsicContentSize.width + Self.shortcutGap
            + shortcutLabel.intrinsicContentSize.width + CreationPanel.shortcutInset
    }
    private static let shortcutGap: CGFloat = 8
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.35 } }

    /// The shortcut's text, Arc's way: modifiers in the system's order, then the key, with thin spaces between.
    static func shortcutText(_ shortcut: Shortcut) -> String {
        var parts: [String] = []
        let modifiers = shortcut.modifiers
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        // "+" with Control is typed as ⌃⇧= on a US keyboard, which is what the panel shows, as Arc does.
        if modifiers.contains(.shift) || shortcut.key == "+" { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(shortcut.key == "+" ? "=" : shortcut.key.uppercased())
        return parts.joined(separator: "\u{2009}")
    }

    init(entry: CreationPanel.Entry, panel: CreationPanel) {
        self.entry = entry
        self.panel = panel
        titleLabel = NSTextField(labelWithString: entry.title)
        shortcutLabel = NSTextField(labelWithString: Self.shortcutText(entry.shortcut))
        // A zero frame could not hold the labels' insets; the panel sets the real frame in its layout.
        super.init(frame: NSRect(x: 0, y: 0, width: CreationPanel.width, height: CreationPanel.rowPitch))
        identifier = NSUserInterfaceItemIdentifier(entry.id)
        let configuration = NSImage.SymbolConfiguration(pointSize: CreationPanel.symbolSize - 3, weight: .regular)
            .applying(.init(paletteColors: [.white]))
        symbol.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        symbol.imageScaling = .scaleNone
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shortcutLabel.font = .systemFont(ofSize: 13)
        shortcutLabel.textColor = NSColor.white.withAlphaComponent(0.5)
        shortcutLabel.alignment = .right
        for view in [symbol, titleLabel, shortcutLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        titleBeforeShortcut = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -Self.shortcutGap)
        NSLayoutConstraint.activate([
            symbol.centerXAnchor.constraint(equalTo: leadingAnchor, constant: CreationPanel.symbolInset + CreationPanel.symbolSize / 2),
            symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbol.widthAnchor.constraint(equalToConstant: CreationPanel.symbolSize),
            symbol.heightAnchor.constraint(equalToConstant: CreationPanel.symbolSize),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: CreationPanel.titleInset),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleBeforeShortcut,
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -CreationPanel.shortcutInset),
            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -CreationPanel.shortcutInset),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(entry.title)
        setAccessibilityHelp(shortcutLabel.stringValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let index = panel.rows.firstIndex(of: self) else { return false }
        panel.pick(index)
        return true
    }

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    override func isAccessibilitySelected() -> Bool { panel.rows.firstIndex(of: self) == panel.selectedIndex }
}
