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
    /// The list's rows as they read top to bottom.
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
    /// Work: two temporary tabs. A second profile holds a tab that must never show up.
    func makeLibrary() throws -> Library {
        let home = window.spaceID
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let research = NodeID(), papers = NodeID(), kept = NodeID(), alpha = NodeID(), favorite = NodeID()
        let app = NodeID(), workPage = NodeID(), workTemp = NodeID(), foreign = NodeID()
        let other = ProfileID(), otherSpace = SpaceID()
        try browser.tryPerform([
            .openTab(id: alpha, url: server.url("/page/alpha"), title: "Page alpha", at: Location(.temporary(home), index: 0)),
            .createFolder(id: research, title: "Research", at: Location(.kept(window.profileID))),
            .createFolder(id: papers, title: "Papers", at: Location(.kept(window.profileID), parent: research)),
            .openTab(id: kept, url: server.url("/form"), title: "Form", at: Location(.kept(window.profileID), parent: papers)),
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
            .addWebApp(id: app, url: server.url("/app?\(server.port)"), title: "Fixture App", displayMode: .window,
                       at: Location(.kept(window.profileID))),
            .openTab(id: workPage, url: server.url("/page/work"), title: "Page work", at: Location(.temporary(work))),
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

    /// Loon's application menu stays as short as Arc's: the choices that have a pane live in Settings, and Services is
    /// where every Mac app keeps it.
    func testAppMenuIsNamedLoon() throws {
        let app = try XCTUnwrap(MainMenu.make().items.first?.submenu)
        XCTAssertEqual(app.title, "Loon")
        XCTAssertEqual(app.items.map(\.title).filter { !$0.isEmpty },
                       ["About Loon", "App Icon", "Settings…", "Check for Updates…", "Make Loon the Default Browser…",
                        "Services", "Hide Loon", "Hide Others", "Show All", "Quit Loon"])
        XCTAssertEqual(app.item(withTitle: "Check for Updates…")?.action, #selector(AppDelegate.checkForUpdates(_:)))
        XCTAssertNotNil(app.item(withTitle: "Services")?.submenu)
        // AppKit keeps the first services menu a process gives it, so in a test run it is the first menu bar made.
        XCTAssertEqual(NSApp.servicesMenu?.title, "Services", "macOS fills Services with its services")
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
                       [.command, .option])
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

    /// The brief: macOS changed "suoben" to "Suoben" as it was typed; the address field and the launcher's field keep what
    /// is typed as typed too. macOS gives a test process no corrections at all, so this reads the switch AppKit's typing
    /// reads in each field's editor instead of typing.
    func testTheAddressFieldAndLauncherDoNotCorrectTyping() throws {
        let address = window.sidebar.addressField.textField
        XCTAssertTrue(window.window?.makeFirstResponder(address) == true)
        let addressEditor = try XCTUnwrap(address.currentEditor() as? NSTextView)
        XCTAssertFalse(addressEditor.isAutomaticSpellingCorrectionEnabled, "address field")
        try open()
        let launcherEditor = try XCTUnwrap(bar.overlay.field.currentEditor() as? NSTextView)
        XCTAssertFalse(launcherEditor.isAutomaticSpellingCorrectionEnabled, "launcher")
    }

    // MARK: Search

    func testSearchListsTheCurrentProfileOnlyWithKindAndContext() throws {
        let library = try makeLibrary()
        try open()
        // The fixture's pages were all made at one moment, so the recent tabs are listed by title.
        XCTAssertEqual(listed, ["Errand", "Form", "Page alpha", "Page work"],
                       "open and kept tabs of every space and nothing else: spaces and actions are found by typing")
        XCTAssertEqual(bar.rows.prefix(4).map(\.detail), ["Work", "Kept tab", "Home", "Work"])
        XCTAssertEqual(commandTitles, ["New Window", "New Private Window", "New Little Window", "New Space", "New Folder",
                                       "Close Tab", "Clear Tabs", "Open in Split View", "File Library", "Downloads", "Edit Space",
                                       "Settings", "General Settings",
                                       "Appearance Settings", "Privacy Settings", "Boosts Settings", "Extensions", "Library",
                                       "Toggle Sidebar", "Focus Sidebar", "About Loon"],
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
        XCTAssertEqual(try entry("Papers").detail, "Folder · Research")
        XCTAssertEqual(try entry("Form").detail, "Kept tab · Research › Papers")
        XCTAssertEqual(try entry("Form").address, "127.0.0.1:\(server.port)/form")
        XCTAssertEqual(try entry("Fixture App").kind, .webApp)
        XCTAssertEqual(try entry("Page alpha").detail, "Tab · Home")
        XCTAssertEqual(try entry("Page work").detail, "Tab · Work")
        XCTAssertEqual(try entry("Settings").detail, "", "a command's title says what it does")
        // Focus Sidebar: the command shows its primary shortcut, not its alternate.
        XCTAssertEqual(try entry("Focus Sidebar").address, "⌥⌘S")
        XCTAssertEqual(try entry("Settings").address, "⌘,", "with its menu shortcut beside it")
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
        XCTAssertEqual(listed, ["Work", "Search the web for “work”", "Page work"])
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
        // docs/command-bar.md: five rows at most, the top hit, the search row, then the best other matches.
        XCTAssertEqual(listed, ["Settings", "Search the web for “settings”", "General Settings", "Appearance Settings",
                                "Privacy Settings"], "the top hit, the search row and three more matches")
        XCTAssertEqual(titles, ["Settings", "General Settings", "Appearance Settings", "Privacy Settings"],
                       "titles before keywords: Edit Space and Extensions, found by keyword, do not fit")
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

    /// The launcher is centered on the whole window; in Dark over a light shade of everything under it, sidebar
    /// included, so the card stands apart, and in Light over nothing, as Arc's (asked for as Loon being as bright as
    /// Arc, whose page stays white under its search bar). It keeps its focus, its keys and its place under nothing but
    /// itself.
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
            if appearance == .aqua {
                XCTAssertEqual(pageAfter, pageBefore, accuracy: 0.005, "light: nothing shades the page under the bar")
                XCTAssertEqual(sidebarAfter, sidebarBefore, accuracy: 0.005, "light: nor the sidebar")
            } else {
                XCTAssertLessThan(pageAfter, pageBefore - 0.04, "\(name): the page under the bar is shaded")
                XCTAssertGreaterThan(pageAfter, pageBefore * 0.6, "\(name): lightly, not a modal dim")
                XCTAssertLessThan(sidebarAfter, sidebarBefore - 0.02, "\(name): the sidebar is shaded with it")
                XCTAssertGreaterThan(sidebarAfter, sidebarBefore * 0.6, "\(name): lightly")
            }
            let card = bar.overlay.card.convert(bar.overlay.card.bounds, to: nil)
            let whole = try XCTUnwrap(window.window?.contentView).bounds
            XCTAssertEqual(card.midX, whole.midX, accuracy: 0.5, "\(name): the card is centered on the whole window, as in Arc")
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
        XCTAssertEqual(selectedTitle(), "Page work", "and at the bottom, the last of the recent tabs")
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

    /// Intent: as in Arc's ⌘T bar (the approved plan to match it), the list has no headings: its rows stand
    /// every 50 pt and the arrow keys step through them one by one, stopping at either end.
    func testArrowKeysStepThroughRowsEvery50Points() throws {
        _ = try makeLibrary()
        try open()
        let table = bar.overlay.table
        XCTAssertEqual(listed, ["Errand", "Form", "Page alpha", "Page work"])
        XCTAssertEqual(table.numberOfRows, 4)
        var down: [Int] = []
        for _ in 0..<5 {
            try arrow(down: true)
            down.append(table.selectedRow)
        }
        XCTAssertEqual(down, [0, 1, 2, 3, 3], "the last row holds the selection")
        XCTAssertEqual(selectedTitle(), "Page work")
        var up: [Int] = []
        for _ in 0..<4 {
            try arrow(down: false)
            up.append(table.selectedRow)
        }
        XCTAssertEqual(up, [2, 1, 0, 0])
        XCTAssertEqual(selectedTitle(), "Errand")
        XCTAssertEqual(table.rect(ofRow: 1).height, 50)
        XCTAssertEqual(table.rect(ofRow: 1).minY, 50)
    }

    /// Intent: as in Arc's ⌘T bar (the approved plan to match it), an open tab's row says Switch to Tab beside
    /// an arrow whether chosen or not; a page that is not open shows its site's domain after its title; other
    /// rows say what Return does only while chosen, and a command shows its shortcut until then
    /// (docs/command-bar.md, "How it looks").
    func testOpenTabsSayFromTheStartWhatReturnDoesAndOtherRowsWhenChosen() throws {
        let library = try makeLibrary()
        try browser.tryPerform([.keepTab(library.workPage)])
        // Gives the kept Page work a live page, as if it had been shown earlier, so its row is an open tab.
        _ = browser.liveTab(for: library.workPage, host: window)
        try open()
        let table = bar.overlay.table
        func cell(_ row: Int) throws -> CommandBarCell {
            try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
        }
        func right(_ row: Int) throws -> String {
            let cell = try cell(row)
            guard !cell.cueLabel.isHidden else { return "" }
            return cell.cueLabel.stringValue + (cell.arrowBox.isHidden ? "" : " →")
        }
        let site = "127.0.0.1"
        XCTAssertEqual(listed, ["Errand", "Form", "Page alpha", "Page work"])
        XCTAssertEqual(try right(0), "Switch to Tab →", "an open tab, not chosen")
        XCTAssertEqual(try right(1), "", "a kept page that is not open says nothing at its right")
        XCTAssertEqual(try cell(1).suffixLabel.stringValue, " - \(site)", "and shows its site")
        XCTAssertTrue(try cell(0).suffixLabel.isHidden, "an open tab shows no site")
        XCTAssertEqual(try right(3), "Switch to Tab →", "a kept tab with a live page is an open tab too")
        XCTAssertTrue(try cell(3).suffixLabel.isHidden, "and shows no site")
        try arrow(down: true)
        try arrow(down: true)
        XCTAssertEqual(try right(1), "Open →", "a kept page opens")
        XCTAssertEqual(try right(0), "Switch to Tab →")

        bar.setQuery("new space")
        XCTAssertEqual(try right(0), "Run →", "the chosen command says Run")
        bar.setQuery("new")
        let newSpace = try XCTUnwrap(bar.rows.firstIndex { $0.title == "New Space" })
        XCTAssertNotEqual(bar.selectedIndex, newSpace)
        XCTAssertEqual(try right(newSpace), "⌃⌘N", "a command not chosen shows its shortcut, with no arrow")
        XCTAssertEqual(try cell(newSpace).accessibilityLabel()?.hasSuffix("⌃⌘N"), true, "and reads it out")
        bar.setQuery("papers")
        XCTAssertEqual(try right(0), "Show Folder →")
        bar.setQuery("swift concurrency")
        XCTAssertEqual(try right(0), "Search →")
        bar.setQuery("example.com/docs")
        XCTAssertEqual(try right(0), "Open →")

        try browser.tryPerform([.openTab(id: NodeID(), url: URL(fileURLWithPath: "/Users/someone/notes.html"),
                                         title: "Local notes", at: Location(.kept(window.profileID)))])
        bar.setQuery("local notes")
        let notes = try XCTUnwrap(bar.rows.firstIndex { $0.title == "Local notes" })
        XCTAssertTrue(try cell(notes).suffixLabel.isHidden, "a file page has no site to show, not the first folder of its path")
    }

    /// Intent: a page that is not open reads as its title, a space, the dash, a space and its site (docs/command-bar.md,
    /// "How it looks"). The labels overlapped, so the row drew "Form- 127.0.0.1" while their strings kept the space;
    /// this reads the drawn row.
    func testASitesRowIsDrawnWithASpaceOnEachSideOfTheDash() throws {
        _ = try makeLibrary()
        try open()
        let row = try XCTUnwrap(bar.rows.firstIndex { $0.title == "Form" })
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(cell.titleLabel.stringValue + cell.suffixLabel.stringValue, "Form - 127.0.0.1")
        cell.layoutSubtreeIfNeeded()
        let scale: CGFloat = 4
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell.bounds.width * scale),
                                                 pixelsHigh: Int(cell.bounds.height * scale), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = cell.bounds.size
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let inked = (Int(cell.titleLabel.frame.minX * scale)..<Int(cell.suffixLabel.frame.maxX * scale)).filter { x in
            (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.2 }
        }
        // At this size letters stand at most 2 pt apart, and a space leaves more than 3.
        let spaces = zip(inked, inked.dropFirst()).map { CGFloat($1 - $0 - 1) / scale }.filter { $0 > 3 }
        XCTAssertEqual(spaces.count, 2, "one before the dash and one after it, in points: \(spaces)")
    }

    /// Intent: a click on the list must not move the keyboard out of the field (docs/command-bar.md, "Keys"),
    /// and neither must a click on the card's message. AppKit gives a clicked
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
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(cell.cueLabel.stringValue, "Open")
        XCTAssertFalse(cell.cueLabel.isHidden)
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

    func testReturnOnATabInAnotherSpaceSwitchesWithoutLoadingOtherPages() throws {
        let library = try makeLibrary()
        let remembered = NodeID()
        try browser.tryPerform([.openTab(id: remembered, url: server.url("/page/remembered"), title: "Remembered",
                                         at: Location(.temporary(library.work)))])
        // Home is shown; Work remembers another page than the one searched for.
        try browser.tryPerform([.activate(remembered), .selectSpace(library.home)])
        window.show(space: library.home)
        XCTAssertNil(browser.liveTabs[remembered])

        try open()
        try type("page work")
        XCTAssertEqual(listed, ["Search the web for “page work”", "Page work"])
        try arrow(down: true)
        XCTAssertEqual(selectedTitle(), "Page work")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work)
        XCTAssertEqual(state.selectedSpaceID, library.work)
        XCTAssertEqual(window.selectedNodeID, library.workPage)
        XCTAssertNotNil(browser.liveTabs[library.workPage])
        XCTAssertNil(browser.liveTabs[remembered], "the space's other remembered page was not opened on the way")
        XCTAssertEqual(state.nodes[library.workPage]?.container, .temporary(library.work), "nothing was duplicated or moved")
    }

    /// Intent: typing the name of a tab open in another space must not make switching to it the default; Return
    /// searches what was typed, and the tab stays one arrow away (the owner's ask: "i dont want you to be able to
    /// search and transfer as the main thing into a tab already open in another space").
    func testReturnSearchesWhenTheMatchIsATabOpenInAnotherSpace() async throws {
        let library = try makeLibrary()
        let errand = try XCTUnwrap(state.children(of: .temporary(library.work)).first { $0.title == "Errand" }?.id)
        _ = browser.liveTab(for: errand, host: window)

        try open()
        try type("errand")
        XCTAssertEqual(listed, ["Search the web for “errand”", "Errand"])
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb, "the search row leads and is chosen")
        XCTAssertEqual(bar.actionLabel(for: try XCTUnwrap(bar.rows.last)), "Switch to Tab")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.home, "the window stayed in its space")
        let searched = try XCTUnwrap(window.selectedTab)
        XCTAssertNotEqual(searched.nodeID, errand)
        try await waitForLoad(searched)
        XCTAssertEqual(searched.url?.path(), "/page/search")
        XCTAssertEqual(state.nodes[errand]?.container, .temporary(library.work), "the tab in Work was left where it was")

        try open()
        try type("errand")
        try arrow(down: true)
        XCTAssertEqual(selectedTitle(), "Errand")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work, "chosen, the tab is still switched to")
        XCTAssertEqual(window.selectedNodeID, errand)
    }

    /// Intent: the launcher lists the search engine's suggestions under the search row, as Arc's bar does (the
    /// owner: "the search bar misses some things", beside Arc listing hellbent meaning and hellenistic under
    /// hello), and Return on one searches it. The engine's answer is Google's real answer for "hello".
    func testSuggestionsListUnderTheSearchRowAndReturnSearchesOne() async throws {
        var asked: [String] = []
        browser.searchSuggestions = { query, _ in
            asked.append(query)
            return query == "hello" ? SearchSuggestions.parse(Data(SearchSuggestionsTests.googleHello.utf8)) : []
        }
        try open()
        try type("hello")
        try await waitAsync("the engine's suggestions to be listed") { self.listed.count == 5 }
        XCTAssertEqual(listed, ["Search the web for “hello”", "hello fresh", "hello kitty", "hello pizza", "hellomillions"],
                       "the suggestion that repeats the typed text is left out; the rest fill the list")
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb, "the search row stays chosen when suggestions arrive")
        XCTAssertTrue(asked.allSatisfy { "hello".hasPrefix($0) }, "asked only for what was typed: \(asked)")
        XCTAssertEqual(asked.last, "hello")

        try arrow(down: true)
        try arrow(down: true)
        XCTAssertEqual(selectedTitle(), "hello kitty")
        XCTAssertEqual(bar.actionLabel(for: try XCTUnwrap(bar.selectedEntry)), "Search")
        try returnKey()
        let searched = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(searched)
        XCTAssertEqual(searched.url?.path(), "/page/search")
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(searched.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "q" }?.value, "hello kitty")
    }

    /// Intent: Settings > Privacy > Search suggestions off sends nothing typed in the launcher to the engine, and an
    /// address typed there never goes to it (docs/privacy.md, Searches).
    func testNoSuggestionIsAskedForWhenTurnedOffOrForAnAddress() async throws {
        var asked: [String] = []
        browser.searchSuggestions = { query, _ in
            asked.append(query)
            return ["\(query) suggested"]
        }
        try open()
        for address in ["example.com", "login.example.com/authorize?redirect_uri=https://app.example.com/cb",
                        "https://contoso.sharepoint.com/sites/HR/Shared Documents/Plan.docx"] {
            bar.setQuery(address)
            XCTAssertEqual(bar.selectedEntry?.kind, .openAddress, address)
        }
        bar.close(restoringFocus: false)

        browser.setShowsSearchSuggestions(false)
        try open()
        try type("tides")
        // A request runs in a task the bar starts on the main actor, so it would have asked once the test yields.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(listed, ["Search the web for “tides”"])
        XCTAssertEqual(asked, [], "nothing typed was sent")

        browser.setShowsSearchSuggestions(true)
        bar.setQuery("tides")
        try await waitAsync("the suggestion to be listed") { self.listed.count == 2 }
        XCTAssertEqual(listed, ["Search the web for “tides”", "tides suggested"])
        XCTAssertEqual(asked, ["tides"])
    }

    func testHiddenEaselInAVisitedSpaceIsNotALauncherResult() throws {
        let library = try makeLibrary()
        let ideas = NodeID(), easel = NodeID()
        try browser.tryPerform([
            .createFolder(id: ideas, title: "Ideas", at: Location(.kept(window.profileID))),
            .createEasel(id: easel, title: "Moodboard", at: Location(.kept(window.profileID), parent: ideas)),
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
        XCTAssertFalse(bar.rows.contains { $0.target == .node(easel) })
        XCTAssertEqual(window.spaceID, library.home)
        XCTAssertNil(browser.liveTabs[library.workPage])
        XCTAssertEqual(state.nodes[ideas]?.isExpanded, false)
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
        XCTAssertEqual(window.spaceID, library.work, "this folder shows in every space, so the space stays")
        XCTAssertTrue(state.nodes[library.research]?.isExpanded == true)
        XCTAssertTrue(state.nodes[library.papers]?.isExpanded == true, "the folder and the ones around it are open")
        let row = window.sidebar.row(of: library.papers)
        XCTAssertGreaterThanOrEqual(row, 0, "the folder has a row in the sidebar")
        XCTAssertTrue(window.sidebar.outlineView.isItemExpanded(window.sidebar.item(.node(library.papers))))
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: try XCTUnwrap(state.children(ofFolder: library.papers).first?.id)), 0)

        window.show(space: library.home)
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

    func testRevealingAFolderKeepsTheSpaceAndFocusesTheShownPage() async throws {
        let library = try makeLibrary()
        window.show(space: library.work)
        let workTab = try await openTab("/page/away", title: "Page away")
        let workView = try XCTUnwrap(workTab.webView)
        XCTAssertTrue(window.window?.makeFirstResponder(workView) == true)

        try open()
        try type("papers")
        XCTAssertEqual(selectedTitle(), "Papers")
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.spaceID, library.work)
        XCTAssertTrue(window.selectedTab === workTab)
        assertFocus(on: workView)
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
        XCTAssertEqual(selectedTitle(), "Fixture App")
        try returnKey()
        XCTAssertEqual(window.spaceID, library.work, "this app shows in every space, so the space stays")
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
        XCTAssertEqual(shelf.section, .archived)

        // Closing a temporary tab archives it: the Library lists it, the bar does not offer it.
        try browser.tryPerform([.closeTab(fixture.alpha)])
        XCTAssertTrue(shelf.view.archive.tabs.contains { $0.title == "Page alpha" }, "the Library lists the archived tab")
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
        XCTAssertEqual(shelf.view.archive.search.stringValue, "")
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
        let row = try XCTUnwrap(bar.rows.firstIndex { $0.title == "Page work" })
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
        XCTAssertEqual(window.shelf?.section, .archived)
        window.shelf?.close(restoringFocus: false)
        try run("customize", expecting: "Edit Space")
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
        // Arc's command bar has Remove Split View, which takes the focused pane out and leaves its tab open
        // (start.arc.net/command-bar-actions); here it is the menu bar's Remove from Split View (⌃⇧-).
        let added = try XCTUnwrap(window.selectedTab)
        try run("remove from split", expecting: "Remove from Split View")
        XCTAssertNil(window.shownSplit, "a split left with one page ends")
        XCTAssertTrue(window.selectedTab === tab, "the page that stayed is on screen")
        XCTAssertNotNil(browser.liveTabs[added.nodeID], "the page taken out is still an open tab")
        window.openSplitView(with: added.nodeID)
        XCTAssertNotNil(window.shownSplit)
        try run("close split", expecting: "Close Split View")
        XCTAssertNil(window.shownSplit)
        try run("toggle sidebar", expecting: "Toggle Sidebar")
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        XCTAssertEqual(window.window?.isVisible, false)
        try await saveScreenshot("launcher-after-commands")
    }

    func testTheLauncherIsCenteredOnTheWindowAtNarrowSizes() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        for (width, appearance) in [(1280.0, NSAppearance.Name.aqua), (1280, .darkAqua), (760, .aqua)] {
            window.window?.setContentSize(NSSize(width: width, height: 820))
            try pressCommandT()
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let card = bar.overlay.card.frame
            XCTAssertGreaterThanOrEqual(card.minX, bar.overlay.bounds.minX + 23.5, "the card keeps its 24 pt margin at \(width) pt")
            XCTAssertLessThanOrEqual(card.maxX, bar.overlay.bounds.maxX - 23.5)
            XCTAssertEqual(card.midX, bar.overlay.bounds.midX, accuracy: 0.5, "centered on the window at \(width) pt")
            try await saveScreenshot("launcher-empty-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            bar.setQuery("page")
            try await saveScreenshot("launcher-typed-\(Int(width))-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
            bar.close(restoringFocus: true)
        }
        window.window?.appearance = nil
    }
}

