// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The command bar driven hidden through the real menu item, real key events and the real
/// results list: search scoping, keyboard selection, activation without reloads, stale entries,
/// space and folder reveal, web apps and focus.
@MainActor
final class CommandBarTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var bar: CommandBarController { window.commandBar! }
    var titles: [String] { bar.results.map(\.title) }
    /// The list as it reads top to bottom: each heading marked, then its rows.
    var listed: [String] { bar.summary()["lines"] as? [String] ?? [] }
    /// The commands the launcher offers this window now, as it lists them.
    var commandTitles: [String] { window.launcherCommands.map(\.title) }

    // MARK: Fixtures

    struct Library {
        var home: SpaceID
        var work: SpaceID
        var other: ProfileID
        var otherSpace: SpaceID
        var alpha: NodeID
        var papers: NodeID
        var research: NodeID
        var favorite: NodeID
        var appWindow: NodeID
        var workPage: NodeID
        var foreign: NodeID
    }

    /// Home: a temporary tab, a kept tab in Research > Papers, a favorite, a window web app.
    /// Work: a kept tab and a temporary one. A second profile holds a tab that must never show up.
    func makeLibrary() throws -> Library {
        let home = window.spaceID
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let research = NodeID(), papers = NodeID(), kept = NodeID(), alpha = NodeID(), favorite = NodeID()
        let app = NodeID(), workPage = NodeID(), workTemp = NodeID(), foreign = NodeID()
        let other = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([
            .openTab(id: alpha, url: server.url("/page/alpha"), title: "Page alpha", at: Location(.temporary(home), index: 0)),
            .createFolder(id: research, title: "Research", at: Location(.kept(home))),
            .createFolder(id: papers, title: "Papers", at: Location(.kept(home), parent: research)),
            .openTab(id: kept, url: server.url("/form"), title: "Form", at: Location(.kept(home), parent: papers)),
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
            .addWebApp(id: app, url: server.url("/app?\(server.port)"), title: "Fixture App", displayMode: .window,
                       at: Location(.kept(home))),
            .openTab(id: workPage, url: server.url("/page/work"), title: "Page work", at: Location(.kept(work))),
            .openTab(id: workTemp, url: server.url("/page/errand"), title: "Errand", at: Location(.temporary(work))),
            .createProfile(id: other, name: "Other", firstSpaceID: otherSpace, firstSpaceName: "Elsewhere"),
            .openTab(id: foreign, url: server.url("/page/alpha-other"), title: "Page alpha other",
                     at: Location(.temporary(otherSpace))),
        ])
        profileIDs.insert(other.rawValue)
        return Library(home: home, work: work, other: other, otherSpace: otherSpace, alpha: alpha, papers: papers,
                       research: research, favorite: favorite, appWindow: app, workPage: workPage, foreign: foreign)
    }

    func open() throws {
        try performMenu("File", "Search Tabs and Spaces…")
        XCTAssertTrue(bar.isOpen)
    }

    /// A key press delivered to the window the way AppKit delivers it to the first responder.
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
               file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false,
                                                   keyCode: keyCode), file: file, line: line)
        nsWindow.sendEvent(event)
    }

    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        for character in text { try press(String(character), keyCode: 0, file: file, line: line) }
    }

    func arrow(down: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let key = down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey
        try press(String(Character(UnicodeScalar(key)!)), keyCode: down ? 125 : 126, file: file, line: line)
    }

    func returnKey() throws { try press("\r", keyCode: 36) }
    func escapeKey() throws { try press("\u{1b}", keyCode: 53) }

    func selectedTitle() -> String? { bar.selectedEntry?.title }

    func assertFocus(on view: NSView, file: StaticString = #filePath, line: UInt = #line) {
        let responder = window.window?.firstResponder
        let owner = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        let focused = (owner ?? (responder as? NSView)).map { $0 === view || $0.isDescendant(of: view) } ?? false
        XCTAssertTrue(focused, "keyboard focus is in \(view), not \(String(describing: responder))", file: file, line: line)
    }

    // MARK: Opening

    func testAppMenuIsNamedLoon() throws {
        let app = try XCTUnwrap(MainMenu.make().items.first?.submenu)
        XCTAssertEqual(app.title, "Loon")
        XCTAssertEqual(app.items.map(\.title).filter { !$0.isEmpty },
                       ["About Loon", "Make Loon the Default Browser…", "Sidebar Settings…", "Extensions…", "Links", "Hide Loon",
                        "Hide Others", "Show All", "Quit Loon"])
    }

    func testMenuItemAndShortcutOpenTheBarAndKeepEveryOtherShortcut() throws {
        let menu = MainMenu.make()
        let file = try XCTUnwrap(menu.item(withTitle: "File")?.submenu)
        let item = try XCTUnwrap(file.item(withTitle: "Search Tabs and Spaces…"))
        XCTAssertEqual(item.keyEquivalent, "a")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(item.action, #selector(BrowserWindowController.showCommandBar(_:)))

        var seen: [String: String] = [:]
        for top in menu.items {
            for entry in top.submenu?.items ?? [] where !entry.keyEquivalent.isEmpty {
                let key = "\(entry.keyEquivalentModifierMask.rawValue)+\(entry.keyEquivalent)"
                XCTAssertNil(seen[key], "\(entry.title) shares its shortcut with \(seen[key] ?? "")")
                seen[key] = entry.title
            }
        }
        let location = try XCTUnwrap(file.item(withTitle: "Open Location…"))
        XCTAssertEqual(location.keyEquivalent, "l")
        XCTAssertEqual(location.keyEquivalentModifierMask, [.command])
        let tabs = try XCTUnwrap(menu.item(withTitle: "Tabs")?.submenu)
        XCTAssertEqual(tabs.item(withTitle: "Keep Tab")?.keyEquivalent, "d")
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Spaces")?.submenu).item(withTitle: "Next Space")?.keyEquivalentModifierMask,
                       [.command, .control])
        XCTAssertEqual(try XCTUnwrap(menu.item(withTitle: "Edit")?.submenu).item(withTitle: "Select All")?.keyEquivalentModifierMask,
                       [.command])

        // Cmd-L still reaches the address field with the bar closed.
        try performMenu("File", "Open Location…")
        assertFocus(on: window.sidebar.addressField.textField)

        try open()
        XCTAssertTrue(bar.overlay.isDescendant(of: window.splitController.splitView), "over the whole window")
        XCTAssertFalse(window.splitController.splitView.arrangedSubviews.contains(bar.overlay), "not a pane of it")
        assertFocus(on: bar.overlay.field)
        XCTAssertEqual(window.window?.isVisible, false, "hidden mode never shows a window")
        XCTAssertFalse(NSApp.isActive)
        try performMenu("File", "Search Tabs and Spaces…")
        XCTAssertFalse(bar.isOpen, "the shortcut closes the bar again")
    }

    func testAddressAndNavigationAreUnchangedByTheBar() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let address = window.sidebar.addressField.stringValue
        let nodes = state.nodes.count
        try open()
        try type("zzz")
        try escapeKey()
        XCTAssertEqual(window.sidebar.addressField.stringValue, address)
        XCTAssertEqual(state.nodes.count, nodes)
        XCTAssertTrue(window.selectedTab === tab)
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
    }

    // MARK: Search

    func testSearchListsTheCurrentProfileOnlyWithKindAndContext() throws {
        let library = try makeLibrary()
        try open()
        // The fixture's pages were all made at one moment, so Recent tabs lists them by title.
        XCTAssertEqual(listed, ["# Recent tabs", "Errand", "Form", "Page alpha", "Page work",
                                "# Spaces", "Work",
                                "# Actions", "New Space", "Open in Split View"],
                       "open and kept tabs of every space, the other space, then the actions that can act: nothing closed to reopen")
        XCTAssertEqual(bar.rows.prefix(4).map(\.detail), ["Work", "Home · kept", "Home", "Work · kept"])
        XCTAssertEqual(commandTitles, ["New Window", "New Space", "New Folder", "Clear Tabs", "Open in Split View",
                                       "File Library", "Customize Space", "Extensions", "Library", "Toggle Sidebar",
                                       "About Loon"],
                       "only commands that can act now: nothing closed to reopen, no split to close, no page to capture; "
                           + "Page alpha is a tab no window shows, so there is one to clear")
        XCTAssertNil(selectedTitle(), "with nothing typed nothing is chosen, so Return opens a blank tab")
        func entry(_ title: String) throws -> CommandBarEntry {
            bar.setQuery(title)
            return try XCTUnwrap(bar.results.first { $0.title == title }, "“\(title)” is listed when typed")
        }
        XCTAssertEqual(try entry("Home").detail, "Space · Current")
        XCTAssertEqual(try entry("Work").detail, "Space")
        XCTAssertEqual(try entry("Page fav").detail, "Favorite · every space")
        XCTAssertEqual(try entry("Papers").detail, "Folder · Home › Research")
        XCTAssertEqual(try entry("Form").detail, "Kept tab · Home › Research › Papers")
        XCTAssertEqual(try entry("Form").address, "127.0.0.1:\(server.port)/form")
        XCTAssertEqual(try entry("Fixture App").kind, .webApp)
        XCTAssertEqual(try entry("Page alpha").detail, "Tab · Home")
        XCTAssertEqual(try entry("Page work").detail, "Kept tab · Work")
        XCTAssertEqual(try entry("Extensions").detail, "", "a command's title says what it does")
        XCTAssertEqual(try entry("Extensions").address, "⌘,", "with its menu shortcut beside it")
        bar.setQuery("page alpha")
        XCTAssertEqual(titles, ["Page alpha"], "the other profile's tab of the same name is not offered")
        bar.setQuery("elsewhere")
        XCTAssertEqual(titles, [], "nor its space")
        _ = library
    }

    func testFilteringByTitleNameAndAddressIsSimpleAndPredictable() throws {
        _ = try makeLibrary()
        try open()
        try type("ALPHA")
        XCTAssertEqual(titles, ["Page alpha"], "case does not matter and the other profile's tab is not offered")
        XCTAssertEqual(selectedTitle(), "Page alpha")

        bar.setQuery("page fav")
        XCTAssertEqual(titles, ["Page fav"], "every word must match")
        bar.setQuery("PAPERS")
        XCTAssertEqual(titles, ["Papers"], "folders match by name")
        bar.setQuery("work")
        XCTAssertEqual(titles, ["Work", "Page work"], "spaces match by name, titles starting with the word first")
        XCTAssertEqual(listed, ["# Top hit", "Work", "Search the web for “work”", "# Kept and favorites", "Page work"])
        bar.setQuery("/page/er")
        XCTAssertEqual(titles, ["Errand"], "addresses match without their scheme")
        bar.setQuery("127.0.0.1")
        XCTAssertFalse(titles.contains("Home"), "spaces have no address")
        XCTAssertTrue(titles.contains("Form"))
        bar.setQuery(server.url("/page/errand").absoluteString)
        XCTAssertEqual(titles, ["Errand"], "a pasted address matches without its scheme")
        bar.setQuery("HTTP://127.0.0.1:\(server.port)/form/")
        XCTAssertEqual(titles, ["Form"], "a typed scheme and trailing slash are ignored")
        bar.setQuery("http://")
        XCTAssertEqual(titles, [], "a bare scheme has no word to search for")
        bar.setQuery("ReSeArCh")
        XCTAssertEqual(titles, ["Research"])
        bar.setQuery("ÁLPHA")
        XCTAssertEqual(titles, ["Page alpha"], "accents are ignored")
        // Titles starting with the word come before titles that merely contain it, then addresses.
        bar.setQuery("fo")
        XCTAssertEqual(titles.first, "Form")
        // Commands are found by their title and by what people call them, never by their shortcut.
        bar.setQuery("extens")
        XCTAssertEqual(titles, ["Extensions"])
        bar.setQuery("settings")
        XCTAssertEqual(titles, ["Customize Space", "Extensions"])
        bar.setQuery("⌘,")
        XCTAssertEqual(titles, [])
    }

    /// The brightness of the rendered window at a point in `view`, from an offscreen snapshot.
    func brightness(at point: NSPoint, in view: NSView, appearance: NSAppearance.Name? = nil) async throws -> CGFloat {
        let data = try await WindowSnapshot.png(of: window, appearance: appearance.flatMap(NSAppearance.init(named:)))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        let inRoot = view.convert(point, to: root)
        let scale = CGFloat(rep.pixelsWide) / root.bounds.width
        let y = root.isFlipped ? inRoot.y : root.bounds.height - inRoot.y
        let color = try XCTUnwrap(rep.colorAt(x: Int(inRoot.x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB))
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    /// The launcher sits in the middle of the page area over a light shade of everything under it, sidebar
    /// included, so the card stands apart; it keeps its focus, its keys and its place under nothing but itself.
    func testTheBarShadesTheWindowAndKeepsItsKeys() async throws {
        _ = try makeLibrary()
        let tab = try await openTab("/page/backdrop", title: "Page backdrop")
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertTrue(window.window?.makeFirstResponder(webView) == true)
        let content = window.content.view
        // Below the card, in the page; and in the sidebar's list.
        let pagePoint = NSPoint(x: content.bounds.midX, y: content.isFlipped ? content.bounds.maxY - 40 : 40)
        let sidebar = window.sidebar.view
        let sidebarPoint = NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let pageBefore = try await brightness(at: pagePoint, in: content, appearance: appearance)
            let sidebarBefore = try await brightness(at: sidebarPoint, in: sidebar, appearance: appearance)
            try open()
            try type("page")
            XCTAssertFalse(bar.overlay.card.frame.contains(bar.overlay.convert(pagePoint, from: content)), "the sample is outside the card")
            let pageAfter = try await brightness(at: pagePoint, in: content, appearance: appearance)
            let sidebarAfter = try await brightness(at: sidebarPoint, in: sidebar, appearance: appearance)
            let name = appearance == .aqua ? "light" : "dark"
            try await saveScreenshot("74-command-bar-backdrop-\(name)", appearance: appearance)
            XCTAssertLessThan(pageAfter, pageBefore - 0.04, "\(name): the page under the bar is shaded")
            XCTAssertGreaterThan(pageAfter, pageBefore * 0.6, "\(name): lightly, not a modal dim")
            XCTAssertLessThan(sidebarAfter, sidebarBefore - 0.02, "\(name): the sidebar is shaded with it")
            XCTAssertGreaterThan(sidebarAfter, sidebarBefore * 0.6, "\(name): lightly")
            let card = bar.overlay.card.convert(bar.overlay.card.bounds, to: nil)
            let whole = try XCTUnwrap(window.window?.contentView).bounds
            let pageArea = window.pageArea.view.convert(window.pageArea.view.bounds, to: nil)
            XCTAssertEqual(card.midX, pageArea.midX, accuracy: 0.5, "\(name): the card is in the middle of the page area")
            XCTAssertGreaterThan(card.minX, pageArea.minX, "\(name): clear of the sidebar")
            XCTAssertGreaterThan(card.minY, whole.midY - card.height, "\(name): in its upper part")
            assertFocus(on: bar.overlay.field)
            XCTAssertEqual(selectedTitle(), bar.rows.first?.title, "the first result stays selected")
            try arrow(down: true)
            XCTAssertEqual(selectedTitle(), bar.rows[1].title, "arrows still move the selection")
            try escapeKey()
            XCTAssertFalse(bar.isOpen)
            assertFocus(on: webView)
        }
        XCTAssertEqual(tab.committedNavigationCount, 1, "the page under the bar never reloaded")
        window.window?.appearance = nil
    }

    func testEmptyAndNoMatchStatesAreDeliberate() async throws {
        _ = try makeLibrary()
        try open()
        XCTAssertNil(bar.action, "nothing typed offers no action")
        try type("qqqq")
        XCTAssertTrue(bar.results.isEmpty)
        XCTAssertNil(bar.overlay.messageText, "the explicit action fills the list")
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb, "with no item matching, the action is the default")
        try await saveScreenshot("70-command-bar-no-match")

        try press("\u{7f}", keyCode: 51)
        XCTAssertEqual(bar.query, "qqq")
        bar.setQuery("page")
        XCTAssertNil(bar.overlay.messageText)
        XCTAssertEqual(titles.first, "Page fav")
        try await saveScreenshot("71-command-bar-filtered")
        bar.setQuery("")
        try await saveScreenshot("72-command-bar")
    }

    func testProfileSwitchRescopesTheOpenResults() throws {
        let library = try makeLibrary()
        try open()
        try type("alpha")
        XCTAssertEqual(titles, ["Page alpha"])
        window.show(space: library.otherSpace)
        XCTAssertTrue(bar.isOpen, "switching the window's space does not close the bar")
        XCTAssertEqual(titles, ["Page alpha other"], "results follow the window's profile")
        XCTAssertEqual(bar.results.first?.detail, "Tab · Elsewhere")
    }

    func testResultsFollowTheStoreWhileOpen() throws {
        let library = try makeLibrary()
        try open()
        try type("page")
        XCTAssertEqual(selectedTitle(), "Page fav")
        let added = NodeID()
        try browser.tryPerform([.openTab(id: added, url: server.url("/page/new"), title: "Page new",
                                         at: Location(.temporary(library.home), index: 0))])
        XCTAssertTrue(titles.contains("Page new"))
        XCTAssertEqual(selectedTitle(), "Page fav", "the selection stays on the same entry")
        try browser.tryPerform([.setCustomTitle(library.favorite, "Renamed fav")])
        XCTAssertEqual(selectedTitle(), "Renamed fav", "still listed for its address")
        try browser.tryPerform([.deleteNode(library.favorite, discardKeptItems: true)])
        XCTAssertFalse(titles.contains("Renamed fav"))
        XCTAssertNotNil(bar.selectedEntry, "the selection moves to a neighbour when its entry goes away")
    }

    // MARK: Keyboard

    func testArrowsMoveSelectionAndEscapeRestoresTheBrowserFocus() async throws {
        _ = try makeLibrary()
        window.sidebar.addressField.focus()
        let address = window.sidebar.addressField.textField
        assertFocus(on: address)
        try open()
        XCTAssertNil(selectedTitle(), "nothing is chosen until an arrow chooses")
        try arrow(down: true)
        XCTAssertEqual(selectedTitle(), "Errand")
        try arrow(down: true)
        XCTAssertEqual(selectedTitle(), "Form")
        try arrow(down: false)
        XCTAssertEqual(selectedTitle(), "Errand")
        try arrow(down: false)
        try arrow(down: false)
        XCTAssertEqual(selectedTitle(), "Errand", "the selection stops at the top")
        for _ in 0..<30 { try arrow(down: true) }
        XCTAssertEqual(selectedTitle(), "Open in Split View", "and at the bottom")
        XCTAssertEqual(bar.overlay.table.selectedRow, bar.overlay.table.numberOfRows - 1)
        try await saveScreenshot("73-command-bar-selection-bottom")
        try press("\t", keyCode: 48)
        assertFocus(on: bar.overlay.field)

        let spaceBefore = window.spaceID
        try escapeKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertNil(bar.overlay.superview)
        XCTAssertEqual(window.spaceID, spaceBefore, "Escape changes nothing")
        assertFocus(on: address)
    }

    /// Intent: group headings are 24 pt lines the arrow keys step over and a click cannot choose
    /// (docs/command-bar.md, "How it looks").
    func testArrowKeysStepOverGroupHeadingsAndAHeadingIsNeverChosen() throws {
        _ = try makeLibrary()
        try open()
        let table = bar.overlay.table
        XCTAssertEqual(listed, ["# Recent tabs", "Errand", "Form", "Page alpha", "Page work",
                                "# Spaces", "Work",
                                "# Actions", "New Space", "Open in Split View"])
        XCTAssertEqual(table.numberOfRows, 10, "seven rows and three headings")
        // The table's line under the selection after each ↓: lines 0, 5 and 7 are headings and never among them.
        var down: [Int] = []
        for _ in 0..<7 {
            try arrow(down: true)
            down.append(table.selectedRow)
        }
        XCTAssertEqual(down, [1, 2, 3, 4, 6, 8, 9], "one press crosses a heading")
        XCTAssertEqual(selectedTitle(), "Open in Split View")
        var up: [Int] = []
        for _ in 0..<6 {
            try arrow(down: false)
            up.append(table.selectedRow)
        }
        XCTAssertEqual(up, [8, 6, 4, 3, 2, 1])
        XCTAssertEqual(selectedTitle(), "Errand")

        XCTAssertEqual(table.rect(ofRow: 5).height, 24, "a heading's line")
        XCTAssertEqual(table.rect(ofRow: 6).height, 36, "a row's line")
        XCTAssertFalse(bar.tableView(table, shouldSelectRow: 5), "a click cannot select a heading")
        XCTAssertTrue(bar.tableView(table, shouldSelectRow: 6))
        // A press that reaches the table's action on a heading's line (with no pointer, the line the table
        // has selected) chooses and opens nothing, and the selection goes back to the chosen row.
        let space = window.spaceID
        table.selectRowIndexes(IndexSet(integer: 5), byExtendingSelection: false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(table.action), to: table.target, from: table))
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertEqual(selectedTitle(), "Errand")
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(window.spaceID, space)
    }

    /// Intent: the selected row says what Return does, and other command rows show their shortcuts
    /// (docs/command-bar.md, "How it looks").
    func testTheSelectedRowShowsItsActionAndOtherCommandsTheirShortcuts() throws {
        _ = try makeLibrary()
        try open()
        let table = bar.overlay.table
        func trailing(_ line: Int) throws -> String {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: line, makeIfNecessary: true) as? CommandBarCell)
            return cell.trailingLabel.isHidden ? "" : cell.trailingLabel.stringValue
        }
        XCTAssertEqual(try trailing(1), "", "a tab that is not selected shows nothing at its right")
        XCTAssertEqual(try trailing(8), "⌃⌘N", "New Space shows its shortcut")
        let newSpace = try XCTUnwrap(table.view(atColumn: 0, row: 8, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(newSpace.accessibilityLabel()?.hasSuffix("⌃⌘N"), true, "and reads it out: \(newSpace.accessibilityLabel() ?? "")")
        try arrow(down: true)
        XCTAssertEqual(try trailing(1), "Switch to Tab ↩")
        try arrow(down: true)
        XCTAssertEqual(try trailing(1), "", "the cue leaves with the selection")
        XCTAssertEqual(try trailing(2), "Open ↩", "a kept tab opens")
        for _ in 0..<3 { try arrow(down: true) }
        XCTAssertEqual(try trailing(6), "Go to Space ↩")
        try arrow(down: true)
        XCTAssertEqual(try trailing(8), "Run ↩", "the selected command says Run in place of its shortcut")
        bar.setQuery("papers")
        XCTAssertEqual(try trailing(1), "Show Folder ↩")
        bar.setQuery("swift concurrency")
        XCTAssertEqual(try trailing(0), "Search ↩")
        bar.setQuery("example.com/docs")
        XCTAssertEqual(try trailing(0), "Open ↩")
    }

    /// Intent: a click on a group heading does nothing (docs/command-bar.md, "Keys"), so it must not move
    /// the keyboard out of the field, and neither must a click on the card's message. AppKit gives a clicked
    /// view the keyboard only when it accepts it.
    func testTheListAndTheMessageRefuseTheKeyboard() throws {
        try open()
        XCTAssertFalse(bar.overlay.table.acceptsFirstResponder, "a click on the list cannot take the keyboard from the field")
        func find(_ view: NSView) -> NSTextField? {
            view.identifier?.rawValue == "commandbar.message" ? view as? NSTextField : view.subviews.lazy.compactMap(find).first
        }
        let message = try XCTUnwrap(find(bar.overlay))
        XCTAssertFalse(message.isSelectable, "nor can a click on the message under the field: selectable text takes it")
    }

    /// Intent: in Add Pane mode Return opens a tab in the new pane, so its row and VoiceOver both say Open
    /// (docs/command-bar.md, the add mode).
    func testAddPaneModeSaysOpenForATabOnTheRowAndToVoiceOver() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        _ = try await openTab("/page/two", title: "Page two")
        window.openSplitView()
        XCTAssertNotNil(bar.addingPane)
        bar.setQuery("one")
        XCTAssertEqual(bar.selectedEntry?.kind, .tab)
        let row = try XCTUnwrap(bar.tableRow(of: 0))
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(cell.trailingLabel.stringValue, "Open ↩")
        let spoken = bar.overlay.field.accessibilityValueDescription() ?? ""
        XCTAssertTrue(spoken.hasPrefix("Page one") && spoken.hasSuffix(", Open"), spoken)
    }

    func testEscapeAndOutsideClickPutFocusBackOnThePage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertTrue(window.window?.makeFirstResponder(webView) == true)
        try open()
        try escapeKey()
        assertFocus(on: webView)

        try open()
        let outside = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 2, y: 2), modifierFlags: [],
                                         timestamp: 0, windowNumber: window.window!.windowNumber, context: nil,
                                         eventNumber: 0, clickCount: 1, pressure: 1)!
        bar.overlay.mouseDown(with: outside)
        XCTAssertFalse(bar.isOpen, "a click outside the card closes it")
        assertFocus(on: webView)
    }

    // MARK: Activation

    func testReturnActivatesTheLiveTabWithoutReplacingOrReloadingIt() async throws {
        let formTab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(formTab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: formTab)
        let rawToken = try await js("return window.__token", in: formTab)
        let token = try XCTUnwrap(rawToken as? String)
        let webView = try XCTUnwrap(formTab.webView)
        let extensionTab = try XCTUnwrap(formTab.extensionTab)

        let other = try await openTab("/page/other", title: "Page other")
        XCTAssertTrue(window.selectedTab === other)
        XCTAssertFalse(formTab.webView?.superview === window.content.webContainer, "the form page is not shown")

        try open()
        try type("form")
        XCTAssertEqual(titles, ["Form"])
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        XCTAssertTrue(window.selectedTab === formTab)
        XCTAssertTrue(browser.liveTabs[formTab.nodeID] === formTab, "the same live tab")
        XCTAssertTrue(formTab.webView === webView, "the same web view")
        XCTAssertTrue(formTab.extensionTab === extensionTab)
        XCTAssertEqual(formTab.committedNavigationCount, 1)
        XCTAssertEqual(server.count("/form"), 1, "no second request")
        let value = try await js("return document.getElementById('field').value", in: formTab) as? String
        XCTAssertEqual(value, "still here", "typed input survived")
        let now = try await js("return window.__token", in: formTab) as? String
        XCTAssertEqual(now, token, "same JS heap")
        XCTAssertEqual(state.nodes.count(where: { $0.value.kind == .tab && $0.value.url == server.url("/form") }), 1)
        assertFocus(on: webView)
        XCTAssertEqual(window.sidebar.row(of: formTab.nodeID), window.sidebar.outlineView.selectedRow)
    }

    func testReturnOnAKeptTabInAnotherSpaceSwitchesWithoutLoadingOtherPages() throws {
        let library = try makeLibrary()
        let remembered = NodeID()
        try browser.tryPerform([.openTab(id: remembered, url: server.url("/page/remembered"), title: "Remembered",
                                         at: Location(.kept(library.work)))])
        // Home is shown; Work remembers another page than the one searched for.
        try browser.tryPerform([.activate(remembered), .selectSpace(library.home)])
        window.show(space: library.home)
        XCTAssertNil(browser.liveTabs[remembered])

        try open()
        try type("page work")
        XCTAssertEqual(selectedTitle(), "Page work")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work)
        XCTAssertEqual(state.selectedSpaceID, library.work)
        XCTAssertEqual(window.selectedNodeID, library.workPage)
        XCTAssertNotNil(browser.liveTabs[library.workPage])
        XCTAssertNil(browser.liveTabs[remembered], "the space's other remembered page was not opened on the way")
        XCTAssertEqual(state.nodes[library.workPage]?.container, .kept(library.work), "nothing was duplicated or moved")
    }

    func testReturnOnAnEaselInAFolderOfAVisitedSpaceOpensItWithoutLoadingTheSpacesLastPage() throws {
        let library = try makeLibrary()
        let ideas = NodeID(), easel = NodeID()
        try browser.tryPerform([
            .createFolder(id: ideas, title: "Ideas", at: Location(.kept(library.work))),
            .createEasel(id: easel, title: "Moodboard", at: Location(.kept(library.work), parent: ideas)),
            .setFolderExpanded(ideas, false),
        ])
        // The window showed Work's page, then went home, and that page was released.
        window.show(space: library.work)
        window.select(node: library.workPage)
        XCTAssertEqual(window.selectedNodeID, library.workPage)
        window.show(space: library.home)
        browser.unload(library.workPage)
        XCTAssertNil(browser.liveTabs[library.workPage])

        try open()
        try type("moodboard")
        XCTAssertEqual(selectedTitle(), "Moodboard")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work)
        XCTAssertEqual(window.selectedNodeID, easel)
        XCTAssertEqual(window.easel?.easelID, easel, "the easel's canvas shows")
        XCTAssertNil(browser.liveTabs[library.workPage], "the page the window last showed in Work was not opened")
        XCTAssertTrue(state.nodes[ideas]?.isExpanded == true)
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: easel), 0, "the easel has a row in the sidebar")
    }

    func testReturnOnASpaceShowsItAndOnAFolderRevealsIt() throws {
        let library = try makeLibrary()
        try browser.tryPerform([.setFolderExpanded(library.research, false), .setFolderExpanded(library.papers, false)])
        window.show(space: library.work)
        XCTAssertEqual(window.spaceID, library.work)

        try open()
        try type("papers")
        XCTAssertEqual(selectedTitle(), "Papers")
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.spaceID, library.home, "the folder's space is shown")
        XCTAssertTrue(state.nodes[library.research]?.isExpanded == true)
        XCTAssertTrue(state.nodes[library.papers]?.isExpanded == true, "the folder and the ones around it are open")
        let row = window.sidebar.row(of: library.papers)
        XCTAssertGreaterThanOrEqual(row, 0, "the folder has a row in the sidebar")
        XCTAssertTrue(window.sidebar.outlineView.isItemExpanded(window.sidebar.item(.node(library.papers))))
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: try XCTUnwrap(state.children(ofFolder: library.papers).first?.id)), 0)

        try open()
        try type("work")
        XCTAssertEqual(titles, ["Work", "Page work"])
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work)
        XCTAssertEqual(state.profiles[window.profileID]?.lastSelectedSpaceID, library.work)
    }

    func testReturnOnATabInACollapsedFolderOpensTheFoldersAroundIt() throws {
        let library = try makeLibrary()
        try browser.tryPerform([.setFolderExpanded(library.research, false), .setFolderExpanded(library.papers, false)])
        let form = try XCTUnwrap(state.children(ofFolder: library.papers).first?.id)
        XCTAssertLessThan(window.sidebar.row(of: form), 0, "the kept tab starts hidden")

        try open()
        try type("form")
        XCTAssertEqual(selectedTitle(), "Form")
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.selectedNodeID, form)
        XCTAssertTrue(state.nodes[library.research]?.isExpanded == true)
        XCTAssertTrue(state.nodes[library.papers]?.isExpanded == true)
        let row = window.sidebar.row(of: form)
        XCTAssertGreaterThanOrEqual(row, 0, "the shown tab has a row in the sidebar")
        XCTAssertEqual(row, window.sidebar.outlineView.selectedRow)
    }

    func testRevealingAFolderInAnotherSpaceFocusesTheShownPage() async throws {
        let library = try makeLibrary()
        let homeTab = try await openTab("/page/home", title: "Page home")
        window.show(space: library.work)
        let workTab = try await openTab("/page/away", title: "Page away")
        let workView = try XCTUnwrap(workTab.webView)
        XCTAssertTrue(window.window?.makeFirstResponder(workView) == true)

        try open()
        try type("papers")
        XCTAssertEqual(selectedTitle(), "Papers")
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.spaceID, library.home)
        XCTAssertNotEqual(workView.window, window.window, "the previous page left the window with its space")
        XCTAssertTrue(window.selectedTab === homeTab)
        assertFocus(on: try XCTUnwrap(homeTab.webView))
    }

    func testReturnOnWebAppsFollowsTheirDisplayMode() async throws {
        let library = try makeLibrary()
        let tab = try XCTUnwrap(window.selectedTab)
        _ = tab
        let selection = window.selectedNodeID

        try open()
        try type("fixture")
        XCTAssertEqual(titles, ["Fixture App"])
        try returnKey()
        let appWindow = try XCTUnwrap(browser.appWindows[library.appWindow], "a window-mode app opens in its own window")
        XCTAssertEqual(window.selectedNodeID, selection, "the browser window keeps what it showed")
        XCTAssertEqual(window.spaceID, library.home)
        XCTAssertEqual(browser.appWindows.count, 1)
        let page = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(page, title: "Fixture App")
        XCTAssertFalse(appWindow.window?.isVisible ?? true)

        try open()
        try type("fixture")
        try returnKey()
        XCTAssertTrue(browser.appWindows[library.appWindow] === appWindow, "an open app is brought forward, not duplicated")
        XCTAssertEqual(server.count("/app"), 1)

        // The same app set to open as a tab uses the browser window.
        browser.appWindows[library.appWindow]?.window?.close()
        try browser.tryPerform([.setDisplayMode(library.appWindow, .tab)])
        window.show(space: library.work)
        try open()
        try type("fixture")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.home)
        XCTAssertEqual(window.selectedNodeID, library.appWindow)
        XCTAssertNil(browser.appWindows[library.appWindow])
        let shown = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(shown, title: "Fixture App")
        assertFocus(on: try XCTUnwrap(shown.webView))
    }

    func testFavoritesActivateInTheCurrentSpace() throws {
        let library = try makeLibrary()
        window.show(space: library.work)
        try open()
        try type("page fav")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work, "a favorite shows in every space, so the space stays")
        XCTAssertEqual(window.selectedNodeID, library.favorite)
    }

    // MARK: With the Library

    /// The launcher and the sidebar Library read the same store and never show at once: the launcher does not offer
    /// archived tabs, Archived tabs lists them, and opening either one closes the other.
    func testBarAndLibraryRunTogetherOnTheSameStore() throws {
        let fixture = try makeLibrary()
        try performMenu("History", "Show Library")
        XCTAssertEqual(window.window?.isVisible, false, "hidden mode never shows a window")
        let shelf = try XCTUnwrap(window.shelf)
        XCTAssertEqual(shelf.category, .archived)

        // Closing a temporary tab archives it: the Library lists it, the bar does not offer it.
        try browser.tryPerform([.closeTab(fixture.alpha)])
        XCTAssertTrue(shelf.overlay.archive.tabs.contains { $0.title == "Page alpha" }, "the Library lists the archived tab")
        try open()
        XCTAssertFalse(shelf.isOpen, "the launcher and the Library never show at once")
        try type("page alpha")
        XCTAssertEqual(titles, [], "archived tabs are not offered by the bar")

        // A kept tab in a folder stays searchable and activates.
        bar.setQuery("form")
        XCTAssertEqual(titles, ["Form"])
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.selectedNodeID.flatMap { state.nodes[$0]?.displayTitle }, "Form")

        // Opening the Library closes the launcher, and its search starts empty.
        try open()
        try performMenu("History", "Show Library")
        XCTAssertFalse(bar.isOpen)
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.overlay.archive.search.stringValue, "")
    }

    // MARK: Stale entries

    func testRemovedEntriesAreNotActivated() throws {
        let library = try makeLibrary()
        try open()
        try type("alpha")
        XCTAssertEqual(selectedTitle(), "Page alpha")
        // The store changes without the windows being told, as in a race with another window.
        _ = try browser.store.perform([.deleteNode(library.alpha)])
        let before = state.nodes.count
        try returnKey()
        XCTAssertTrue(bar.isOpen, "a missing entry keeps the bar open")
        XCTAssertEqual(bar.overlay.noticeText, "That item is no longer available.")
        XCTAssertTrue(bar.results.isEmpty)
        XCTAssertNil(browser.liveTabs[library.alpha])
        XCTAssertEqual(state.nodes.count, before, "nothing was created")
        XCTAssertNotEqual(window.selectedNodeID, library.alpha)
    }

    func testEntriesMovedToAnotherProfileAreNotActivated() throws {
        let library = try makeLibrary()
        try open()
        try type("page alpha")
        XCTAssertEqual(selectedTitle(), "Page alpha")
        _ = try browser.store.perform([.move([library.alpha], to: Location(.temporary(library.otherSpace), index: 0),
                                             crossProfile: .confirmed)])
        try returnKey()
        XCTAssertTrue(bar.isOpen)
        XCTAssertNotNil(bar.overlay.noticeText)
        XCTAssertNil(browser.liveTabs[library.alpha], "the foreign profile's page was not opened in this window")
        XCTAssertEqual(window.profileID, library.otherSpace == window.spaceID ? library.other : state.spaces[library.home]?.profileID)
        XCTAssertFalse(titles.contains("Page alpha"))
        XCTAssertFalse(titles.contains("Page alpha other"))
        XCTAssertTrue(titles.isEmpty)
    }

    func testEntriesMovedWithinTheProfileResolveToTheirNewPlace() throws {
        let library = try makeLibrary()
        try open()
        try type("page alpha")
        XCTAssertEqual(selectedTitle(), "Page alpha")
        _ = try browser.store.perform([.move([library.alpha], to: Location(.temporary(library.work), index: 0))])
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.spaceID, library.work, "it is activated where it is now")
        XCTAssertEqual(window.selectedNodeID, library.alpha)
    }

    func testClickingAResultActivatesIt() throws {
        let library = try makeLibrary()
        try open()
        try type("work")
        let row = try XCTUnwrap(bar.rows.firstIndex { $0.title == "Page work" }.flatMap(bar.tableRow(of:)))
        bar.overlay.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        // A click sends the table's action; with no pointer the selected row is the one acted on.
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(bar.overlay.table.action), to: bar.overlay.table.target, from: bar.overlay.table))
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.selectedNodeID, library.workPage)
    }
}

