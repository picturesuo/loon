// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// Key presses through the real menu bar: installed as the application's main menu with its items acting on a
/// window, offered in NSApplication's order, and recorded by the items that ran.
@MainActor
class ShortcutTestCase: ShellTestCase {
    private var previousMenu: NSMenu?
    private var observer: NSObjectProtocol?
    @MainActor final class Recorder { var performed: [String] = [] }
    let recorder = Recorder()

    /// US layout virtual key codes.
    let aKey: CGKeyCode = 0, fKey: CGKeyCode = 3, zKey: CGKeyCode = 6, cKey: CGKeyCode = 8, wKey: CGKeyCode = 13
    let eKey: CGKeyCode = 14, tKey: CGKeyCode = 17, equalsKey: CGKeyCode = 24, pKey: CGKeyCode = 35, lKey: CGKeyCode = 37
    let nKey: CGKeyCode = 45

    override func setUp() async throws {
        try await super.setUp()
        previousMenu = NSApp.mainMenu
        let recorder = self.recorder
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: nil) { note in
            // Posted synchronously on the main thread by the menu that sent the action.
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { recorder.performed.append((note.userInfo?["MenuItem"] as? NSMenuItem)?.title ?? "?") }
        }
    }

    override func tearDown() async throws {
        NSApp.mainMenu = previousMenu
        if let observer { NotificationCenter.default.removeObserver(observer) }
        try await super.tearDown()
    }

    /// Installs the real menu bar as the main menu, its items acting on `controller` the way the key
    /// window's responder chain would (hidden test windows are never key). Items the controller does
    /// not handle keep no target, so they are disabled, as they are in that window.
    func installMenu(for controller: NSWindowController) {
        let menu = MainMenu.make()
        let split = (controller as? BrowserWindowController)?.splitController
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu); continue }
                guard let action = item.action else { continue }
                if controller.responds(to: action) { item.target = controller } else if let split, split.responds(to: action) { item.target = split }
            }
        }
        aim(menu)
        NSApp.mainMenu = menu
    }

    /// A key press as the keyboard produces it, by virtual key code, so AppKit derives the characters.
    func hardwareKey(_ keyCode: CGKeyCode, _ flags: CGEventFlags) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        event.flags = flags
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    /// Offers a key press in NSApplication's order for the key window: the window's key equivalents,
    /// then the menu bar; a key neither claims goes to the first responder. Returns the titles of the
    /// menu items performed once WebKit has had time to show the key to the page and re-send it, and, given
    /// `count`, not before that many were performed or 15 seconds passed.
    @discardableResult
    func press(_ keyCode: CGKeyCode, _ flags: CGEventFlags = .maskCommand, in controller: NSWindowController? = nil,
               untilPerformed count: Int = 0) async throws -> [String] {
        let nsWindow = try XCTUnwrap((controller ?? window).window)
        let event = try hardwareKey(keyCode, flags)
        recorder.performed = []
        if !nsWindow.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            nsWindow.firstResponder?.keyDown(with: event)
        }
        // 0.6 s lets a key that should do nothing, or a page that re-sends one twice, show it. A key the page
        // focuses reaches the menu only once WebKit's page process hands it back, which on a busy runner takes
        // longer than any fixed wait, so a press that should perform waits for it instead.
        try await Task.sleep(for: .milliseconds(600))
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while recorder.performed.count < count, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return recorder.performed
    }

    /// Presses a key and checks which menu items it performed.
    func expectPress(_ keyCode: CGKeyCode, _ flags: CGEventFlags = .maskCommand, in controller: NSWindowController? = nil,
                     performs expected: [String], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
        let performed = try await press(keyCode, flags, in: controller, untilPerformed: expected.count)
        XCTAssertEqual(performed, expected, message, file: file, line: line)
    }

}
