// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The ask these answer: after a click in the sidebar, ⌘Z brings back the tab that was just closed, the way Reopen
/// Closed Tab (⇧⌘T) restores it, while ⌘Z in text that has the keyboard still undoes typing there.
@MainActor
final class UndoClosedTabTests: ShortcutTestCase {
    private var sidebar: SidebarViewController { window.sidebar }

    /// A press and release on the list at `place`, given to the view the window's hit test finds there, with the
    /// release queued first because the list follows the press until it comes. AppKit gives a list the keyboard only
    /// on a click in the key window, which a hidden test window never is, so the window says it is during the click.
    private func clickList(at place: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws {
        let list = sidebar.outlineView
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        nsWindow.layoutIfNeeded()
        XCTAssertTrue(list.visibleRect.contains(place), "the place is on screen", file: file, line: line)
        let point = list.convert(place, to: nil)
        let hit = try XCTUnwrap(nsWindow.contentView?.superview?.hitTest(point), file: file, line: line)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0),
                          file: file, line: line)
        }
        try postMouse(try event(.leftMouseUp), file: file, line: line)
        let isKey = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow)), file: file, line: line)
        let real = method_setImplementation(isKey, imp_implementationWithBlock({ _ in true } as @convention(block) (NSWindow) -> Bool))
        defer { method_setImplementation(isKey, real) }
        hit.mouseDown(with: try event(.leftMouseDown))
        while NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
    }

    /// Clicks the list below its last row, where there is nothing to select.
    private func clickTheListsEmptyPart(file: StaticString = #filePath, line: UInt = #line) throws {
        let list = sidebar.outlineView
        try XCTUnwrap(window.window, file: file, line: line).layoutIfNeeded()
        let place = NSPoint(x: list.bounds.midX, y: list.rect(ofRow: list.numberOfRows - 1).maxY + 12)
        XCTAssertEqual(list.row(at: place), -1, file: file, line: line)
        try clickList(at: place, file: file, line: line)
    }

    /// Presses ⌘Z in a turn of the run loop of its own, as a key arrives, and returns the menu items it performed
    /// before it returned. Edit › Undo has no target: AppKit offers it to the key window's responders, from the one
    /// with the keyboard up, and the first that answers validates it and acts. A hidden test window is never key, so
    /// the item is aimed at that responder here, as `installMenu` aims the others. Not `press`, which hands a key
    /// nothing claimed to the keyboard's holder, where ⌘Z ends in the alert sound.
    private func pressCommandZ() throws -> [String] {
        let nsWindow = try XCTUnwrap(window.window)
        let action = Selector(("undo:"))
        let undo = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "Edit")?.submenu?.items.first { $0.action == action })
        finishRunLoopTurn()
        undo.target = sequence(first: try XCTUnwrap(nsWindow.firstResponder), next: \.nextResponder).first { $0.responds(to: action) }
        let event = try hardwareKey(zKey, .maskCommand)
        recorder.performed = []
        if !nsWindow.performKeyEquivalent(with: event) { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
        return recorder.performed
    }

    /// Opens Page a, then Page b, which goes on to a second page so it has history, then Page c, which is shown and
    /// has the keyboard, as while it is read.
    private func openThreeTabs() async throws -> (a: BrowserTab, b: BrowserTab, c: BrowserTab) {
        installMenu(for: window)
        let a = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(a, title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        b.load(server.url("/page/b-later"))
        try await waitForLoad(b, title: "Page b-later")
        let c = try await openTab("/page/c", title: "Page c")
        XCTAssertTrue(try XCTUnwrap(window.window).makeFirstResponder(try XCTUnwrap(c.webView)))
        XCTAssertEqual(temporaryTitles, ["Page c", "Page b-later", "Page a"])
        return (a, b, c)
    }

    /// Fails unless Page b is back as Reopen Closed Tab restores it: shown, first in the list, with its history.
    private func assertPageBIsBack(_ id: NodeID, _ when: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertEqual(window.selectedNodeID, id, "Page b is shown, \(when)", file: file, line: line)
        XCTAssertNil(browser.state.archive[id], "Page b is no longer in the archive, \(when)", file: file, line: line)
        let back = try XCTUnwrap(window.selectedTab, file: file, line: line)
        try await waitForLoad(back, title: "Page b-later", file: file, line: line)
        XCTAssertEqual(temporaryTitles, ["Page b-later", "Page c", "Page a"], "Page b is first in the list, \(when)", file: file, line: line)
        try await wait("its history is back, \(when)", file: file, line: line) { back.canGoBack }
        back.goBack()
        try await waitForLoad(back, title: "Page b", file: file, line: line)
        back.goForward()
        try await waitForLoad(back, title: "Page b-later", file: file, line: line)
    }

    func testCommandZAfterAClickInTheSidebarBringsBackTheTabClosedWithItsXOrCommandW() async throws {
        let (a, b, _) = try await openThreeTabs()
        let nsWindow = try XCTUnwrap(window.window)
        try await saveScreenshot("undo-closed-tab-1-three-tabs")

        // The x on Page b's row, which shows while the pointer is over the row.
        let row = try XCTUnwrap(cell(of: b))
        row.setHover(true)
        try click(row.closeButton)
        XCTAssertEqual(temporaryTitles, ["Page c", "Page a"], "the x closed Page b")
        XCTAssertEqual(browser.state.archive[b.nodeID]?.title, "Page b-later")
        try await saveScreenshot("undo-closed-tab-2-closed-with-x")

        try clickTheListsEmptyPart()
        XCTAssertTrue(nsWindow.firstResponder === sidebar.outlineView, "a click in the list gives it the keyboard")
        let afterX = try pressCommandZ()
        try await waitForLoad(try XCTUnwrap(window.selectedTab))
        try await saveScreenshot("undo-closed-tab-3-command-z-after-x")
        XCTAssertEqual(afterX, ["Undo Close Tab"], "⌘Z after the x and a click in the sidebar")
        try await assertPageBIsBack(b.nodeID, "after its x")

        // ⌘W from the page, then a click on another tab's row, which shows its page.
        let reopened = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(reopened.webView)))
        try await expectPress(wKey, performs: ["Close Tab"])
        XCTAssertEqual(temporaryTitles, ["Page c", "Page a"], "⌘W closed Page b")
        let title = try XCTUnwrap(cell(of: a)).titleLabel
        try clickList(at: sidebar.outlineView.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), from: title))
        XCTAssertTrue(nsWindow.firstResponder === sidebar.outlineView, "a click on a row gives the list the keyboard")
        XCTAssertTrue(window.selectedTab === a, "and shows its page")
        let afterW = try pressCommandZ()
        XCTAssertEqual(afterW, ["Undo Close Tab"], "⌘Z after ⌘W and a click in the sidebar")
        try await assertPageBIsBack(b.nodeID, "after ⌘W")
    }

    func testCommandZUndoesTypingWhereverTextHasTheKeyboard() async throws {
        let (a, b, c) = try await openThreeTabs()
        let nsWindow = try XCTUnwrap(window.window)
        window.close(b)
        func assertPageBStaysClosed(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(temporaryTitles, ["Page c", "Page a"], "⌘Z in \(place) opens nothing", file: file, line: line)
            XCTAssertEqual(browser.state.archive[b.nodeID]?.title, "Page b-later", "Page b stays closed, \(place)",
                           file: file, line: line)
        }

        // The address field, which sits in the sidebar.
        let field = sidebar.addressField.textField
        XCTAssertTrue(nsWindow.makeFirstResponder(field))
        let address = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let shown = address.string
        address.insertText("loon", replacementRange: NSRange(location: (shown as NSString).length, length: 0))
        XCTAssertEqual(address.string, shown + "loon")
        _ = try pressCommandZ()
        XCTAssertEqual(address.string, shown, "⌘Z in the address field takes back what was typed there")
        assertPageBStaysClosed("the address field")
        sidebar.addressField.abandonEditing()

        // A rename, whose field sits in a row of the list.
        sidebar.beginRename(a.nodeID)
        let title = try XCTUnwrap(try XCTUnwrap(cell(of: a)).titleLabel.currentEditor() as? NSTextView)
        XCTAssertEqual(title.string, "Page a")
        title.insertText("loon", replacementRange: NSRange(location: 6, length: 0))
        XCTAssertEqual(title.string, "Page aloon")
        _ = try pressCommandZ()
        XCTAssertEqual(title.string, "Page a", "⌘Z in a rename takes back what was typed there")
        assertPageBStaysClosed("a rename")
        title.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // A Boost's CSS, over the page.
        window.editBoost()
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        editor.codeButton.performClick(nil)
        XCTAssertTrue(nsWindow.makeFirstResponder(editor.css))
        editor.css.insertText("p { }", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(editor.css.string, "p { }")
        _ = try pressCommandZ()
        XCTAssertEqual(editor.css.string, "", "⌘Z in a Boost's CSS takes back what was typed there")
        assertPageBStaysClosed("a Boost editor")
        editor.close()

        // A field of the page. WebKit shows the key to the page first and sends it on to the menu after.
        try await js("""
            document.body.insertAdjacentHTML('afterbegin', '<input id="field">');
            document.getElementById('field').focus();
            document.execCommand('insertText', false, 'loon');
            """, in: c)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(c.webView)))
        let typed = try await js("return document.getElementById('field').value", in: c) as? String
        XCTAssertEqual(typed, "loon")
        _ = try pressCommandZ()
        try await waitAsync("⌘Z in the page takes back what was typed there") {
            (try? await self.js("return document.getElementById('field').value", in: c)) as? String == ""
        }
        assertPageBStaysClosed("a page")
    }
}
