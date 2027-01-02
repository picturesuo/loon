// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// Extension keyboard shortcuts (a manifest's `commands`), which never take over a shortcut that is Loon's or the
/// Mac's (the extensions doc's shortcut rule).
@MainActor
final class ExtensionShortcutTests: ShellTestCase {
    @MainActor private final class Hits: NSObject {
        var count = 0
        @objc func hit(_ sender: Any?) { count += 1 }
    }

    /// Every press Loon's own menu bar would answer, with every item enabled, is one `isReserved` keeps from
    /// extensions. Bounded: each virtual key code of the keyboard, 0 to 127, with each of the 16 sets of Command,
    /// Shift, Option and Control, read through the Mac's current keyboard layout.
    func testNoPressLoonsMenuBarAnswersIsLeftToAnExtension() throws {
        let menu = MainMenu.make()
        // A second copy, every item enabled and aimed at `hits`, shows which presses the menu bar would answer.
        let answering = MainMenu.make()
        let hits = Hits()
        func answerEverything(_ menu: NSMenu) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate = nil
            menu.autoenablesItems = false
            for item in menu.items {
                if let submenu = item.submenu { answerEverything(submenu); continue }
                item.isEnabled = true
                item.target = hits
                item.action = #selector(Hits.hit(_:))
            }
        }
        answerEverything(answering)

        let modifierKeys: Set<CGKeyCode> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        let flags: [CGEventFlags] = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        var answered = 0
        var leftToExtensions: [String] = []
        for code in CGKeyCode(0)...127 where !modifierKeys.contains(code) {
            for set in 0..<16 {
                let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
                cgEvent.flags = CGEventFlags(flags.enumerated().filter { set & (1 << $0.offset) != 0 }.map(\.element))
                guard let event = NSEvent(cgEvent: cgEvent), event.type == .keyDown else { continue }
                let before = hits.count
                guard answering.performKeyEquivalent(with: event), hits.count > before else { continue }
                answered += 1
                if ExtensionShortcut(event)?.isReserved(event, menu: menu) != true {
                    leftToExtensions.append("key code \(code) with \(event.modifierFlags.intersection(ExtensionShortcut.modifierMask))")
                }
            }
        }
        XCTAssertGreaterThan(answered, 40, "the menu bar answers Loon's shortcuts")
        XCTAssertEqual(leftToExtensions, [], "a press the menu bar answers is not an extension's")
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 32, keyDown: true))
        cgEvent.flags = [.maskCommand, .maskShift]
        let free = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        XCTAssertEqual(ExtensionShortcut(free)?.isReserved(free, menu: menu), false,
                       "⇧⌘U, which nothing in Loon or macOS uses, stays free for an extension")
    }

    /// Chrome's names in a manifest's `suggested_key`, as Chrome reads them on a Mac, with Bitwarden's shortcuts.
    func testChromeSuggestedKeysReadAsOnAMac() {
        XCTAssertEqual(ExtensionShortcut(chromeSuggestedKey: "Ctrl+Shift+L"), ExtensionShortcut(key: "l", modifiers: [.command, .shift]))
        XCTAssertEqual(ExtensionShortcut(chromeSuggestedKey: "Ctrl+Shift+9"), ExtensionShortcut(key: "9", modifiers: [.command, .shift]))
        XCTAssertEqual(ExtensionShortcut(chromeSuggestedKey: "Command+Shift+Y"), ExtensionShortcut(key: "y", modifiers: [.command, .shift]))
        XCTAssertEqual(ExtensionShortcut(chromeSuggestedKey: "MacCtrl+Alt+Comma"), ExtensionShortcut(key: ",", modifiers: [.control, .option]))
        XCTAssertNil(ExtensionShortcut(chromeSuggestedKey: "Shift+F5"), "a key name Loon does not know")
        XCTAssertNil(ExtensionShortcut(chromeSuggestedKey: "L"), "a shortcut needs a modifier")
    }
}

extension ShellTestCase {
    /// A Command, Shift, Option or Control press offered the way NSApplication offers it to the key window first,
    /// with Loon's own menu bar in place for the window to check against.
    func pressExtensionShortcut(_ keyCode: CGKeyCode, _ flags: CGEventFlags, in browserWindow: BrowserWindowController) throws {
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        cgEvent.flags = flags
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        let previousMenu = NSApp.mainMenu
        NSApp.mainMenu = MainMenu.make()
        defer { NSApp.mainMenu = previousMenu }
        _ = try XCTUnwrap(browserWindow.window).performKeyEquivalent(with: event)
    }
}
