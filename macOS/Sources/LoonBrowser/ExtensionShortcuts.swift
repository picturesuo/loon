// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A key press as an extension's keyboard shortcut (its manifest's `commands`) names it: the key, as typed without
/// modifiers, and the modifiers held.
struct ExtensionShortcut: Hashable {
    static let modifierMask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// Lower-cased, as typed with no modifier: "l", "9", ",", or AppKit's character for a function key.
    var key: String
    var modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        self.modifiers = modifiers.intersection(Self.modifierMask)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }

    /// The key press `event` is; nil for anything but a key going down.
    init?(_ event: NSEvent) {
        guard event.type == .keyDown, let key = event.characters(byApplyingModifiers: []), !key.isEmpty else { return nil }
        self.init(key: key, modifiers: event.modifierFlags)
    }

    /// A Chrome manifest's `suggested_key`, such as "Ctrl+Shift+L", as Chrome reads it on a Mac: Ctrl and Command are
    /// Command, MacCtrl is Control and Alt is Option. Nil for a key this Mac's keyboard has no character for.
    init?(chromeSuggestedKey text: String) {
        var modifiers: NSEvent.ModifierFlags = []
        var key: String?
        for part in text.split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part.lowercased() {
            case "ctrl", "command": modifiers.insert(.command)
            case "macctrl": modifiers.insert(.control)
            case "alt": modifiers.insert(.option)
            case "shift": modifiers.insert(.shift)
            default:
                guard key == nil, let named = Self.chromeKeys[part.lowercased()] ?? (part.count == 1 ? part.lowercased() : nil)
                else { return nil }
                key = named
            }
        }
        guard let key, !modifiers.isEmpty else { return nil }
        self.init(key: key, modifiers: modifiers)
    }

    private static func function(_ key: Int) -> String { String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ") }

    /// Chrome's key names that are not the character itself.
    private static let chromeKeys: [String: String] = [
        "comma": ",", "period": ".", "space": " ",
        "home": function(NSHomeFunctionKey), "end": function(NSEndFunctionKey),
        "pageup": function(NSPageUpFunctionKey), "pagedown": function(NSPageDownFunctionKey),
        "insert": function(NSInsertFunctionKey), "delete": function(NSDeleteFunctionKey),
        "up": function(NSUpArrowFunctionKey), "down": function(NSDownArrowFunctionKey),
        "left": function(NSLeftArrowFunctionKey), "right": function(NSRightArrowFunctionKey),
    ]

    /// Whether `event`, this press, is Loon's or the Mac's, so no extension may take it: a menu bar item has it,
    /// whether or not it is enabled now; Loon's own windows take it before the menu bar; macOS uses it for the app or
    /// its windows; or it holds only Control, perhaps with Shift, which text fields read as editing keys (Control-A,
    /// Control-E).
    @MainActor func isReserved(_ event: NSEvent, menu: NSMenu?) -> Bool {
        if modifiers.isSubset(of: [.control, .shift]) { return true }
        if Self.loonAndSystemShortcuts.contains(self) { return true }
        guard let menu else { return false }
        return KeyEquivalentProbe.menu(menu, answers: event)
    }

    private static func press(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> ExtensionShortcut {
        ExtensionShortcut(key: key, modifiers: modifiers)
    }

    /// Presses no menu item names that are still Loon's or the Mac's. macOS: switching windows (⌘` and ⇧⌘`), Help's
    /// search (⇧⌘/), Force Quit (⌥⌘Esc), Lock Screen (⌃⌘Q), Log Out (⇧⌘Q), the Dock (⌥⌘D), Spotlight and input
    /// sources (⌘Space, ⌃⌘Space for emoji), and the screenshot keys (⇧⌘3 to ⇧⌘6). Loon's windows: ⌘Return opens what
    /// the address field or command bar holds, ⌘Delete removes a sidebar row, and ⌘O opens a peeked link as a tab.
    static let loonAndSystemShortcuts: Set<ExtensionShortcut> = [
        press("`", [.command]), press("`", [.command, .shift]), press("/", [.command, .shift]),
        press("\u{1b}", [.command, .option]), press("q", [.command, .control]), press("q", [.command, .shift]),
        press("d", [.command, .option]), press(" ", [.command]), press(" ", [.command, .control]),
        press("3", [.command, .shift]), press("4", [.command, .shift]), press("5", [.command, .shift]),
        press("6", [.command, .shift]),
        press("\r", [.command]), press("\u{3}", [.command]), press("\u{7f}", [.command]), press("o", [.command]),
    ]
}

extension BrowserWindowController {
    /// Runs the extension command whose keyboard shortcut `event` is, for the selected tab, in that tab's profile:
    /// the first extension in install order that has it. A press that is Loon's or the Mac's
    /// (`ExtensionShortcut.isReserved`) never runs one. Returns whether one ran.
    func performExtensionShortcut(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, let shortcut = ExtensionShortcut(event), !shortcut.modifiers.isEmpty,
              let tab = selectedTab else { return false }
        let profile = tab.context.profile
        if let chromium = profile.chromiumExtensionCoordinator {
            guard let command = chromium.command(for: shortcut), !shortcut.isReserved(event, menu: NSApp.mainMenu) else { return false }
            chromium.performCommand(command.name, of: command.id, in: tab)
            return true
        }
        guard let command = profile.extensions?.command(for: event, inPrivateWindow: profile.isPrivate),
              !shortcut.isReserved(event, menu: NSApp.mainMenu), let context = command.webExtensionContext else { return false }
        context.performCommand(command)
        return true
    }
}

/// Asks AppKit itself whether a menu has an item for a key press, enabled or not, without running any. Key equivalents
/// match in ways that are AppKit's own (Shift implied by an upper-case key, the character Shift types on the key, the
/// keyboard layout, arrow and keypad keys), so a copy of the menu, every item enabled and aimed at the probe, is
/// asked instead of matching by hand.
@MainActor
final class KeyEquivalentProbe: NSObject {
    private var answered = false

    @objc private func answer(_ sender: Any?) { answered = true }

    static func menu(_ menu: NSMenu, answers event: NSEvent) -> Bool {
        let probe = KeyEquivalentProbe()
        return probe.answering(menu).performKeyEquivalent(with: event) && probe.answered
    }

    /// Each submenu is brought up to date first, as AppKit does before it matches a key against it.
    private func answering(_ menu: NSMenu) -> NSMenu {
        menu.delegate?.menuNeedsUpdate?(menu)
        let copy = NSMenu(title: menu.title)
        copy.autoenablesItems = false
        for item in menu.items where !item.isSeparatorItem {
            let clone = NSMenuItem(title: item.title, action: #selector(answer(_:)), keyEquivalent: item.keyEquivalent)
            clone.keyEquivalentModifierMask = item.keyEquivalentModifierMask
            clone.isHidden = item.isHidden
            clone.allowsKeyEquivalentWhenHidden = item.allowsKeyEquivalentWhenHidden
            clone.target = self
            clone.isEnabled = true
            if let submenu = item.submenu { clone.submenu = answering(submenu) }
            copy.addItem(clone)
        }
        return copy
    }
}
