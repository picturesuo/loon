// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Find in page, driven through the real windows: the menu items, real key events into the
/// window, and the page's own selection and scroll position as the evidence.
@MainActor
final class FindTests: ShellTestCase {
    private var content: ContentViewController { window.content }
    private var bar: FindBar { content.findBar }

    private func openFindPage(_ name: String = "a") async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/find?\(name)").absoluteString)
        try await waitForLoad(tab, title: "Find \(name)")
        return tab
    }

    private func findItem(_ title: String) throws -> NSMenuItem {
        let edit = try XCTUnwrap(MainMenu.make().item(withTitle: "Edit")?.submenu)
        let find = try XCTUnwrap(edit.item(withTitle: "Find")?.submenu)
        return try XCTUnwrap(find.item(withTitle: title), title)
    }

    private func runFind(_ title: String, in target: NSResponder? = nil, enabled: Bool = true,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try findItem(title)
        let target = target ?? window!
        let validating = try XCTUnwrap(target as? NSMenuItemValidation)
        XCTAssertEqual(validating.validateMenuItem(item), enabled, "\(title) enabled", file: file, line: line)
        guard enabled else { return }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: target, from: item), file: file, line: line)
    }

    private func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                       in target: NSWindow? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(target ?? window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false,
                                                   keyCode: keyCode), file: file, line: line)
        // NSApplication dispatches a key press as a potential key equivalent "based on the presence of modifier
        // flags" and sends Control presses to performKeyEquivalent: before keyDown:; characters typed with no
        // modifier or Shift only are not key equivalents and go to the first responder as keyDown:
        // (Cocoa Event Handling Guide, "Handling Key Events"). The guide names Command and Control; Option is not documented, so it is not modelled.
        if !modifiers.intersection([.command, .control]).isEmpty, nsWindow.performKeyEquivalent(with: event) {
            return
        }
        // Through the application's queue so NSApp.currentEvent is the key press while it is handled, which is
        // how the find field tells Shift-Return from Return.
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true),
                                   file: file, line: line)
        XCTAssertTrue(queued.keyCode == event.keyCode && queued.modifierFlags == event.modifierFlags,
                      "the key press is the event taken from the queue", file: file, line: line)
        // NSApp.currentEvent stays the last event taken from the queue; a neutral one replaces it so a key press
        // does not leak into whatever runs next.
        defer {
            let neutral = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                             context: nil, subtype: 0, data1: 0, data2: 0)
            if let neutral {
                NSApp.postEvent(neutral, atStart: true)
                _ = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            }
        }
        nsWindow.sendEvent(queued)
    }

    /// The routing this file used to apply to every key: the window's key equivalents first. Kept only as
    /// the counterfactual for `testUnmodifiedReturnAndEscapeReachTheFindFieldNotAPagePromptsDefaultButton`.
    private func pressOfferingKeyEquivalentsFirst(_ characters: String, keyCode: UInt16, in nsWindow: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false,
                                                   keyCode: keyCode))
        if !nsWindow.performKeyEquivalent(with: event) { nsWindow.sendEvent(event) }
    }

    /// Types into the find field the way the field editor receives it.
    private func type(_ text: String, in content: ContentViewController? = nil) throws {
        let editor = try XCTUnwrap((content ?? self.content).findBar.field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func selection(in tab: BrowserTab) async throws -> (text: String, element: String, scrollY: Double) {
        let result = try await js("""
            const s = getSelection();
            const node = s.anchorNode && (s.anchorNode.parentElement || s.anchorNode);
            return [s.toString(), node && node.id || '', window.scrollY];
            """, in: tab) as? [Any]
        let values = try XCTUnwrap(result)
        return (values[0] as? String ?? "", values[1] as? String ?? "", (values[2] as? NSNumber)?.doubleValue ?? 0)
    }

    private func status() -> String { bar.statusLabel.stringValue }

    /// Waits for the selected match to be in the given element.
    private func waitForMatch(_ id: String, in tab: BrowserTab, _ message: String = "") async throws {
        try await waitAsync("match in \(id) \(message)") {
            ((try? await self.selection(in: tab))?.element) == id
        }
    }

    // MARK: Opening, closing, focus

    func testFindIsDisabledWithoutASearchablePage() async throws {
        try runFind("Find…", enabled: false)
        try runFind("Find Next", enabled: false)
        let tab = try await openFindPage()
        try runFind("Find…")
        XCTAssertTrue(content.isFindOpen)
        // Next and Previous need a query as well as a page.
        try runFind("Find Next", enabled: false)
        _ = tab
    }

    func testMenuShortcuts() throws {
        let find = try findItem("Find…")
        XCTAssertEqual(find.keyEquivalent, "f")
        XCTAssertEqual(find.keyEquivalentModifierMask, [.command])
        let next = try findItem("Find Next")
        XCTAssertEqual(next.keyEquivalent, "g")
        XCTAssertEqual(next.keyEquivalentModifierMask, [.command])
        let previous = try findItem("Find Previous")
        XCTAssertEqual(previous.keyEquivalent, "g")
        XCTAssertEqual(previous.keyEquivalentModifierMask, [.command, .shift])
    }

    func testFindFocusesTheFieldAndEscapeHandsTheKeyboardBackToThePage() async throws {
        let tab = try await openFindPage()
        try await js("""
            document.getElementById('field').value = 'draft text';
            window.__keys = 0;
            document.addEventListener('keydown', () => { window.__keys += 1 });
            """)
        let requests = server.count("/find")
        let navigations = tab.committedNavigationCount
        let token = try await js("return window.__token") as? String

        try runFind("Find…")
        XCTAssertTrue(content.isFindOpen)
        XCTAssertTrue(bar.isEditing, "the caret is in the find field")
        try type("needle")
        try await waitForMatch("n1", in: tab)

        try press("\u{1b}", keyCode: 53)
        XCTAssertFalse(content.isFindOpen, "Escape closes the bar")
        let responder = window.window?.firstResponder as? NSView
        XCTAssertTrue(responder === tab.webView || responder?.isDescendant(of: tab.webView!) == true,
                      "and the page has the keyboard again")
        try press("j", keyCode: 38)
        try await waitAsync("keys reach the page") { (try? await self.js("return window.__keys")) as? Int == 1 }

        let actual1 = try await js("return document.getElementById('field').value") as? String
        XCTAssertEqual(actual1, "draft text")
        let actual2 = try await js("return window.__token") as? String
        XCTAssertEqual(actual2, token, "the page was not reloaded")
        XCTAssertEqual(server.count("/find"), requests)
        XCTAssertEqual(tab.committedNavigationCount, navigations)
    }

    func testFindBarMovesBelowAPagePromptAndBackWhenItIsAnswered() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        let root = try XCTUnwrap(content.view as NSView?)
        root.layoutSubtreeIfNeeded()
        let resting = bar.frame

        let webView = try XCTUnwrap(tab.webView)
        Task { _ = try? await webView.callAsyncJavaScript("window.__c = confirm('Leave?')", contentWorld: .page) }
        try await wait("confirm prompt") { !tab.prompts.isEmpty }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(content.isFindOpen)
        XCTAssertFalse(content.promptBar.isHidden)
        XCTAssertFalse(bar.frame.intersects(content.promptBar.frame), "the find bar does not cover the prompt")

        content.promptBar.secondaryButton.performClick(nil)
        try await wait("confirm answered") { tab.prompts.isEmpty }
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.frame, resting, "the find bar returns to its place")
    }

    /// Plain Return and Escape reach the find field's action even with a page prompt on screen whose default
    /// and cancel buttons claim them as key equivalents; offering them to the window's key equivalents first
    /// (the old helper) is what answered the prompt, and AppKit does not route unmodified keys that way.
    func testUnmodifiedReturnAndEscapeReachTheFindFieldNotAPagePromptsDefaultButton() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try await waitForMatch("n1", in: tab)
        let webView = try XCTUnwrap(tab.webView)
        Task { _ = try? await webView.callAsyncJavaScript("window.__c = confirm('Leave?')", contentWorld: .page) }
        try await wait("confirm prompt") { !tab.prompts.isEmpty }
        let nsWindow = try XCTUnwrap(window.window)
        XCTAssertEqual(content.promptBar.primaryButton.keyEquivalent, "\r", "OK is the prompt's default button")
        XCTAssertEqual(content.promptBar.secondaryButton.keyEquivalent, "\u{1b}", "Cancel answers Escape")
        XCTAssertTrue(bar.isEditing, "the caret is still in the find field")
        var nexts = 0, previouses = 0, dismisses = 0
        bar.onNext = { nexts += 1 }
        bar.onPrevious = { previouses += 1 }
        bar.onDismiss = { dismisses += 1 }

        // Counterfactual: the old routing answers the prompt and never reaches the field.
        try pressOfferingKeyEquivalentsFirst("\r", keyCode: 36, in: nsWindow)
        XCTAssertTrue(tab.prompts.isEmpty, "counterfactual: key-equivalent-first Return pressed the prompt's OK")
        XCTAssertEqual(nexts, 0, "counterfactual: and the find field never saw it")

        // The documented route, on a fresh prompt.
        Task { _ = try? await webView.callAsyncJavaScript("window.__c = confirm('Again?')", contentWorld: .page) }
        try await wait("second confirm prompt") { !tab.prompts.isEmpty }
        XCTAssertTrue(bar.isEditing)
        try press("\r", keyCode: 36)
        XCTAssertEqual(nexts, 1, "Return is the find field's Find Next")
        XCTAssertFalse(tab.prompts.isEmpty, "the prompt's default button was not pressed")
        try press("\r", keyCode: 36, modifiers: [.shift])
        XCTAssertEqual(previouses, 1, "Shift-Return is the find field's Find Previous")
        XCTAssertEqual(nexts, 1)
        XCTAssertFalse(tab.prompts.isEmpty, "and the prompt's default button was not pressed")
        try press("\u{1b}", keyCode: 53)
        XCTAssertEqual(dismisses, 1, "Escape is the find field's close")
        XCTAssertFalse(tab.prompts.isEmpty, "and the prompt's Cancel was not pressed")
        content.promptBar.secondaryButton.performClick(nil)
        try await wait("prompt answered") { tab.prompts.isEmpty }
    }

    func testFindAgainSelectsTheLastQuery() async throws {
        _ = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try press("\u{1b}", keyCode: 53)
        try runFind("Find…")
        XCTAssertEqual(bar.query, "needle", "the window remembers its query")
        let editor = try XCTUnwrap(bar.field.currentEditor())
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 6), "and selects it so typing replaces it")
    }

    // MARK: Matching

    func testQueriesFindNextPreviousAndWrap() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try await waitForMatch("n1", in: tab)
        try await saveScreenshot("80-find-bar")
        XCTAssertEqual(status(), "", "no invented counts")
        let first = try await selection(in: tab)
        XCTAssertEqual(first.text, "needle")
        XCTAssertGreaterThan(first.scrollY, 500, "the page scrolled to the match")

        // Return and Find Next go forward, case-insensitively: n2 is "NEEDLE", n3 is "Needle".
        try press("\r", keyCode: 36)
        try await waitForMatch("n2", in: tab)
        let actual3 = try await selection(in: tab).text
        XCTAssertEqual(actual3, "NEEDLE")
        try runFind("Find Next")
        try await waitForMatch("n3", in: tab)
        // Wraps from the last match to the first.
        try press("\r", keyCode: 36)
        try await waitForMatch("n1", in: tab, "after wrapping")

        // Shift-Return and Find Previous go back, wrapping the other way.
        try press("\r", keyCode: 36, modifiers: [.shift])
        try await waitForMatch("n3", in: tab, "after wrapping back")
        try runFind("Find Previous")
        try await waitForMatch("n2", in: tab)
        XCTAssertEqual(status(), "")
    }

    func testNoMatchStateClearsWhenTheQueryMatchesAgain() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("zzyzx")
        try await wait("no-match state") { self.status() == "No matches" }
        try press("\r", keyCode: 36)
        try await wait("still no matches") { self.status() == "No matches" }

        bar.field.currentEditor()?.selectAll(nil)
        try type("quixotic")
        try await wait("no-match state clears") { self.status().isEmpty }
        try await waitForMatch("mixed", in: tab)
        let actual4 = try await selection(in: tab).text
        XCTAssertEqual(actual4, "QuiXotic")

        // An emptied query clears the state and searches nothing.
        bar.field.currentEditor()?.selectAll(nil)
        try type("zzyzx")
        try await wait("no-match again") { self.status() == "No matches" }
        bar.field.currentEditor()?.selectAll(nil)
        (bar.field.currentEditor() as? NSTextView)?.delete(nil)
        try await wait("cleared") { self.status().isEmpty }
    }

    func testRepeatedQueriesTypedIncrementallyFollowTheQuery() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        for query in ["ne", "needl", "needle"] {
            bar.field.currentEditor()?.selectAll(nil)
            try type(query)
        }
        try await waitForMatch("n1", in: tab)
        bar.field.currentEditor()?.selectAll(nil)
        try type("paragraph 100")
        try await waitAsync("paragraph 100 selected") {
            ((try? await self.selection(in: tab))?.text) == "paragraph 100"
        }
        bar.field.currentEditor()?.selectAll(nil)
        try type("needle")
        try await waitAsync("needle again") { ((try? await self.selection(in: tab))?.text.lowercased()) == "needle" }
    }

    /// Extending a query keeps the match it extends rather than jumping to the next one.
    func testExtendingTheQueryStaysOnTheSameMatch() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try await waitForMatch("n1", in: tab)
        try type(" is")
        try await waitAsync("still the first match") {
            let selected = try? await self.selection(in: tab)
            return selected?.text == "needle is"
        }
    }

    /// Typing runs Loon's collapse step in its own content world: a page that wraps
    /// `Selection.prototype.collapseToStart` never sees the call. WebKit's own find still selects
    /// each matching prefix, which the page observes; that is native find's documented behavior.
    func testTypingNeverRoutesTheCollapseThroughThePagesOwnCollapse() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/find-hostile").absoluteString)
        try await waitForLoad(tab, title: "Find Hostile")
        try runFind("Find…")
        let query = "needle-secret"
        var typed = ""
        for character in query {
            typed.append(character)
            bar.field.currentEditor()?.selectAll(nil)
            try type(typed)
            try await waitAsync("\(typed) selected") {
                ((try? await self.selection(in: tab))?.text.lowercased()) == typed
            }
        }
        let report = try await js("return [window.__intercepted, window.__observed]", in: tab) as? [Any]
        let values = try XCTUnwrap(report)
        XCTAssertEqual((values[0] as? NSNumber)?.intValue, 0, "the page intercepted Loon's collapse call")
        let observed = Set((values[1] as? [String] ?? []).map { $0.lowercased() })
        XCTAssertTrue(observed.contains(query), "positive control: native find's selection stays observable, got \(observed)")
    }

    /// Find Next with the bar closed reopens it without taking the keyboard from the page.
    func testFindNextWithTheBarClosedKeepsThePageFocused() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try await waitForMatch("n1", in: tab)
        try press("\u{1b}", keyCode: 53)
        try runFind("Find Next")
        XCTAssertTrue(content.isFindOpen)
        try await waitForMatch("n2", in: tab)
        let responder = window.window?.firstResponder as? NSView
        XCTAssertTrue(responder === tab.webView || responder?.isDescendant(of: tab.webView!) == true)
    }

    // MARK: Stale answers and switches

    func testSwitchingTabsWhileASearchIsPendingNeverMarksTheOtherTab() async throws {
        let first = try await openFindPage("first")
        // Open the page with the tab itself: typing into a fresh tab races its initial blank load.
        let second = try XCTUnwrap(window.newTab(url: server.url("/find?second")))
        XCTAssertTrue(window.selectedTab === second)
        try await waitForLoad(second, title: "Find second")
        window.select(node: first.nodeID)

        try runFind("Find…")
        try type("zzyzx")
        // The miss is on its way; show the other tab before it can be delivered.
        window.select(node: second.nodeID)
        XCTAssertTrue(content.shownTab === second)
        XCTAssertEqual(status(), "", "the other tab starts clean")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(status(), "", "a late answer for the first tab never lands on the second")

        // And the first tab's page was left alone.
        let actual5 = try await selection(in: first).text
        XCTAssertEqual(actual5, "")
        // Searching the second tab works there.
        try runFind("Find Next")
        try await wait("miss on second tab") { self.status() == "No matches" }
        window.select(node: first.nodeID)
        XCTAssertEqual(status(), "", "going back does not bring the old answer back")
    }

    func testSwitchingProfilesWhileASearchIsPending() async throws {
        let tab = try await openFindPage()
        let homeSpace = window.spaceID
        try runFind("Find…")
        try type("zzyzx")
        let other = try XCTUnwrap(window.createProfile())
        profileIDs.insert(other.rawValue)
        XCTAssertNotEqual(window.profileID, other.rawValue == window.profileID.rawValue ? nil : window.profileID)
        XCTAssertNil(window.selectedTab, "the other profile's space has no page yet")
        XCTAssertFalse(content.isFindOpen, "so there is nothing to search and no bar")
        try runFind("Find…", enabled: false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(status(), "")

        window.show(space: homeSpace)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertFalse(content.isFindOpen)
        XCTAssertEqual(status(), "")
        let actual6 = try await selection(in: tab).text
        XCTAssertEqual(actual6, "")
        try runFind("Find…")
        try runFind("Find Next")
        try await wait("a fresh search works") { self.status() == "No matches" }
    }

    func testCrashedAndFailedPagesCannotBeSearched() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        XCTAssertTrue(content.isFindOpen)
        try type("needle")
        _ = try? await tab.webView?.evaluateJavaScript("1")
        tab.perform(NSSelectorFromString("webViewWebContentProcessDidTerminate:"), with: tab.webView)
        try await wait("crash state") { tab.isCrashed }
        XCTAssertFalse(content.canFind)
        XCTAssertFalse(content.isFindOpen, "the bar goes away with the page")
        try runFind("Find…", enabled: false)
        try runFind("Find Next", enabled: false)
    }

    // MARK: Shift-Return event path

    /// What the field editor does with a Shift-Return handed straight to it, and what NSApplication does
    /// with the same key press: records the evidence for how the bar tells Shift-Return from Return.
    func testShiftReturnEventPath() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("needle")
        try await waitForMatch("n1", in: tab)
        let nsWindow = try XCTUnwrap(window.window)
        let editor = try XCTUnwrap(bar.field.currentEditor() as? NSTextView)
        let shiftReturn = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: nsWindow.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        var nexts = 0, previouses = 0
        bar.onNext = { nexts += 1 }
        bar.onPrevious = { previouses += 1 }
        // 1. Straight into the field editor: Shift-Return arrives as insertNewline, i.e. "next".
        editor.keyDown(with: shiftReturn)
        print("FIND-EVIDENCE field editor keyDown(shift-return): next=\(nexts) previous=\(previouses)")
        XCTAssertEqual(previouses, 0)
        // 2. Through the window's key-equivalent pass, which NSApplication runs before keyDown.
        nexts = 0
        XCTAssertTrue(nsWindow.performKeyEquivalent(with: shiftReturn))
        print("FIND-EVIDENCE window.performKeyEquivalent(shift-return): next=\(nexts) previous=\(previouses)")
        XCTAssertEqual(previouses, 1)
        XCTAssertEqual(nexts, 0)
        // 3. Through NSApplication itself.
        previouses = 0
        NSApp.sendEvent(shiftReturn)
        print("FIND-EVIDENCE NSApp.sendEvent(shift-return) with no key window: next=\(nexts) previous=\(previouses) keyWindow=\(String(describing: NSApp.keyWindow))")
    }

    // MARK: Web apps

    func testWebAppWindowFindsInItsOwnPage() async throws {
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/find?app"), title: "Find App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        let page = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(page, title: "Find app")
        try await js("document.getElementById('field').value = 'app draft'", in: page)
        let requests = server.count("/find")
        let token = try await js("return window.__token", in: page) as? String

        try runFind("Find…", in: appWindow)
        XCTAssertTrue(appWindow.content.isFindOpen)
        XCTAssertFalse(content.isFindOpen, "the browser window's bar is separate")
        let nsWindow = try XCTUnwrap(appWindow.window)
        XCTAssertTrue(appWindow.content.findBar.isEditing)
        try type("needle", in: appWindow.content)
        try await waitForMatch("n1", in: page)
        try press("\r", keyCode: 36, in: nsWindow)
        try await waitForMatch("n2", in: page)
        try press("\r", keyCode: 36, modifiers: [.shift], in: nsWindow)
        try await waitForMatch("n1", in: page)
        try runFind("Find Next", in: appWindow)
        try await waitForMatch("n2", in: page)

        try press("\u{1b}", keyCode: 53, in: nsWindow)
        XCTAssertFalse(appWindow.content.isFindOpen)
        let responder = nsWindow.firstResponder as? NSView
        XCTAssertTrue(responder === page.webView || responder?.isDescendant(of: page.webView!) == true)
        let actual7 = try await js("return document.getElementById('field').value", in: page) as? String
        XCTAssertEqual(actual7, "app draft")
        let actual8 = try await js("return window.__token", in: page) as? String
        XCTAssertEqual(actual8, token)
        XCTAssertEqual(server.count("/find"), requests)
    }

    func testMovingAPageToAnotherWindowWhileSearchingDropsTheOldAnswer() async throws {
        let tab = try await openFindPage()
        try runFind("Find…")
        try type("zzyzx")
        let second = browser.openWindow()
        second.take(tab)
        second.select(node: tab.nodeID)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(content.isFindOpen, "the first window no longer shows the page")
        XCTAssertEqual(status(), "")
        XCTAssertEqual(second.content.findBar.statusLabel.stringValue, "")
    }
}
