// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The ask these answer: after a click in the sidebar, the × that closed the tab included, ⌘Z brings back the tab that
/// was just closed, the way Reopen Closed Tab (⇧⌘T) restores it, while ⌘Z in text clicked or typed in since still
/// undoes typing there. After a drop, a rename or a keep, which Loon cannot undo, it brings nothing back.
@MainActor
final class UndoClosedTabTests: ShortcutTestCase {
    private var sidebar: SidebarViewController { window.sidebar }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: try XCTUnwrap(window.window, file: file, line: line).windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0),
                      file: file, line: line)
    }

    /// A press and release at a point of the window: past the window's mouse-down monitor, as AppKit sends every
    /// press, then to the view the hit test finds there, with the release queued first because views follow the press
    /// until it comes.
    private func click(at point: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws {
        let hit = try XCTUnwrap(window.window?.contentView?.superview?.hitTest(point), file: file, line: line)
        try postMouse(try mouse(.leftMouseUp, at: point), file: file, line: line)
        hit.mouseDown(with: try XCTUnwrap(window.passMouseDown(try mouse(.leftMouseDown, at: point)), file: file, line: line))
        while NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
    }

    /// The middle of `view` in the window, once the window has laid itself out.
    private func middle(of view: NSView) -> NSPoint {
        window.window?.layoutIfNeeded()
        return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// Clicks the × on a tab's row, which shows while the pointer is over the row.
    private func clickTheX(of tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) throws {
        let row = try XCTUnwrap(cell(of: tab), file: file, line: line)
        row.setHover(true)
        try click(at: middle(of: row.closeButton), file: file, line: line)
        XCTAssertNotNil(browser.state.archive[tab.nodeID], "the × closed the tab", file: file, line: line)
    }

    /// Presses ⌘Z in a turn of the run loop of its own, as a key arrives, and returns the menu items it performed
    /// before it returned. Edit › Undo has no target: AppKit offers it to the key window's responders, from the one
    /// with the keyboard up, and the first that answers validates it and acts. A hidden test window is never key, so
    /// the item is aimed at that responder here, as `installMenu` aims the others. Not `press`, which hands a key
    /// nothing claimed to the keyboard's holder, where ⌘Z ends in the alert sound.
    private func pressCommandZ() throws -> [String] {
        let nsWindow = try XCTUnwrap(window.window)
        _ = try editUndo()
        let event = try hardwareKey(zKey, .maskCommand)
        recorder.performed = []
        if !nsWindow.performKeyEquivalent(with: event) { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
        return recorder.performed
    }

    /// Edit › Undo as the open menu shows it, aimed at the responder that answers it.
    private func editUndo() throws -> NSMenuItem {
        let action = Selector(("undo:"))
        let undo = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "Edit")?.submenu?.items.first { $0.action == action })
        finishRunLoopTurn()
        undo.target = sequence(first: try XCTUnwrap(window.window?.firstResponder), next: \.nextResponder).first { $0.responds(to: action) }
        undo.menu?.update()
        return undo
    }

    /// Makes `event` the one the app is handling, which is what `NSApp.currentEvent` says while it is handled.
    private func startHandling(_ event: NSEvent, file: StaticString = #filePath, line: UInt = #line) {
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue), until: nil, inMode: .default, dequeue: true)
        XCTAssertEqual(NSApp.currentEvent?.type, event.type, file: file, line: line)
    }

    /// Types a new name in the row of the tab `id`, whose rename is still open after.
    private func typeName(_ name: String, for id: NodeID) throws -> NSTextView {
        sidebar.beginRename(id)
        let editor = try XCTUnwrap(try XCTUnwrap(cell(of: id)).titleLabel.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(name, replacementRange: editor.selectedRange())
        return editor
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

        try clickTheX(of: b)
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

    func testCommandZBringsBackTheTabRightAfterItsXOrAClickElsewhereInTheSidebar() async throws {
        let favorite = NodeID()
        browser.perform([.openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID)))],
                        in: window)
        let (_, b, c) = try await openThreeTabs()
        let nsWindow = try XCTUnwrap(window.window)

        // The × of a tab behind the shown one: the page being read keeps the keyboard.
        try clickTheX(of: b)
        XCTAssertTrue(nsWindow.firstResponder === c.webView, "the page still has the keyboard")
        try await saveScreenshot("undo-at-once-1-closed-with-x")
        _ = try pressCommandZ()
        try await waitForLoad(try XCTUnwrap(window.selectedTab))
        try await saveScreenshot("undo-at-once-2-command-z")
        try await assertPageBIsBack(b.nodeID, "right after its ×")

        // The × of the shown tab, then every other part of the sidebar the list's keyboard does not cover.
        try clickTheX(of: try XCTUnwrap(window.selectedTab))
        _ = try pressCommandZ()
        XCTAssertEqual(window.selectedNodeID, b.nodeID, "⌘Z right after the × of the shown tab")
        let places: [(String, NSView)] = [
            ("a favorite", try XCTUnwrap(sidebar.favoritesGrid.tiles.first)),
            ("the space's name", sidebar.spaceHeading),
            ("the bottom bar", try XCTUnwrap(sidebar.spaceBar.chips.first(where: \.isSelectedSpace))),
        ]
        for (place, view) in places {
            window.close(try XCTUnwrap(browser.liveTabs[b.nodeID]))
            XCTAssertNotNil(browser.state.archive[b.nodeID])
            XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(window.selectedTab?.webView)))
            try click(at: middle(of: view))
            XCTAssertFalse(sidebar.hasListKeyboard, "\(place) does not give the list the keyboard")
            _ = try pressCommandZ()
            XCTAssertEqual(window.selectedNodeID, b.nodeID, "⌘Z after a click on \(place)")
            XCTAssertNil(browser.state.archive[b.nodeID], "Page b is back after a click on \(place)")
        }
    }

    /// The empty window moves the keyboard to its launcher by itself, which is no typing to undo.
    func testCommandZBringsBackTheOnlyTabRightAfterItsXOpenedTheLauncher() async throws {
        installMenu(for: window)
        let only = try XCTUnwrap(window.selectedTab).nodeID
        try typeAddress(server.url("/page/a").absoluteString)
        try await waitForLoad(try XCTUnwrap(window.selectedTab), title: "Page a")
        XCTAssertEqual(browser.state.children(of: .temporary(window.spaceID)).map(\.id), [only])

        try clickTheX(of: try XCTUnwrap(window.selectedTab))
        try await wait("the empty window opens its launcher") { self.window.commandBar?.isOpen == true }
        XCTAssertTrue(window.window?.firstResponder is NSText, "with the keyboard")
        _ = try pressCommandZ()
        XCTAssertEqual(window.selectedNodeID, only, "⌘Z right after the × of the only tab")
        XCTAssertNil(browser.state.archive[only])
        XCTAssertEqual(window.commandBar?.isOpen, false, "the launcher goes with the empty window")
    }

    /// The launcher New Tab opens is for typing, so ⌘Z there reopens nothing under it.
    func testCommandZInTheLauncherNewTabOpensReopensNothing() async throws {
        let (_, b, c) = try await openThreeTabs()
        window.close(b)
        try click(at: middle(of: sidebar.newTabButton))
        XCTAssertEqual(window.commandBar?.isOpen, true, "New Tab opens the launcher")
        _ = try pressCommandZ()
        XCTAssertNotNil(browser.state.archive[b.nodeID], "Page b stays closed")
        XCTAssertTrue(window.selectedTab === c)
    }

    /// What may come between closing a tab and ⌘Z.
    private enum Step: CaseIterable { case pressSidebar, pressPage, pressAddress, key, command, loonFocusesText, textChange, undo }

    /// Takes the keyboard as a page does, ⌘Z included, and does nothing with it, so a key a test sends reaches no page
    /// and sounds no alert.
    private final class KeySink: NSView {
        var undos = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {}
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.isUndo, window?.firstResponder === self else { return false }
            undos += 1
            return true
        }
    }

    /// The rule, from the ask: ⌘Z reopens a tab only while the person's latest press, key or change of text was a press
    /// on the sidebar outside its text; an earlier ⌘Z, or Loon moving the keyboard to text by itself, does not count.
    /// Every order of three steps, then ⌘Z.
    func testCommandZReopensOnlyWhileTheSidebarWasTouchedLastInEveryOrderOfThreeSteps() async throws {
        let (_, b, _) = try await openThreeTabs()
        let nsWindow = try XCTUnwrap(window.window)
        let sink = KeySink()
        nsWindow.contentView?.addSubview(sink)
        let heading = middle(of: sidebar.spaceHeading), page = middle(of: window.content.view), address = middle(of: sidebar.addressField)
        let field = sidebar.addressField.textField
        window.close(b)

        var orders = 0
        for first in Step.allCases { for second in Step.allCases { for third in Step.allCases {
            let order = [first, second, third]
            orders += 1
            _ = window.passMouseDown(try mouse(.leftMouseDown, at: page))
            var sidebarLast = false
            for step in order + [.undo] {
                XCTAssertTrue(nsWindow.makeFirstResponder(sink))
                switch step {
                case .pressSidebar: _ = window.passMouseDown(try mouse(.leftMouseDown, at: heading))
                case .pressPage: _ = window.passMouseDown(try mouse(.leftMouseDown, at: page))
                case .pressAddress: _ = window.passMouseDown(try mouse(.leftMouseDown, at: address))
                case .key: nsWindow.sendEvent(try hardwareKey(aKey, []))
                case .command: _ = nsWindow.performKeyEquivalent(with: try hardwareKey(cKey, .maskCommand))
                case .loonFocusesText:
                    window.focusAddressField(revealingSidebar: false)
                    XCTAssertNotNil(field.currentEditor())
                    continue
                case .textChange:
                    XCTAssertTrue(nsWindow.makeFirstResponder(field))
                    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                    editor.insertText("a", replacementRange: NSRange(location: 0, length: 0))
                case .undo:
                    _ = nsWindow.performKeyEquivalent(with: try hardwareKey(zKey, .maskCommand))
                    let isBack = browser.state.archive[b.nodeID] == nil
                    XCTAssertEqual(isBack, sidebarLast, "⌘Z in \(order), then ⌘Z")
                    if isBack { window.close(try XCTUnwrap(browser.liveTabs[b.nodeID])) }
                    continue
                }
                sidebarLast = step == .pressSidebar
            }
        } } }
        XCTAssertEqual(orders, 512)
    }

    /// The ask: after a drop, a rename or a keep, ⌘Z in the sidebar opened an old closed tab. Until a tab closes, the
    /// key does nothing, in the sidebar or in the page, and Edit › Undo is dim.
    func testAfterADropARenameOrAKeepCommandZDoesNothingUntilATabCloses() async throws {
        let (a, b, c) = try await openThreeTabs()
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.setContentSize(NSSize(width: 1400, height: 820))
        let sink = KeySink()
        nsWindow.contentView?.addSubview(sink)
        /// With typing of its own to undo, which Edit › Undo offers.
        func giveThePageTheKeyboard() throws {
            XCTAssertTrue(nsWindow.makeFirstResponder(sink))
            try XCTUnwrap(nsWindow.undoManager).registerUndo(withTarget: sink) { $0.undos += 1 }
        }
        let heading = middle(of: sidebar.spaceHeading)
        let changes: [(String, () throws -> Void)] = [
            ("a rename", { try self.typeName("Renamed", for: a.nodeID).doCommand(by: #selector(NSResponder.insertNewline(_:))) }),
            ("a drop in the list", {
                let drag = try self.dragPasteboard(for: [a.nodeID])
                XCTAssertTrue(self.acceptDrop(drag, item: self.sidebar.item(.section(.temporary)), index: 0))
            }),
            ("a keep", {
                self.window.select(node: a.nodeID)
                try self.performMenu("Tabs", "Keep Tab")
            }),
            ("an unkeep", {
                self.window.select(node: a.nodeID)
                try self.performMenu("Tabs", "Keep Tab")
            }),
            ("a link dropped in the list", {
                XCTAssertTrue(self.window.openDroppedURL(self.server.url("/page/link"), at: Location(.temporary(self.window.spaceID), index: 0)))
            }),
            ("a tab dropped on the page", {
                self.window.select(node: c.nodeID)
                XCTAssertEqual(self.window.pageArea.makeDrop?([.page(a.nodeID)], 1), true)
            }),
        ]
        window.close(b)
        for (index, (change, make)) in changes.enumerated() {
            // Changed from the keyboard, with no press in the sidebar.
            XCTAssertTrue(nsWindow.makeFirstResponder(sink))
            startHandling(try hardwareKey(aKey, []))
            nsWindow.sendEvent(try hardwareKey(aKey, []))
            try make()
            let before = browser.state.nodes.mapValues(\.container)

            try giveThePageTheKeyboard()
            XCTAssertFalse(try editUndo().isEnabled, "Edit › Undo is dim in the page after \(change)")
            _ = try pressCommandZ()
            _ = window.passMouseDown(try mouse(.leftMouseDown, at: heading))
            _ = try pressCommandZ()
            XCTAssertEqual(sink.undos, 0, "⌘Z after \(change) undoes no typing in the page either")
            XCTAssertTrue(nsWindow.makeFirstResponder(sidebar.outlineView))
            let undo = try editUndo()
            XCTAssertFalse(undo.isEnabled, "Edit › Undo is dim after \(change)")
            XCTAssertEqual(undo.title, "Undo", "Edit › Undo names nothing to undo after \(change)")
            XCTAssertEqual(try pressCommandZ(), [], "⌘Z in the list after \(change)")
            if index == 0 { try await saveScreenshot("undo-after-rename") }
            XCTAssertEqual(browser.state.nodes.mapValues(\.container), before, "⌘Z after \(change) brings nothing back")

            // Reopen Closed Tab still does, and the next close gives ⌘Z its tab again.
            window.reopenClosedTab(nil)
            XCTAssertEqual(window.selectedNodeID, b.nodeID, "⇧⌘T after \(change)")
            window.close(try XCTUnwrap(browser.liveTabs[b.nodeID]))
            XCTAssertTrue(nsWindow.makeFirstResponder(sidebar.outlineView))
            XCTAssertTrue(try editUndo().isEnabled)
            XCTAssertEqual(try pressCommandZ(), ["Undo Close Tab"], "⌘Z after \(change) and a close")
            XCTAssertEqual(window.selectedNodeID, b.nodeID, "⌘Z after \(change) and a close brings the closed tab back")
            window.close(try XCTUnwrap(browser.liveTabs[b.nodeID]))
        }

        // A click in the page that ends a rename gives ⌘Z to the page.
        let link = try XCTUnwrap(temporaryNodes.first { $0.url == server.url("/page/link") }).id
        _ = try typeName("Renamed by a click", for: link)
        let press = try mouse(.leftMouseDown, at: middle(of: window.content.view))
        startHandling(press)
        _ = window.passMouseDown(press)
        try giveThePageTheKeyboard()
        XCTAssertEqual(browser.state.nodes[link]?.customTitle, "Renamed by a click")
        XCTAssertTrue(try editUndo().isEnabled, "Edit › Undo is the page's after a click there")
        _ = try pressCommandZ()
        XCTAssertEqual(sink.undos, 1, "and ⌘Z goes on to the page")
    }

    /// Intent (Dec 29): "Command Z doesn't do anything in the sidebar." A rename left unchanged, as a double click on a
    /// row and a click away leave it, changes nothing, so ⌘Z still brings back the tab closed before it, and the row
    /// keeps following its page's title.
    func testCommandZStillBringsBackTheClosedTabAfterARenameLeftUnchanged() async throws {
        let (a, b, _) = try await openThreeTabs()
        try clickTheX(of: b)
        sidebar.beginRename(a.nodeID)
        try clickTheListsEmptyPart()
        XCTAssertNil(browser.state.nodes[a.nodeID]?.customTitle, "an unchanged rename pins no title")
        XCTAssertEqual(try pressCommandZ(), ["Undo Close Tab"])
        XCTAssertEqual(window.selectedNodeID, b.nodeID, "⌘Z brings the closed tab back")
    }

    /// Intent (Dec 29): "Command Z doesn't do anything in the sidebar." A row dropped back where it was, as a click
    /// that moves a little can drop it, changes nothing, so ⌘Z still brings back the tab closed before it.
    func testCommandZStillBringsBackTheClosedTabAfterADropBackInPlace() async throws {
        let (_, b, c) = try await openThreeTabs()
        try clickTheX(of: b)
        let order = temporaryTitles
        let index = try XCTUnwrap(temporaryNodes.firstIndex { $0.id == c.nodeID })
        XCTAssertTrue(acceptDrop(try dragPasteboard(for: [c.nodeID]), item: sidebar.item(.section(.temporary)), index: index))
        XCTAssertEqual(temporaryTitles, order, "the drop put the tab back where it was")
        try clickTheListsEmptyPart()
        XCTAssertEqual(try pressCommandZ(), ["Undo Close Tab"])
        XCTAssertEqual(window.selectedNodeID, b.nodeID, "⌘Z brings the closed tab back")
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

        // Each place takes the keyboard right after a press on the sidebar, which ⌘Z would otherwise answer.
        let heading = middle(of: sidebar.spaceHeading)
        func pressSidebar() throws { _ = window.passMouseDown(try mouse(.leftMouseDown, at: heading)) }

        // The address field, which sits in the sidebar.
        try pressSidebar()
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
        try pressSidebar()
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
        try pressSidebar()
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

        // A field of the page, typed in with no click first. In a hidden window WebKit tells the page of a key but,
        // once other text has had the keyboard, may not insert its letter, so the page inserts it. WebKit shows ⌘Z to
        // the page first and sends it on to the menu after.
        try await js("""
            document.body.insertAdjacentHTML('afterbegin', '<input id="field">');
            const field = document.getElementById('field');
            field.addEventListener('keydown', (event) => {
              if (event.key !== 'a') return;
              event.preventDefault();
              document.execCommand('insertText', false, event.key);
            });
            field.focus();
            """, in: c)
        XCTAssertTrue(nsWindow.makeFirstResponder(try XCTUnwrap(c.webView)))
        try pressSidebar()
        nsWindow.sendEvent(try hardwareKey(aKey, []))
        try await waitAsync("the page takes the key") {
            (try? await self.js("return document.getElementById('field').value", in: c)) as? String == "a"
        }
        _ = try pressCommandZ()
        try await waitAsync("⌘Z in the page takes back what was typed there") {
            (try? await self.js("return document.getElementById('field').value", in: c)) as? String == ""
        }
        assertPageBStaysClosed("a page")
    }
}