// MARK: - Launcher

/// ⌘T opens the same bar as a launcher: Return with nothing typed gives a blank tab, typed text opens a new
/// tab, Escape opens nothing, and commands do what their menu items do.
@MainActor
final class LauncherTests: ShellTestCase {
    var bar: CommandBarController { window.commandBar! }

    func pressCommandT() throws {
        try performMenu("File", "New Tab")
        XCTAssertEqual(window.commandBar?.isOpen, true)
    }

    func testCommandTOpensTheLauncherAndReturnWithNothingTypedGivesABlankTab() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let nodes = browser.state.nodes.count
        try pressCommandT()
        XCTAssertEqual(browser.state.nodes.count, nodes, "opening the launcher creates nothing")
        XCTAssertTrue(window.selectedTab === first)
        bar.setQuery("   ")
        XCTAssertNil(bar.selectedEntry)
        bar.activateSelection()
        XCTAssertFalse(bar.isOpen)
        let blank = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(blank.isBlank)
        XCTAssertTrue(window.sidebar.addressField.isEditing, "the blank tab's address field is ready")
        XCTAssertEqual(browser.state.nodes.count, nodes + 1)
    }

    func testTypedAddressesAndSearchesOpenANewTabAndEscapeOpensNothing() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let webView = try XCTUnwrap(first.webView)
        XCTAssertTrue(window.window?.makeFirstResponder(webView) == true)
        let nodes = browser.state.nodes.count
        try pressCommandT()
        bar.setQuery(server.url("/page/typed").absoluteString)
        XCTAssertEqual(bar.selectedEntry?.kind, .openAddress)
        bar.close(restoringFocus: true)
        XCTAssertEqual(browser.state.nodes.count, nodes, "Escape opened nothing")
        XCTAssertEqual(server.count("/page/typed"), 0, "and loaded nothing")
        XCTAssertTrue(window.window?.firstResponder === webView, "focus went back to the page")

        try pressCommandT()
        bar.setQuery(server.url("/page/typed").absoluteString)
        bar.activateSelection()
        let opened = try XCTUnwrap(window.selectedTab)
        XCTAssertFalse(opened === first)
        try await waitForLoad(opened, title: "Page typed")
        XCTAssertEqual(browser.state.children(of: .temporary(window.spaceID)).first?.id, opened.nodeID, "at the top of the tabs")

        try pressCommandT()
        bar.setQuery("loon launcher words")
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb)
        bar.activateSelection()
        let searched = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(searched)
        XCTAssertEqual(searched.url?.path(), "/page/search")
        XCTAssertTrue(first.webView === webView && first.committedNavigationCount == 1, "the first page never reloaded")
    }

    func testCommandsDoWhatTheirMenuItemsDo() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        func run(_ query: String, expecting title: String) throws {
            try pressCommandT()
            bar.setQuery(query)
            XCTAssertEqual(bar.selectedEntry?.title, title, query)
            XCTAssertEqual(bar.selectedEntry?.kind, .command)
            bar.activateSelection()
            XCTAssertEqual(bar.isOpen, title == "Open in Split View")
        }
        try run("extensions", expecting: "Extensions")
        XCTAssertNotNil(ExtensionsSettingsController.shared(for: browser), "the extension manager opened, hidden")
        try run("library", expecting: "Library")
        XCTAssertEqual(window.shelf?.isOpen, true, "the sidebar Library opened")
        XCTAssertEqual(window.shelf?.category, .archived)
        window.shelf?.close(restoringFocus: false)
        try run("customize", expecting: "Customize Space")
        XCTAssertNotNil(window.customization)
        try run("about", expecting: "About Loon")
        XCTAssertEqual(browser.aboutPanelRequests, 1, "the standard About panel was asked for")
        let spaces = browser.state.spaces(in: window.profileID).count
        try run("new space", expecting: "New Space")
        XCTAssertEqual(browser.state.spaces(in: window.profileID).count, spaces + 1)
        window.show(space: try XCTUnwrap(browser.state.spaces(in: window.profileID).first?.id))
        window.select(tab)
        try run("split", expecting: "Open in Split View")
        XCTAssertNil(window.shownSplit)
        XCTAssertTrue(bar.isOpen)
        bar.setQuery(server.url("/page/split").absoluteString)
        bar.activateSelection()
        XCTAssertNotNil(window.shownSplit)
        try run("close split", expecting: "Close Split View")
        XCTAssertNil(window.shownSplit)
        try run("toggle sidebar", expecting: "Toggle Sidebar")
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        XCTAssertEqual(window.window?.isVisible, false)
        try await saveScreenshot("launcher-after-commands")
    }

    func testTheLauncherReadsInTheMiddleOfThePageAreaAtNarrowSizes() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        for (width, appearance) in [(1280.0, NSAppearance.Name.aqua), (1280, .darkAqua), (760, .aqua)] {
            window.window?.setContentSize(NSSize(width: width, height: 820))
            try pressCommandT()
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let card = bar.overlay.card.frame
            let pageArea = bar.overlay.convert(window.pageArea.view.bounds, from: window.pageArea.view)
            XCTAssertGreaterThanOrEqual(card.minX, pageArea.minX + 23, "the card keeps its margin at \(width) pt")
            XCTAssertLessThanOrEqual(card.maxX, bar.overlay.bounds.maxX - 23)
            XCTAssertEqual(card.midX, pageArea.midX, accuracy: 0.5, "in the middle of the page area at \(width) pt")
            try await saveScreenshot("launcher-empty-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            bar.setQuery("page")
            try await saveScreenshot("launcher-typed-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            bar.close(restoringFocus: true)
        }
        window.window?.appearance = nil
    }
}
