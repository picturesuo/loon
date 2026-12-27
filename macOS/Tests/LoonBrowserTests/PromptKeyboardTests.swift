// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// A page waiting on its own dialog (alert, confirm, prompt) cannot take keys: one it got now would
/// reach it only after the answer. Return and Escape answer the dialog instead, which takes the
/// keyboard when it appears over the focused page and hands it back afterwards, in browser and web
/// app windows. Plain and Shift presses go through the application's queue to the window, Command
/// presses to the window's key equivalents and then the menu bar installed as the main menu.
@MainActor
final class PromptKeyboardTests: ShellTestCase {
    private var previousMenu: NSMenu?
    private var observer: NSObjectProtocol?
    @MainActor private final class Recorder { var performed: [String] = [] }
    private let recorder = Recorder()

    let returnKey: UInt16 = 36, escapeKey: UInt16 = 53
    /// US layout virtual key codes.
    let aKey: CGKeyCode = 0, wKey: CGKeyCode = 13, lKey: CGKeyCode = 37

    override func setUp() async throws {
        try await super.setUp()
        previousMenu = NSApp.mainMenu
        let recorder = self.recorder
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { recorder.performed.append((note.userInfo?["MenuItem"] as? NSMenuItem)?.title ?? "?") }
        }
    }

    override func tearDown() async throws {
        NSApp.mainMenu = previousMenu
        if let observer { NotificationCenter.default.removeObserver(observer) }
        try await super.tearDown()
    }

    // MARK: Keys

    /// A plain or Shift key press, through the application's queue so NSApp.currentEvent is the press.
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in target: NSWindow? = nil) throws {
        let nsWindow = try XCTUnwrap(target ?? window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true))
        defer {
            if let neutral = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                                context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(neutral, atStart: true)
                _ = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            }
        }
        nsWindow.sendEvent(queued)
    }

    func pressReturn(in target: NSWindow? = nil) throws { try press("\r", keyCode: returnKey, in: target) }
    func pressEscape(in target: NSWindow? = nil) throws { try press("\u{1b}", keyCode: escapeKey, in: target) }

    /// A Command shortcut offered the way NSApplication offers it for the key window: the window's key
    /// equivalents (a focused page's web view shows it to the page and re-sends it), then the menu bar.
    @discardableResult
    func shortcut(_ keyCode: CGKeyCode, _ flags: CGEventFlags = .maskCommand) async throws -> [String] {
        let menu = MainMenu.make()
        let split = window.splitController
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu); continue }
                guard let action = item.action else { continue }
                if window.responds(to: action) { item.target = window } else if split.responds(to: action) { item.target = split }
            }
        }
        aim(menu)
        NSApp.mainMenu = menu
        let nsWindow = try XCTUnwrap(window.window)
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
        cgEvent.flags = flags
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        recorder.performed = []
        if !nsWindow.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            nsWindow.firstResponder?.keyDown(with: event)
        }
        try await Task.sleep(for: .milliseconds(600))
        return recorder.performed
    }

    // MARK: Pages

    /// Runs page JavaScript and returns its JSON-compatible result, failing instead of waiting forever
    /// after `timeout` seconds: a page that is waiting on one of its dialogs never answers.
    @discardableResult
    func run(_ script: String, in tab: BrowserTab, timeout: Double = 10,
             file: StaticString = #filePath, line: UInt = #line) async throws -> Any? {
        let webView = try XCTUnwrap(tab.webView, file: file, line: line)
        @MainActor final class Once {
            var continuation: CheckedContinuation<String?, Never>?
            func resume(_ value: String?) { continuation?.resume(returning: value); continuation = nil }
        }
        let once = Once()
        let wrapped = "return JSON.stringify({ value: await (async () => { \(script) })() })"
        let json: String? = await withCheckedContinuation { continuation in
            once.continuation = continuation
            webView.callAsyncJavaScript(wrapped, arguments: [:], in: nil, in: .page) { result in
                MainActor.assumeIsolated { once.resume((try? result.get()) as? String) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                once.resume(nil)
            }
        }
        let data = try XCTUnwrap(json?.data(using: .utf8),
                                 "the page did not answer within \(timeout) s (is it waiting on a dialog?)", file: file, line: line)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
        return object["value"]
    }

    /// A page whose focused button runs `dialog` (a JavaScript expression) on each activation, counting
    /// activations, answers and every key the page sees, in the page and at the server (`/seen/name/...`).
    func openDialogPage(_ name: String, dialog: String, in controller: BrowserWindowController? = nil) async throws -> BrowserTab {
        let tab = try await openTab("/page/\(name)", title: "Page \(name)", in: controller)
        try await arm(tab, name: name, dialog: dialog)
        return tab
    }

    func arm(_ tab: BrowserTab, name: String, dialog: String) async throws {
        try await run("""
            const button = document.createElement('button');
            button.id = 'act'; button.textContent = 'Delete item';
            document.body.prepend(button);
            window.__acted = 0; window.__answers = [];
            button.addEventListener('click', () => {
                window.__acted++;
                fetch('/seen/\(name)/acted-' + window.__acted, { keepalive: true });
                window.__answers.push(\(dialog));
            });
            addEventListener('keydown', e => {
                fetch('/seen/\(name)/key-' + encodeURIComponent(e.key), { keepalive: true });
            }, true);
            button.focus();
            """, in: tab)
        let nsWindow = try XCTUnwrap(tab.webView?.window)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(tab.webView)))
    }

    /// Answers whatever dialog is still up with its OK button, as a person does once their keys did
    /// nothing, waiting each time for any dialog a key still queued for the page opens. Returns how many.
    /// (The page's own JavaScript never answers while it waits on a dialog.)
    @discardableResult
    func clickAwayDialogs(of tab: BrowserTab) async throws -> Int {
        var clicked = 0
        while let prompt = tab.prompts.first, clicked < 4 {
            tab.answer(prompt, with: prompt.kind == .confirm ? .ok : prompt.safeDefault)
            clicked += 1
            try await Task.sleep(for: .milliseconds(1500))
        }
        return clicked
    }

    /// What the page reported at the server, sorted, after two round trips through the page so that any
    /// key still queued for it has been delivered and its reports have arrived.
    func seen(_ name: String, in tab: BrowserTab) async throws -> [String] {
        let left = try await clickAwayDialogs(of: tab)
        XCTAssertEqual(left, 0, "no dialog was left for the mouse")
        try await run("return 1", in: tab)
        try await run("return 1", in: tab)
        try await Task.sleep(for: .milliseconds(400))
        return server.requests.map(\.path).filter { $0.hasPrefix("/seen/\(name)/") }
            .map { String($0.dropFirst("/seen/\(name)/".count)) }.sorted()
    }

    func answers(in tab: BrowserTab) async throws -> [Any] {
        try await clickAwayDialogs(of: tab)
        let answers = try await run("return window.__answers", in: tab)
        return try XCTUnwrap(answers as? [Any])
    }

    func content(of tab: BrowserTab) -> ContentViewController {
        (tab.host as? WebAppWindowController)?.content ?? (tab.host as? BrowserWindowController)?.content ?? window.content
    }

    /// Has the page press its own button a moment from now, without waiting for an answer from the page:
    /// the reply to a script that opens a dialog can wait for that dialog.
    func pressButtonLater(in tab: BrowserTab) throws {
        try XCTUnwrap(tab.webView).evaluateJavaScript("setTimeout(() => document.getElementById('act').click(), 50); 0")
    }

    /// Whether the dialog of the window showing `tab` has the keyboard (the bar, or its text field's editor).
    func dialogHasKeyboard(_ tab: BrowserTab) -> Bool {
        let bar = content(of: tab).promptBar
        let responder = tab.webView?.window?.firstResponder
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        return (owner ?? (responder as? NSView)).map { $0 === bar || $0.isDescendant(of: bar) } ?? false
    }

    func pageHasKeyboard(_ tab: BrowserTab) -> Bool {
        guard let webView = tab.webView else { return false }
        return webView.window?.firstResponder === webView
    }

    /// Activates the focused page button with Return (the page has the keyboard and no dialog yet).
    func activateButton(of tab: BrowserTab) async throws {
        XCTAssertTrue(pageHasKeyboard(tab), "the page has the keyboard before the dialog")
        try pressReturn(in: tab.webView?.window)
        try await wait("the page's dialog") { tab.prompts.count == 1 }
    }

    // MARK: Confirm

    func testReturnAcceptsAPageConfirmOnceAndNothingReachesThePageAfterwards() async throws {
        let tab = try await openDialogPage("accept", dialog: "confirm('Delete this item?')")
        try await activateButton(of: tab)
        XCTAssertTrue(dialogHasKeyboard(tab), "the confirm took the keyboard from the page")
        XCTAssertFalse(window.content.promptBar.isHidden)

        try pressReturn()
        XCTAssertTrue(tab.prompts.isEmpty, "Return accepted the confirm")
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [true])
        let pageSaw = try await seen("accept", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter"],
                       "the page saw only the Return that pressed its button: the action ran once and nothing replayed")
        XCTAssertTrue(tab.prompts.isEmpty, "no second dialog")
        XCTAssertTrue(window.content.promptBar.isHidden)
        XCTAssertTrue(pageHasKeyboard(tab), "the page has the keyboard back")
    }

    func testEscapeCancelsAPageConfirmAndNothingReachesThePageAfterwards() async throws {
        let tab = try await openDialogPage("cancel", dialog: "confirm('Delete this item?')")
        try await activateButton(of: tab)
        try pressEscape()
        XCTAssertTrue(tab.prompts.isEmpty, "Escape cancelled the confirm")
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [false])
        let pageSaw = try await seen("cancel", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter"], "Escape never reached the page")
        XCTAssertTrue(pageHasKeyboard(tab))
    }

    /// The page got the keyboard back while its dialog waits (as a click into it does): a Return there
    /// answers the dialog rather than waiting for the page and replaying afterwards.
    func testAReturnThatReachesTheWaitingPageAnswersItsDialogInstead() async throws {
        let tab = try await openDialogPage("clicked", dialog: "confirm('Delete this item?')")
        try await activateButton(of: tab)
        XCTAssertTrue(window.window?.makeFirstResponder(try XCTUnwrap(tab.webView)) == true)
        try pressReturn()
        XCTAssertTrue(tab.prompts.isEmpty)
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [true])
        let pageSaw = try await seen("clicked", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter"])
    }

    /// Without a dialog, Return and Escape stay the page's, and a mouse answer still restores the page.
    func testOrdinaryPageKeysAndMouseAnswersAreUnchanged() async throws {
        let tab = try await openTab("/page/plain", title: "Page plain")
        try await arm(tab, name: "plain", dialog: "'no dialog'")
        try pressEscape()
        try pressReturn()
        let pageSaw = try await seen("plain", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter", "key-Escape"], "the page's own keys, once each")
        XCTAssertTrue(tab.prompts.isEmpty)

        let asked = try await openDialogPage("mouse", dialog: "confirm('Delete this item?')")
        try await activateButton(of: asked)
        window.content.promptBar.primaryButton.performClick(nil)
        XCTAssertTrue(asked.prompts.isEmpty)
        let answered = try await answers(in: asked)
        XCTAssertEqual(answered as? [Bool], [true])
        XCTAssertTrue(pageHasKeyboard(asked), "a mouse answer gives the page the keyboard back too")
    }

    // MARK: Alert and prompt

    func testAlertAndPromptTakeTheKeyboardAndAnswerWithReturnAndEscape() async throws {
        let alerting = try await openDialogPage("alert", dialog: "alert('Saved')")
        try await activateButton(of: alerting)
        XCTAssertTrue(dialogHasKeyboard(alerting))
        try pressReturn()
        XCTAssertTrue(alerting.prompts.isEmpty, "Return dismissed the alert")
        let alertSaw = try await seen("alert", in: alerting)
        XCTAssertEqual(alertSaw, ["acted-1", "key-Enter"])

        let asking = try await openDialogPage("ask", dialog: "prompt('Name?', 'draft')")
        try await activateButton(of: asking)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "the prompt's text field has the keyboard")
        XCTAssertTrue(editor.delegate as? NSTextField === window.content.promptBar.inputField)
        XCTAssertEqual(editor.string, "draft")
        editor.selectAll(nil)
        editor.insertText("Ada", replacementRange: editor.selectedRange())
        try pressReturn()
        XCTAssertTrue(asking.prompts.isEmpty, "Return answered with the typed text")
        let answered = try await answers(in: asking)
        XCTAssertEqual(answered as? [String], ["Ada"])

        try await clickAwayDialogs(of: asking)
        try await run("document.getElementById('act').focus()", in: asking)
        XCTAssertTrue(window.window?.makeFirstResponder(try XCTUnwrap(asking.webView)) == true)
        try await activateButton(of: asking)
        try pressEscape()
        XCTAssertTrue(asking.prompts.isEmpty, "Escape cancelled the prompt")
        let allAnswers = try await answers(in: asking)
        XCTAssertEqual(allAnswers.count, 2)
        XCTAssertTrue(allAnswers.last is NSNull, "a cancelled prompt answers null")
        let askSaw = try await seen("ask", in: asking)
        XCTAssertEqual(askSaw, ["acted-1", "acted-2", "key-Enter", "key-Enter"])
    }

    // MARK: Web app windows

    func testAWebAppWindowsConfirmTakesTheKeyboardToo() async throws {
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/app"), title: "Board", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        let tab = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(tab, title: "Page app")
        try await arm(tab, name: "app", dialog: "confirm('Delete this item?')")
        try await activateButton(of: tab)
        XCTAssertTrue(dialogHasKeyboard(tab))
        XCTAssertTrue(window.content.promptBar.isHidden, "the browser window shows no dialog")
        try pressReturn(in: appWindow.window)
        XCTAssertTrue(tab.prompts.isEmpty)
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [true])
        let pageSaw = try await seen("app", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter"])
        XCTAssertTrue(pageHasKeyboard(tab))
    }

    // MARK: What the dialog leaves alone

    /// A dialog that appears while the address field, find bar or command bar is being typed in leaves
    /// the keyboard there, and their own Return and Escape keep their meaning.
    func testADialogNeverTakesTheKeyboardFromTheAddressFieldFindBarOrCommandBar() async throws {
        let tab = try await openDialogPage("fields", dialog: "confirm('Delete this item?')")
        func dialogLater() async throws {
            try await clickAwayDialogs(of: tab)
            try pressButtonLater(in: tab)
            try await wait("the page's dialog") { tab.prompts.count == 1 }
        }

        try performMenu("File", "Open Location…")
        let field = window.sidebar.addressField.textField
        try await dialogLater()
        XCTAssertTrue((window.window?.firstResponder as? NSTextView)?.delegate as? NSTextField === field, "the address field keeps the keyboard")
        try pressEscape()
        XCTAssertEqual(tab.prompts.count, 1, "Escape in the address field does not answer the dialog")
        XCTAssertTrue(dialogHasKeyboard(tab), "leaving the address field for the waiting page lands on its dialog")
        try pressEscape()
        XCTAssertTrue(tab.prompts.isEmpty)

        try await clickAwayDialogs(of: tab)
        window.findInPage(nil)
        try await dialogLater()
        XCTAssertTrue(window.content.findBar.isEditing, "the find field keeps the keyboard")
        try pressReturn()
        XCTAssertEqual(tab.prompts.count, 1, "Return in the find field searches, it does not answer")
        try pressEscape()
        XCTAssertFalse(window.content.isFindOpen)
        XCTAssertTrue(dialogHasKeyboard(tab), "closing find over the waiting page lands on its dialog")
        try pressEscape()
        XCTAssertTrue(tab.prompts.isEmpty)

        try await clickAwayDialogs(of: tab)
        try performMenu("File", "Search Tabs and Spaces…")
        let bar = try XCTUnwrap(window.commandBar)
        try await dialogLater()
        XCTAssertTrue(bar.isOpen)
        XCTAssertTrue((window.window?.firstResponder as? NSTextView)?.delegate as? NSTextField === bar.overlay.field,
                      "the command bar keeps the keyboard")
        try pressEscape()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(tab.prompts.count, 1, "Escape closed the command bar only")
        XCTAssertTrue(dialogHasKeyboard(tab), "closing the command bar over the waiting page lands on its dialog")
        try pressReturn()
        XCTAssertTrue(tab.prompts.isEmpty)
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [false, false, true])
        let pageSaw = try await seen("fields", in: tab)
        XCTAssertEqual(pageSaw.filter { $0.hasPrefix("key-") }, [], "no key reached the page")
    }

    /// Another tab's dialog is never answered from the shown tab, and switching to it gives it the keyboard.
    func testAnotherTabsDialogWaitsForItsOwnTab() async throws {
        let background = try await openDialogPage("background", dialog: "confirm('Delete this item?')")
        let shown = try await openDialogPage("shown", dialog: "'no dialog'")
        try pressButtonLater(in: background)
        try await wait("the background tab's dialog") { background.prompts.count == 1 }
        XCTAssertTrue(window.content.promptBar.isHidden)
        XCTAssertTrue(pageHasKeyboard(shown), "the shown page keeps the keyboard")
        try pressReturn()
        XCTAssertEqual(background.prompts.count, 1, "the other tab's dialog is untouched")
        let shownSaw = try await seen("shown", in: shown)
        XCTAssertEqual(shownSaw, ["acted-1", "key-Enter"], "the shown page got its own Return")

        try performMenu("File", "Search Tabs and Spaces…")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("Page background")
        try pressReturn()
        XCTAssertTrue(window.selectedTab === background)
        XCTAssertTrue(dialogHasKeyboard(background), "switching to the waiting tab lands on its dialog")
        try pressReturn()
        XCTAssertTrue(background.prompts.isEmpty)
        let answered = try await answers(in: background)
        XCTAssertEqual(answered as? [Bool], [true])
        let backgroundSaw = try await seen("background", in: background)
        XCTAssertEqual(backgroundSaw, ["acted-1"], "the background page saw no key")
    }

    /// ⌘L, ⇧⌘A and ⌘W still act at once while a dialog has the keyboard; a dialog in another profile's
    /// window leaves this window alone.
    func testReservedShortcutsAndOtherProfilesAreUnchanged() async throws {
        let tab = try await openDialogPage("reserved", dialog: "confirm('Delete this item?')")
        try await activateButton(of: tab)
        let location = try await shortcut(lKey)
        XCTAssertEqual(location, ["Open Location…"])
        XCTAssertTrue((window.window?.firstResponder as? NSTextView)?.delegate as? NSTextField === window.sidebar.addressField.textField)
        try pressEscape()
        XCTAssertTrue(dialogHasKeyboard(tab))
        let search = try await shortcut(aKey, [.maskCommand, .maskShift])
        XCTAssertEqual(search, ["Search Tabs and Spaces…"])
        try pressEscape()
        XCTAssertEqual(tab.prompts.count, 1)

        let other = ProfileID(), otherSpace = SpaceID()
        _ = try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: otherSpace, firstSpaceName: "Home")])
        profileIDs.insert(other.rawValue)
        let otherWindow = browser.openWindow(space: otherSpace)
        otherWindow.newTab()
        let elsewhere = try await openDialogPage("elsewhere", dialog: "confirm('Delete this item?')", in: otherWindow)
        try await activateButton(of: elsewhere)
        XCTAssertTrue(dialogHasKeyboard(elsewhere), "the other window's dialog has that window's keyboard")
        XCTAssertEqual(tab.prompts.count, 1, "this window's dialog is still waiting")
        XCTAssertTrue(dialogHasKeyboard(tab), "and still has this window's keyboard")

        let close = try await shortcut(wKey)
        XCTAssertEqual(close, ["Close Tab"])
        XCTAssertTrue(tab.isClosed, "⌘W closes the tab, dropping its dialog with the safe answer")
        XCTAssertEqual(elsewhere.prompts.count, 1, "the other profile's dialog is untouched")
    }

    // MARK: Whole key presses

    /// One key event of `type` through the application's queue to the window, as `press` sends a key down.
    func send(_ type: NSEvent.EventType, _ characters: String, keyCode: UInt16, isARepeat: Bool = false,
              in target: NSWindow? = nil) throws {
        let nsWindow = try XCTUnwrap(target ?? window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: keyCode))
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true))
        nsWindow.sendEvent(queued)
    }

    /// A whole key press as a finger makes it: down, held about 120 ms (with one auto-repeat when
    /// `repeats`), then up.
    func pressFully(_ characters: String, keyCode: UInt16, repeats: Bool = false, in target: NSWindow? = nil) async throws {
        try send(.keyDown, characters, keyCode: keyCode, in: target)
        try await Task.sleep(for: .milliseconds(60))
        if repeats { try send(.keyDown, characters, keyCode: keyCode, isARepeat: true, in: target) }
        try await Task.sleep(for: .milliseconds(60))
        try send(.keyUp, characters, keyCode: keyCode, in: target)
    }

    /// Reports every key the page sees go up, as a page that acts on a key's release (a chat box that
    /// sends on the release of Return) would see it.
    func watchReleases(on tab: BrowserTab, name: String) async throws {
        try await run("""
            addEventListener('keyup', e => fetch('/seen/\(name)/up-' + encodeURIComponent(e.key), { keepalive: true }), true);
            """, in: tab)
    }

    /// What the page reported once a whole press of `x`, which it must see go down and up, has arrived.
    /// Key events reach the page in order, so any earlier release has arrived by then too.
    func seenAfterSentinel(_ name: String, in tab: BrowserTab) async throws -> [String] {
        XCTAssertTrue(pageHasKeyboard(tab), "the page has the keyboard for the sentinel press")
        try await pressFully("x", keyCode: 7, in: tab.webView?.window)
        try await wait("the sentinel's release") { self.server.requests.contains { $0.path == "/seen/\(name)/up-x" } }
        return try await seen(name, in: tab)
    }

    /// The dialog takes the whole key press: neither the auto-repeat nor the release of the Return,
    /// keypad Enter or Escape that answered it reaches the page, whether the dialog had the keyboard or
    /// the press reached the waiting page first.
    func testTheRestOfAKeyPressThatAnswersADialogNeverReachesThePage() async throws {
        let tab = try await openDialogPage("whole", dialog: "confirm('Delete this item?')")
        try await watchReleases(on: tab, name: "whole")
        // The page opens each dialog itself, so no press of the page's own is involved.
        try pressButtonLater(in: tab)
        try await wait("the page's dialog") { tab.prompts.count == 1 }
        XCTAssertTrue(dialogHasKeyboard(tab))
        try await pressFully("\r", keyCode: returnKey, repeats: true)
        XCTAssertTrue(tab.prompts.isEmpty, "Return accepted the confirm")
        XCTAssertTrue(pageHasKeyboard(tab), "the page has the keyboard back")

        try pressButtonLater(in: tab)
        try await wait("the second dialog") { tab.prompts.count == 1 }
        try await pressFully("\u{3}", keyCode: 76)
        XCTAssertTrue(tab.prompts.isEmpty, "keypad Enter accepted the confirm")

        try pressButtonLater(in: tab)
        try await wait("the third dialog") { tab.prompts.count == 1 }
        try await pressFully("\u{1b}", keyCode: escapeKey)
        XCTAssertTrue(tab.prompts.isEmpty, "Escape cancelled the confirm")

        // The press reaches the waiting page first (as after a click into it) and answers from there.
        try pressButtonLater(in: tab)
        try await wait("the fourth dialog") { tab.prompts.count == 1 }
        XCTAssertTrue(window.window?.makeFirstResponder(try XCTUnwrap(tab.webView)) == true)
        try await pressFully("\r", keyCode: returnKey)
        XCTAssertTrue(tab.prompts.isEmpty, "a Return at the waiting page answered")

        let pageSaw = try await seenAfterSentinel("whole", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "acted-2", "acted-3", "acted-4", "key-x", "up-x"],
                       "the page saw nothing of the presses that answered its dialogs")
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [true, true, false, true])
    }

    /// An answer that opens the page's next dialog, then the page's own Return: each part of a press goes
    /// only where its press went, and the page gets its own later press down and up, once each.
    func testSuccessiveDialogsThenAnOrdinaryPressReachTheirOwnTargets() async throws {
        let tab = try await openDialogPage("chain", dialog: "confirm('First?') && confirm('Second?')")
        try await watchReleases(on: tab, name: "chain")
        try pressButtonLater(in: tab)
        try await wait("the first dialog") { tab.prompts.count == 1 }
        let first = try XCTUnwrap(tab.prompts.first)
        try await pressFully("\r", keyCode: returnKey)
        try await wait("the second dialog") { tab.prompts.first.map { $0 !== first } ?? false }
        XCTAssertTrue(dialogHasKeyboard(tab), "the dialog that follows one that had the keyboard takes it")
        try await pressFully("\r", keyCode: returnKey)
        XCTAssertTrue(tab.prompts.isEmpty)

        try await run("""
            document.body.insertAdjacentHTML('afterbegin', '<input id="plain">');
            document.getElementById('plain').focus();
            """, in: tab)
        XCTAssertTrue(pageHasKeyboard(tab))
        try await pressFully("\r", keyCode: returnKey)
        let pageSaw = try await seenAfterSentinel("chain", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter", "key-x", "up-Enter", "up-x"],
                       "only the page's own presses reached it, down and up once each")
        let answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [Bool], [true])
    }

    /// In a web app window too, the release of the Return that answered the dialog stays with the dialog.
    func testAWebAppWindowsDialogTakesTheWholeKeyPress() async throws {
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/wholeapp"), title: "Board", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        let tab = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(tab, title: "Page wholeapp")
        try await arm(tab, name: "wholeapp", dialog: "confirm('Delete this item?')")
        try await watchReleases(on: tab, name: "wholeapp")
        try pressButtonLater(in: tab)
        try await wait("the web app's dialog") { tab.prompts.count == 1 }
        XCTAssertTrue(dialogHasKeyboard(tab))
        try await pressFully("\r", keyCode: returnKey, in: appWindow.window)
        XCTAssertTrue(tab.prompts.isEmpty)
        let pageSaw = try await seenAfterSentinel("wholeapp", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-x", "up-x"])
    }

    // MARK: Typed text

    /// Typing goes through the prompt field's own editor, as a person's typing does.
    func typeIntoPrompt(_ text: String, in controller: BrowserWindowController? = nil) throws {
        let target = controller ?? window!
        let editor = try XCTUnwrap(target.window?.firstResponder as? NSTextView, "the prompt's field has the keyboard")
        XCTAssertTrue(editor.delegate as? NSTextField === target.content.promptBar.inputField)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// What a person types into a page's prompt stays with that prompt while they switch tabs or move its
    /// page to another window and back, and Return answers once with it. The page itself is untouched,
    /// and a cancelled prompt's text never comes back in the next one.
    func testAPromptKeepsItsTypedTextAcrossTabSwitchesAndWindowMoves() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        try performMenu("Tabs", "Keep Tab")
        try await run("document.getElementById('field').value = 'form text'", in: tab)
        try await arm(tab, name: "draft", dialog: "prompt('Name?', 'draft')")
        let view = try XCTUnwrap(tab.webView)
        let token = try await run("return window.__token", in: tab) as? String
        let forms = server.count("/form")

        try await activateButton(of: tab)
        try typeIntoPrompt("Ada")
        let other = try await openTab("/page/other", title: "Page other")
        XCTAssertTrue(window.selectedTab === other && window.content.promptBar.isHidden)
        clickRow(of: tab)
        XCTAssertEqual(window.content.promptBar.inputField.stringValue, "Ada", "switching tabs kept the typed text")

        let second = browser.openWindow(space: window.spaceID)
        clickRow(of: tab, in: second)
        XCTAssertTrue(tab.webView === view && tab.host === second, "the same page moved")
        XCTAssertTrue(window.content.promptBar.isHidden)
        XCTAssertEqual(second.content.promptBar.inputField.stringValue, "Ada", "its prompt moved with the typed text")
        clickRow(of: tab)
        XCTAssertTrue(tab.webView === view && tab.host === window && second.content.promptBar.isHidden)
        XCTAssertEqual(window.content.promptBar.inputField.stringValue, "Ada", "and came back with it")

        XCTAssertTrue(window.window?.makeFirstResponder(view) == true, "a click into the waiting page")
        try pressReturn()
        XCTAssertTrue(tab.prompts.isEmpty)
        var answered = try await answers(in: tab)
        XCTAssertEqual(answered as? [String], ["Ada"], "answered once, with the typed text")
        let pageSaw = try await seen("draft", in: tab)
        XCTAssertEqual(pageSaw, ["acted-1", "key-Enter"], "no key reached the page afterwards")
        let tokenNow = try await run("return window.__token", in: tab) as? String
        XCTAssertEqual(tokenNow, token, "the page was not reloaded")
        let field = try await run("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(field, "form text")
        XCTAssertEqual(view.backForwardList.backList.count, 1)
        XCTAssertEqual(server.count("/form"), forms, "no request")

        // A cancelled prompt's text does not come back in the page's next prompt.
        try await run("document.getElementById('act').focus()", in: tab)
        XCTAssertTrue(window.window?.makeFirstResponder(view) == true)
        try await activateButton(of: tab)
        try typeIntoPrompt("Bob")
        try pressEscape()
        XCTAssertTrue(tab.prompts.isEmpty)
        try await run("document.getElementById('act').focus()", in: tab)
        XCTAssertTrue(window.window?.makeFirstResponder(view) == true)
        try await activateButton(of: tab)
        XCTAssertEqual(window.content.promptBar.inputField.stringValue, "draft", "a new prompt starts from the page's default text")
        try pressEscape()
        answered = try await answers(in: tab)
        XCTAssertEqual(answered.count, 3)
        XCTAssertTrue(answered.dropFirst().allSatisfy { $0 is NSNull }, "both later prompts were cancelled")
    }
}
