// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// A Back or Forward button that also reaches further, as in Arc: a long press or a right-click lists the pages
/// that way, nearest first, and choosing one goes straight to it. A ⌘-click on the button or on a listed page
/// opens that page in a new tab instead, behind this one unless Shift is held too, as a ⌘-click on a link does.
@MainActor
final class HistoryButton: BarButton {
    enum Direction { case back, forward }
    let direction: Direction
    /// The page the button navigates, read at each press.
    var tab: () -> BrowserTab? = { nil }
    /// Runs before the button moves its page through history, as its click action would.
    var willNavigate: () -> Void = {}
    /// How long the button is held before the list opens instead of a click.
    static let pressDelay: TimeInterval = 0.4
    /// A mouse click on the button is under way. Only then is `NSApp.currentEvent` this press's own: it stays the last
    /// event once handled, and WebKit makes a shortcut its page left alone current again, so a press without a click
    /// (VoiceOver's, say) would take that shortcut's ⌘ for a ⌘-click.
    private var isClicked = false

    /// `arrows` draws Arc's sidebar arrows at 15 pt; without it the button keeps the 14 pt chevrons of the split
    /// panes' headers.
    init(_ direction: Direction, id: String, size: CGFloat = 28, arrows: Bool = false, plateCorner: CGFloat? = nil) {
        self.direction = direction
        let label = direction == .back ? "Back" : "Forward"
        super.init(side: size, plateCorner: plateCorner)
        image = arrows
            ? Theme.symbol(direction == .back ? "arrow.backward" : "arrow.forward", label, pointSize: 15, weight: .medium)
            : Theme.symbol(direction == .back ? "chevron.left" : "chevron.right", label, pointSize: 14, weight: .medium)
        imagePosition = .imageOnly
        setAccessibilityLabel(label)
        toolTip = label
        identifier = NSUserInterfaceItemIdentifier(id)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The pages this button reaches, nearest first.
    var entries: [WKBackForwardListItem] {
        guard let tab = tab() else { return [] }
        return direction == .back ? tab.backHistory : tab.forwardHistory
    }

    /// The list a long press or a right-click shows; nil when there is nowhere to go.
    func historyMenu() -> NSMenu? {
        let entries = entries
        guard !entries.isEmpty else { return nil }
        let menu = NSMenu(title: direction == .back ? "Back" : "Forward")
        menu.autoenablesItems = false
        for entry in entries {
            let title = entry.title.flatMap { $0.isEmpty ? nil : $0 } ?? entry.url.absoluteString
            let item = NSMenuItem(title: title, action: #selector(chooseEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry
            item.toolTip = entry.url.absoluteString
            menu.addItem(item)
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? { isEnabled ? historyMenu() : nil }

    override func mouseDown(with event: NSEvent) {
        isClicked = true
        defer { isClicked = false }
        guard isEnabled, !event.modifierFlags.contains(.command), let window else { return super.mouseDown(with: event) }
        // NSButton draws its press only once its own tracking starts, which is after the wait below.
        highlight(true)
        defer { highlight(false) }
        // A release or a drag within the delay is an ordinary click, left queued for NSButton's own tracking.
        let early = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: Date(timeIntervalSinceNow: Self.pressDelay),
                                     inMode: .eventTracking, dequeue: false)
        if early != nil { return super.mouseDown(with: event) }
        guard let menu = historyMenu() else { return super.mouseDown(with: event) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : bounds.minY - 4), in: self)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        let flags = isClicked ? NSApp.currentEvent?.modifierFlags ?? [] : []
        guard flags.contains(.command) else { return super.sendAction(action, to: target) }
        openNearestInNewTab(activate: flags.contains(.shift))
        return true
    }

    /// What a ⌘-click on the button does: opens the nearest page that way in a new tab, and leaves this page where
    /// it is, also when there is nowhere to go. Both engines answer the nearest page; only WebKit gives the whole
    /// list the menu shows.
    func openNearestInNewTab(activate: Bool = false) {
        guard let tab = tab(), let url = direction == .back ? tab.engineBackURL : tab.engineForwardURL else { return }
        tab.host?.tab(tab, openInNewTab: url, activate: activate)
    }

    @objc private func chooseEntry(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? WKBackForwardListItem else { return }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        open(entry, inNewTab: flags.contains(.command), activate: flags.contains(.shift))
    }

    /// Goes to `entry` in the button's page, or opens its address in a new tab beside it.
    func open(_ entry: WKBackForwardListItem, inNewTab: Bool, activate: Bool = false) {
        guard let tab = tab() else { return }
        if inNewTab {
            tab.host?.tab(tab, openInNewTab: entry.url, activate: activate)
        } else {
            willNavigate()
            tab.go(to: entry)
        }
    }
}
