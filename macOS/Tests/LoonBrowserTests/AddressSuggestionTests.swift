// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The address field's suggestions driven hidden with key presses through the window and its field
/// editor, and clicks through the window: which pages are offered, that typing and choosing fetch
/// nothing, that a chosen open page is the same page without a reload, and that Return, Escape, Tab
/// and the reserved shortcuts keep their meaning.
@MainActor
final class AddressSuggestionTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var field: AddressField { window.sidebar.addressField }
    var suggestions: AddressSuggestionsController { window.sidebar.suggestions }

    struct Library {
        var home: SpaceID
        var work: SpaceID
        var other: ProfileID
        var otherSpace: SpaceID
        var alpha: NodeID
        var research: NodeID
        var form: NodeID
        var favorite: NodeID
        var appWindow: NodeID
        var workPage: NodeID
        var foreign: NodeID
    }

    /// Home: a temporary tab, a kept tab in the Research folder, a favorite, a window web app.
    /// Work: a temporary tab. A second profile holds a tab that must never be suggested here.
    func makeLibrary() throws -> Library {
        let home = window.spaceID
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let research = NodeID(), form = NodeID(), alpha = NodeID(), favorite = NodeID()
        let app = NodeID(), workPage = NodeID(), foreign = NodeID()
        let other = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([
            .openTab(id: alpha, url: server.url("/page/alpha"), title: "Page alpha", at: Location(.temporary(home), index: 0)),
            .createFolder(id: research, title: "Research pages", at: Location(.kept(window.profileID))),
            .openTab(id: form, url: server.url("/form"), title: "Form", at: Location(.kept(window.profileID), parent: research)),
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
            .addWebApp(id: app, url: server.url("/app?\(server.port)"), title: "Fixture App", displayMode: .window,
                       at: Location(.kept(window.profileID))),
            .openTab(id: workPage, url: server.url("/page/work"), title: "Page work", at: Location(.temporary(work))),
            .createProfile(id: other, name: "Other", firstSpaceID: otherSpace, firstSpaceName: "Elsewhere"),
            .openTab(id: foreign, url: server.url("/page/alpha-other"), title: "Page alpha other",
                     at: Location(.temporary(otherSpace))),
        ])
        profileIDs.insert(other.rawValue)
        return Library(home: home, work: work, other: other, otherSpace: otherSpace, alpha: alpha, research: research,
                       form: form, favorite: favorite, appWindow: app, workPage: workPage, foreign: foreign)
    }

    // MARK: Input

    /// The menu bar with its items acting on `controller`, the way the key window's responder chain
    /// would aim them (hidden test windows are never key).
    func menu(for controller: BrowserWindowController) -> NSMenu {
        let menu = MainMenu.make()
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu); continue }
                if let action = item.action, controller.responds(to: action) { item.target = controller }
            }
        }
        aim(menu)
        return menu
    }

    /// A key press the way AppKit delivers one: Command and Control presses are offered as key
    /// equivalents first (the window's, then the menu bar's), everything else goes through the
    /// application's queue to the window and on to the first responder.
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
               in target: BrowserWindowController? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap((target ?? window).window, file: file, line: line)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false,
                                                   keyCode: keyCode), file: file, line: line)
        if !modifiers.intersection([.command, .control]).isEmpty {
            if nsWindow.performKeyEquivalent(with: event) || menu(for: target ?? window).performKeyEquivalent(with: event) { return }
        }
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true),
                                   file: file, line: line)
        XCTAssertTrue(queued.type == .keyDown && queued.keyCode == event.keyCode && queued.characters == event.characters,
                      "the key press is the event taken from the queue", file: file, line: line)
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

    func type(_ text: String, in target: BrowserWindowController? = nil) throws {
        for character in text { try press(String(character), keyCode: 0, in: target) }
    }

    func arrow(down: Bool, in target: BrowserWindowController? = nil) throws {
        let key = down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey
        try press(String(Character(UnicodeScalar(key)!)), keyCode: down ? 125 : 126, in: target)
    }

    func returnKey() throws { try press("\r", keyCode: 36) }
    func escapeKey() throws { try press("\u{1b}", keyCode: 53) }
    func tabKey() throws { try press("\t", keyCode: 48) }
    func backspace() throws { try press("\u{7f}", keyCode: 51) }

    /// ⌘L through the menu, as the shortcut runs it.
    func focusAddress(in target: BrowserWindowController? = nil) throws {
        try performMenu("File", "Open Location…", in: target)
        XCTAssertTrue((target ?? window).sidebar.addressField.isEditing)
    }

    /// A left click at the centre of `view`, delivered to the view the window's hit test finds there.
    /// Hidden windows are not sent mouse events, so the window's step is done here: the hit view gets
    /// the keyboard only if it accepts it, then the press.
    func click(_ view: NSView, in target: BrowserWindowController? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap((target ?? window).window, file: file, line: line)
        // A hidden window lays out late: a row just shown has no size yet, and its centre is over a favorite.
        nsWindow.layoutIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let content = try XCTUnwrap(nsWindow.contentView, file: file, line: line)
        let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point), file: file, line: line)
        // Stops here: a favorite waits in its press for a mouse-up that never comes to a hidden window.
        _ = try XCTUnwrap(hit === view ? hit : nil, "the click lands on \(view), not \(hit)", file: file, line: line)
        if hit.acceptsFirstResponder { nsWindow.makeFirstResponder(hit) }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1), file: file, line: line)
        hit.mouseDown(with: event)
    }

    func assertFocus(on view: NSView, in target: BrowserWindowController? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        let responder = (target ?? window).window?.firstResponder
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        let focused = (owner ?? (responder as? NSView)).map { $0 === view || $0.isDescendant(of: view) } ?? false
        XCTAssertTrue(focused, "keyboard focus is in \(view), not \(String(describing: responder))", file: file, line: line)
    }

    var shownTitles: [String] { window.sidebar.suggestions.view.shownRows.map(\.titleLabel.stringValue) }

    // MARK: What is offered

    func testOnlyThisProfilesWebPagesMatchInTheCommandBarsOrder() throws {
        let library = try makeLibrary()
        let profile = window.profileID
        func titles(_ query: String) -> [String] {
            CommandBarSearch.addressSuggestions(in: state, profile: profile, currentSpace: library.home, query: query).map(\.title)
        }
        XCTAssertEqual(titles("page"), ["Page fav", "Page alpha", "Page work"],
                       "favorites, then this space, then other spaces; never the other profile's page")
        XCTAssertEqual(titles("alpha"), ["Page alpha"], "the other profile's “Page alpha other” is not offered")
        XCTAssertEqual(titles("research"), [], "folders are not offered, and a folder's name does not match its pages")
        XCTAssertEqual(titles("fixture"), ["Fixture App"])
        XCTAssertEqual(titles("127.0.0.1 form"), ["Form"], "words match the address without its scheme")
        XCTAssertEqual(titles("http://127.0.0.1:\(server.port)/form"), ["Form"], "a typed scheme is ignored")
        XCTAssertEqual(titles("   "), [], "blanks offer nothing")
        XCTAssertEqual(titles(""), [])
        let other = CommandBarSearch.addressSuggestions(in: state, profile: library.other, currentSpace: library.otherSpace,
                                                        query: "alpha")
        XCTAssertEqual(other.map(\.title), ["Page alpha other"], "each profile sees only its own pages")

        // Blank tabs, folders and pages without a web address are skipped; the list is short.
        var commands: [Command] = []
        for index in 0..<8 {
            commands.append(.openTab(id: NodeID(), url: server.url("/page/many\(index)"), title: "Many \(index)",
                                     at: Location(.temporary(library.home), index: 0)))
        }
        commands.append(.createFolder(id: NodeID(), title: "Many folder", at: Location(.kept(window.profileID))))
        try browser.tryPerform(commands)
        let many = titles("many")
        XCTAssertEqual(many.count, CommandBarSearch.addressSuggestionLimit)
        XCTAssertFalse(many.contains("Many folder"))
        XCTAssertEqual(titles("New Tab"), [], "the window's blank tab is not a suggestion")
        let blank = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(blank.isBlank)
    }

    func testSanitizedAddressesOnlyAndUserInfoIsNotShown() throws {
        let library = try makeLibrary()
        let secret = NodeID()
        // An address with a user name and password is kept by the store; the list shows it without them.
        try browser.tryPerform([
            .openTab(id: secret, url: URL(string: "http://user:hunter2@127.0.0.1:\(server.port)/page/secret")!,
                     title: "Secret page", at: Location(.kept(window.profileID))),
        ])
        let entries = CommandBarSearch.addressSuggestions(in: state, profile: window.profileID, currentSpace: library.home,
                                                          query: "secret")
        XCTAssertEqual(entries.map(\.title), ["Secret page"])
        try focusAddress()
        try type("secret")
        let row = try XCTUnwrap(suggestions.view.shownRows.first)
        XCTAssertFalse(row.detailLabel.stringValue.contains("hunter2"), row.detailLabel.stringValue)
        XCTAssertFalse((row.accessibilityLabel() ?? "").contains("hunter2"))
        XCTAssertFalse((row.toolTip ?? "").contains("hunter2"))
        XCTAssertEqual(CommandBarSearch.addressSuggestions(in: state, profile: window.profileID, currentSpace: library.home,
                                                           query: "hunter2").count, 0, "a password never matches")
    }

    // MARK: Keyboard

    func testTypingListsMatchesAndNothingIsFetchedUntilOneIsChosen() async throws {
        let library = try makeLibrary()
        let requests = server.requests.count
        let liveBefore = Set(browser.liveTabs.keys)

        try focusAddress()
        XCTAssertFalse(suggestions.isShown, "⌘L alone, with the address selected, shows no list")
        try type("pa")
        XCTAssertTrue(suggestions.isShown)
        XCTAssertEqual(shownTitles, ["Page fav", "Page alpha", "Page work"])
        XCTAssertNil(suggestions.highlightedIndex, "nothing is chosen until the person chooses")
        try arrow(down: true)
        XCTAssertEqual(suggestions.highlightedIndex, 0)
        try arrow(down: true)
        try arrow(down: true)
        try arrow(down: true)
        XCTAssertEqual(suggestions.highlightedIndex, 2, "Down stops at the last row")
        XCTAssertEqual(field.stringValue, "pa", "choosing a row never changes the typed text")
        try arrow(down: false)
        try arrow(down: false)
        XCTAssertEqual(suggestions.highlightedIndex, 0)
        try arrow(down: false)
        XCTAssertNil(suggestions.highlightedIndex, "Up from the first row goes back to no choice")
        try type("ge w")
        XCTAssertEqual(shownTitles, ["Page work"])
        try backspace()
        try backspace()
        XCTAssertEqual(field.stringValue, "page")
        XCTAssertEqual(shownTitles.count, 3, "deleting widens the list again")
        try type("zzz")
        XCTAssertFalse(suggestions.isShown, "no match, no list")
        assertFocus(on: field.textField)

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, requests, "typing and choosing made no request")
        XCTAssertEqual(Set(browser.liveTabs.keys), liveBefore, "no page was created or loaded")
        XCTAssertNil(browser.liveTabs[library.workPage])
    }

    /// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: the
    /// launcher and the address field search one reading of the library, made at the first typed letter, made again
    /// only once the library changed, and let go when both have closed.
    func testTypedLettersSearchOneReadingOfTheLibrary() throws {
        let library = try makeLibrary()
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        let read = window.searchListsRead
        bar.setQuery("p")
        XCTAssertEqual(window.searchListsRead, read + 1, "the first letter reads the library once")
        bar.setQuery("pa")
        bar.setQuery("pag")
        XCTAssertEqual(window.searchListsRead, read + 1, "a later letter reads the library zero times")

        // ⌘L beside the open launcher.
        try focusAddress()
        try type("pa")
        XCTAssertEqual(shownTitles, ["Page fav", "Page alpha", "Page work"])
        XCTAssertEqual(window.searchListsRead, read + 1, "the address field searches the launcher's reading")

        browser.perform([.openTab(url: server.url("/page/late"), title: "Page late", at: Location(.temporary(library.home)))],
                        in: window)
        XCTAssertEqual(Set(shownTitles), ["Page fav", "Page alpha", "Page work", "Page late"], "the list follows the library")
        XCTAssertEqual(window.searchListsRead, read + 2, "a changed library is read once for the two of them")

        bar.close(restoringFocus: false)
        XCTAssertTrue(window.holdsSearchList, "the address field still searches it")
        try escapeKey()
        XCTAssertFalse(suggestions.isShown)
        XCTAssertFalse(window.holdsSearchList, "with both closed, the reading is let go")
    }

    func testReturnWithoutAChoiceOpensWhatIsTyped() async throws {
        _ = try makeLibrary()
        let tab = try XCTUnwrap(window.selectedTab)
        try focusAddress()
        try type("alpha")
        XCTAssertEqual(shownTitles, ["Page alpha"])
        try returnKey()
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(tab.url?.query(), "q=alpha", "the typed text is searched as before, not the suggestion opened")
        XCTAssertEqual(server.count("/page/alpha"), 0)
        XCTAssertFalse(suggestions.isShown)
        XCTAssertFalse(field.isEditing)

        // A typed address with a matching page is opened as typed too.
        try focusAddress()
        try type("127.0.0.1:\(server.port)/page/fav")
        XCTAssertEqual(shownTitles, ["Page fav"])
        try returnKey()
        try await waitForLoad(tab, title: "Page fav")
        XCTAssertTrue(window.selectedTab === tab, "the shown tab navigated; the favorite was not opened")
        XCTAssertNil(browser.liveTabs[try XCTUnwrap(state.children(of: .favorites(window.profileID)).first?.id)])
    }

    func testChoosingAnOpenPageShowsTheSamePageWithoutAReload() async throws {
        let library = try makeLibrary()
        window.select(node: library.form)
        let formTab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(formTab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: formTab)
        let rawToken = try await js("return window.__token", in: formTab)
        let token = try XCTUnwrap(rawToken as? String)
        let webView = try XCTUnwrap(formTab.webView)
        let other = try await openTab("/page/other", title: "Page other")
        XCTAssertTrue(window.selectedTab === other)
        let requests = server.requests.count

        try focusAddress()
        try type("form")
        XCTAssertEqual(shownTitles, ["Form"])
        try arrow(down: true)
        try escapeKey()
        XCTAssertFalse(suggestions.isShown, "the first Escape hides the list")
        XCTAssertTrue(field.isEditing, "and keeps editing")
        XCTAssertEqual(field.stringValue, "form", "with the typed text")
        try arrow(down: true)
        XCTAssertTrue(suggestions.isShown, "Down shows the list again")
        XCTAssertEqual(suggestions.highlightedIndex, 0)
        try returnKey()

        XCTAssertTrue(window.selectedTab === formTab)
        XCTAssertTrue(browser.liveTabs[library.form] === formTab, "the same live tab")
        XCTAssertTrue(formTab.webView === webView, "the same web view")
        XCTAssertEqual(formTab.committedNavigationCount, 1)
        XCTAssertEqual(server.count("/form"), 1, "no second request")
        XCTAssertEqual(server.requests.count, requests, "choosing made no request")
        let value = try await js("return document.getElementById('field').value", in: formTab) as? String
        XCTAssertEqual(value, "still here", "typed input survived")
        let now = try await js("return window.__token", in: formTab) as? String
        XCTAssertEqual(now, token, "same JS heap")
        XCTAssertFalse(field.isEditing)
        XCTAssertFalse(suggestions.isShown)
        XCTAssertEqual(field.stringValue, formTab.addressDisplay.text, "the field shows the chosen page")
        assertFocus(on: webView)
        XCTAssertEqual(window.sidebar.row(of: library.form), window.sidebar.outlineView.selectedRow)

        // Choosing the page already shown only ends editing.
        try focusAddress()
        try type("form")
        try arrow(down: true)
        try returnKey()
        XCTAssertTrue(window.selectedTab === formTab)
        XCTAssertEqual(formTab.committedNavigationCount, 1)
        XCTAssertEqual(server.count("/form"), 1)
        assertFocus(on: webView)
    }

    func testEscapeTwiceRestoresTheAddressAndTabLeavesTheListBehind() async throws {
        _ = try makeLibrary()
        let tab = try await openTab("/page/shown", title: "Page shown")
        let webView = try XCTUnwrap(tab.webView)
        try focusAddress()
        try type("page")
        XCTAssertTrue(suggestions.isShown)
        try escapeKey()
        XCTAssertEqual(field.stringValue, "page")
        try escapeKey()
        XCTAssertFalse(field.isEditing, "the second Escape ends editing as before")
        XCTAssertEqual(field.stringValue, tab.addressDisplay.text, "and restores the address")
        assertFocus(on: webView)

        try focusAddress()
        try type("page")
        XCTAssertTrue(suggestions.isShown)
        try tabKey()
        XCTAssertFalse(suggestions.isShown, "Tab hides the list and does what it did before")
        XCTAssertEqual(tab.committedNavigationCount, 1, "nothing was opened")
        XCTAssertEqual(server.count("/page/search"), 0)
    }

    func testPasteAndInputMethodComposition() throws {
        _ = try makeLibrary()
        try focusAddress()
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        // A test-owned pasteboard, never the general one.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("work", forType: .string)
        XCTAssertTrue(editor.readSelection(from: pasteboard))
        editor.didChangeText()
        XCTAssertEqual(field.stringValue, "work")
        XCTAssertEqual(shownTitles, ["Page work"], "pasted text is matched like typed text")

        // While an input method composes, arrows and Return belong to it.
        editor.setMarkedText("ぺ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(suggestions.handle(#selector(NSResponder.moveDown(_:)), in: editor))
        XCTAssertFalse(suggestions.handle(#selector(NSResponder.insertNewline(_:)), in: editor))
        XCTAssertNil(suggestions.highlightedIndex)
        editor.unmarkText()
    }

    // MARK: Clicking

    func testClickReopensAPageInAnotherSpaceAndKeepsEditingUntilThen() async throws {
        let library = try makeLibrary()
        try focusAddress()
        try type("work")
        let row = try XCTUnwrap(suggestions.view.shownRows.first)
        XCTAssertEqual(row.titleLabel.stringValue, "Page work")
        XCTAssertEqual(row.detailLabel.stringValue, "Tab · 127.0.0.1:\(server.port)/page/work")
        XCTAssertFalse(row.acceptsFirstResponder, "a row never takes the keyboard from the field")
        try click(row)
        XCTAssertEqual(window.spaceID, library.work, "the page's space is shown")
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.nodeID, library.workPage)
        try await waitForLoad(tab, title: "Page work")
        XCTAssertEqual(server.count("/page/work"), 1, "the page reopened once")
        XCTAssertFalse(suggestions.isShown)
        XCTAssertFalse(field.isEditing)
    }

    func testAWindowAppOpensInItsWindow() throws {
        let library = try makeLibrary()
        try focusAddress()
        try type("fixture")
        try arrow(down: true)
        try returnKey()
        XCTAssertNotNil(browser.appWindows[library.appWindow], "the app opened in its own window")
        XCTAssertNotEqual(window.selectedNodeID, library.appWindow)
        XCTAssertFalse(field.isEditing)
    }

    // MARK: Stale pages

    func testAPageThatGoesAwayLeavesTheListAndCannotBeOpened() async throws {
        let library = try makeLibrary()
        try focusAddress()
        try type("alpha")
        XCTAssertEqual(shownTitles, ["Page alpha"])
        try arrow(down: true)
        // Closed elsewhere while the list is shown: the list follows the store.
        browser.perform([.deleteNode(library.alpha)], in: nil)
        XCTAssertFalse(suggestions.isShown)
        XCTAssertTrue(field.isEditing)
        XCTAssertEqual(field.stringValue, "alpha", "the typed text stays")

        // A choice made before the store changed is checked again and refused.
        let requests = server.requests.count
        try backspace()
        try type("a")
        suggestions.activate(library.alpha)
        XCTAssertEqual(window.sidebar.noticeView.text, "That item is no longer available.")
        XCTAssertTrue(field.isEditing, "editing goes on")
        XCTAssertEqual(field.stringValue, "alpha")
        // A page of another profile is refused the same way.
        suggestions.activate(library.foreign)
        XCTAssertTrue(field.isEditing)
        XCTAssertNil(browser.liveTabs[library.foreign])
        XCTAssertEqual(server.requests.count, requests)

        // A title change while the list is shown is picked up.
        try browser.tryPerform([.setCustomTitle(library.favorite, "Alpha favorite")])
        XCTAssertEqual(shownTitles, ["Alpha favorite"])
    }

    // MARK: Focus and shortcuts

    func testReservedShortcutsStillWorkWhileTheListIsShown() async throws {
        _ = try makeLibrary()
        try focusAddress()
        try type("page")
        XCTAssertTrue(suggestions.isShown)
        let before = window.selectedNodeID
        try press("t", keyCode: 17, modifiers: [.command])
        XCTAssertEqual(window.commandBar?.isOpen, true, "⌘T opened the launcher")
        XCTAssertFalse(suggestions.isShown, "the list went with the address field's editing")
        window.commandBar?.activateSelection()
        XCTAssertNotEqual(window.selectedNodeID, before, "Return with nothing typed opened a tab")
        XCTAssertEqual(window.selectedTab?.isBlank, true)
        XCTAssertFalse(suggestions.isShown, "the list went with the old tab's editing")
        assertFocus(on: field.textField)
        XCTAssertEqual(field.stringValue, "")

        try type("page")
        XCTAssertTrue(suggestions.isShown)
        try press("a", keyCode: 0, modifiers: [.command, .shift])
        XCTAssertEqual(window.commandBar?.isOpen, true, "⇧⌘A opened the command bar")
        XCTAssertFalse(suggestions.isShown)
        try escapeKey()
        XCTAssertEqual(window.commandBar?.isOpen, false)

        // ⌘L while typing starts editing over, as it did before: the field shows the page's address,
        // all selected, and the list goes until something is typed.
        let tab = try await openTab("/page/shown", title: "Page shown")
        try focusAddress()
        try type("pa")
        XCTAssertTrue(suggestions.isShown)
        try press("l", keyCode: 37, modifiers: [.command])
        assertFocus(on: field.textField)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        XCTAssertEqual(field.stringValue, tab.addressDisplay.text)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: (field.stringValue as NSString).length),
                       "⌘L selects all of the field")
        XCTAssertFalse(suggestions.isShown)
        editor.selectAll(nil)
        XCTAssertFalse(suggestions.isShown, "selecting is not editing")
        try type("p")
        XCTAssertTrue(suggestions.isShown, "typing over the selection lists again")
        XCTAssertEqual(field.stringValue, "p")
    }

    func testChoosingNeverTouchesAnotherWindowOrProfile() async throws {
        let library = try makeLibrary()
        let second = browser.openWindow()
        second.show(space: library.otherSpace)
        let foreignTab = try await openTab("/page/alpha-elsewhere", title: "Page alpha-elsewhere", in: second)
        try focusAddress(in: second)
        try type("alpha", in: second)
        XCTAssertEqual(second.sidebar.suggestions.titles, ["Page alpha-elsewhere", "Page alpha other"],
                       "the other window lists its own profile's pages")

        try focusAddress()
        try type("alpha")
        XCTAssertEqual(shownTitles, ["Page alpha"])
        try arrow(down: true)
        try returnKey()
        let alpha = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(alpha, title: "Page alpha")
        assertFocus(on: second.sidebar.addressField.textField, in: second)
        XCTAssertEqual(second.sidebar.addressField.stringValue, "alpha", "the other window's draft is untouched")
        XCTAssertTrue(second.selectedTab === foreignTab)
        XCTAssertEqual(foreignTab.committedNavigationCount, 1)
    }

    func testChoosingAPageWaitingOnADialogDoesNotAnswerIt() async throws {
        _ = try makeLibrary()
        let dialogTab = try await openTab("/page/dialogs", title: "Page dialogs")
        let webView = try XCTUnwrap(dialogTab.webView)
        _ = try await openTab("/page/other", title: "Page other")
        // The page stays blocked on its dialog, so the script is not awaited.
        Task { _ = try? await webView.callAsyncJavaScript("window.__c = confirm('Leave?')", contentWorld: .page) }
        try await wait("confirm") { !dialogTab.prompts.isEmpty }

        try focusAddress()
        try type("dialogs")
        XCTAssertEqual(shownTitles, ["Page dialogs"])
        try arrow(down: true)
        try returnKey()
        XCTAssertTrue(window.selectedTab === dialogTab)
        XCTAssertFalse(field.isEditing, "the field does not keep the keyboard over a waiting page")
        XCTAssertFalse(window.content.promptBar.isHidden, "the dialog is shown")
        XCTAssertEqual(dialogTab.prompts.count, 1, "the Return that chose the page did not answer the dialog")
        XCTAssertFalse(try XCTUnwrap(dialogTab.prompts.first).isResolved)
        window.content.promptBar.secondaryButton.performClick(nil)
        try await wait("answered") { dialogTab.prompts.isEmpty }
    }

    // MARK: Layout

    func testListFitsCompactAndWideSidebars() async throws {
        _ = try makeLibrary()
        let long = NodeID()
        try browser.tryPerform([
            .openTab(id: long, url: server.url("/page/a-very-long-address-that-will-not-fit-in-a-narrow-sidebar-at-all"),
                     title: "A page with a title much longer than any narrow sidebar can show",
                     at: Location(.kept(window.profileID))),
        ])
        for (name, compact, width) in [("compact-200", true, 200.0), ("compact-160", true, 160.0), ("normal", false, 300.0)] {
            browser.perform([.setCompactSidebar(compact), .setSidebarWidth(width)], in: window)
            try focusAddress()
            try type("page")
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let list = suggestions.view
            let sidebar = window.sidebar.view
            XCTAssertTrue(suggestions.isShown)
            let fieldFrame = field.convert(field.bounds, to: sidebar)
            let listFrame = list.convert(list.bounds, to: sidebar)
            XCTAssertFalse(listFrame.intersects(fieldFrame.insetBy(dx: 0, dy: 0.5)), "\(name): the list is under the field")
            XCTAssertTrue(sidebar.bounds.contains(listFrame), "\(name): the list is inside the sidebar")
            let rows = list.shownRows
            XCTAssertEqual(rows.count, 4)
            for row in rows {
                let frame = row.convert(row.bounds, to: sidebar)
                XCTAssertTrue(listFrame.contains(frame), "\(name): rows sit in the list")
                XCTAssertGreaterThan(row.titleLabel.frame.width, 60, "\(name): titles have room")
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.bounds.maxX, "\(name): titles are clipped by the row")
                XCTAssertFalse(row.titleLabel.stringValue.isEmpty)
                XCTAssertFalse(row.detailLabel.stringValue.isEmpty)
            }
            let outline = try XCTUnwrap(window.sidebar.outlineView.enclosingScrollView)
            XCTAssertGreaterThanOrEqual(listFrame.minY, outline.convert(outline.bounds, to: sidebar).maxY - 0.5,
                                        "\(name): the tabs move down instead of being covered")
            try arrow(down: true)
            try arrow(down: true)
            try await saveScreenshot("address-suggestions-\(name)", appearance: .aqua)
            try await saveScreenshot("address-suggestions-\(name)-dark", appearance: .darkAqua)
            try escapeKey()
            try escapeKey()
        }
    }

    /// Intent: "really nitpick". The list has the corner and fill of the field above it, its titles start where the
    /// titles of the rows below do, and its chosen row looks like the launcher's.
    func testListMatchesTheFieldTheRowsBelowAndTheLaunchersChosenRow() async throws {
        let library = try makeLibrary()
        let content = try XCTUnwrap(window.window?.contentView)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: name)
            try focusAddress()
            try type("page")
            try arrow(down: true)
            content.superview?.layoutSubtreeIfNeeded()
            // Drawing is what fills the layers of a hidden window.
            _ = try await WindowSnapshot.png(of: window)

            let list = suggestions.view
            let card = try XCTUnwrap(list.subviews.first?.layer)
            XCTAssertEqual(card.cornerRadius, field.layer?.cornerRadius, "\(name.rawValue): the field's corner")
            XCTAssertEqual(card.backgroundColor, field.layer?.backgroundColor, "\(name.rawValue): the field's fill")

            let chosen = try XCTUnwrap(list.shownRows.first), other = try XCTUnwrap(list.shownRows.last)
            let tab = try XCTUnwrap(cell(of: library.alpha))
            func left(_ label: NSView) -> CGFloat { label.convert(label.bounds, to: nil).minX }
            XCTAssertEqual(left(other.titleLabel), left(tab.titleLabel), accuracy: 0.5, "\(name.rawValue): titles share an edge")

            let fill = try XCTUnwrap(chosen.layer?.backgroundColor)
            XCTAssertEqual(chosen.titleLabel.textColor, .white)
            XCTAssertEqual(chosen.detailLabel.textColor, .white)
            XCTAssertEqual(other.titleLabel.textColor, .labelColor)
            XCTAssertEqual(other.detailLabel.textColor, window.sidebar.chrome.fieldHint)
            try arrow(down: false)
            XCTAssertEqual(chosen.detailLabel.textColor, window.sidebar.chrome.fieldHint, "a row no longer chosen is quiet again")
            try escapeKey()
            try escapeKey()

            window.showCommandBar(nil)
            let bar = try XCTUnwrap(window.commandBar)
            bar.setQuery("page")
            content.superview?.layoutSubtreeIfNeeded()
            let table = bar.overlay.table
            let launcherRow = try XCTUnwrap(table.rowView(atRow: table.selectedRow, makeIfNecessary: true) as? CommandBarRowView)
            XCTAssertEqual(NSColor(cgColor: fill)?.usingColorSpace(.sRGB)?.description,
                           launcherRow.accent.usingColorSpace(.sRGB)?.description, "\(name.rawValue): the launcher's fill")
            bar.close(restoringFocus: false)
        }
    }
}