extension CommandBarTests {
    /// Visited sites use their known artwork in both fields and on every matching launcher row, even if it
    /// arrives after typing. This visit uses WebKit's simulated response so the test makes no outside request.
    func testVisitedSiteArtworkReplacesTheLetters() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        let view = try XCTUnwrap(tab.webView)
        let page = try XCTUnwrap(URL(string: "https://www.field.invalid/notes"))
        let icons = window.context.favoriteIcons
        let origin = try XCTUnwrap(FavoriteIcons.origin(page))
        _ = icons.beginDiscovery(origin: origin, limited: false)
        view.loadSimulatedRequest(URLRequest(url: page), responseHTML: "<title>Field station</title><h1>Field notes</h1>")
        try await waitForLoad(tab, title: "Field station")
        try browser.tryPerform([.openTab(url: page.appending(path: "lake"), title: "Field journal", at: Location(.kept(window.profileID)))])
        try open()
        try type("fie")
        XCTAssertEqual(bar.rows.first?.kind, .visitedSite)
        let letter = try XCTUnwrap(bar.overlay.siteIcon)
        let selected = bar.selectedIndex
        icons.store(try XCTUnwrap(FavoriteIcons.thumbnail(favoriteIconArtwork())), origin: origin, persistent: true)
        window.sidebar.favoriteIconArrived(origin: origin)
        let art = try XCTUnwrap(icons.image(for: page))
        try await saveScreenshot("site", appearance: .darkAqua)
        XCTAssertFalse(bar.overlay.fieldIcon.image === letter)
        XCTAssertTrue(bar.overlay.fieldIcon.image === art)
        XCTAssertTrue(window.sidebar.addressField.siteIcon.image === art)
        XCTAssertEqual(bar.selectedIndex, selected)
        let matches = bar.rows.indices.filter { [.visitedSite, .keptTab, .tab].contains(bar.rows[$0].kind) }
        XCTAssertGreaterThanOrEqual(matches.count, 2)
        for row in matches {
            let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
            XCTAssertTrue(cell.imageView?.image === art, bar.rows[row].title)
        }
    }
}
